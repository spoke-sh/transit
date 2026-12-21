"""Decision evidence for a bounded signed or SQL Table history on physical disk."""
from collections import Counter
import hashlib
import json
from pathlib import Path
import subprocess

from runner.capture import identity, provenance
from runner.paths import ROOT
from storage.tables.token_contention import events, frames, usage


def cases(*, parameterized=False):
    # Hand-written expectations, shared by the independently signed and SQL callers.
    rows = {}
    result = []

    def add(template, parameter, counts, **changes):
        for key, value in changes.items():
            if value is None:
                del rows[key]
            else:
                rows[key] = value
        case = dict(counts=counts, rows=sorted((int(k[1:]), v) for k, v in rows.items()))
        if parameterized:
            result.append(dict(case, sql=template, value=parameter))
        else:
            result.append(dict(case, sql=template.replace("$1", str(parameter))))

    add("INSERT INTO decision_rows VALUES ($1, 10)", 1, (1, 1), k1=10)
    add("INSERT INTO decision_rows VALUES ($1, 20)", 2, (1, 1), k2=20)
    add("UPDATE decision_rows SET v = $1 WHERE k = 1", 11, (1, 1), k1=11)
    add("UPDATE decision_rows SET v = $1 WHERE k = 1", 11, (1, 0))
    add("UPDATE decision_rows SET v = $1 WHERE k <= 2", 20, (2, 1), k1=20)
    add("UPDATE decision_rows SET v = $1 WHERE k = 3", 30, (0, 0))
    add("DELETE FROM decision_rows WHERE k = $1", 3, (0, 0))
    add("INSERT INTO decision_rows VALUES ($1, 80)", 1, None)
    add("DELETE FROM decision_rows WHERE k = $1", 1, (1, 1), k1=None)
    add("INSERT INTO decision_rows VALUES ($1, 33)", 3, (1, 1), k3=33)
    add("INSERT INTO decision_rows VALUES ($1, 99)", 1, (1, 1), k1=99)
    return result


def records(root, node, definition, *, rollback=False):
    # The process is stopped. Walk every non-native segment twice. The Python
    # reader checks file coordinates, coverage, definition and checksum. Zig
    # validates the full frame and decodes the owner's action at that position.
    physical = frames(root, definition)
    decoded = {}
    transactions = []
    for path in (root / "native/wal").glob("part-*-*.twal"):
        if int(path.stem.split("-")[1]) == 0:
            continue
        output = subprocess.check_output([node, "--inspect-decisions", str(path)], timeout=30)
        for line in output.splitlines():
            row = json.loads(line)
            key = row["partition"], row["lsn"]
            assert key not in decoded
            kind, digest = physical[key]
            if row["kind"] == "policy_control":
                assert rollback and kind == 2
                transactions.append((*key, row["evidence"]["transaction"]))
            else:
                assert kind == {"row_delta": 3, "catalog_ddl": 4, "manifest_checkpoint": 6}[row["kind"]]
            assert bytes(row["checksum"]).decode() == digest.hex()
            decoded[key] = row
    assert physical.keys() == decoded.keys()
    if rollback:
        assert transactions and sorted(transactions) == [(transactions[0][0], 0, "freeze"), (transactions[0][0], 1, "aborted")]
    for part in {part for part, _ in physical}:
        offsets = sorted(lsn for partition, lsn in physical if partition == part)
        assert offsets == list(range(len(offsets)))
    return decoded


def reconcile(trace, disk):
    # An attempt alone cannot establish acceptance. Every observed return must
    # name a unique physical frame, including non-token actions such as pins.
    attempts, returns = Counter(), Counter()
    for event in trace:
        if event[0] == "attempt":
            _, part, lsn, kind = event
            attempts[int(part), int(lsn), kind] += 1
        elif event[0] == "append":
            _, part, end, kind = event
            returns[int(part), int(end) - 1, kind] += 1
    actual = Counter((p, lsn, row["kind"]) for (p, lsn), row in disk.items())
    assert attempts == returns == actual, (attempts - actual, returns - actual, actual - returns)


def recovery_evidence(pages, control, progress, lost, expected_losses):
    # These observations are independent. A settlement without a pending
    # scan could come from a foreground retry, or a missed reply fault.
    assert control is not None and (0, [control], None) in pages, "Missing complete pending scan"
    assert [p["pending"] for p in progress if p["receipt"] == control] == [True, False]
    assert lost == expected_losses and lost, "Missing or repeated combined reply fault"


