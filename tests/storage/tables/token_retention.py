"""Recover the same signed receipt after archive, collection and name reuse."""
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import time

from runner.capture import identity, provenance
from runner.paths import ROOT
from storage.local.collection import checkpoint
from storage.local.wal import metadata
from storage.tables.token_contention import check_usage, events, frames, usage


def wal(root, definition, expected_partition=2):
    """Read published metadata separately from the complete Table frames."""
    return metadata(root / "native/wal", definition, expected_partition)


def table_roots(root, definition, expected_partition=2, *, live_tail=None):
    roots = {}

    def visit(partition, lsn, body):
        if body[:8] != b"TACCEPT1":
            return
        assert body[8:40].hex() == definition
        length, = struct.unpack_from("<I", body, 40)
        record = json.loads(body[44:44 + length])
        current = record["root"]
        assert current["partition"] == partition and current["next_lsn"] == lsn + 1
        if partition not in roots or roots[partition]["next_lsn"] <= lsn:
            roots[partition] = current

    frames(root, definition, visit, published=None if live_tail is None else (expected_partition, live_tail))
    expected = wal(root, definition, expected_partition)[1] if live_tail is None else live_tail
    assert roots[expected_partition]["next_lsn"] == expected
    return roots


def check_trim(current, metadata, through):
    floor, tail, cleaned = metadata
    assert current["history_floor"] == 0
    assert through <= floor == cleaned <= current["archive"]["through"]
    assert through <= current["recovery"]["next_lsn"] <= tail == current["next_lsn"]
    assert current["maintenance"]["archive_target"] is None


def check_sweep(state, epoch):
    assert state["phase"] == "complete" and not state["aborted"] and state["cuts"]["complete"]
    assert state["cut"]["storage_epoch"] == state["cuts"]["epoch"] == epoch
    assert state["retained_objects"] > 0 and state["reclaimed_objects"] > 0
    assert state["reclaimed_bytes"] > 0
    return {key: state[key] for key in ("inventory_end", "retained_objects", "reclaimed_objects", "reclaimed_bytes")}


def collect(root, reopen, definition):
    # Let the service authorize the cut and establish the real reader-grace
    # fence. Resume that pass without scheduling a second on the same files.
    prior = checkpoint(root / "native", "data", definition)
    last = prior["cut"]["storage_epoch"] if prior else 0
    child = reopen("collect")
    deadline = time.monotonic() + 1800
    epoch = None
    while True:
        assert child.poll() is None and time.monotonic() < deadline, ("collection", epoch)
        state = checkpoint(root / "native", "data", definition)
        if state and state["cut"]["storage_epoch"] > last:
            if epoch is None:
                epoch = state["cut"]["storage_epoch"]
                assert state["phase"] == "mark"
                print(f"Table receipt collection started at storage epoch {epoch}", flush=True)
                child = reopen("resume")
                continue
            assert state["cut"]["storage_epoch"] == epoch
            if state["phase"] == "complete":
                result = check_sweep(state, epoch)
                reopen()
                return dict(epoch=epoch, **result)
        time.sleep(.1)


def archive(root, definition, reopen):
    through = wal(root, definition)[1]
    child = reopen("archive")
    deadline = time.monotonic() + 180
    while True:
        assert child.poll() is None and time.monotonic() < deadline, ("archive", through)
        floor, tail, cleaned = wal(root, definition)
        if cleaned >= through and floor == cleaned:
            # Trim can finish before the checkpoint and archive completion
            # frames publish. Stopping here could interrupt either append.
            published = table_roots(root, definition, live_tail=tail)[2]
            recovery = published["recovery"]
            if recovery and recovery["next_lsn"] >= through and published["maintenance"]["archive_target"] is None:
                reopen()
                # With maintenance stopped, require the full physical suffix
                # and published metadata to agree just as in every later check.
                current = table_roots(root, definition)[2]
                check_trim(current, wal(root, definition), through)
                return current
        time.sleep(.1)


def check_owners(roots, expected):
    indexes = {partition: table["client_index"] for partition, table in roots.items() if table["client_index"]}
    assert len(indexes) == expected
    assert {index["generation"] for index in indexes.values()} == set(range(1, expected + 1))
    assert all(index["local_count"] == 1 for index in indexes.values())
    assert indexes[2]["generation"] == 2
    return indexes[2]


def check_receipt(original, recovered, winner, decision):
    assert original == recovered
    assert recovered["binding"] == winner and recovered["operation_id"] == 4
    assert recovered["position"] == dict(partition=2, next_lsn=decision)
    result = recovered["table_result"]["committed"]
    assert result["position"] == recovered["position"]
    assert (result["matched"], result["affected"], result["live_rows"]) == (1, 1, 1)


