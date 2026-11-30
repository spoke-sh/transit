"""Installed private behavior and replacement schedules; preserve failed owners."""
from contextlib import nullcontext
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import secrets
import socket
import ssl
import subprocess
import threading
import time
from urllib.parse import urlparse

from runner.capture import identity, provenance
from runner.paths import ROOT


CASES = ("small", "large", "head", "begin", "claim", "input", "acquire", "dispatch",
         "draft", "staged", "executed", "decision", "cleared", "poison", "exception",
         "capacity", "stop", "stale")
FAULTS = CASES[2:13]


HTTP_FAULTS = {
    "http_pre_dispatch": ("dispatch", "before"),
    "http_authorized": ("dispatch", "after"),
    "http_sealed": ("observe", "before"),
    "http_observed": ("observe", "after"),
}
HTTP_CASES = ("http_success", "http_unknown", "http_failure", "http_partial", "http_outbox", "http_followups", *HTTP_FAULTS)
ALL_CASES = CASES + ("calls", "timers_pool", "services", "server_services", "capture", "preparation") + HTTP_CASES


class CapacityProxy:
    """Forwards HTTP calls to the authority, or returns 503 HttpCapacity on demand."""

    def __init__(self, target_url, stop_at=None, queue_fault=None, *, admission_retries=0, hold_direct=None, before_direct=None):
        self.before_direct = before_direct
        self.hold_direct = hold_direct
        parsed = urlparse(target_url)
        self.host = parsed.hostname
        self.port = parsed.port
        self.admission_retries = admission_retries
        self.capacity_replies = 0
        self.refuse = False
        self.refusals = 0
        self.queue_fault = queue_fault
        self.idle_wait = threading.Event()
        self.stop_at = stop_at
        self.stopped = threading.Event()
        self.resume = threading.Event()
        owner = self

        class Server(ThreadingHTTPServer):
            daemon_threads = False

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_):
                pass

            def handle(self):
                try:
                    super().handle()
                except (BrokenPipeError, ConnectionResetError):
                    # A killed role can reset an idle persistent connection.
                    self.close_connection = True

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length) if length else b""
                if owner.refuse or (owner.before_direct and self.path == "/table/v1" and owner.before_direct(json.loads(body))):
                    owner.refusals += 1
                    payload = b'{"err":"HttpCapacity"}'
                    self.send_response(503)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    self.wfile.write(payload)
                    return
                command = {}
                if owner.stop_at and self.path == "/v1/command":
                    command = json.loads(body)["request"]["command"]
                if owner.stop_at and owner.stop_at[0] in command and owner.stop_at[1] == "before":
                    owner.stopped.set()
                    owner.resume.wait(timeout=60)
                    self.close_connection = True
                    return
                headers = {"Content-Type": "application/json"}
                for key in ("x-transit-control", "x-transit-wait"):
                    if key in self.headers:
                        headers[key] = self.headers[key]
                conn = HTTPConnection(owner.host, owner.port, timeout=30)
                try:
                    for attempt in range(owner.admission_retries + 1):
                        conn.request("POST", self.path, body, headers)
                        resp = conn.getresponse()
                        data = resp.read()
                        # The listener returns this specific refusal before dispatch.
                        # Preserve the nonce, signature, request bytes and lane. A
                        # lost response or any other 503 goes to the original caller.
                        if (attempt == owner.admission_retries or resp.status != 503
                                or data != b'{"err":"HttpCapacity"}'):
                            break
                        owner.capacity_replies += 1
                        time.sleep(min(0.025 * (2 ** attempt), 0.5))
                    if owner.hold_direct and self.path == "/table/v1" and resp.status == 200:
                        if owner.hold_direct(json.loads(body), json.loads(data)):
                            owner.stopped.set()
                            owner.resume.wait(timeout=60)
                            self.close_connection = True
                            return
                    if owner.queue_fault and self.path == "/table/v1" and resp.status == 200:
                        action = json.loads(body)["action"]
                        queue = action.get("queue") if isinstance(action, dict) else None
                        if queue:
                            answer = json.loads(data)["result"]["queue"]
                            if "wait" in queue and "timed_out" in answer:
                                owner.idle_wait.set()
                            operation = answer.get("operation") or {}
                            if ("admit_effect" in queue and "effect_admission" in answer and owner.queue_fault == "admission" or
                                    "release" in operation and owner.queue_fault == "release" or
                                    "wait" in queue and "claim" in operation and owner.queue_fault == "selection"):
                                owner.stopped.set()
                                owner.resume.wait(timeout=60)
                                self.close_connection = True
                                return
                    if owner.stop_at and owner.stop_at[0] in command and owner.stop_at[1] == "after":
                        assert resp.status == 200
                        owner.stopped.set()
                        owner.resume.wait(timeout=60)
                        self.close_connection = True
                        return
                    self.send_response(resp.status)
                    self.send_header("Content-Type", resp.getheader("Content-Type", "application/json"))
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                finally:
                    conn.close()

        self.server = Server(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever)

    @property
    def url(self):
        return f"http://127.0.0.1:{self.server.server_port}"

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.resume.set()
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=15)
        assert not self.thread.is_alive()


