"""Capture storage fault schedules over the real signed service and local disk."""

import base64
import json
import subprocess
import hashlib
import time
import signal


def decoded(binary):
    return json.loads(base64.b64decode(binary["base64"], validate=True))


class Faults:
    def __init__(self, root):
        self.root = root
        self.seen = set()
        self.revoke = None
        self.revoked = 0
        self.tamper = None
        self.tampered = 0
        self.refused = []
        self.caller = None
        self.killed = 0

    def kill_caller(self):
        assert self.caller is not None and self.caller.poll() is None
        self.caller.kill()
        assert self.caller.wait(timeout=15) == -signal.SIGKILL
        self.killed += 1

    def refuse(self, envelope):
        action = envelope.get("action")
        if not isinstance(action, dict):
            return None
        advance = action.get("client_progress", {}).get("advance")
        if (not advance or advance["format"] != 0xC5585031 or advance["key"]["account"] != [99] * 32
                or len(self.refused) == 2):
            return None
        state = decoded(decoded(advance["bytes"])["payload"])
        if state["phase"] != "retaining":
            return None
        rejection = ("StorageQuota", "AuthorityUnavailable")[len(self.refused)]
        self.refused.append(rejection)
        return rejection

    def transform(self, envelope, data):
        action = envelope.get("action")
        if not isinstance(action, dict) or "page" not in action.get("stream", {}):
            return data
        if self.revoke is not None:
            terminal, callback = self.revoke
            if action["stream"]["page"]["cursor"]["coverage"]["complete"] == terminal:
                self.revoke = None
                callback()
                self.revoked += 1
        if self.tamper is None:
            return data
        parsed = json.loads(data)
        page = parsed["result"]["stream"]["page"]
        assert len(page["rows"]) == 1
        if self.tamper == "missing":
            page["rows"] = []
        elif self.tamper == "corrupt":
            row = page["rows"][0]
            encoded = bytearray(base64.b64decode(row["encoded"]["base64"], validate=True))
            encoded[-1] ^= 1
            row["encoded"]["base64"] = base64.b64encode(encoded).decode()
        elif self.tamper == "substitute":
            page["rows"][0]["operation"]["operation"] += 123
        elif self.tamper == "reorder":
            page["rows"][0]["offset"] += 1
        else:
            raise AssertionError(self.tamper)
        self.tamper = None
        self.tampered += 1
        return json.dumps(parsed).encode()

    def select(self, envelope, data):
        action = envelope.get("action")
        if not isinstance(action, dict):
            return None
        result = json.loads(data)["result"]
        label = None
        progress = action.get("client_progress", {})
        original = progress.get("stage_original")
        if original and original["binding"]["intent"]["external"]["operation"] == 751032:
            label = "original-staged"
        advance = progress.get("advance")
        if advance and advance["format"] in (0xC5585031, 0xC5584331):
            state = decoded(decoded(advance["bytes"])["payload"])
            if advance["format"] == 0xC5585031:
                tx = state.get("transaction")
                if tx and tx["begin"]["operation"]["operation"] == 751033:
                    if tx["batch"] is not None:
                        label = "append-prepared"
                    elif tx["last_statement"]:
                        label = "batch-result-checkpoint"
                if state["phase"] == "retaining":
                    label = "committed-checkpoint"
                if state["phase"] == "finalizing" and state["transaction"] is None:
                    label = "retained-checkpoint"
            elif state["phase"] == "closing":
                label = "release-checkpoint"
        transaction = action.get("transaction", {})
        settle = transaction.get("settle")
        if settle and "decided" in result["transaction"]["status"]["observation"]:
            label = {751034: "append-commit", 751066: "seal-commit"}.get(settle["operation"]["operation"])
        stream = action.get("stream", {})
        observed = stream.get("operation", {}).get("append")
        if observed and observed["operation"]["operation"] == 751036:
            label = "append-observed"
        work = stream.get("mutate", {}).get("work", {})
        consume = work.get("consume")
        if consume:
            label = {751037: "capture-pin", 752001: "reader-pin"}.get(consume["operation"]["operation"])
        release = work.get("release")
        if release and release["operation"]["operation"] == 752003:
            label = "reader-release"
        kv = action.get("kv", {})
        mutation = kv.get("mutate")
        if mutation and mutation["binding"]["identity"]["operation"] == 751038:
            label = "descriptor-commit"
        if "pin" in kv and kv["pin"]["owner"]["operation"] == 752002:
            label = "metadata-pin"
        if "release" in kv and kv["release"]["source"]["owner"]["operation"] == 752002:
            label = "metadata-release"
        if label is None or label in self.seen:
            return None
        self.seen.add(label)
        # Fixture-only originals and observations stay in the owned private
        # directory. An invalid response context cannot establish completion.
        (self.root / (label + ".json")).write_text(json.dumps({"request": envelope, "response": json.loads(data)}))
        return label


