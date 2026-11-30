"""An installed server owns a transactional HTTP service without a native courier."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import re
from pathlib import Path
import shutil
import subprocess
import sys
import threading

from harness.local_installation import ExternalInstallation
from harness.processes import children, command
from runtime.station.transactional import CapacityProxy, wait_status


def run(transit, caller):
    caller = str(Path(caller).resolve())
    host = ExternalInstallation(transit)
    host.config["realm"] = 42
    seed = host.root / "registrar.seed"
    seed.touch(mode=0o600)
    seed.write_text("11" * 32)
    host.config["external"].update(root_seed_file=str(seed), delivery="actor_outboxes", request_timeout_ms=30000)
    profile = host.root / "profile.json"
    base = Path(str(profile) + ".station-http_outbox")
    other = Path(str(profile) + ".station-http_other_outbox")
    other_status = host.installation / "station" / "independent" / "status.json"
    status = host.installation / "station" / "exchange" / "status.json"
    requests = []
    received = threading.Event()
    release_peer = threading.Event()

    class Peer(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def do_POST(self):
            requests.append((self.path, self.rfile.read(int(self.headers["Content-Length"]))))
            if self.path == "/committed":
                received.set()
                release_peer.wait()
            elif self.path == "/independent":
                if not received.wait(timeout=25):
                    return
            else:
                self.send_error(404)
                return
            body = bytes((i * 7 + 11) % 256 for i in range(8193))
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    peer = ThreadingHTTPServer(("127.0.0.1", 0), Peer)
    thread = threading.Thread(target=peer.serve_forever)
    thread.start()

    def start():
        host.path.write_text(json.dumps(host.config))
        host.start()
        host.ready()
        assert not (host.installation / "courier.seed").exists()
        assert not (host.installation / "courier.json").exists()
        record = host.record()
        # Slots 10 and 11 record the courier and maintenance grants.
        assert record["service_grants"]['delivery'] is None and record["service_grants"]['maintenance'] is not None
        assert all("courier.json" not in command(pid) for pid in children(host.process.pid))

    def call(action):
        subprocess.run([caller, host.url, action, str(profile)], check=True, timeout=180)

    def call_while_serving(action):
        # Compete for the bounded listener with two service loops and server
        # readiness. Only an explicit refusal before dispatch permits a retry.
        with CapacityProxy(host.url, admission_retries=12) as client:
            subprocess.run([caller, client.url, action, str(profile)], check=True, timeout=180)
            print(f"{action} observed {client.capacity_replies} pre-dispatch capacity refusals.", flush=True)

    passed = False
    try:
        start()
        call("provision")
        host.stop()
        tables = host.root / "table.json"
        tables.write_text(json.dumps(dict(catalog=json.loads(profile.read_text())["catalog"],
                                         registrar=dict(principal=0, seed_file=str(seed)))))
        host.config["external"]["table_file"] = str(tables)
        start()
        for target, case in ((base, "http_outbox"), (other, "http_other_outbox")):
            Path(str(target) + ".endpoint").write_text(json.dumps(dict(address="127.0.0.1", port=peer.server_port)))
            call("station-transaction-setup-" + case)
            call("station-transaction-stage-" + case)
        # Exercise both accepted backlog at boot and a new intent while serving.
        call("station-transaction-freeze-http_outbox")
        host.stop()
        worker_seed = host.root / "exchange.seed"
        worker_seed.touch(mode=0o600)
        worker_seed.write_text("1d" * 32)
        manifest = host.root / "station.json"
        registration = json.loads(Path(str(base) + ".service").read_text())

        independent_seed = host.root / "independent.seed"
        independent_seed.touch(mode=0o600)
        independent_seed.write_text("2e" * 32)
        sibling = json.loads(Path(str(other) + ".service").read_text())
        independent = dict(name="independent", mode="http_outbox", principal=sibling["actor"]["connection"]["principal"],
                           seed_file=str(independent_seed), interval_ms=250, request_timeout_ms=30000, http_outbox=sibling)

        def register(**options):
            service = dict(name="exchange", principal=101, seed_file=str(worker_seed),
                           interval_ms=250, request_timeout_ms=30000, **options)
            manifest.write_text(json.dumps(dict(version=1, definition=registration["actor"]["definition"],
                                                realm=42, services=[service, independent])))

        host.config["station"] = {"file": str(manifest)}
        register(mode="observe", watches=[dict(pid=registration["actor"]["pid"], resource=1)])
        host.path.write_text(json.dumps(host.config))
        host.start()
        assert host.process.wait(timeout=30) != 0
        assert "UnknownField" in Path(host.logs[-1].name).read_text()
        host.stop()
        assert host.record()["station_manifest"] is None
        register(mode="http_outbox", http_outbox=registration)
        start()
        boot = json.loads(status.read_text())["boot"]
        assert received.wait(timeout=90), "the committed request did not reach its peer"
        call_while_serving("station-transaction-freeze-http_other_outbox")
        blocked_at = json.loads(status.read_text())["observed_ms"]
        try:
            wait_status(status, host.process,
                        lambda view: view["ready"] and view["boot"] == boot and
                        view["observed_ms"] > blocked_at and view["completed_passes"] == 0, timeout=20)
            wait_status(other_status, host.process,
                        lambda view: view["ready"] and view["completed_passes"] == 1, timeout=20)
            assert json.loads(status.read_text())["completed_passes"] == 0
        except (TimeoutError, AssertionError):
            # Observe the original capture before releasing its peer or stopping
            # either signer. Role counters alone cannot distinguish closure from
            # an observed HTTP reply.
            try:
                call_while_serving("station-transaction-httpcheckpoint-http_outbox")
                evidence = json.loads(Path(f"{base}.checkpoint").read_bytes())
                failure = evidence["failure"] or {}
                print("Blocked HTTP capture", dict(phase=evidence["phase"], disposition=evidence["disposition"],
                      reason=failure.get("reason"), operation=failure.get("operation"),
                      body_bytes=evidence["body_bytes"]), file=sys.stderr, flush=True)
            except (subprocess.SubprocessError, OSError, ValueError, KeyError) as inspection_error:
                print(f"Blocked HTTP capture inspection failed ({type(inspection_error).__name__})", file=sys.stderr)
            raise
        release_peer.set()
        wait_status(status, host.process,
                    lambda view: view["ready"] and view["boot"] == boot and view["completed_passes"] == 1,
                    timeout=120)
        assert sorted(requests) == [(path, bytes([255]) * 1024) for path in ("/committed", "/independent")]
        host.stop(kill=True)
        start()
        replacement = json.loads(status.read_text())
        assert replacement["ready"] and replacement["boot"] != boot
        call_while_serving("station-transaction-httpverify-http_outbox")
        call_while_serving("station-transaction-httpverify-http_other_outbox")
        assert sorted(requests) == [(path, bytes([255]) * 1024) for path in ("/committed", "/independent")]
        host.stop()
        # Registration is permanent across restarts. Preserve its original
        # receipt and verify refusal before any service can dispatch again.
        def refused(cause):
            host.path.write_text(json.dumps(host.config))
            host.start()
            assert host.process.wait(timeout=45) != 0
            assert cause in Path(host.logs[-1].name).read_text()
            assert not (host.installation / "server-ready").exists()
            host.stop()

        accepted = manifest.read_bytes()
        record_file = host.installation / "installation.json"
        original_record = record_file.read_bytes()
        damaged = json.loads(original_record)
        del damaged["station_manifest"]
        record_file.write_text(json.dumps(damaged))
        refused("MissingField")
        record_file.write_bytes(original_record)
        edited = json.loads(accepted)
        edited["services"].pop()
        manifest.write_text(json.dumps(edited))
        refused("StationManifestChanged")
        manifest.write_bytes(accepted)
        original_station = host.config.pop("station")
        refused("MissingStationManifest")
        host.config["station"] = original_station
        start()
        assert sorted(requests) == [(path, bytes([255]) * 1024) for path in ("/committed", "/independent")]
        host.stop()
        host.config["external"]["delivery"] = "native_courier"
        host.path.write_text(json.dumps(host.config))
        host.start()
        assert host.process.wait(timeout=30) != 0
        assert "InstallationIdentityMismatch" in Path(host.logs[-1].name).read_text()
        assert not (host.installation / "courier.seed").exists()
        passed = True
        print("Two installed actor outboxes each served one POST across replacement. The independent actor completed while the other peer held its reply.")
    finally:
        release_peer.set()
        peer.shutdown()
        peer.server_close()
        thread.join(timeout=15)
        assert not thread.is_alive()
        host.cleanup()
        if passed:
            shutil.rmtree(host.root)
        else:
            # Preserve the failing activation and decision across CI cleanup.
            # Only installation-local counters, boot IDs and diagnostic names
            # belong in the shared test log.
            for role_file in (status, other_status):
                if role_file.is_file():
                    view = json.loads(role_file.read_text())
                    print(role_file.parent.name, {k: view.get(k) for k in
                          ("boot", "ready", "completed_passes", "observed_ms", "error_name")}, file=sys.stderr)
            for manager in host.logs:
                diagnostics = Path(manager.name).read_text()
                names = re.findall(r'(?:error_type|cause)="([A-Za-z0-9_]+)"', diagnostics)
                print(f"{Path(manager.name).name} errors: {sorted(set(names))}", file=sys.stderr)
            print(f"Retained failed installed outbox at {host.root}", file=sys.stderr)


if __name__ == "__main__":
    run(*sys.argv[1:])
