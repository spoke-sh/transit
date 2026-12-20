"""Two signed processes compete on disk. Inspect the resulting WAL independently."""
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import time

from runner.capture import identity, provenance
from runner.paths import ROOT


class ReplyFault:
    def __init__(self):
        self.dropped = []
        self.pages = []

    def observe(self, request, data):
        action = request.get("action")
        if not isinstance(action, dict):
            return False
        token = action.get("client_token", {})
        if "bind" in token or "commit_table" in token:
            receipt = json.loads(data)["result"]["client_token"]
            assert receipt["binding"] == next(iter(token.values()))
            self.dropped.append(receipt)
            return True
        query = action.get("client_progress", {}).get("list")
        if query is not None:
            page = json.loads(data)["result"]["client_progress"]["page"]
            ids = [int(state["receipt"]["operation_id"]) for state in page["entries"] if state]
            self.pages.append((query["scope"]["account"][0], query["pending"], query["after"], ids, page["next"]))
        return False


def events(root):
    data = (root / "token.events").read_bytes()
    assert not data or data.endswith(b"\n"), "Truncated token event"
    records = []
    for line in data.decode("ascii").splitlines():
        assert line.startswith("TOKEN ") and line[6:].strip(), line
        records.append(line.split()[1:])
    return records


def wait_event(root, mark, name, *children):
    limit = time.monotonic() + 12
    while time.monotonic() < limit:
        if any(row[0] == name for row in events(root)[mark:]):
            return
        if any(child.poll() is not None for child in children):
            break
        time.sleep(.01)
    raise AssertionError((name, events(root)[mark:]))


def frames(root, definition, visit=None, *, published=None):
    """Count frames on disk independently of the provider's returned receipts."""
    result = {}
    for path in (root / "native/wal").glob("part-*-*.twal"):
        _, partition, first = path.stem.split("-")
        partition, lsn = int(partition), int(first)
        if partition == 0:  # Native grants and bootstrap have their own WAL.
            continue
        # A live archive reader supplies one (partition, exclusive tail)
        # from published metadata. Never read a concurrently appended suffix.
        if published is not None and (partition != published[0] or lsn >= published[1]):
            continue
        with path.open("rb") as stream:
            while (published is None or lsn < published[1]) and (header := stream.read(128)):
                assert len(header) == 128 and header[:5] == b"TWAL\x01"
                assert header[64:96].hex() == definition
                assert struct.unpack_from("<HQ", header, 6) == (128, partition)
                assert struct.unpack_from("<Q", header, 32)[0] == lsn
                size, = struct.unpack_from("<I", header, 48)
                assert size <= 4 * 1024 * 1024
                body = stream.read(size)
                assert len(body) == size and hashlib.sha256(body).digest()[:8] == header[56:64]
                assert stream.read(-size % 64) == bytes(-size % 64)
                assert (partition, lsn) not in result
                if visit is not None:
                    visit(partition, lsn, body)
                result[partition, lsn] = header[5], header[56:64]
                lsn += 1
    assert result
    return result


def check_race(schedule, race, before, dropped):
    assert [row[0] for row in race] == [
        "acquired", "slot", "attempt", "paused", "blocked", "append", "exit",
        "acquired", "slot", "exit"], race
    assert [row[1] for row in race if row[0] in ("acquired", "slot", "blocked", "exit")] == [
        "720001", "720001", "720002", "720001", "720002", "720002", "720002"], race
    assert len(dropped) == 1
    queue = schedule[0] == "q"
    partition = {"a": 2, "b": 3, "q": 1}[schedule[0]]
    lsn = sum(part == partition for part, _ in before)
    kind = "catalog_ddl" if queue else "row_delta"
    assert race[2][1:] == [str(partition), str(lsn), kind]
    assert race[5][1:] == [str(partition), str(lsn + 1), kind]
    assert dropped[0]["position"] == dict(partition=partition, next_lsn=lsn + 1)
    assert race[6][2:] == race[9][2:] == [
        str(sum(part == 1 for part, _ in before) + queue), str(1 if queue else 2)]
    return partition, lsn


def check_usage(rows, inputs, pending):
    assert rows
    budget = sum(item["budget"]["bytes"] for item in inputs)
    for row in rows:
        assert list(map(int, row[1:6])) == [
            inputs[0]["key"]["account"][0], len(inputs), budget, pending, 0], row


def check_pages(pages, expected):
    # Only seed 1 and the unexecuted enqueues after operation 4 are pending.
    pending = [1] + [n for n, entry in enumerate(expected[4:], 5) if "workload" in entry["intent"]]
    wanted = []
    for account, history, open_ids in ((61, list(range(1, len(expected) + 1)), pending), (62, [1], [])):
        for selection, ids in ((False, history), (True, open_ids)):
            for start in range(0, max(1, len(ids)), 8):
                wanted.append((account, selection, ids[start - 1] if start else None,
                               ids[start:start + 8], ids[start + 7] if start + 8 < len(ids) else None))
    assert pages == wanted, pages


def usage(rows):
    return [row for row in rows if row[0] == "usage"]


def read_pair(root, command):
    mark = len(events(root))
    (root / "hold").touch()
    reader = subprocess.Popen(command)
    try:
        wait_event(root, mark, "reading", reader)
        subprocess.run(command, check=True, timeout=90)
        (root / "release").touch()
        assert reader.wait(timeout=35) == 0
    finally:
        if reader.poll() is None:
            (root / "release").touch()
            reader.kill()
            reader.wait(timeout=15)