def phase_runner(caller, endpoint, profile, root):
    def run(phase, timeout):
        print(f"Exchange phase: {phase}", flush=True)
        log = root / (phase + ".stderr")
        with log.open("wb") as output:
            result = subprocess.run([caller, endpoint, phase, str(profile)], stdout=subprocess.PIPE, stderr=output, timeout=timeout)
        diagnostic = log.read_text()
        assert result.returncode == 0, (phase, diagnostic)
        measurements = [json.loads(line) for line in diagnostic.splitlines() if line.startswith("{")]
        memory = measurements[-1]
        assert 0 < memory["allocator_peak_bytes"] <= 32 * 1024 * 1024 and memory["allocator_live_bytes"] == 0, memory
        # The runner retains stdout after the private successful installation
        # is removed. Publish only phase names and numeric memory evidence.
        print(json.dumps({"capture_phase": phase,
                          "allocator_peak_bytes": memory["allocator_peak_bytes"],
                          "allocator_live_bytes": memory["allocator_live_bytes"]}, sort_keys=True), flush=True)
        return measurements

    return run


def retention(caller, endpoint, profile, root, restart):
    run = phase_runner(caller, endpoint, profile, root)
    run("retention-prepare", 600)
    restart(maintenance=True)
    deadline = time.monotonic() + 1800
    checkpoint = root / "native" / ".data-collection"
    while not checkpoint.exists():
        assert time.monotonic() < deadline, "Capture collection did not start"
        time.sleep(.1)
    # The service creates the authorized cut. Drain its ordinary bounded mark
    # steps with the exclusive disk owner, then let the service establish the
    # real-time fence and perform the sweep without overwriting the completed
    # checkpoint with a second unassisted cut before observation.
    restart(flush_only=True, mark_seconds=max(1, deadline - time.monotonic()))
    while True:
        if checkpoint.exists():
            encoded = checkpoint.read_bytes()
            assert hashlib.sha256(encoded[:-32]).digest() == encoded[-32:]
            state = json.loads(encoded[:-32])
            if state["phase"] == "complete" and not state["aborted"] and state["cuts"]["complete"]:
                assert state["reclaimed_objects"] > 0, state
                summary = {key: state[key] for key in
                    ("phase", "aborted", "inventory_end", "retained_objects", "reclaimed_objects", "reclaimed_bytes")}
                (root / "collection.json").write_text(json.dumps(summary))
                print(json.dumps({"capture_collection": summary}, sort_keys=True), flush=True)
                print(f"Exchange collection: {state['reclaimed_objects']} objects reclaimed with nine live publication/read boundaries.", flush=True)
                break
        assert time.monotonic() < deadline, "Capture collection did not complete"
        time.sleep(.1)
    restart(inspect=True)
    run("retention-recover", 600)