def wait_status(status_path, proc, predicate, timeout=20.0):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        if status_path.exists():
            try:
                last = json.loads(status_path.read_text())
            except ValueError:
                last = None
            if last is not None and predicate(last):
                return last
        if proc.poll() is not None:
            raise RuntimeError(f"Station role exited early with {proc.returncode}; last status={last}")
        time.sleep(0.025)
    raise TimeoutError(f"Station role status timeout at {status_path}; last={last}")


def exercise_server_services(caller, transit_bin, root, profile, url, restart):
    assert transit_bin is not None, "server_services requires the transit CLI binary"
    transit_path = str(Path(transit_bin).resolve())
    restart(maintenance=False)
    subprocess.run([caller, url, "station-transaction-server_services_setup", str(profile)], check=True, timeout=180)
    restart(maintenance=True)
    saved = json.loads(Path(f"{profile}.server-services").read_text())

    svc_dir = root / "server-station-services"
    obs_dir = svc_dir / "observer"
    life_dir = svc_dir / "lifecycle"
    obs_dir.mkdir(parents=True, exist_ok=True)
    life_dir.mkdir(parents=True, exist_ok=True)

    obs_seed = svc_dir / "observer.seed"
    obs_seed.write_text(bytes([131] * 32).hex())
    obs_seed.chmod(0o600)
    life_seed = svc_dir / "lifecycle.seed"
    life_seed.write_text(bytes([133] * 32).hex())
    life_seed.chmod(0o600)

    obs_status = obs_dir / "status.json"
    life_status = life_dir / "status.json"
    obs_cfg_path = obs_dir / "config.json"
    life_cfg_path = life_dir / "config.json"

    boot1 = [17] * 16
    boot2 = [34] * 16
    life_boot = [51] * 16

    obs_proc = None
    life_proc = None
    obs_log = (obs_dir / "role.log").open("w+")
    life_log = (life_dir / "role.log").open("w+")

    try:
        with CapacityProxy(url) as proxy:
            def write_obs_config(boot):
                obs_cfg_path.write_text(json.dumps(dict(
                    url=proxy.url,
                    realm=42,
                    principal=saved["obs_principal"],
                    seed_file=str(obs_seed),
                    mode="observe",
                    transactional=[saved["obs_watch"]],
                    lease_ms=30000,
                    interval_ms=50,
                    request_timeout_ms=2000,
                    status_file=str(obs_status),
                    boot=boot,
                )))

            write_obs_config(boot1)
            life_cfg_path.write_text(json.dumps(dict(
                url=url,
                realm=42,
                principal=saved["local_life_principal"],
                seed_file=str(life_seed),
                mode="lifecycle",
                transactional=[saved["local_life_watch"]],
                lease_ms=30000,
                interval_ms=50,
                request_timeout_ms=2000,
                status_file=str(life_status),
                boot=life_boot,
                local_stop=str(life_dir),
            )))

            obs_proc = subprocess.Popen([transit_path, "__transit_role_v1", "station", str(obs_cfg_path)],
                                        stdout=obs_log, stderr=subprocess.STDOUT)
            life_proc = subprocess.Popen([transit_path, "__transit_role_v1", "station", str(life_cfg_path)],
                                         stdout=life_log, stderr=subprocess.STDOUT)

            wait_status(obs_status, obs_proc, lambda s: s["ready"] and s["boot"] == boot1 and s["completed_passes"] >= 1)
            wait_status(life_status, life_proc, lambda s: s["ready"] and s["boot"] == life_boot and s["completed_passes"] >= 1)

            # 1. Explicit HttpCapacity refusal withdraws readiness without killing the sequencer or changing boot.
            proxy.refusals = 0
            proxy.refuse = True
            wait_status(obs_status, obs_proc, lambda s: not s["ready"] and s["error_name"] == "AuthorityUnavailable")
            deadline = time.monotonic() + 10.0
            while proxy.refusals < 4:
                assert obs_proc.poll() is None, "Observer exited under HttpCapacity pressure"
                assert time.monotonic() < deadline, "Insufficient HttpCapacity refusals observed"
                time.sleep(0.025)
            proxy.refuse = False
            wait_status(obs_status, obs_proc, lambda s: s["ready"] and s["boot"] == boot1)

            # 2. SIGKILL observer OS child and restart with a fresh boot nonce.
            obs_proc.kill()
            assert obs_proc.wait(timeout=15) == -signal.SIGKILL
            obs_proc = None
            write_obs_config(boot2)
            obs_proc = subprocess.Popen([transit_path, "__transit_role_v1", "station", str(obs_cfg_path)],
                                        stdout=obs_log, stderr=subprocess.STDOUT)
            wait_status(obs_status, obs_proc, lambda s: s["ready"] and s["boot"] == boot2 and s["completed_passes"] >= 1)

            # 3. Pump Supervisor through retry_wait -> TimerTicket -> retry_requested via OS observer!
            subprocess.run([caller, url, "station-transaction-server_services_pump", str(profile)], check=True, timeout=180)

            # 4. Lifecycle OS child must write stop.json and hold local_child at generation 1 until stopped.json appears!
            stop_file = life_dir / "stop.json"
            deadline = time.monotonic() + 15.0
            while not stop_file.exists():
                assert life_proc.poll() is None
                assert time.monotonic() < deadline, "Lifecycle role did not write stop.json"
                time.sleep(0.025)
            stop_req = json.loads(stop_file.read_text())
            assert stop_req == dict(boot=life_boot, pid=saved["local_child_pid"], generation=1, failure=1), stop_req
            base_passes = json.loads(life_status.read_text())["completed_passes"]
            wait_status(life_status, life_proc, lambda s: s["ready"] and s["completed_passes"] >= base_passes + 2)
            subprocess.run([caller, url, "station-transaction-server_services_check_gated", str(profile)], check=True, timeout=60)

            # Publish joined stop acknowledgement -> lifecycle executes native own + Actor.Head unblock!
            (life_dir / "stopped.json.tmp").write_text(json.dumps(stop_req))
            (life_dir / "stopped.json.tmp").replace(life_dir / "stopped.json")

            # 5. Verify TMO1 delivery, replacement worker commit at generation 2, and rotate lifecycle key!
            subprocess.run([caller, url, "station-transaction-server_services_verify", str(profile)], check=True, timeout=180)

            # 6. Idle key rotation causes the running lifecycle OS process to withdraw readiness and exit non-zero!
            exit_code = life_proc.wait(timeout=15)
            life_proc = None
            assert exit_code != 0
            final_life_status = json.loads(life_status.read_text())
            assert not final_life_status["ready"]
    finally:
        for proc in (obs_proc, life_proc):
            if proc is not None and proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=10)
        obs_log.close()
        life_log.close()


