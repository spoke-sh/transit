"""Kill the exclusive native collector; verify exact physical reclamation."""
from runner.paths import ROOT
from storage.local.collection import Allocation, checkpoint, inventory
from storage.local.wal import metadata
import json
from pathlib import Path
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
from unittest import TestCase


def run(binary, profile="native"):
    binary = str(Path(binary).resolve())
    assert profile in ("native", "direct"), profile
    suffix = ["direct"] if profile == "direct" else []
    definition = json.loads(
        (ROOT / "contracts/transit-v1.schema.json").read_text()
    )["x-transit"]["definition"]

    def call(directory, operation):
        result = subprocess.run([binary, str(directory), operation, "none", *suffix],
                                capture_output=True, text=True, timeout=120)
        assert result.returncode == 0, (operation, result.stderr)
        assert not result.stderr, result.stderr
        return json.loads(result.stdout)

    with tempfile.TemporaryDirectory(prefix="transit-native-collection-") as temporary:
        root = Path(temporary)
        schedules = 0
        for large in (False, True):
            original = root / f"original-{large}"
            expected = call(original, "init-large" if large else "init")
            assert expected["source_activity"] > 0, expected
            body = b"x" * (64 * 1024 + (profile == "direct")) if large else b"unaccepted bytes"
            candidate = Allocation(definition, 1, expected["key"], body)
            assert candidate.name == expected["allocation"]
            assert bytes(candidate.meta["sha256"]).hex() == expected["digest"]
            candidate.verify(original)
            intent = checkpoint(original, candidate.owner, definition)
            assert intent["phase"] == "deleting" and intent["pending"]["allocation"] == candidate.allocation
            assert intent["pending"]["cursor"] < intent["inventory_end"]
            probe = root / f"probe-{large}"
            shutil.copytree(original, probe)
            counts = call(probe, "delete")
            assert counts["deletes"] == (4 if large else 3) and 5 <= counts["syncs"] <= 12, counts
            # A deletion count alone cannot establish the expected identity.
            # Damage only the expendable probe, never the crash/recovery copies.
            check = TestCase()
            with check.assertRaises(AssertionError):
                candidate.verify(original, removed=True)
            with check.assertRaises(FileNotFoundError):
                candidate.verify(probe)
            with check.assertRaises(AssertionError):
                Allocation(definition, 1, candidate.key, body + b"!").verify(original)
            with check.assertRaises(FileNotFoundError):
                Allocation(definition, 1, "table-segments/other.tseg", body).verify(original)
            state = probe / f".{candidate.owner}-collection"
            state.write_bytes(state.read_bytes()[:-1])
            with check.assertRaisesRegex(AssertionError, "Invalid checkpoint"):
                checkpoint(probe, candidate.owner, definition)
            points = ([f"sync-{i}" for i in range(1, counts["syncs"] + 1)] +
                      [f"delete-{i}" for i in range(1, 5 if large else 4)] + ["intent", "publish", "consumed", "state", "ack"])
            for point in points:
                directory = root / f"{large}-{point}"
                shutil.copytree(original, directory)
                with subprocess.Popen([binary, str(directory), "delete", point, *suffix],
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE, text=True) as child:
                    try:
                        with selectors.DefaultSelector() as ready:
                            ready.register(child.stdout, selectors.EVENT_READ)
                            assert ready.select(60), (point, "boundary not reached")
                        assert child.stdout.readline() == '{"stopped":true}\n', point
                        assert child.poll() is None, (point, "not a process death")
                        child.kill()
                        assert child.wait(timeout=10) == -signal.SIGKILL
                        assert child.stdout.read() == "" and child.stderr.read() == ""
                    finally:
                        if child.poll() is None:
                            child.kill()
                            child.wait(timeout=10)
                queue = directory / f"{candidate.owner}-allocations/queue"
                if point in ("intent", "consumed"):
                    assert checkpoint(directory, candidate.owner, definition) == intent
                    consumed = point == "consumed"
                    candidate.verify(directory, removed=consumed)
                    _, tail, _ = metadata(queue, definition, 0)
                    cursor, _, marker = inventory(queue, candidate.owner, definition, tail - 1)
                    assert cursor == intent["pending"]["cursor"] + int(consumed)
                    if consumed:
                        assert marker is None
                recovered = call(directory, "recover")
                assert recovered["position"] == expected["position"], (point, recovered)
                assert recovered["source_activity"] == expected["source_activity"], (point, recovered)
                assert recovered["phase"] == "complete", (point, recovered)
                if profile == "native":
                    assert recovered["reclaimed"] > expected["previous_reclaimed"], (point, recovered)
                # Direct counters count confirmed removal replies. A process death
                # can lose that observation; physical absence is the oracle below.
                candidate.verify(directory, removed=True)
                final = checkpoint(directory, candidate.owner, definition)
                assert final["phase"] == "complete" and final["cut"] == intent["cut"], point
                floor, tail, cleaned = metadata(queue, definition, 0)
                assert floor == cleaned == intent["inventory_end"]
                assert call(directory, "recover") == recovered, point
                assert metadata(queue, definition, 0) == (floor, tail, cleaned)
            schedules += len(points)
    print(f"Local {profile} collection: {schedules} SIGKILL schedules preserve accepted "
          "roots and unrelated objects, resume exact deletion/FIFO progress, and "
          "remove the descriptor, payload, checksums and allocation marker.")


if __name__ == "__main__":
    run(*sys.argv[1:])