def exercise(caller, endpoint, profile, root, faults, restart, direct_endpoint):
    for phase in ("prepare", "recover", "verify", "reader-open", "reader-read", "reader-close"):
        for attempt in range(24):
            before = len(faults.seen) + len(faults.refused)
            child = subprocess.Popen([caller, endpoint, phase, str(profile)], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            faults.caller = child
            try:
                stdout, stderr = child.communicate(timeout=180)
                result = subprocess.CompletedProcess(child.args, child.returncode, stdout, stderr)
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait(timeout=15)
                faults.caller = None
            (root / f"{phase}-{attempt}.stderr").write_bytes(result.stderr)
            if result.returncode == 0:
                break
            assert len(faults.seen) + len(faults.refused) == before + 1, (phase, result.returncode, result.stderr.decode())
            assert result.returncode == -signal.SIGKILL or b"InvalidTableResponse" in result.stderr or b"AuthorityUnavailable" in result.stderr, result.stderr
            restart()
        else:
            raise AssertionError(("capture recovery budget", phase))
        restart()
    expected = {"original-staged", "append-prepared", "batch-result-checkpoint", "committed-checkpoint",
                "retained-checkpoint", "append-commit", "descriptor-commit", "seal-commit", "append-observed",
                "capture-pin", "reader-pin", "reader-release", "metadata-pin", "metadata-release", "release-checkpoint"}
    assert faults.seen == expected, (faults.seen, expected - faults.seen)
    assert faults.refused == ["StorageQuota", "AuthorityUnavailable"]
    assert faults.killed == 2
    print(f"Exchange capture: {len(expected)} lost verified replies, process replacements, exact sealed bytes and saved cleanup passed.", flush=True)
    run = phase_runner(caller, endpoint, profile, root)
    run("conflicts", 180)
    run("growth", 3600)
    restart()
    readback(caller, endpoint, profile, root, faults, direct_endpoint)


def readback(caller, endpoint, profile, root, faults, direct_endpoint):
    """Exercise the saved capture after restart without repeating its writes."""
    run = phase_runner(caller, endpoint, profile, root)
    observations = run("growth-read", 600)
    for direction, lengths in (("request", [65536] * 256), ("response", [0, 1, 65536])):
        digest = hashlib.sha256()
        for ordinal, length in enumerate(lengths):
            digest.update(bytes((i * 73 + ordinal * 29 + 19) % 256 for i in range(length)))
        actual = next(value for value in observations if value.get("capture_direction") == direction)
        assert actual == dict(capture_direction=direction, chunks=len(lengths), bytes=sum(lengths), sha256=digest.hexdigest()), actual
    print(f"Exchange capture: 16 MiB request, explicit-empty/multi-chunk response and bounded allocator passed: {observations[-1]}", flush=True)
    access_and_tamper(caller, endpoint, profile, root, faults, direct_endpoint)


def access_and_tamper(caller, endpoint, profile, root, faults, direct_endpoint):
    """Exercise independent viewer reads and corruption against saved captures."""
    run = phase_runner(caller, endpoint, profile, root)
    run("access-prepare", 180)
    for kind in ("first", "terminal", "empty"):
        for source in ("metadata", "stream"):
            phase = f"access-{kind}-{source}"
            def revoke():
                subprocess.run([caller, direct_endpoint, f"access-deny-{kind}-{source}", str(profile)],
                               check=True, capture_output=True, timeout=60)
            faults.revoke = (kind == "terminal", revoke)
            run(phase, 180)
            assert faults.revoke is None, phase
    assert faults.revoked == 6
    for kind in ("corrupt", "missing", "substitute", "reorder"):
        faults.tamper = kind
        run("tamper-" + kind, 180)
        assert faults.tamper is None
    assert faults.tampered == 4
    run("tamper-prefix", 180)
    run("tamper-allocation", 180)
    print("Exchange capture: revoked first/empty/terminal reads, corrupted/missing/substituted/reordered rows, and independent cleanup passed.", flush=True)


class LifecycleFaults:
    def __init__(self, root):
        self.root = root
        self.seen = set()
        self.caller = None
        self.killed = 0

    def kill_caller(self):
        assert self.caller is not None and self.caller.poll() is None
        self.caller.kill()
        assert self.caller.wait(timeout=15) == -signal.SIGKILL
        self.killed += 1

    def refuse(self, _envelope):
        return None

    def transform(self, _envelope, data):
        return data

    def select(self, envelope, data):
        action = envelope.get("action")
        if not isinstance(action, dict):
            return None
        label = None
        stream_release = action.get("stream", {}).get("mutate", {}).get("work", {}).get("release")
        if stream_release:
            label = {
                928002: "hold-release-stream",
                911040: "retire-drain",
            }.get(stream_release["operation"]["operation"])
        kv_mutate = action.get("kv", {}).get("mutate")
        if kv_mutate and kv_mutate["binding"]["identity"]["operation"] == 935001:
            label = "lifecycle-pending"
        admit_effect = action.get("queue", {}).get("admit_effect")
        if admit_effect and admit_effect["cursor"]["receipt"]["claim"]["operation"]["operation"] == 912160:
            label = "lifecycle-admit"
        queue_work = action.get("queue", {}).get("mutate", {}).get("work", {})
        if "settle" in queue_work and queue_work["settle"]["operation"]["operation"] == 936103:
            label = "lifecycle-ack"
        if "release" in queue_work and queue_work["release"]["operation"]["operation"] == 936105:
            label = "lifecycle-claim-release"
        if label is None or label in self.seen:
            return None
        self.seen.add(label)
        (self.root / (label + ".json")).write_text(json.dumps({"request": envelope, "response": json.loads(data)}))
        return label


def lifecycle(caller, endpoint, profile, root, faults, restart):
    run = phase_runner(caller, endpoint, profile, root)
    run("lifecycle-setup", 600)
    restart(lease_expiry=True)
    for attempt in range(24):
        before = len(faults.seen)
        child = subprocess.Popen([caller, endpoint, "lifecycle-faults", str(profile)], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        faults.caller = child
        try:
            stdout, stderr = child.communicate(timeout=180)
            result = subprocess.CompletedProcess(child.args, child.returncode, stdout, stderr)
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=15)
            faults.caller = None
        (root / f"lifecycle-faults-{attempt}.stderr").write_bytes(result.stderr)
        if result.returncode == 0:
            diagnostic = result.stderr.decode()
            measurements = [json.loads(line) for line in diagnostic.splitlines() if line.startswith("{")]
            memory = measurements[-1]
            assert 0 < memory["allocator_peak_bytes"] <= 32 * 1024 * 1024 and memory["allocator_live_bytes"] == 0, memory
            break
        assert len(faults.seen) == before + 1, (attempt, result.returncode, result.stderr.decode())
        assert result.returncode == -signal.SIGKILL or b"InvalidTableResponse" in result.stderr or b"AuthorityUnavailable" in result.stderr, result.stderr
        restart(lease_expiry=True)
    else:
        raise AssertionError("lifecycle recovery budget")
    expected = {
        "hold-release-stream",
        "retire-drain",
        "lifecycle-pending",
        "lifecycle-admit",
        "lifecycle-ack",
        "lifecycle-claim-release",
    }
    assert faults.seen == expected, (faults.seen, expected - faults.seen)
    assert faults.killed == 2
    print(f"Exchange lifecycle: {len(expected)} lost replies, worker rotation, holds and retirement recovery passed.", flush=True)


def lifecycle_gc(caller, endpoint, profile, root, restart):
    run = phase_runner(caller, endpoint, profile, root)
    run("lifecycle-gc-setup", 600)
    # Advance opted-in Stream age expiry past both retired [0, 1) and held [1, 3)
    # before cutting the DirectStorageGraph collection in this fresh installation.
    restart(flush_only=True)
    run("lifecycle-await-expiry", 600)
    restart(maintenance=True)
    deadline = time.monotonic() + 1800
    checkpoint = root / "native" / ".data-collection"
    while not checkpoint.exists():
        assert time.monotonic() < deadline, "Lifecycle collection did not start"
        time.sleep(.1)
    restart(flush_only=True, lifecycle_mark_seconds=max(1, deadline - time.monotonic()))
    while True:
        if checkpoint.exists():
            encoded = checkpoint.read_bytes()
            assert hashlib.sha256(encoded[:-32]).digest() == encoded[-32:]
            state = json.loads(encoded[:-32])
            if state["phase"] == "complete" and not state["aborted"] and state["cuts"]["complete"]:
                assert state["reclaimed_objects"] >= 3, state
                summary = {key: state[key] for key in
                    ("phase", "aborted", "inventory_end", "retained_objects", "reclaimed_objects", "reclaimed_bytes")}
                (root / "lifecycle-collection.json").write_text(json.dumps(summary))
                print(json.dumps({"lifecycle_collection": summary}, sort_keys=True), flush=True)
                break
        assert time.monotonic() < deadline, "Lifecycle collection did not complete"
        time.sleep(.1)
    restart(lifecycle_inspect=True)
    run("lifecycle-verify-gc", 600)