def exercise_outbox(caller, transit, base, profile, url, restart, requests, expected_request):
    def phase(name):
        subprocess.run([caller, url, f"station-transaction-{name}-http_outbox", str(profile)], check=True, timeout=180)

    phase("setup")
    phase("stage")
    registration = json.loads(Path(base + ".service").read_text())
    status = Path(base + ".status")
    role_config = Path(base + ".role")
    assert set(registration) == {"actor", "route", "files", "additional_routes"}
    assert registration["files"] == [] and registration["additional_routes"] == []
    for boot_id, fault in enumerate(("selection", "admission", "release", "complete", "idle"), 1):
        with CapacityProxy(url, queue_fault=fault) as proxy:
            boot = [boot_id] * 16
            role_config.write_text(json.dumps(dict(url=proxy.url, realm=42, principal=101, seed_file=base + ".seed",
                                                   mode="http_outbox", http_outbox=registration, interval_ms=250,
                                                   request_timeout_ms=30000, status_file=str(status), boot=boot)))
            child = subprocess.Popen([transit, "__transit_role_v1", "station", str(role_config)])
            try:
                if fault == "selection":
                    assert proxy.idle_wait.wait(timeout=30), "expected a bounded idle Queue wait before committing the turn"
                    assert not requests
                    phase("freeze")
                if fault in ("selection", "admission", "release"):
                    assert proxy.stopped.wait(timeout=60), f"missing committed {fault} reply"
                    assert not requests
                    child.kill()
                    assert child.wait(timeout=15) == -signal.SIGKILL
                else:
                    passes = int(fault == "complete")
                    wait_status(status, child, lambda s: s["boot"] == boot and s["ready"] and s["completed_passes"] == passes, timeout=60)
                    assert proxy.idle_wait.wait(timeout=45), "the service did not return to the Queue"
                    assert requests == [("/committed", expected_request)], f"{fault}: {len(requests)} peer requests"
            finally:
                if child.poll() is None:
                    child.terminate()
                    child.wait(timeout=15)
        restart()
    phase("httpverify")
    assert requests == [("/committed", expected_request)]
    return dict(case="http_outbox", original_selection_reply_lost=True, native_admission_reply_lost=True,
                claim_release_reply_lost=True, peer_requests=1, owner_sigkill_restarts=5, passed=True)


