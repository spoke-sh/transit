"""Reopen the joined native owner for a finite SOURCE handoff after peer removal."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time

from storage.tables.direct_table_service import run


def qualify(worker, host, caller, profile, url, restart):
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
            Path(base + ".endpoint").write_text(str(server.server_port))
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
    node, caller, worker, host = sys.argv[1:]
    run(node, caller, "station-transaction", station_case=lambda *args: qualify(worker, host, *args))