def verify(receipts, disk, controls=(), internal=()):
    expected = cases()
    assert len(receipts) == len(expected)
    first_id = receipts[0]["operation_id"]
    original = receipts[0]["binding"]["key"]
    account = original["account"]
    partition = receipts[0]["position"]["partition"]
    decisions = {}
    creates = set()
    progress = {token: [] for token in controls}
    for pos, row in sorted(disk.items()):
        data = row["evidence"]
        if data.get("decision") is not None:
            # CREATE publishes the empty Table as a mutation at offset zero.
            mutation = data["decision"].get("mutation")
            if mutation and mutation["binding"]["action"] == "create":
                assert pos[1] == 0 and data["count"] == 0
                creates.add(pos[0])
                continue
            decisions[pos] = data
        elif data.get("progress") is not None:
            binding = data["progress"]["receipt"]["binding"]
            key = binding["key"]
            if key["account"] == account:
                token = tuple(key["token"])
                assert token in controls, "Unexpected Catalog decision"
                assert key == dict(original, token=list(token))
                assert binding["intent"]["table"]["binding"]["action"] == "create"
                state = data["progress"]
                assert state["receipt"]["operation_id"] == controls[token]
                progress[token].append(state)
            else:
                assert "external" in binding["intent"], "Unexpected cross-account decision"
                tag = binding["intent"]["external"]["record"]["format"]
                assert tag in internal and key["account"] == internal[tag]
                assert key["connection"] == original["connection"]
    assert partition in creates and len(creates) == max(1, len(controls))
    for pair in progress.values():
        assert [state["pending"] for state in pair] == [True, False]
        assert pair[0]["receipt"] == pair[1]["receipt"]
    assert len(decisions) == len(expected), (len(decisions), len(expected))
    summary = []
    for index, (case, receipt) in enumerate(zip(expected, receipts, strict=True), 1):
        key = receipt["binding"]["key"]
        assert key == dict(original, token=[index] * 16)
        assert receipt["operation_id"] == first_id + index - 1
        position = receipt["position"]
        part, end = position["partition"], position["next_lsn"]
        assert part == partition and (part, end - 1) in decisions
        record = decisions.pop((part, end - 1))
        assert record["count"] == index and record["through"] == end
        binding = receipt["binding"]["intent"]["table"]["binding"]
        assert binding["action"] == case["sql"].split()[0].lower()
        if case["counts"] is None:
            op = record["decision"]["operation"]
            assert op["phase"] == "rejected" and op["reason"] == "duplicate_key"
            assert receipt["table_result"] == {"rejected": "duplicate_key"}
        else:
            op = record["decision"]["mutation"]
            assert op["transaction"] is None
            matched, changed = case["counts"]
            assert op["outcome"] == dict(position=position, matched=matched, affected=changed,
                                         live_rows=len(case["rows"]))
            assert receipt["table_result"] == {"committed": op["outcome"]}
        assert op["binding"] == binding
        summary.append(dict(token_byte=index, id=receipt["operation_id"], position=position, action=binding["action"],
                            data_operation=binding["identity"]["operation"], live_rows=len(case["rows"]),
                            counts=case["counts"], rejection="duplicate_key" if case["counts"] is None else None))
    assert not decisions
    return summary


def phase(trace):
    return dict(file_syncs=sum(row == ["sync"] for row in trace),
                immutable_puts=sum(int(row[1]) for row in trace if row[0] == "puts"),
                appends=sum(row[0] == "append" for row in trace))


def direct(node, caller, url, proxy, profile, root, fault, shutdown):
    from storage.tables.token_definitions import reject_copies

    def call(name):
        subprocess.run([caller, proxy if name == "submit" else url, "token-contention-decisions-" + name, str(profile)], check=True, timeout=180)

    (root / "cases.json").write_text(json.dumps(cases()))
    call("setup")
    start = len(events(root))
    call("submit")
    end = len(events(root))
    shutdown()
    receipts = json.loads((root / "receipts.json").read_bytes())
    assert fault.receipt == receipts[1]
    rejected = reject_copies(root, fault.receipt, shutdown)
    refused = len(events(root))
    shutdown(reopen=True)
    reopened = len(events(root))
    assert fault.refuse() == fault.fresh
    call("retry")
    shutdown()
    trace = events(root)
    definition = receipts[0]["binding"]["key"]["definition"]
    disk = records(root, node, definition)
    reconcile(trace, disk)
    summary = verify(receipts, disk)
    for index, (receipt, case) in enumerate(zip(receipts, cases(), strict=True), 1):
        binding = receipt["binding"]
        assert binding["intent"]["table"]["binding"]["identity"]["operation"] == 751000 + index
        assert bytes(binding["fingerprint"]) == hashlib.sha256(case["sql"].encode()).digest()
    counts = dict(submit=phase(trace[start:end]), refusal=phase(trace[end:refused]),
                  reopen=phase(trace[refused:reopened]), retry=phase(trace[reopened:]))
    assert counts["submit"]["appends"] == len(summary)
    assert counts["submit"]["file_syncs"] > 0 and counts["submit"]["immutable_puts"] > 0
    assert counts["refusal"]["appends"] == counts["reopen"]["appends"] == counts["retry"]["appends"] == 0
    for observed in (trace[start:end], trace[reopened:]):
        account = usage(observed)[-1]
        assert list(map(int, account[1:6])) == [61, len(receipts), sum(r["binding"]["budget"]["bytes"] for r in receipts), 0, 0]
    print(json.dumps(dict(profile="installed-direct-table-decisions", source=provenance(ROOT), definition=definition,
                          binaries=[identity(Path(node)), identity(Path(caller))], decisions=summary,
                          foreground_catalog=0, phases=counts, lost_operation=fault.receipt["operation_id"],
                          disk_refusals=rejected, fresh_and_recovered_refusals=fault.fresh)), flush=True)
