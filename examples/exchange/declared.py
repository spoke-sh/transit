"""Run the declared Zig caller against the authenticated finite peer fixtures."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))

from runtime.station.transactional import exercise_http
from storage.tables.direct_table_service import run


def exercise(protocol, authority, proof, caller, worker, server):
    def consumer(action, url, prefix):
        def file(suffix):
            return Path(f"{prefix}.{suffix}")

        binding = json.loads(file("binding").read_bytes())
        proposal = json.loads(file("proposal").read_bytes())
        connection = binding["actor"]["connection"]
        config = dict(url=url, connection=connection, seed_file=str(file("seed")))

        def invoke(selected, *, rejected=False):
            path = file("example-config")
            path.write_text(json.dumps(dict(config, action=selected)))
            result = subprocess.run([caller, protocol, path], capture_output=True, text=True, timeout=180)
            if rejected:
                assert result.returncode and not result.stdout, "changed proposal produced an outcome"
                return
            if result.returncode:
                raise RuntimeError("Exchange caller failed: " + result.stderr[-1600:])
            return json.loads(result.stdout)

        if action == "prepare":
            request = dict(publish=dict(binding=binding, proposal=proposal))
            original = invoke(request)
            assert original["phase"] == "called" and int(original["id"]) == int(proposal["capture"]["id"])
            # A replacement receives the same fixed route and capture. A newer
            # endpoint revision must never reuse the retained intent.
            changed = json.loads(json.dumps(request))
            route = changed["publish"]["proposal"]["request"][protocol]["route"]
            route["revision"] = str(int(route["revision"]) + 1)
            invoke(changed, rejected=True)
            assert invoke(request) == original
            return
        if action == "complete":
            request = dict(receive=dict(binding=binding, capture=proposal["capture"]))
            saved = invoke(request)
            assert saved["disposition"] == "observed" and saved["effect"] and saved["attempt"]
            assert invoke(request) == saved
            return
        assert action == "replay"
        reference = json.loads(file("replay").read_bytes())
        config["connection"] = reference.pop("connection")
        # The inspected transcript belongs to an independently enrolled reader.
        seed = file("example-reader.seed")
        seed.touch(mode=0o600)
        seed.write_text(bytes([47] * 32).hex())
        config["seed_file"] = str(seed)
        invalid = dict(reference, chain="00" * 32)
        invoke(dict(replay=invalid), rejected=True)
        result = invoke(dict(replay=reference))
        framed = file("expected").read_bytes()
        decoded = bytearray()
        while framed:
            assert len(framed) >= 4
            size = int.from_bytes(framed[:4], "little")
            assert size <= len(framed) - 4
            decoded.extend(framed[4:4 + size])
            framed = framed[4 + size:]
        assert result["status"] == int(file("status").read_text())
        assert result["members"] > 0 and result["body_bytes"] == len(decoded)
        assert result["sha256"] == hashlib.sha256(decoded).hexdigest()

    if protocol == "http":
        def schedule(proof, profile, url, restart):
            outcome = exercise_http(proof, worker, server, profile, url, restart, "http_success", (),
                                    consumer=consumer, declared_example=True)
            assert outcome["passed"] and outcome["peer_requests"] == 1
            print("Declared HTTP caller recovered its original request, outcome and complete response.", flush=True)
    else:
        from runtime.station.transactional_rpc import METHODS, qualify
        def schedule(proof, profile, url, restart):
            return qualify(worker, *METHODS[0], proof, profile, url, restart, consumer=consumer)
    run(authority, proof, "station-transaction", station_case=schedule)


if __name__ == "__main__":
    protocol, *binaries = sys.argv[1:]
    if protocol not in ("http", "grpc") or len(binaries) != 5:
        raise SystemExit("expected http|grpc AUTHORITY PROOF CALLER CONNECTOR SERVER")
    exercise(protocol, *(str(Path(binary).resolve(strict=True)) for binary in binaries))