def exercise_followups(caller, transit, profile, url, restart):
    case = 'http_followups'
    base = Path(f'{profile}.station-{case}')
    received = []

    class Peer(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def log_message(self, *_):
            pass

        def respond(self):
            body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
            received.append((self.command, self.path, self.headers.get('Idempotency-Key'), body))
            self.send_response(307 if self.path == '/committed' else 202 if self.command == 'DELETE' else 200)
            if self.path == '/committed':
                self.send_header('Location', '/moved')
            self.send_header('Content-Length', '0')
            self.end_headers()

        do_POST = do_GET = do_DELETE = respond

    def phase(name):
        subprocess.run([caller, url, f'station-transaction-{name}-{case}', profile], check=True, timeout=180)

    expected = [('POST', '/committed', 'accepted-root', b'request body'),
                ('POST', '/committed', 'accepted-root', b'request body'),
                ('POST', '/moved', 'accepted-root', b'request body'),
                ('GET', '/status', 'accepted-root', b''),
                ('DELETE', '/remote', 'accepted-root', b'')]
    with ThreadingHTTPServer(('127.0.0.1', 0), Peer) as peer:
        thread = threading.Thread(target=peer.serve_forever)
        thread.start()
        try:
            Path(f'{base}.endpoint').write_text(json.dumps(dict(address="127.0.0.1", port=peer.server_port)))
            seed = Path(f'{base}.seed')
            seed.touch(mode=0o600, exist_ok=False)
            seed.write_text(bytes([29] * 32).hex())
            phase('setup')
            registration = json.loads(Path(f'{base}.service').read_text())
            for index, command in enumerate(('original', 'retry', 'redirect', 'reconcile', 'cancel'), 1):
                phase(command)
                assert received == expected[:index - 1]
                restart()
                boot = [index] * 16
                status = Path(f'{base}.status')
                config = Path(f'{base}.role')
                config.write_text(json.dumps(dict(url=url, realm=42, principal=101, seed_file=str(seed),
                    mode='http_outbox', http_outbox=registration, interval_ms=50,
                    request_timeout_ms=30000, status_file=str(status), boot=boot)))
                worker = subprocess.Popen([transit, '__transit_role_v1', 'station', config])
                try:
                    wait_status(status, worker, lambda v: v['boot'] == boot and v['ready'] and v['completed_passes'] == 1, timeout=60)
                finally:
                    worker.terminate()
                    worker.wait(timeout=15)
                assert received == expected[:index]
            restart()
            phase('finish')
            assert received == expected
        finally:
            peer.shutdown()
            thread.join(timeout=10)
            assert not thread.is_alive()
    return dict(case=case, peer_requests=len(received), owner_sigkill_restarts=6, passed=True)


def notification_fault(worker, url, file, phase, fault, restart, seen, tx):
    """Lose the actual signed Queue publication, then recover its original receipt."""
    target = json.loads(file("config").read_bytes())["input"]["target"]
    config = json.loads(file("worker").read_bytes())
    receipts = []
    retired = []

    def notification(envelope):
        action = envelope.get("action")
        if not isinstance(action, dict):
            return None
        enqueue = action.get("queue", {}).get("mutate", {}).get("work", {}).get("enqueue")
        return enqueue if enqueue and enqueue["target"] == target else None

    def before(envelope):
        if fault == "retirement" and notification(envelope):
            assert seen == [tx] and not retired
            phase("retirecaller")
            retired.append(True)

    def accepted(envelope, response):
        append = notification(envelope)
        if append:
            receipt = response["result"]["queue"]["operation"]["enqueue"]
            assert receipt["append"] == append
            receipts.append(receipt)
            return len(receipts) == 1
        return False

    def command(proxy):
        file("proxy").write_text(json.dumps(config | {"url": proxy.url}))
        return [worker, "--transactional", str(file("proxy"))]

    with CapacityProxy(url, before_direct=before, hold_direct=accepted) as proxy:
        with subprocess.Popen(command(proxy)) as child:
            try:
                assert proxy.stopped.wait(timeout=90), "Missing committed caller notification"
            finally:
                child.kill()
                child.wait(timeout=15)
            assert child.returncode == -signal.SIGKILL
    assert len(receipts) == 1 and seen == [tx]
    assert bool(retired) == (fault == "retirement")
    restart()
    with CapacityProxy(url, hold_direct=accepted) as replacement:
        subprocess.run(command(replacement), check=True, timeout=180)
    assert receipts == [receipts[0], receipts[0]] and seen == [tx]


def exercise_http(caller, worker, transit_bin, profile, url, restart, case, bindings, *, board=None, browser=False, consumer=None, fault=None, declared_example=False, native_directory=None):
    if fault is not None and (case != "http_success" or fault not in ("published", "retirement")):
        raise ValueError("Invalid HTTP notification fault schedule")
    if consumer and (bindings or case != "http_success"):
        raise ValueError("The installed caller requires its own HTTP Exchange")
    expected_request = bytes([255]) * 1024
    response_body = bytes((n * 7 + 11) % 256 for n in range(8193))
    received = threading.Event()
    finish = threading.Event()
    requests = []

    credential = secrets.token_hex(24) if case == 'http_success' else None

    class Peer(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def do_POST(self):
            if credential is not None:
                if self.headers.get("Authorization") != "Bearer " + credential:
                    self.send_error(403)
                    return
            requests.append((self.path, self.rfile.read(int(self.headers["Content-Length"]))))
            received.set()
            if case == "http_unknown":
                finish.wait(timeout=60)
                return
            if case == "http_failure":
                self.close_connection = True
                return
            self.send_response(200)
            self.send_header("Content-Length", str(len(response_body)))
            if credential is not None:
                self.send_header("Set-Cookie", "session=" + credential)
            self.end_headers()
            if case == "http_partial":
                self.wfile.write(response_body[:4096])
                self.wfile.flush()
                finish.wait(timeout=60)
                self.close_connection = True
                return
            self.wfile.write(response_body)

    base = f"{profile}.station-{case}"
    server = ThreadingHTTPServer(("127.0.0.1", 0), Peer)
    tls_cases = ("http_success", "http_pre_dispatch", "http_authorized", "http_unknown")
    if case in tls_cases:
        def certificate(stem):
            subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout",
                            stem + ".key", "-out", stem + ".pem", "-days", "1", "-subj", "/CN=localhost",
                            "-addext", "subjectAltName=DNS:localhost"], check=True, capture_output=True, timeout=20)
        certificate(base)
        if case == "http_success":
            certificate(base + ".other")
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(base + ".pem", base + ".key")
        server.socket = tls.wrap_socket(server.socket, server_side=True)
    thread = threading.Thread(target=server.serve_forever)
    thread.start()
    Path(f"{base}.endpoint").write_text(json.dumps(dict(address="127.0.0.1", port=server.server_port)))
    seed = Path(f"{base}.seed")
    seed.touch(mode=0o600)
    seed.write_text(bytes([29] * 32).hex())
    credential_file = Path(f"{base}.credential")
    if credential is not None:
        with credential_file.open("x") as out:
            os.fchmod(out.fileno(), 0o600)
            out.write(credential)
    child = None
    try:
        if case == "http_outbox":
            return exercise_outbox(caller, transit_bin, base, profile, url, restart, requests, expected_request)
        def phase(name):
            subprocess.run([caller, url, f"station-transaction-{name}-{case}", str(profile)], check=True, timeout=180)
        def file(suffix):
            return Path(f"{base}.{suffix}")
        phase("setuphandoff" if declared_example else "setup")
        public = (bindings or consumer) and case == "http_success"
        if public:
            from runtime.station.capture_abi import public_capture
            phase("proposal")
            if consumer:
                file("status").write_text("200")
                file("expected").write_bytes(len(response_body).to_bytes(4, "little") + response_body)
                consumer("prepare", url, Path(base))
            else:
                public_capture(*bindings, file, url)
        else:
            phase("stage")
            phase("freeze")
        phase("attach")
        restart()
        cmd = [worker, "--transactional", f"{base}.worker"]
        worker_config = json.loads(Path(f"{base}.worker").read_text())
        if case == "http_success":
            ca = Path(base + ".pem")
            original_ca = ca.read_bytes()
            ca.write_bytes(Path(base + ".other.pem").read_bytes())
            rejected = subprocess.run(cmd, capture_output=True, timeout=30)
            assert rejected.returncode != 0 and b"HttpEndpointChanged" in rejected.stderr
            assert requests == []
            ca.write_bytes(original_ca)
            wrong = json.loads(json.dumps(worker_config))
            wrong["binding"]["files"][0]["header"] = "X-Unrelated"
            file("wrong-grant").write_text(json.dumps(wrong))
            denied = subprocess.run([worker, "--transactional", str(file("wrong-grant"))], capture_output=True, timeout=30)
            assert denied.returncode and b"HttpCredentialNotGranted" in denied.stderr and not requests
        expected_count = 0 if case in ("http_pre_dispatch", "http_authorized") else 1
        checkpoint = None
        def committed_capture(envelope, response):
            nonlocal checkpoint
            action = envelope.get("action")
            if not received.is_set() or not isinstance(action, dict) or "mutate" not in action.get("kv", {}):
                return False
            assert "kv" in response["result"]
            phase("httpcheckpoint")
            observed = json.loads(file("checkpoint").read_bytes())
            if case == "http_partial":
                reached = observed["body_bytes"] == 4096
            else:
                reached = observed["failure"] is not None and observed["failure"]["reason"] == "transport_failure"
            if reached:
                checkpoint = observed
            return reached

        proxy_context = nullcontext()
        if case in ("http_partial", "http_failure"):
            proxy_context = CapacityProxy(url, hold_direct=committed_capture)
        elif case in HTTP_FAULTS:
            proxy_context = CapacityProxy(url, HTTP_FAULTS[case])
        if fault:
            notification_fault(worker, url, file, phase, fault, restart, requests, ("/committed", expected_request))
        else:
            with proxy_context as proxy:
                if proxy is not None:
                    scoped_config = Path(f"{base}.proxy-worker")
                    scoped_config.write_text(json.dumps(worker_config | {"url": proxy.url}))
                    child = subprocess.Popen([worker, "--transactional", str(scoped_config)])
                    assert proxy.stopped.wait(timeout=60), f"{case}: worker did not reach {proxy.stop_at}"
                else:
                    child = subprocess.Popen(cmd)
                    assert received.wait(timeout=45), f"{case}: peer did not receive the committed request"
                if case != "http_success":
                    child.kill()
                    assert child.wait(timeout=15) == -signal.SIGKILL
                    finish.set()
                else:
                    assert child.wait(timeout=60) == 0
        if credential is not None:
            credential_file.unlink()
        if case in tls_cases:
            Path(base + ".pem").unlink()
        expected_requests = [("/committed", expected_request)] * expected_count
        assert requests == expected_requests
        restart()
        # The installed server service child recovers from the same directory.
        # Its input contains the admitted row key, never an external send permit.
        status = Path(f"{base}.role-status")
        role_config = Path(f"{base}.role")
        boot = [126] * 16
        role_config.write_text(json.dumps(dict(url=url, realm=42, principal=101,
                                               seed_file=str(seed), mode="http_exchange",
                                               http_exchange=worker_config["binding"], interval_ms=50,
                                               request_timeout_ms=5000, status_file=str(status), boot=boot)))
        child = subprocess.Popen([transit_bin, "__transit_role_v1", "station", str(role_config)])
        wait_status(status, child, lambda s: s["boot"] == boot and s["ready"] and s["completed_passes"] == 1, timeout=60)
        child.terminate()
        child.wait(timeout=15)
        restart()
        subprocess.run(cmd, check=True, timeout=60)
        if public:
            if consumer:
                phase("httpreplay")
                consumer("replay", url, Path(base))
                if fault != "retirement":
                    consumer("complete", url, Path(base))
            else:
                from runtime.station.capture_abi import installed_replay
                phase("httpreplay")
                installed_replay(*bindings, file, url, [response_body], 200, "http", phase)
                if fault != "retirement":
                    public_capture(*bindings, file, url, complete=True)
            if declared_example:
                phase("httpverifyexample")
            else:
                phase("retiredcaller" if fault == "retirement" else "httpverifypublic")
        else:
            phase("retiredcaller" if fault == "retirement" else "httpverify")
        if case in ("http_partial", "http_failure"):
            assert checkpoint is not None
            phase("httpcheckpoint")
            restored = json.loads(file("checkpoint").read_bytes())
            for key in ("body_bytes", "native", "coverage"):
                assert restored[key] == checkpoint[key], (key, restored, checkpoint)
            if case == "http_failure":
                assert restored["failure"] == checkpoint["failure"]
            else:
                assert restored["failure"]["reason"] == "recovered_incomplete"
                assert restored["failure"]["prefix"] == checkpoint["coverage"]
        if board:
            from interfaces.board.station_capture import inspect
            inspect(board, profile, url, file, phase, state_name="actor_state_http_success",
                    status=200, terminal_code=200, browser=browser)
        if credential is not None:
            # Scan the retained installation with a bounded overlap so an
            # expanded header crossing a read boundary cannot evade the check.
            needle = credential.encode()
            retained = 0
            for artifact in (native_directory or profile.parent / "native").rglob("*"):
                if artifact.is_file():
                    retained += 1
                    with artifact.open("rb") as source:
                        overlap = b""
                        while chunk := source.read(65536):
                            data = overlap + chunk
                            assert needle not in data, "Expanded credential in retained installation"
                            overlap = data[-(len(needle)-1):]
            assert retained > 0
        assert requests == expected_requests
    finally:
        finish.set()
        if child is not None and child.poll() is None:
            child.kill()
            child.wait(timeout=15)
        server.shutdown()
        server.server_close()
        thread.join(timeout=15)
        assert not thread.is_alive()
    return dict(case=case, notification_fault=fault, peer_requests=len(requests),
                worker_sigkill=bool(fault) or case != "http_success", owner_sigkill_restarts=3 + int(bool(fault)), passed=True)


