"""Interrupt a signed Table INSERT or empty TRUNCATE inside the local WAL. Inspect disk before recovery."""
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess

from runner.capture import identity, provenance
from runner.paths import ROOT
from storage.tables.token_contention import check_usage, events, frames, usage, wait_event


# Each stop has an exact prefix of owner observations. The temporary file
# can sync before the segment. "meta-sync" records the owner's check of
# both completed syncs before rename. "returned" is outside the backend,
# still before the Table owner can publish its index.
POINTS = ("before", "partial", "written", "synced", "temporary", "replaced", "returned", "fail_sync")
BARRIERS = ["segment-sync", "meta-sync", "replaced", "publish-sync"]


def check_trace(point, rows):
    prefix = [["acquired", "720001"], ["slot", "720001", "0"],
              ["attempt", "2", "2", "row_delta"], ["paused"]]
    if point != "fail_sync":
        prefix.append(["blocked", "720002"])
    assert rows[:len(prefix)] == prefix, rows
    frame = rows[len(prefix)]
    assert frame[:3] == ["frame", "2", "2"] and len(frame) == 8, frame
    trailing = rows[len(prefix) + 1:]
    if point == "fail_sync":
        # The watcher and request run independently once append releases the
        # backend mutex. Both must observe the poisoned owner before probing it.
        assert len(trailing) == 4 and trailing[0] == ["failed-sync"], rows
        assert trailing.count(["stop", "fail_sync"]) == 1, rows
        request = [row for row in trailing if row[0] != "stop"]
        assert request[:2] == [["failed-sync"], ["poisoned"]], rows
        assert len(request) == 3 and request[2][:2] == ["exit", "720001"], rows
    else:
        completed = max(0, POINTS.index(point) - POINTS.index("written"))
        assert trailing == [[step] for step in BARRIERS[:completed]] + [["stop", point]], rows
    return frame


def check_recovery(point, recovery, observed, previous, interrupted):
    assert ["wal-directory-sync"] in recovery
    if point in ("partial", "written", "synced", "temporary", "fail_sync"):
        assert ["recovered-segment-sync"] in recovery
        assert recovery.index(["recovered-segment-sync"]) < recovery.index(["wal-directory-sync"])
    absent = point in ("before", "partial")
    assert observed == (previous if absent else interrupted)
    return absent


def frontier(metadata, definition):
    assert len(metadata) == 128 and metadata[:8] == b"LWMT\x01\0\0\0"
    assert metadata[8:40].hex() == definition
    assert hashlib.sha256(metadata[:96]).digest() == metadata[96:]
    partition, writer, policy, floor, next_lsn, cleaned = struct.unpack_from("<6Q", metadata, 40)
    assert partition == 2 and writer > 0 and policy > 0 and floor == cleaned == 0
    assert metadata[88:96] == bytes(8)
    return next_lsn


def check_suffix(point, previous, current, frame, definition):
    _, _, _, offset, size, full_hash, short, short_hash = frame
    assert int(offset) == len(previous) and current.startswith(previous)
    suffix = current[len(previous):]
    if point == "before":
        assert not suffix
        return
    assert suffix[:8] == b"TWAL\x01\x03\x80\0"
    assert struct.unpack_from("<Q", suffix, 8)[0] == 2
    assert struct.unpack_from("<Q", suffix, 32)[0] == 2
    assert suffix[64:96].hex() == definition
    payload, = struct.unpack_from("<I", suffix, 48)
    assert 1 < payload <= 4 * 1024 * 1024
    assert int(size) == 128 + payload + (-payload % 64)
    if point == "partial":
        assert len(suffix) == int(short) == 128 + payload // 2
        assert hashlib.sha256(suffix).hexdigest() == short_hash
    else:
        assert len(suffix) == int(size) and hashlib.sha256(suffix).hexdigest() == full_hash
        assert hashlib.sha256(suffix[128:128 + payload]).digest()[:8] == suffix[56:64]
        assert suffix[128 + payload:] == bytes(-payload % 64)


def check_decision(before, after, receipt, binding, *, reset=False):
    assert before.items() <= after.items()
    assert after.keys() - before.keys() == {(2, 2)} and after[2, 2][0] == 3
    assert receipt["binding"] == binding and receipt["operation_id"] == 4
    assert receipt["position"] == dict(partition=2, next_lsn=3)
    result = receipt["table_result"]["committed"]
    assert result["position"] == receipt["position"]
    n = 0 if reset else 1
    assert (result["matched"], result["affected"], result["live_rows"]) == (n, n, n)


def interrupt(root, command, point, kill_node):
    mark = len(events(root))
    children = []
    try:
        (root / "arm").touch()
        live = point == "fail_sync"
        children.append(subprocess.Popen(command("fail-sync" if live else "interrupted")))
        wait_event(root, mark, "paused", *children)
        if not live:
            children.append(subprocess.Popen(command("blocked")))
            wait_event(root, mark, "blocked", *children)
        (root / "release").touch()
        if not live:
            wait_event(root, mark, "stop", *children)
            kill_node()
        for child in children:
            assert child.wait(timeout=35) == 0, child.args[2]
        if live:
            wait_event(root, mark, "stop")
        race = events(root)[mark:]
        frame = check_trace(point, race)
        if live:
            subprocess.run(command("unavailable"), timeout=35, check=True)
            assert sum(row[0] == "attempt" for row in events(root)[mark:]) == 1
            kill_node()
        return frame, race
    finally:
        for child in children:
            if child.poll() is None:
                child.kill()
            child.wait(timeout=15)