def overlap(root, command, rival="rival"):
    mark = len(events(root))
    children = []
    try:
        (root / "arm").touch()
        children.append(subprocess.Popen(command("winner", True)))
        wait_event(root, mark, "paused", *children)
        children.append(subprocess.Popen(command(rival)))
        wait_event(root, mark, "blocked", *children)
        (root / "release").touch()
        for child in children:
            assert child.wait(timeout=35) == 0, child.args[2]
    finally:
        if any(child.poll() is None for child in children):
            (root / "release").touch()
        for child in children:
            if child.poll() is None:
                child.kill()
            child.wait(timeout=15)
    return events(root)[mark:]


def exercise(node, caller, url, proxy, profile, root, schedule, fault, restart):
    def command(phase, via_proxy=False):
        return [caller, proxy if via_proxy else url, "token-contention-" + phase, str(profile)]

    def call(phase, via_proxy=False):
        subprocess.run(command(phase, via_proxy), check=True, timeout=90)

    call("seed-" + schedule)
    original = (root / "inputs.json").read_bytes()
    saved = json.loads(original)
    winner = saved["winner"]
    definition = winner["key"]["definition"]
    queue = schedule[0] == "q"
    assert winner["key"] == saved["rival"]["key"] == saved["alternate"]["key"]
    assert winner["fingerprint"] == saved["alternate"]["fingerprint"] != saved["rival"]["fingerprint"]
    assert winner["intent"] != saved["alternate"]["intent"]
    assert winner["fingerprint"][0] == ord(schedule[0])
    assert saved["rival"]["fingerprint"][0] == ord(schedule[1])
    before = frames(root, definition)
    # These Tables are created first, then pinned at the same local position.
    assert sorted(n for part, n in before if part == 2) == sorted(n for part, n in before if part == 3) == [0, 1]
    restart()
    mark = len(events(root))
    call("checkpoint")
    baseline = usage(events(root)[mark:])
    check_usage(baseline, saved["seeds"], 1)
    assert frames(root, definition) == before
    race = overlap(root, command)
    partition, lsn = check_race(schedule, race, before, fault.dropped)
    decided = frames(root, definition)
    assert before.items() <= decided.items()
    assert decided.keys() - before.keys() == {(partition, lsn)}
    assert decided[partition, lsn][0] == (4 if queue else 3)

    # Hold an ordinary reader in one resident. A second signed read must
    # discover the same receipt through a different resident.
    mark = len(events(root))
    read_pair(root, command("lookup"))
    readers = usage(events(root)[mark:])
    assert len(readers) == 2 and readers[0][6] != readers[1][6], readers
    assert all(row[7:9] == race[6][2:] for row in readers)
    syncs, puts = [int(readers[0][n]) - int(baseline[-1][n]) for n in (9, 10)]
    assert syncs > 0 and puts > 0
    reader_slots = [int(row[6]) for row in readers]
    call("live")
    assert json.loads((root / "observed.json").read_bytes()) == fault.dropped[0]
    restart()
    call("recover")
    call("retry")
    inputs = saved["seeds"] + [winner]
    check_usage(usage(events(root)[mark:]), inputs, 1 + queue)
    assert frames(root, definition) == decided
    assert not any(row[0] in ("attempt", "append") for row in events(root)[mark:])

    mark = len(events(root))
    if queue:
        call("settle")
    restart()
    call("settled")
    settled = frames(root, definition)
    assert decided.items() <= settled.items()
    additions = settled.keys() - decided.keys()
    # Queue partition zero was allocated after the three Table partitions.
    assert sorted(part for part, _ in additions) == ([1, 5] if queue else [])
    check_usage(usage(events(root)[mark:]), inputs, 1)
    call("grow")
    extra = json.loads((root / "extra.json").read_bytes())
    inputs += extra["more"]
    complete = frames(root, definition)
    for cold in (False, True):
        if cold:
            restart()
        mark = len(events(root))
        fault.pages.clear()
        call("history", True)
        check_pages(fault.pages, inputs)
        charges = usage(events(root)[mark:])
        assert [row[1] for row in charges] == ["61", "62", "61"]
        check_usage([row for row in charges if row[1] == "61"], inputs, 10)
        check_usage([row for row in charges if row[1] == "62"], [extra["independent"]], 0)
        assert frames(root, definition) == complete
    assert (root / "inputs.json").read_bytes() == original
    assert json.loads((root / "extra.json").read_bytes()) == extra
    assert len(fault.dropped) == 1
    print(json.dumps(dict(profile="installed-token-contention", order=schedule,
                          source=provenance(ROOT), binaries=[identity(Path(path)) for path in (node, caller)],
                          definition=definition, inputs_sha256=hashlib.sha256(original).hexdigest(),
                          events=race, dropped=1, file_syncs=syncs, immutable_puts=puts,
                          observer_slots=reader_slots, restarts=4,
                          decisions={"catalog": int(queue), "table": int(not queue), "retry": 0},
                          account_usage=[dict(account=int(row[1]), operations=int(row[2]),
                                              reserved_bytes=int(row[3]), pending=int(row[4]))
                                         for row in charges[:2]],
                          settlement_partitions=sorted(part for part, _ in additions),
                          history_pages=fault.pages, passed=True)), flush=True)