def reject_copies(root, definition, reopen):
    """Damage independently selected evidence only in stopped disposable copies."""
    reopen("stop")
    native = root / "native"
    original = root / "original"
    index = check_owners(table_roots(root, definition), 2)
    floor, tail, _ = wal(root, definition)
    assert floor < tail
    errors = []
    for case, expected in (("owners", "MissingDataIndexObject"), ("tokens", "ObjectDigestMismatch"),
                           ("suffix", "WalHistoryMissing")):
        native.rename(original)
        shutil.copytree(original, native)
        if case == "suffix":
            segment = max((native / "wal").glob("part-2-*.twal"), key=lambda p: int(p.stem.split("-")[-1]))
            with segment.open("r+b") as handle:
                handle.truncate(segment.stat().st_size - 1)
        else:
            digest = bytes(index[case]["location"]).hex()
            name = hashlib.sha256(f"data-index/{digest}.data".encode()).hexdigest()
            path = native / "objects" / f"{name}-{digest}.data"
            content = path.read_bytes()
            assert hashlib.sha256(content).hexdigest() == digest
            if case == "owners":
                (native / "keys" / name).unlink()
            else:
                path.write_bytes(content[:-1] + bytes([content[-1] ^ 1]))
        log = root / "node.log"
        offset = log.stat().st_size
        try:
            reopen()
        except RuntimeError as failure:
            assert str(failure) == "Service exited before readiness", failure
        else:
            raise AssertionError(f"Ready with damaged {case}")
        message = log.read_bytes()[offset:]
        assert b"service.failed" in message and expected.encode() in message, message[-500:]
        errors.append(expected)
        shutil.rmtree(native)
        original.rename(native)
    reopen()
    return errors


def exercise(node, caller, url, proxy, profile, root, fault, reopen):
    def call(phase, drop=False):
        subprocess.run([caller, proxy if drop else url, "token-contention-" + phase, str(profile)],
                       timeout=600 if phase == "retain-owners" else 180, check=True)

    def read(name):
        return json.loads((root / (name + ".json")).read_bytes())

    call("seed-aq")
    saved = read("inputs")
    winner = saved["winner"]
    definition = winner["key"]["definition"]
    assert winner["key"] == saved["rival"]["key"] and winner["fingerprint"] != saved["rival"]["fingerprint"]
    first = archive(root, definition, reopen)
    call("checkpoint")
    before = frames(root, definition)
    call("winner", True)
    assert len(fault.dropped) == 1
    decision = first["next_lsn"] + 1
    inserted = frames(root, definition)
    assert before.items() <= inserted.items() and inserted.keys() - before.keys() == {(2, decision - 1)}
    assert inserted[2, decision - 1][0] == 3
    call("retain-later")
    later = frames(root, definition)
    assert inserted.items() <= later.items() and later.keys() - inserted.keys() == {(1, sum(p == 1 for p, _ in inserted))}
    inputs = saved["seeds"] + [winner, read("later")]
    comparisons = []

    def verify(stage):
        mark = len(events(root))
        baseline = frames(root, definition)
        for attempt in range(2):
            call("retain-check-" + stage)
            check_receipt(fault.dropped[0], read("observed"), winner, decision)
            if not attempt:
                call("retain-retry")
        observed = usage(events(root)[mark:])
        check_usage(observed, inputs, 2)
        assert frames(root, definition) == baseline
        roots = table_roots(root, definition)
        index = check_owners(roots, len(inputs) - 3)
        assert index["next_lsn"] == decision
        assert roots[2]["retired"] == (stage in ("dropped", "reused", "grown"))
        assert all(int(row[8]) == len(inputs) - 3 for row in observed)
        comparisons.append(stage)
        print(f"Table receipt {stage}: {len(inputs)} operations and exact retry verified", flush=True)

    reopen()
    assert table_roots(root, definition)[2]["recovery"] == first["recovery"]
    verify("suffix")
    call("retain-pin")
    second = archive(root, definition, reopen)
    assert first["recovery"]["next_lsn"] < decision <= second["recovery"]["next_lsn"]
    verify("maintained")
    predecessor = table_roots(root, definition)[2]
    call("retain-truncate")
    reset = table_roots(root, definition)[2]
    assert reset["next_lsn"] == reset["changed_lsn"] == predecessor["next_lsn"] + 1
    assert reset["live_rows"] == 0 and reset["interpretation"] == predecessor["interpretation"]
    call("retain-pin-reset")
    third = archive(root, definition, reopen)
    assert third["recovery"]["next_lsn"] > reset["next_lsn"]
    # Protect both sides of the reset in the same live-Table sweep. The
    # second sweep below checks both pins again after the name is reused.
    verify("cleared")
    sweeps = [collect(root, reopen, definition)]
    verify("cleared")
    for action, stage in (("rename", "renamed"), ("drop", "dropped"), ("reuse", "reused")):
        call("retain-" + action)
        reopen()
        verify(stage)
    sweeps.append(collect(root, reopen, definition))
    verify("reused")
    rejected = reject_copies(root, definition, reopen)
    verify("reused")
    call("retain-owners")
    extra = read("owners")
    inputs.extend(extra["bindings"])
    reopen()
    verify("grown")
    inventory = read("inventory")
    assert inventory["seen"] == 65 and inventory["pages"] > 1
    assert saved == read("inputs")
    print(json.dumps(dict(profile="installed-token-retention", source=provenance(ROOT),
                          binaries=[identity(Path(path)) for path in (node, caller)], definition=definition,
                          decision=decision, checkpoints=[item["recovery"]["next_lsn"] for item in (first, second, third)],
                          truncate_position=reset["next_lsn"],
                          trim_floor=wal(root, definition)[0], sweeps=sweeps, rejected_opens=rejected,
                          stages=comparisons, inventory=inventory, owners=len(inputs) - 3,
                          operations=len(inputs), pending=2, passed=True)), flush=True)