def reject_open(root, segment, point, expected_error, open_node):
    # Never damage the actual installation. Retain a failed copy on mismatch.
    native = root / "native"
    original = root / "original"
    native.rename(original)
    shutil.copytree(original, native)
    if expected_error == "CorruptWalFrame":
        data = bytearray(segment.read_bytes())
        data[-1] ^= 1
        segment.write_bytes(data)
    elif expected_error == "WalHistoryMissing":
        segment.write_bytes(segment.read_bytes()[:-1])
    damaged = segment.read_bytes()
    log = root / "node.log"
    offset = log.stat().st_size
    mark = len(events(root))
    try:
        open_node(point)
    except RuntimeError as failure:
        assert str(failure) == "Service exited before readiness", failure
    else:
        raise AssertionError("Damaged or unsynced WAL admitted a ready owner")
    message = log.read_bytes()[offset:]
    assert b"service.failed" in message and expected_error.encode() in message, message[-500:]
    if point == "fail_recovery":
        assert events(root)[mark:].count(["failed-recovery-sync"]) == 1
    assert segment.read_bytes() == damaged
    shutil.rmtree(native)
    original.rename(native)


def exercise(node, caller, url, profile, root, point, kill_node, open_node, *, reset=False):
    def command(phase):
        return [caller, url, "token-contention-" + phase, str(profile)]

    def call(phase):
        subprocess.run(command(phase), check=True, timeout=90)

    call("seed-tq" if reset else "seed-aq")
    original = (root / "inputs.json").read_bytes()
    saved = json.loads(original)
    winner = saved["winner"]
    definition = winner["key"]["definition"]
    action = winner["intent"]["table"]["binding"]["action"]
    assert action == ("truncate" if reset else "insert")
    assert winner["key"] == saved["rival"]["key"]
    assert winner["fingerprint"] != saved["rival"]["fingerprint"]
    segment = root / "native/wal/part-2-0.twal"
    meta = segment.with_name("part-2.meta")
    previous = segment.read_bytes()
    before = frames(root, definition)
    assert frontier(meta.read_bytes(), definition) == 2 and (2, 2) not in before
    kill_node()
    open_node(point)
    mark = len(events(root))
    call("checkpoint")
    check_usage(usage(events(root)[mark:]), saved["seeds"], 1)
    assert frames(root, definition) == before
    frame, race = interrupt(root, command, point, kill_node)
    interrupted = segment.read_bytes()
    check_suffix(point, previous, interrupted, frame, definition)
    published = frontier(meta.read_bytes(), definition)
    assert published == (3 if point in ("replaced", "returned") else 2)
    rejected = []
    if point == "written":
        reject_open(root, segment, "fail_recovery", "InputOutput", open_node)
        rejected.append("InputOutput")
    if point == "returned":
        for error in ("CorruptWalFrame", "WalHistoryMissing"):
            reject_open(root, segment, "reopen", error, open_node)
            rejected.append(error)
        mark = len(events(root))
        child = open_node("rebuild", ready=False)
        wait_event(root, mark, "stop", child)
        assert events(root)[-1] == ["stop", "rebuild"]
        kill_node()
        assert segment.read_bytes() == interrupted

    mark = len(events(root))
    open_node("reopen")
    recovery = events(root)[mark:]
    absent = check_recovery(point, recovery, segment.read_bytes(), previous, interrupted)
    if absent:
        mark = len(events(root))
        call("checkpoint")
        check_usage(usage(events(root)[mark:]), saved["seeds"], 1)
        assert frames(root, definition) == before
        call("resume")
    mark = len(events(root))
    call("live")
    receipt = json.loads((root / "observed.json").read_bytes())
    def validate_reset(partition, lsn, body):
        if (partition, lsn) != (2, 2):
            return
        assert body[:8] == b"TACCEPT1" and body[8:40].hex() == definition
        assert struct.unpack_from("<I", body, 40)[0] == len(body) - 44
        record = json.loads(body[44:])
        assert record["action"]["mutation"]["binding"] == winner["intent"]["table"]["binding"]
        assert record["root"]["changed_lsn"] == record["root"]["next_lsn"] == 3
        assert record["root"]["live_rows"] == 0

    decided = frames(root, definition, validate_reset if reset else None)
    check_decision(before, decided, receipt, winner, reset=reset)
    call("retry")
    inputs = saved["seeds"] + [winner]
    check_usage(usage(events(root)[mark:]), inputs, 1)
    assert frames(root, definition) == decided
    kill_node()
    open_node("reopen")
    cold = len(events(root))
    call("recover")
    check_usage(usage(events(root)[cold:]), inputs, 1)
    assert frames(root, definition) == decided
    assert not any(row[0] in ("attempt", "append") for row in events(root)[mark:])
    assert (root / "inputs.json").read_bytes() == original
    print(json.dumps(dict(profile="installed-append-interruption", action=action, point=point,
                          source=provenance(ROOT), binaries=[identity(Path(path)) for path in (node, caller)],
                          definition=definition, inputs_sha256=hashlib.sha256(original).hexdigest(),
                          events=race, suffix_bytes=len(interrupted) - len(previous), frontier=published,
                          rejected_opens=rejected, rebuild_killed=point == "returned", recovery=recovery,
                          operation_id=receipt["operation_id"], recovered_before_retry=not absent,
                          decisions=dict(table=1, catalog=0, retry=0), passed=True)), flush=True)