def exercise_preparation(caller, profile, url, restart, consumer=None):
    base = Path(f"{profile}.station-preparation")
    def phase(name):
        subprocess.run([caller, url, f"station-transaction-{name}-preparation", profile], check=True, timeout=180)

    with socket.socket() as peer:
        peer.bind(("127.0.0.1", 0))
        peer.listen()
        peer.setblocking(False)
        Path(f"{base}.endpoint").write_text(json.dumps(dict(address="127.0.0.1", port=peer.getsockname()[1])))
        with Path(f"{base}.seed").open('x') as seed:
            os.fchmod(seed.fileno(), 0o600)
            seed.write('1d' * 32)
        for step in ("setup", "refuse", "complete", "retire", "verify"):
            if consumer and step in ("refuse", "complete"):
                if step == "refuse":
                    phase("proposal")
                consumer(step, url, base)
            else:
                phase(step)
            if consumer and step == "verify":
                consumer(step, url, base)
            try:
                connection, _ = peer.accept()
            except BlockingIOError:
                pass
            else:
                connection.close()
                raise AssertionError("Refused preparation contacted the peer")
            restart()
    return dict(case="preparation", peer_connections=0, native_effects=0, owner_sigkill_restarts=5, passed=True)


def exercise(node, caller, root, profile, url, restart, transit_bin=None, http_bin=None, *bindings, scenarios=None, interrupted=None):
    selected = os.environ.get("TRANSIT_STATION_TRANSACTION_CASES")
    cases = scenarios if scenarios is not None else tuple(selected.split(",")) if selected else ALL_CASES
    assert cases and all(case in ALL_CASES for case in cases)
    outcomes = []
    for case in cases:
        if case == "preparation":
            outcomes.append(exercise_preparation(caller, profile, url, restart))
            continue
        if case == "http_followups":
            outcomes.append(exercise_followups(caller, transit_bin, profile, url, restart))
            continue
        if case in HTTP_CASES:
            assert http_bin is not None and transit_bin is not None
            outcomes.append(exercise_http(caller, http_bin, transit_bin, profile, url, restart, case, bindings))
            continue
        if case == "capture":
            phases = ("setup", "stage", "freeze", "attach", "redelivery", "response", "seal", "observe", "replay", "childauthorize", "childrecover", "cleanup", "directory", "pages")
            for phase in phases:
                subprocess.run([caller, url, f"station-transaction-{phase}-capture", str(profile)], check=True, timeout=180)
                restart(maintenance=phase == "attach")
            outcomes.append(dict(case=case, owner_sigkill_restarts=len(phases), passed=True))
            continue
        if case == "server_services":
            exercise_server_services(caller, transit_bin, root, profile, url, restart)
            outcomes.append(dict(case=case, worker_sigkill=True, owner_sigkill_restarts=1,
                                 replacement_principal=1214, original_binding_unchanged=True, passed=True))
            continue
        if case in ("calls", "timers_pool", "services"):
            restart(maintenance=(case in ("timers_pool", "services")))
            subprocess.run([caller, url, f"station-transaction-{case}", str(profile)], check=True, timeout=180)
            outcomes.append(dict(case=case, worker_sigkill=False, owner_sigkill_restarts=1,
                                 replacement_principal=1202 if case == "calls" else 1209 if case == "timers_pool" else 1210,
                                 original_binding_unchanged=True, passed=True))
            continue
        def command(phase, endpoint=url):
            return [caller, endpoint, f"station-transaction-{phase}-{case}", str(profile)]
        subprocess.run(command("setup"), check=True, timeout=180)
        saved = Path(f"{profile}.station-{case}")
        original = saved.read_bytes()
        if case in FAULTS:
            marker = Path(f"{saved}.ready")
            with (root / f"actor-{case}.log").open("w") as output:
                child = subprocess.Popen(command("execute"), stdout=output, stderr=subprocess.STDOUT)
                try:
                    deadline = time.monotonic() + 180
                    while not marker.exists():
                        if child.poll() is not None:
                            raise RuntimeError(f"Actor {case} exited before its interruption boundary; see {root}")
                        if time.monotonic() >= deadline:
                            raise TimeoutError(f"Actor {case} did not reach its interruption boundary")
                        time.sleep(0.025)
                    assert json.loads(marker.read_text()) == {"point": case}
                    child.kill()
                    assert child.wait(timeout=15) == -signal.SIGKILL
                finally:
                    if child.poll() is None:
                        child.kill()
                        child.wait(timeout=15)
            if interrupted is not None:
                interrupted()
        elif case == "small":
            remaining = {"lookup": 5, "checkpoint": 5}

            def refuse_original(request):
                action = request["action"]
                if remaining["lookup"] and request.get("transaction") and "lookup" in action:
                    remaining["lookup"] -= 1
                    return True
                if not remaining["lookup"] and remaining["checkpoint"] and "mutate" in action.get("kv", {}):
                    remaining["checkpoint"] -= 1
                    return True
                return False

            with CapacityProxy(url, before_direct=refuse_original) as proxy:
                subprocess.run(command("execute", proxy.url), check=True, timeout=180)
                assert not any(remaining.values()) and proxy.refusals == 10
        else:
            subprocess.run(command("execute"), check=True, timeout=180)
        restart()
        subprocess.run(command("recover"), check=True, timeout=180)
        if case == "large":
            subprocess.run(command("admit"), check=True, timeout=180)
            restart()
        subprocess.run(command("verify"), check=True, timeout=180)
        restart()
        subprocess.run(command("verify"), check=True, timeout=180)
        assert saved.read_bytes() == original
        outcomes.append(dict(case=case, worker_sigkill=case in FAULTS,
                             owner_sigkill_restarts=3 if case == "large" else 2, replacement_principal=1000 + CASES.index(case),
                             original_binding_unchanged=True, passed=True))
    binaries = [identity(Path(path)) for path in (node, caller)]
    if transit_bin is not None:
        binaries.append(identity(Path(transit_bin)))
    if http_bin is not None and any(case.startswith("http_") for case in cases):
        binaries.append(identity(Path(http_bin)))
    print(json.dumps(dict(profile="private_transactional_station", source=provenance(ROOT),
                          binaries=binaries,
                          complete=cases == ALL_CASES, outcomes=outcomes, passed=True)))
