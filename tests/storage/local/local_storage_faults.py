"""Kill real local owners at publication boundaries; independently check recovery."""
from runner.paths import ROOT
from storage.local import archive_fencing
import hashlib
import json
from pathlib import Path
import selectors
import signal
import struct
import subprocess
import sys
import tempfile
from unittest import TestCase


def run(binary):
    binary = str(Path(binary).resolve())
    definition = bytes.fromhex(json.loads(
        (ROOT / "contracts/transit-v1.schema.json").read_text()
    )["x-transit"]["definition"])
    schedules = 0

    def command(directory, mode, point, readers):
        return [binary, str(directory), mode, point] + ([] if readers is None else [json.dumps(readers)])

    def call(directory, mode, point="none", readers=None):
        result = subprocess.run(command(directory, mode, point, readers),
                                capture_output=True, text=True, timeout=30)
        assert result.returncode == 0, (mode, point, result.stderr)
        assert not result.stderr, result.stderr
        return json.loads(result.stdout)

    def kill(directory, mode, point, readers=None):
        nonlocal schedules
        with subprocess.Popen(command(directory, mode, point, readers), stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as child:
            try:
                with selectors.DefaultSelector() as ready:
                    ready.register(child.stdout, selectors.EVENT_READ)
                    assert ready.select(30), (mode, point, "boundary not reached")
                line = child.stdout.readline()
                assert line == '{"stopped":true}\n', (mode, point, line,
                    child.stderr.read() if child.poll() is not None else "child still running")
                assert child.poll() is None, (mode, point, "owner exited instead of waiting")
                if mode.startswith("wal-"):
                    assert call(directory, "wal-locked") == {"locked": True}
                child.kill()
                assert child.wait(timeout=10) == -signal.SIGKILL
                assert child.stdout.read() == "" and child.stderr.read() == ""
                schedules += 1
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait(timeout=10)

    def metadata(directory):
        raw = (directory / "part-17.meta").read_bytes()
        assert len(raw) == 128 and raw[:8] == b"LWMT\x01\0\0\0"
        assert raw[8:40] == definition and raw[88:96] == bytes(8)
        assert hashlib.sha256(raw[:96]).digest() == raw[96:]
        partition, writer, policy, floor, frontier, cleaned = struct.unpack_from("<6Q", raw, 40)
        assert partition == 17
        assert cleaned <= floor <= frontier
        return dict(writer=writer, policy=policy, floor=floor, frontier=frontier, cleaned=cleaned)

    def rows(directory, floor, payloads):
        result = call(directory, "wal-inspect", str(floor))
        assert result["tail"] == len(payloads), result
        assert result["trimmed"] == (floor != 0), result
        expected = [dict(lsn=i, writer=7 if payload == "successor" else 3,
                         policy=9 if payload == "successor" else 5, payload=payload)
                    for i, payload in enumerate(payloads) if i >= floor]
        assert result["rows"] == expected, (result, expected)

    points = {
        "append": ["write", "sync-1", "sync-2", "sync-3", "publish", "sync-4", "ack"],
        "fence": ["sync-1", "publish", "sync-2", "ack"],
        "trim": ["sync-1", "publish", "sync-2", "delete-1", "delete-2", "sync-3", "sync-4", "sync-5", "publish-2", "sync-6", "ack"],
        "trim-all": ["sync-1", "publish", "sync-2", "delete-1", "delete-2", "delete-3", "sync-3", "sync-4", "sync-5", "sync-6", "publish-2", "sync-7", "ack"],
    }
    with tempfile.TemporaryDirectory(prefix="transit-local-crashes-", dir="/var/tmp") as temporary:
        root = Path(temporary)
        for operation, boundaries in points.items():
            for point in boundaries:
                directory = root / f"wal-{operation}-{point}"
                assert call(directory, "wal-init") == {"tail": 3}
                kill(directory, f"wal-{operation}", point)
                meta = metadata(directory)
                payloads = [f"accepted-{i}" for i in range(3)]
                if operation == "append" and point != "write":
                    payloads.append("uncertain")
                trimming = operation in ("trim", "trim-all")
                trim_floor = 3 if operation == "trim-all" else 2
                floor = trim_floor if trimming and point != "sync-1" else 0
                fenced = operation == "fence" and point != "sync-1"
                published_append = operation == "append" and point in ("publish", "sync-4", "ack")
                completed_trim = trimming and point in (
                    "publish-2", "sync-7" if operation == "trim-all" else "sync-6", "ack")
                assert meta == dict(writer=7 if fenced else 3, policy=9 if fenced else 5,
                                    floor=floor, frontier=4 if published_append else 3,
                                    cleaned=trim_floor if completed_trim else 0), meta
                rows(directory, floor, payloads)
                if fenced:
                    assert call(directory, "wal-stale") == {"fenced": True}
                if trimming:
                    # Repeating the authorized boundary must finish interrupted
                    # physical removal even when its floor was already saved.
                    assert call(directory, f"wal-{operation}") == {"tail": 3}
                    assert metadata(directory)["cleaned"] == trim_floor
                    for lsn in range(3):
                        assert (directory / f"part-17-{lsn}.twal").exists() == (lsn >= trim_floor), point
                    floor = trim_floor
                    rows(directory, floor, payloads)
                assert call(directory, "wal-advance") == {"tail": len(payloads) + 1}
                rows(directory, floor, [*payloads, "successor"])

        # Small objects derive chunk checksums from their descriptor; larger
        # objects also publish a checks file. Cover every barrier in both paths.
        for scale in (1, 16384):
            large = scale != 1
            suffix = "-large" if large else ""
            def object_call(directory, operation, point="none"):
                return call(directory, f"objects-{operation}{suffix}", point)
            for operation in ("replace", "immutable"):
                for point in [*(f"sync-{i}" for i in range(1, 6 if large else 5)), *(f"content-link-{i}" for i in range(1, 3 if large else 2)), "publish", "ack"]:
                    directory = root / f"objects-{scale}-{operation}-{point}"
                    assert object_call(directory, "init") == {"initialized": True}
                    kill(directory, f"objects-{operation}{suffix}", point)
                    published = point in ("sync-5" if large else "sync-4", "publish", "ack")
                    key = "head" if operation == "replace" else "new.tseg"
                    expected = ("after" if published else "before") if operation == "replace" else (
                        "immutable" if published else None)
                    expected = expected * scale if expected is not None else None
                    result = object_call(directory, "inspect", key)
                    assert result["value"] == expected, (operation, point, result)
                    if expected is None:
                        assert result["meta"] is None
                    else:
                        assert result["meta"]["size"] == len(expected)
                        assert bytes(result["meta"]["sha256"]) == hashlib.sha256(expected.encode()).digest()
                    # Recover using the same content/condition, not an unconditional
                    # overwrite. Immutable retries must verify previously linked bytes.
                    retried = object_call(directory, operation)
                    assert retried == {"accepted": operation == "immutable" or not published}
                    assert object_call(directory, "inspect", key)["value"] == (
                        "after" if operation == "replace" else "immutable") * scale
                    if operation == "immutable":
                        assert object_call(directory, "conflict") == {"conflict": True}
            for point in [*(f"sync-{i}" for i in range(1, 9 if large else 7)),
                          *(f"content-link-{i}" for i in range(1, 5 if large else 3)),
                          "publish", "publish-2", "ack"]:
                directory = root / f"objects-{scale}-batch-{point}"
                assert object_call(directory, "init") == {"initialized": True}
                kill(directory, f"objects-batch{suffix}", point)
                for index, (key, value) in enumerate((("batch-a", "first"), ("batch-b", "second"))):
                    # All descriptor files sync before any descriptor name is
                    # replaced. Holding either concurrent barrier prevents both
                    # publications; the final sync is the keys directory.
                    visible = point in ({f"sync-{8 if large else 6}", "publish", "publish-2", "ack"}
                                        if index == 0 else {f"sync-{8 if large else 6}", "publish-2", "ack"})
                    result = object_call(directory, "inspect", key)
                    assert result["value"] == (value * scale if visible else None), (point, key, result)
                assert object_call(directory, "batch") == {"accepted": True}
                for key, value in (("batch-a", "first"), ("batch-b", "second")):
                    result = object_call(directory, "inspect", key)
                    assert result["value"] == value * scale, (point, key, result)
                    assert bytes(result["meta"]["sha256"]) == hashlib.sha256((value * scale).encode()).digest()

        def table_rows(directory, archived, next_segment=1):
            result = call(directory, "table-inspect")
            assert result == dict(archived=archived, tail=3 + archived, rows=2,
                                  pinned=1, receipt=1, history=2, current=[1, 2], next_segment=next_segment), result

        def staging_points(operation, initialize="init"):
            directory = root / f"staging-probe-{operation}"
            assert call(directory, f"table-{initialize}") == {"tail": 3}
            # Discover only the physical cut points, never the expected result.
            # The child exits at the second guard, before WAL acceptance.
            count = call(directory, f"table-{operation}", "staging-boundaries")["syncs"]
            assert 0 < count <= 32, (operation, count)
            table_rows(directory, 0, next_segment=3 if initialize == "compact-init" else 1)
            return [f"stage-sync-{i}" for i in range(1, count + 1)]

        # The one-frame-per-file WAL recovers a complete synced frame even
        # when publication of the new metadata was interrupted.
        synced = ("accept-sync-1", "accept-sync-2", "accept-sync-3",
                  "accept-publish", "accept-sync-4", "ack")
        acceptance_points = ["before-accept", "accept-write", *synced]

        receipts = [dict(position=dict(partition=17, next_lsn=lsn), matched=1,
                         affected=1, live_rows=rows) for lsn, rows in [(1, 1), (3, 2)]]

        def flush_state(accepted):
            # The first insert, pin and later insert occupy LSNs 0, 1 and 2.
            # A physical placement change adds no logical receipt.
            first = dict(id=1, operation=1, kind="wal", position=0)
            second = dict(id=2, operation=2, kind="wal", position=2)
            if accepted:
                first.update(kind="segment", position=1)
            return dict(tail=3 + accepted, next_segment=1 + accepted, changed_lsn=3,
                        history_floor=0, scanned=3 + accepted, receipts=receipts,
                        original=dict(id=1, kind="wal", position=0), copy=None, target=None, completed=0,
                        current=[second, first] if accepted else [first, second],
                        pending=2 - accepted, complete=True, oldest=2 if accepted else 0)

        def check_flush(observed, accepted):
            expected = flush_state(accepted)
            assert observed == expected, ("wrong flush coverage", observed, expected)

        # The values alone cannot distinguish a later cut, duplicate acceptance
        # or treating a staged segment as an accepted replacement.
        check = TestCase()
        later = flush_state(True)
        later["current"][0].update(kind="segment", position=1)
        later.update(pending=0, oldest=None)
        duplicate = dict(flush_state(True), tail=5, next_segment=3, scanned=5)
        staged = dict(flush_state(False), current=flush_state(True)["current"])
        for invalid, accepted in [(later, True), (duplicate, True), (staged, False)]:
            with check.assertRaisesRegex(AssertionError, "wrong flush coverage"):
                check_flush(invalid, accepted)

        flush_staging = staging_points("flush")
        for point in [*flush_staging, *acceptance_points, "deny-accept"]:
            directory = root / f"table-flush-{point}"
            assert call(directory, "table-init") == {"tail": 3}
            if point == "deny-accept":
                assert call(directory, "table-flush", point) == dict(denied=True, tail=3)
            else:
                kill(directory, "table-flush", point)
            # A recovered tail can lead the published frontier. Read the
            # metadata before opening a new owner or issuing a retry.
            published = point in ("accept-publish", "accept-sync-4", "ack")
            wal = metadata(directory / "wal")
            assert wal == dict(writer=1, policy=1, floor=0, frontier=3 + published, cleaned=0), (point, wal)
            accepted = point in synced
            check_flush(call(directory, "table-flush-inspect"), accepted)
            for moved in (int(not accepted), 0):
                assert call(directory, "table-flush") == dict(moved=moved, tail=4), point
                check_flush(call(directory, "table-flush-inspect"), True)

        archive_staging = staging_points("archive")
        archive_points = [*archive_staging, *acceptance_points]
        for point in archive_points:
            directory = root / f"table-archive-{point}"
            assert call(directory, "table-init") == {"tail": 3}
            kill(directory, "table-archive", point)
            accepted = int(point in synced)
            table_rows(directory, accepted)
            assert metadata(directory / "wal")["floor"] == 0
            assert call(directory, "table-archive-all") == {"archived": 3}
            assert call(directory, "table-trim") == {"archived": 3}
            table_rows(directory, 3)
            assert metadata(directory / "wal")["floor"] == 3

        for point in ["sync-1", "publish", "sync-2", "delete-1", "delete-2", "delete-3", "sync-3", "ack"]:
            directory = root / f"table-trim-{point}"
            assert call(directory, "table-init") == {"tail": 3}
            assert call(directory, "table-archive-all") == {"archived": 3}
            kill(directory, "table-trim", point)
            assert metadata(directory / "wal")["floor"] == (0 if point == "sync-1" else 3)
            table_rows(directory, 3)
            assert call(directory, "table-trim") == {"archived": 3}
            for lsn in range(3):
                assert not (directory / "wal" / f"part-17-{lsn}.twal").exists()
            table_rows(directory, 3)

        # Staging and WAL acceptance have separate fault selectors.
        # Keep the last two staging barriers before any acceptance frame exists.
        compact_staging = staging_points("compact", "compact-init")
        compact_points = [*compact_staging, *acceptance_points]
        for point in compact_points:
            directory = root / f"table-compact-{point}"
            assert call(directory, "table-compact-init") == {"tail": 3}
            kill(directory, "table-compact", point)
            accepted = int(point in synced)
            expected = dict(archived=0, tail=3 + accepted, rows=2, pinned=1,
                            receipt=1, history=2, current=[1, 2], next_segment=3 + accepted)
            observed = call(directory, "table-compact-inspect")
            assert observed == expected, (point, observed, expected)
            assert call(directory, "table-compact") == dict(next_segment=4, rows=0 if accepted else 2)
            expected.update(tail=4, next_segment=4)
            assert call(directory, "table-compact-inspect") == expected
            assert call(directory, "table-compact") == dict(next_segment=4, rows=0)
            assert call(directory, "table-compact-inspect") == expected
        checkpoint_staging = staging_points("checkpoint")
        checkpoint_points = [*checkpoint_staging, *acceptance_points]
        for point in checkpoint_points:
            directory = root / f"table-checkpoint-{point}"
            assert call(directory, "table-init") == {"tail": 3}
            kill(directory, "table-checkpoint", point)
            accepted = int(point in synced)
            expected = dict(archived=0, tail=3 + accepted, rows=2, pinned=1, receipt=1,
                            history=2, current=[1, 2], checkpoint=3 if accepted else 0,
                            replayed=1 if accepted else 3)
            assert call(directory, "table-checkpoint-inspect") == expected
            assert metadata(directory / "wal")["floor"] == 0
            for _ in range(2):
                assert call(directory, "table-checkpoint") == dict(checkpoint=3, tail=4)
                expected.update(tail=4, checkpoint=3, replayed=1)
                assert call(directory, "table-checkpoint-inspect") == expected
            # Checkpointing did not expire old data. Archive/trim remains an
            # independent operation with its own accepted prefix coverage.
            assert call(directory, "table-archive-all") == {"archived": 3}
            assert call(directory, "table-trim") == {"archived": 3}
            expected.update(archived=3, tail=7, replayed=4)
            assert call(directory, "table-checkpoint-inspect") == expected
        # Independent finite oracle: begin, skip each one-row dense input, then
        # complete. Each unit has one acceptance; row/segment identities stay put.
        def maintenance_state(steps):
            return dict(archived=0, tail=3 + steps, rows=2, pinned=1, receipt=1,
                        history=2, current=[1, 2], next_segment=3,
                        target=(dict(before_segment=3, source_lsn=3, after_segment=steps - 1)
                                if 1 <= steps <= 3 else None),
                        completed=3 if steps == 4 else 0)

        for stage in range(4):
            for point in acceptance_points:
                directory = root / f"table-maintenance-{stage}-{point}"
                assert call(directory, "table-compact-init") == {"tail": 3}
                for step in range(stage):
                    assert call(directory, "table-maintenance") == dict(worked=True, tail=4 + step)
                assert call(directory, "table-maintenance-inspect") == maintenance_state(stage)
                kill(directory, "table-maintenance", point)
                accepted = int(point in synced)
                steps = stage + accepted
                assert call(directory, "table-maintenance-inspect") == maintenance_state(steps)
                while steps < 4:
                    steps += 1
                    assert call(directory, "table-maintenance") == dict(worked=True, tail=3 + steps)
                    assert call(directory, "table-maintenance-inspect") == maintenance_state(steps)
                assert call(directory, "table-maintenance") == dict(worked=False, tail=7)
                assert call(directory, "table-maintenance-inspect") == maintenance_state(4)
        # Hold a copy across both serializations of release and automatic
        # relocation. The old one-row maintenance schedule must still skip.
        def merge_state(prefix):
            merged = "merge" in prefix
            complete = "complete" in prefix
            pin = dict(id=1, kind="segment", position=1)
            current = [dict(id=i, operation=i, kind="segment", position=3 if merged else i)
                       for i in (1, 2)]
            return dict(tail=5 + len(prefix), scanned=5 + len(prefix), next_segment=3 + merged,
                        changed_lsn=3, history_floor=0, receipts=receipts, current=current,
                        original=None if "release" in prefix else pin, copy=pin,
                        target=None if complete else dict(source_lsn=3, before_segment=3, after_segment=0),
                        completed=3 if complete else 0, pending=0, complete=True, oldest=None)

        def check_merge(actual, prefix):
            assert actual == merge_state(prefix), ("wrong merge coverage", prefix, actual)

        final = ("merge", "release", "complete")
        for invalid, prefix in [
            (dict(merge_state(final), original=merge_state(())["original"]), final),
            (dict(merge_state(final), copy=None), final),
            (dict(merge_state(()), current=merge_state(final)["current"]), ()),
            (dict(merge_state(final), next_segment=5, tail=9, scanned=9), final),
        ]:
            with check.assertRaisesRegex(AssertionError, "wrong merge coverage"):
                check_merge(invalid, prefix)

        def prepare_merge(directory, prefix):
            assert call(directory, "table-compact-init") == {"tail": 3}
            readers = call(directory, "table-copy")
            assert [readers[k]["owner"]["operation"] for k in ("original", "copy")] == [100, 101]
            assert readers["original"]["content"] != readers["copy"]["content"]
            assert call(directory, "table-merge") == dict(worked=True, tail=5)
            if prefix:
                advance(directory, readers, prefix[0], 6)
            return readers

        def advance(directory, readers, operation, tail):
            if operation == "release":
                assert call(directory, "table-release", readers=readers) == dict(released=True, tail=tail)
            else:
                assert call(directory, "table-merge") == dict(worked=True, tail=tail)

        merge_stops = 0
        for order in [("release", "merge", "complete"), final]:
            for index, action in enumerate(order[:2]):
                mode = f"table-{action}"
                prefix = order[:index]
                name = f"table-{order[0]}-first-{action}"
                probe = root / f"{name}-probe"
                readers = prepare_merge(probe, prefix)
                count = call(probe, mode, "staging-boundaries", readers)["syncs"]
                assert 0 < count <= 32, (name, count)
                check_merge(call(probe, "table-merge-inspect", readers=readers), prefix)
                staging = [f"stage-sync-{i}" for i in range(1, count + 1)]
                merge_stops += len(staging) + len(acceptance_points)
                for point in [*staging, *acceptance_points, "deny-accept"]:
                    directory = root / f"{name}-{point}"
                    readers = prepare_merge(directory, prefix)
                    if point == "deny-accept":
                        assert call(directory, mode, point, readers) == dict(denied=True, tail=5 + index)
                    else:
                        kill(directory, mode, point, readers)
                    published = point in ("accept-publish", "accept-sync-4", "ack")
                    assert metadata(directory / "wal") == dict(
                        writer=1, policy=1, floor=0, frontier=5 + index + published, cleaned=0)
                    steps = index + int(point in synced)
                    check_merge(call(directory, "table-merge-inspect", readers=readers), order[:steps])
                    for step in range(steps, len(order)):
                        advance(directory, readers, order[step], 6 + step)
                        check_merge(call(directory, "table-merge-inspect", readers=readers), order[:step + 1])
                    advance(directory, readers, "release", 8)
                    assert call(directory, "table-merge") == dict(worked=False, tail=8)
                    check_merge(call(directory, "table-merge-inspect", readers=readers), order)
                    assert call(directory, "table-release-copy", readers=readers) == dict(released=True, tail=9)
        # Archive/checkpoint I/O is covered above. Independently kill publication
        # of the fixed automatic target and its completion after that coverage.
        def inspect_archive(directory, steps, saved=(), change_at=None, epochs=(1, 1)):
            observed = call(directory, "table-archive-maintenance-inspect")
            frames = archive_fencing.prefix(directory, steps, saved)
            records, state = archive_fencing.decode(frames, definition, steps, change_at, epochs)
            archive_fencing.check_archive(observed, steps, records, state, receipts)
            return frames

        # Exercise the oracle against an actual uninterrupted publication.
        # Every counterexample retains both row values and their original receipts.
        directory = root / "table-archive-controls"
        assert call(directory, "table-init") == {"tail": 3}
        for step in (1, 2):
            assert call(directory, "table-archive-maintenance") == dict(worked=True, tail=3 + step)
        frames = inspect_archive(directory, 2)
        records, state = archive_fencing.decode(frames, definition, 2)
        observed = call(directory, "table-archive-maintenance-inspect")
        handle = observed["handle"]
        other = dict(handle, owner=dict(handle["owner"], operation=101))
        for invalid in (dict(observed, target=dict(observed["target"], through_lsn=4)),
                        dict(observed, archived=1), dict(observed, handle=other)):
            with check.assertRaisesRegex(AssertionError, "wrong archive recovery"):
                archive_fencing.check_archive(invalid, 2, records, state, receipts)
        with check.assertRaisesRegex(AssertionError, "wrong frame epochs"):
            archive_fencing.decode(frames, definition, 2, change_at=4, epochs=(2, 1))
        with check.assertRaisesRegex(AssertionError, "wrong publication count"):
            archive_fencing.decode(frames + frames[-1:], definition, 2)

        for stage in (0, 3):
            for point in acceptance_points:
                directory = root / f"table-archive-maintenance-{stage}-{point}"
                assert call(directory, "table-init") == {"tail": 3}
                for step in range(stage):
                    assert call(directory, "table-archive-maintenance") == dict(worked=True, tail=4 + step)
                saved = inspect_archive(directory, stage)
                kill(directory, "table-archive-maintenance", point)
                steps = stage + int(point in synced)
                saved = inspect_archive(directory, steps, saved)
                while steps < 4:
                    steps += 1
                    assert call(directory, "table-archive-maintenance") == dict(worked=True, tail=3 + steps)
                    saved = inspect_archive(directory, steps, saved)
                assert call(directory, "table-archive-maintenance") == dict(worked=False, tail=7)
                inspect_archive(directory, 4, saved)
                assert metadata(directory / "wal")["floor"] == 0

        def exercise_fence(stage, axis, point):
            mode = f"table-fence-{axis}"
            epochs = (2, 1) if axis == "writer" else (1, 2)
            change_at = 3 + stage
            directory = root / f"{mode}-{stage}-{point}"
            assert call(directory, "table-init") == {"tail": 3}
            for step in range(stage):
                assert call(directory, "table-archive-maintenance") == dict(worked=True, tail=4 + step)
            saved = inspect_archive(directory, stage)
            original = call(directory, "table-flush-inspect")
            assert original == dict(flush_state(False), tail=change_at, scanned=change_at)
            assert metadata(directory / "wal") == dict(
                writer=1, policy=1, floor=0, frontier=change_at, cleaned=0)
            before = set((directory / "objects/keys").iterdir())

            def recovered(steps):
                nonlocal saved
                # Inspect the durable frontier and the complete prefix before
                # the recovering owner has an opportunity to repair anything.
                tail = 3 + steps
                assert metadata(directory / "wal") == dict(
                    writer=epochs[0], policy=epochs[1], floor=0, frontier=tail, cleaned=0)
                raw = archive_fencing.prefix(directory, steps, saved)
                saved = inspect_archive(directory, steps, raw, change_at, epochs)
                assert call(directory, "table-flush-inspect") == dict(original, tail=tail, scanned=tail)

            refused = dict(stale="StaleWriterEpoch" if axis == "writer" else "StalePolicyEpoch",
                           tail=change_at)
            if point == "ack":
                assert call(directory, mode, "reject") == refused
            else:
                kill(directory, mode, point)
            if stage == 1:
                pages = archive_fencing.staged_archive(directory, definition, before, saved)
            else:
                checkpoint = archive_fencing.staged_checkpoint(directory, definition, before, saved)
            recovered(stage)
            # Reopen without installing the fence again. The same old pair
            # must still be rejected by the WAL, even with identical staging.
            assert call(directory, mode, "stale") == refused
            recovered(stage)
            for step in range(stage + 1, 5):
                if point == "ack" and step == stage + 1:
                    kill(directory, mode, "ack")
                else:
                    assert call(directory, mode) == dict(worked=True, tail=3 + step)
                recovered(step)
            records, _ = archive_fencing.decode(saved, definition, 4, change_at, epochs)
            if stage == 1:
                directory_ref = records[4]["root"]["archive"]["directory"]
                assert archive_fencing.octets(directory_ref["location"]) in pages
            else:
                reference = records[5]["root"]["recovery"]
                content = reference["content"]
                assert reference["next_lsn"] == 5
                assert (content["bytes"], archive_fencing.octets(content["sha256"])) == checkpoint
            assert call(directory, mode) == dict(worked=False, tail=7)
            recovered(4)

        stops = set()
        for stage in (1, 2):
            for axis in ("writer", "policy"):
                for point in ("fenced", "rejected", "ack"):
                    prior = schedules
                    exercise_fence(stage, axis, point)
                    assert schedules == prior + 1
                    stops.add((stage, axis, point))
        assert len(stops) == 12
    # Both small and multi-chunk object publication schedules are required.
    flush_stops = len(flush_staging) + len(acceptance_points)
    assert schedules == 181 + len(flush_staging) + len(archive_staging) + len(compact_staging) + len(checkpoint_staging) + merge_stops + len(stops), schedules
    print(f"Local storage: {schedules} SIGKILL schedules preserve acknowledged WAL data, "
          "fences, resumable trim, complete object descriptors, exact immutable retries "
          f"and Table flush ({flush_stops} stops plus guard denial), archival, compaction and "
          f"checkpoints, including release before and after merge ({merge_stops} stops plus four "
          f"guard denials), archive and checkpoint fencing ({len(stops)} stops), automatic targets and skip progress, "
          "with original receipts, snapshots and logical history.")


if __name__ == "__main__":
    run(sys.argv[1])
