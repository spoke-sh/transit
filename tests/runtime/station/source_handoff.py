"""Reopen the joined native owner for a finite SOURCE handoff after peer removal."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time
from urllib.request import build_opener, ProxyHandler

from harness.services import wait_ready

from storage.tables.direct_table_service import run


def qualify(worker, host, installed, caller, profile, url, restart):
    base = str(profile) + ".station-source_http"
    requests = []
    response = bytes((i * 7 + 11) % 256 for i in range(8193))

    class Peer(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def do_GET(self):
            requests.append(self.path)
            self.send_response(200)
            self.send_header("Content-Length", str(len(response)))
            self.end_headers()
            self.wfile.write(response)

    seed = Path(base + ".seed")
    seed.touch(mode=0o600)
    seed.write_text(bytes([29] * 32).hex())
    with ThreadingHTTPServer(("127.0.0.1", 0), Peer) as server:
        peer = threading.Thread(target=server.serve_forever)
        peer.start()
        try:
            Path(base + ".endpoint").write_text(json.dumps(dict(address="127.0.0.1", port=server.server_port)))
            for stage in ("setup", "stage", "freeze", "attach"):
                subprocess.run([caller, url, f"station-transaction-{stage}-source_http", str(profile)], check=True, timeout=180)
            assert requests == []
            subprocess.run([worker, "--transactional", base + ".worker"], check=True, timeout=180)
            assert requests == ["/feed"]
        finally:
            server.shutdown()
            peer.join(timeout=10)
            assert not peer.is_alive()

    def offline(config):
        role = str(json.loads(profile.read_text())["role"])
        saved = base + ".import"
        command = [host, str(config), base + ".worker", role, saved]

        def interrupt(mode):
            marker = Path(saved + ".ready")
            marker.unlink(missing_ok=True)
            with subprocess.Popen([*command, mode]) as child:
                try:
                    until = time.monotonic() + 180
                    while not marker.exists():
                        assert child.poll() is None and time.monotonic() < until, mode
                        time.sleep(0.05)
                    assert marker.read_text() == "ready"
                finally:
                    child.kill()
                    assert child.wait(timeout=15) == -signal.SIGKILL

        if installed is not None:
            for mode in ("prepare", "verified"):
                subprocess.run([*command, mode], check=True, timeout=180)
            status = Path(saved + ".status")
            environment = {**os.environ, "TRANSIT_SOURCE_REGISTRATION": saved + ".registration",
                           "TRANSIT_SOURCE_REGISTRATION_DIGEST": Path(saved + ".digest").read_text(),
                           "TRANSIT_SOURCE_REGISTRATION_STATUS": str(status)}
            launch = [installed, "__transit_role_v1", "node", str(config)]
            # A different original must fail before the owner or importer starts.
            wrong = {**environment, "TRANSIT_SOURCE_REGISTRATION_DIGEST": "00" * 32}
            rejected = subprocess.run(launch, env=wrong, capture_output=True, timeout=30)
            assert rejected.returncode and b"RegisteredSourceChanged" in rejected.stderr and not status.exists(), rejected
            for activation in range(2):
                status.unlink(missing_ok=True)
                with subprocess.Popen(launch, env=environment) as child:
                    try:
                        deadline = time.monotonic() + 180
                        wait_ready(build_opener(ProxyHandler({})), child, url + "/health")
                        subprocess.run([*command, "observed"], check=True, timeout=180)
                        while True:
                            assert child.poll() is None and time.monotonic() < deadline
                            if status.exists():
                                report = json.loads(status.read_bytes())
                                assert report["failure"] is None, report
                                if report["phase"] == "released":
                                    break
                            time.sleep(0.05)
                        if activation:
                            subprocess.run([*command, "public"], check=True, timeout=180)
                    finally:
                        child.terminate()
                        child.wait(timeout=15)
                # Resume the same still-live consumer pin on the next server.
                subprocess.run([*command, "readback" if activation else "retain_read"], check=True, timeout=180)
            assert requests == ["/feed"]
            print("Installed SOURCE resumed the verified original, served signed capture reads and reopened the same publication after restart.", flush=True)
            return

        for mode in ("prepare", "held", "verified", "sealed", "rights"):
            subprocess.run([*command, mode], check=True, timeout=180)
        interrupt("decision_ack_lost")
        subprocess.run([*command, "settled"], check=True, timeout=180)
        interrupt("release_ack_lost")
        subprocess.run([*command, "released"], check=True, timeout=180)
        subprocess.run([*command, "released"], check=True, timeout=180)
        subprocess.run([*command, "readback"], check=True, timeout=180)
        assert requests == ["/feed"]
        print("Transactional SOURCE recovered the original committed reply and released holder after both process losses with the peer offline.", flush=True)

    return offline


if __name__ == "__main__":
    node, caller, worker, host, installed = sys.argv[1:]
    for owner in (None, installed):
        run(node, caller, "station-transaction", station_case=lambda *args: qualify(worker, host, owner, *args))
