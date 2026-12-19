"""Qualify an installed transactional HTTP journey with native courier disabled."""
import base64
import hashlib
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

from harness.processes import children, joined
from harness.services import free_port
from runner.capture import identity, provenance
from runner.paths import ROOT

SECRET_VALUE = b"fixture-transactional-secret-v1"
COOKIE_SECRET = b"fixture-peer-cookie-secret"


class CleanThreadingHTTPServer(ThreadingHTTPServer):
    daemon_threads = False


def make_worker_config(
    *,
    url,
    state,
    which_actor,
    activation_dir,
    ca_file,
    peer_port,
    credential_file,
    scope_target="/orders/ok",
    fault="none",
    mode="drain",
):
    slot = state[f"{which_actor}_actor"]
    principal = slot["principal"]
    seed_file = (
        state["bootstrap"]["worker_1_seed_file"]
        if principal == 101
        else state["bootstrap"]["worker_2_seed_file"]
    )
    connection = dict(slot["actor"]["connection"])
    connection["principal"] = principal
    return {
        "profile": "transactional_http_v1",
        "definition": state["definition"],
        "url": url,
        "connection": connection,
        "seed_file": seed_file,
        "caller_pid": slot["actor"]["pid"],
        "generation": slot["generation"],
        "code": 1,
        "workload": None,
        "activation_directory": str(activation_dir),
        "exclusive_activation": False,
        "namespace": 1,
        "metadata": state["metadata"],
        "staging": state["staging"],
        "stream": state["stream"],
        "outbox": slot["actor"]["outbox"],
        "reply_inbox": slot["actor"]["inbox"],
        "lease_ms": 30000,
        "endpoint_revision": 1,
        "endpoint": {
            "host": "localhost",
            "address": "127.0.0.1",
            "port": peer_port,
            "tls": True,
            "ca_file": str(ca_file),
            "timeout_ms": 60000,
            "request_bytes": 65536,
            "response_bytes": 65536,
            "response_headers": ["content-type", "content-length", "x-order-receipt"],
        },
        "credentials": [
            {
                "binding": "api_token",
                "version": 1,
                "header": "Authorization",
                "file": str(credential_file),
            }
        ],
        "scope": {
            "method": "POST",
            "target": scope_target,
            "headers": ["Content-Type", "Idempotency-Key", "Authorization"],
        },
        "mode": mode,
        "lease_ms": 100 if fault in ("stop_after_pending", "stop_after_admit_no_ack") else 10000,
        "poll_interval_ms": 25,
        "max_steps": 32,
        "request_timeout_ms": 15000,
        "fault": fault,
    }


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: http_transactional.py <transit-cli> <http-worker> <proof-helper>")
    cli_src, worker_bin, helper_bin = (Path(arg).resolve() for arg in sys.argv[1:4])

    root = Path(tempfile.mkdtemp(prefix="transit-http-tx-proof-", dir="/var/tmp"))
    server_proc = None
    server_logs = []
    peer_server = None
    peer_thread = None
    proxy_server = None
    proxy_thread = None
    active_child = None

    try:
        # Copy transit executable so retained runtime identity stays fixed across restarts.
        cli_bin = root / "transit"
        shutil.copy2(cli_src, cli_bin)
        activation_dir = root / "worker-activations"
        activation_dir.mkdir(mode=0o700)

        root_seed = root / "operator-root.seed"
        root_seed.write_text("11" * 32)
        root_seed.chmod(0o600)
        registrar_seed = root / "table-registrar.seed"
        registrar_seed.write_text("22" * 32)
        registrar_seed.chmod(0o600)
        w1_seed = root / "worker-101.seed"
        w2_seed = root / "worker-102.seed"
        credential_file = root / "api-token.secret"
        credential_file.write_bytes(SECRET_VALUE)
        credential_file.chmod(0o600)

        # Generate X.509 TLS certificate for independent HTTPS peer.
        tls_key = root / "peer.key"
        tls_cert = root / "peer.pem"
        subprocess.run(
            [
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(tls_key), "-out", str(tls_cert), "-days", "1",
                "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

        peer_lock = threading.Lock()
        peer_counts = {}
        hang_received = threading.Event()
        release_hang = threading.Event()
        peer_errors = []
        ok_response_body = (b'{"receipt":"accepted-order","items":[' + (b'"line-item",' * 40) + b'"end"]}')

        class PeerHandler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_):
                pass

            def do_POST(self):
                try:
                    length = int(self.headers.get("Content-Length", "0"))
                    raw = self.rfile.read(length)
                    assert self.headers.get("Authorization") == "Bearer " + SECRET_VALUE.decode(), self.headers
                    assert "Idempotency-Key" in self.headers
                    body_obj = json.loads(raw.decode())
                    assert body_obj["amount"] == 4200
                    with peer_lock:
                        peer_counts[self.path] = peer_counts.get(self.path, 0) + 1
                    if self.path == "/orders/hang":
                        hang_received.set()
                        release_hang.wait(timeout=120)
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("X-Order-Receipt", f"rcpt-{body_obj['order_id']}")
                    self.send_header("Set-Cookie", COOKIE_SECRET.decode())
                    self.send_header("Content-Length", str(len(ok_response_body)))
                    self.end_headers()
                    self.wfile.write(ok_response_body)
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
                    pass
                except BaseException as exc:
                    peer_errors.append(repr(exc))
                    raise

        peer_server = CleanThreadingHTTPServer(("127.0.0.1", 0), PeerHandler)
        tls_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls_ctx.load_cert_chain(str(tls_cert), str(tls_key))
        peer_server.socket = tls_ctx.wrap_socket(peer_server.socket, server_side=True)
        peer_port = peer_server.server_port
        peer_thread = threading.Thread(target=peer_server.serve_forever)
        peer_thread.start()

        # Reserve node and gateway ports for transit server (external_workers_v1, courier=false).
        reserved = {19104, 19105, 19106, 19107, 19108, 19109, peer_port}
        ports = []
        while len(ports) < 2:
            candidate = free_port()
            if candidate not in reserved:
                reserved.add(candidate)
                ports.append(candidate)
        node_port, gateway_port = ports
        installation_dir = root / "installation"
        config_path = root / "transit.yaml"
        table_json = root / "table.json"
        boot_json = root / "bootstrap.json"
        state_json = root / "fixture-state.json"

        def write_server_config(with_table: bool):
            cfg = {
                "version": 1,
                "installation": str(installation_dir),
                "realm": 73,
                "ports": {"node": node_port, "gateway": gateway_port},
                "sql": {"native": {"local": False}},
                "applications": None,
                "external": {
                    "listen": "127.0.0.1",
                    "root_seed_file": str(root_seed),
                    "request_timeout_ms": 15000,
                    "maintenance": {"interval_ms": 25},
                    "courier": False,
                    "table_file": str(table_json) if with_table else None,
                },
            }
            config_path.write_text(json.dumps(cfg))

        def assert_courier_disabled():
            assert not (installation_dir / "courier.seed").exists(), "courier.seed must not exist"
            assert not (installation_dir / "courier.json").exists(), "courier.json must not exist"
            assert server_proc is not None and server_proc.poll() is None
            for pid in children(server_proc.pid):
                cmdline = Path(f"/proc/{pid}/cmdline").read_bytes() if Path(f"/proc/{pid}/cmdline").exists() else b""
                assert b"courier.json" not in cmdline, f"Unexpected courier process: {cmdline!r}"

        def start_server(with_table: bool):
            nonlocal server_proc
            assert server_proc is None
            write_server_config(with_table)
            log_file = (root / f"server-{len(server_logs)}.stderr").open("wb")
            server_logs.append(log_file)
            server_proc = subprocess.Popen(
                [str(cli_bin), "server", "--no-ui", "--config", str(config_path)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=log_file,
                cwd=root,
                env={"PATH": "/unavailable", "LANG": "C"},
            )
            line = server_proc.stdout.readline().decode()
            assert line, Path(log_file.name).read_text()
            ready_msg = json.loads(line)
            assert ready_msg["ready"] is True and ready_msg["profile"] == "external_workers_v1", ready_msg
            assert_courier_disabled()
            # Confirm native /health is 200 OK.
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            with opener.open(f"http://127.0.0.1:{node_port}/health", timeout=10) as resp:
                assert resp.status == 200
            return ready_msg["native_url"]

        def stop_server(kill: bool = False):
            nonlocal server_proc
            if server_proc is None:
                return
            owned = children(server_proc.pid)
            if server_proc.poll() is None:
                if kill:
                    server_proc.kill()
                else:
                    server_proc.terminate()
            server_proc.wait(timeout=20)
            if not kill:
                assert server_proc.returncode == 0, Path(server_logs[-1].name).read_text()
            joined(owned)
            server_proc.stdout.close()
            server_proc = None

        # Fault-injecting & secret-auditing proxy in front of transit server.
        proxy_lock = threading.Lock()
        drop_once = set()
        dropped_counts = {}
        proxy_failures = []
        provisioning = threading.Event()
        setup_retries = {}
        recovered_receipt = threading.Event()

        class TransitProxyHandler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_):
                pass

            def forward(self, body, headers):
                # Never restart provisioning or allocate a new sequence after
                # an uncertain reply. Worker fault traffic passes through once.
                setup = provisioning.is_set() and self.path in ("/v1/query", "/v1/command", "/table/v1")
                receipt = None
                for attempt in range(3):
                    conn = HTTPConnection("127.0.0.1", node_port, timeout=30)
                    try:
                        conn.request("POST", self.path, body, headers)
                        resp = conn.getresponse()
                        data = resp.read()
                    finally:
                        conn.close()

                    assert SECRET_VALUE not in data, "Secret leaked in Transit response"
                    assert COOKIE_SECRET not in data, "Cookie secret leaked in Transit response"
                    if not setup:
                        return resp, data
                    if (self.path == "/v1/command" and attempt == 0
                            and resp.status == 200 and not recovered_receipt.is_set()):
                        # Exercise the same retry path after acceptance. Keep
                        # the first receipt solely as the independent oracle.
                        receipt = json.loads(data)
                        refusal = {"err": "AuthorityUnavailable"}
                    elif resp.status == 503 and attempt < 2:
                        refusal = json.loads(data)
                    else:
                        break
                    if refusal not in ({"err": "HttpCapacity"}, {"err": "ControlCapacity"}, {"err": "AuthorityUnavailable"}):
                        break
                    reason = "injected_after_acceptance" if receipt is not None and attempt == 0 else refusal["err"]
                    setup_retries[reason] = setup_retries.get(reason, 0) + 1
                    time.sleep(.05)

                if receipt is not None:
                    assert resp.status == 200 and json.loads(data) == receipt and receipt["position"] > 0
                    recovered_receipt.set()
                return resp, data

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length) if length else b""
                try:
                    # Assert raw secrets never enter any request to Transit!
                    assert SECRET_VALUE not in body, "Request secret leaked into Transit wire payload"
                    assert COOKIE_SECRET not in body, "Response cookie secret leaked into Transit wire payload"
                    # Check base64-encoded chunks as well.
                    assert base64.b64encode(SECRET_VALUE) not in body, "Base64 secret leaked into Transit payload"
                    assert base64.b64encode(COOKIE_SECRET) not in body, "Base64 cookie leaked into Transit payload"

                    headers = {"Content-Type": "application/json"}
                    for h_name in ("x-transit-control", "x-transit-wait"):
                        if h_name in self.headers:
                            headers[h_name] = self.headers[h_name]

                    resp, data = self.forward(body, headers)

                    matched_drop = None
                    if resp.status == 200:
                        parsed = json.loads(body.decode())
                        if self.path == "/v1/command":
                            cmd = parsed.get("request", {}).get("command", {})
                            if "observe" in cmd:
                                matched_drop = "observe"
                        elif self.path == "/table/v1":
                            act = parsed.get("action", {})
                            if isinstance(act, dict):
                                if "admit_effect" in act.get("queue", {}):
                                    matched_drop = "admit_effect"
                                elif "settle" in act.get("transaction", {}):
                                    matched_drop = "completion_settle"

                    with proxy_lock:
                        should_drop = matched_drop is not None and matched_drop in drop_once
                        if should_drop:
                            drop_once.remove(matched_drop)
                            dropped_counts[matched_drop] = dropped_counts.get(matched_drop, 0) + 1

                    if should_drop:
                        self.close_connection = True
                        return

                    self.send_response(resp.status)
                    self.send_header("Content-Type", resp.getheader("Content-Type", "application/json"))
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass
                except BaseException as exc:
                    proxy_failures.append(repr(exc))
                    raise

        proxy_server = CleanThreadingHTTPServer(("127.0.0.1", 0), TransitProxyHandler)
        proxy_url = f"http://127.0.0.1:{proxy_server.server_port}"
        proxy_thread = threading.Thread(target=proxy_server.serve_forever)
        proxy_thread.start()

        def helper(*args):
            res = subprocess.run(
                [str(helper_bin), *args],
                capture_output=True,
                text=True,
                timeout=180,
            )
            assert res.returncode == 0, f"helper {args} failed:\nstdout={res.stdout}\nstderr={res.stderr}"
            return json.loads(res.stdout.strip().splitlines()[-1])

        def run_worker(which_actor="main", scope_target="/orders/ok", fault="none", mode="drain", expect_ok=True):
            state = json.loads(state_json.read_text())
            w_cfg = make_worker_config(
                url=proxy_url,
                state=state,
                which_actor=which_actor,
                activation_dir=activation_dir,
                ca_file=tls_cert,
                peer_port=peer_port,
                credential_file=credential_file,
                scope_target=scope_target,
                fault=fault,
                mode=mode,
            )
            cfg_file = root / f"worker-{which_actor}-{fault}.json"
            cfg_file.write_text(json.dumps(w_cfg))
            res = subprocess.run(
                [str(worker_bin), str(cfg_file)],
                capture_output=True,
                text=True,
                timeout=180,
            )
            if not expect_ok:
                assert res.returncode != 0, res
                return res
            assert res.returncode == 0, f"worker ({which_actor}, {fault}) failed:\nstdout={res.stdout}\nstderr={res.stderr}"
            for line in res.stderr.splitlines():
                if line.strip().startswith("{"):
                    rec = json.loads(line)
                    assert rec["service_name"] == "transit-station-http-worker"
                assert SECRET_VALUE.decode() not in line
                assert COOKIE_SECRET.decode() not in line
            return json.loads(res.stdout.strip())

        # Phase 1: Bootstrap native authority on transit server with courier=false.
        native_url = start_server(with_table=False)
        helper(
            "bootstrap-authority",
            native_url,
            str(root_seed),
            str(registrar_seed),
            str(w1_seed),
            str(w2_seed),
            str(table_json),
            str(boot_json),
        )
        stop_server(kill=False)

        # Phase 2: Restart transit server with external.table_file attached and courier=false.
        native_url = start_server(with_table=True)
        provisioning.set()
        try:
            helper("provision-objects", proxy_url, str(boot_json), str(state_json))
        finally:
            provisioning.clear()
        assert recovered_receipt.is_set(), "Provisioning did not recover the original command receipt"

        # ------------------------------------------------------------------
        # Journey 0: Pre-commit caller SIGKILL at .staged rolls back >4 writes, >256B & outbox!
        # ------------------------------------------------------------------
        staged_marker = root / "rollback-staged.json"
        active_child = subprocess.Popen(
            [
                str(helper_bin), "commit-order", proxy_url, str(state_json),
                "rollback", "900", "/orders/ok", "1", str(tls_cert), "localhost",
                str(peer_port), str(staged_marker),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        deadline = time.monotonic() + 120.0
        while not staged_marker.exists():
            assert active_child.poll() is None, active_child.stderr.read().decode()
            assert time.monotonic() < deadline, "Caller did not reach .staged interrupt"
            time.sleep(0.025)
        active_child.kill()
        assert active_child.wait(timeout=15) == -signal.SIGKILL
        active_child = None

        helper("own", proxy_url, str(state_json), "rollback", "102")
        helper("verify-rollback", proxy_url, str(state_json), "900")
        assert peer_counts == {}, peer_counts

        # ------------------------------------------------------------------
        # Journey 1: Recoverable TLS HTTP 200 journey across faults, worker key/generation
        # rotation, transit server SIGKILL replacement, public Replay, hold release & retirement.
        # ------------------------------------------------------------------
        order_1 = helper(
            "commit-order", proxy_url, str(state_json),
            "main", "1001", "/orders/ok", "1", str(tls_cert), "localhost", str(peer_port),
        )
        assert order_1["committed"] is True

        # 1a. Persist StoredPending before admit_effect, then rotate worker principal & generation!
        paused_pending = run_worker("main", fault="stop_after_pending")
        assert paused_pending["paused"] is True and paused_pending["effect"] is None
        snap = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap["has_pending"] is True and snap["admitted_effect"] is None and not snap["acknowledged"]
        assert peer_counts == {}

        rotated = helper("own", proxy_url, str(state_json), "main", "102")
        assert rotated["principal"] == 102 and rotated["generation"] == 2

        # 1b. Drop first admit_effect reply; verify replacement worker recovers same native effect ID
        # and does not ACK outbox before Model.admitted is durable!
        with proxy_lock:
            drop_once.add("admit_effect")
        failed_admit = run_worker("main", fault="stop_after_admit_no_ack", expect_ok=False)
        assert failed_admit.returncode != 0
        assert dropped_counts.get("admit_effect") == 1, (dropped_counts, failed_admit.stdout, failed_admit.stderr)

        paused_no_ack = run_worker("main", fault="stop_after_admit_no_ack")
        assert paused_no_ack["paused"] is True and paused_no_ack["effect"] is not None
        effect_1 = paused_no_ack["effect"]
        snap = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap["admitted_effect"] == effect_1 and snap["effect_id"] == effect_1
        assert snap["acknowledged"] is False and snap["effect_phase"] == "pending"

        paused_admitted = run_worker("main", fault="stop_after_admit")
        assert paused_admitted["effect"] == effect_1
        snap = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap["acknowledged"] is True and snap["effect_phase"] == "pending"
        assert peer_counts == {}

        # 1c. Replace transit server (SIGKILL + restart) with courier=false after admission before dispatch!
        stop_server(kill=True)
        start_server(with_table=True)
        assert_courier_disabled()
        snap_after_srv = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap_after_srv["admitted_effect"] == effect_1 and snap_after_srv["effect_phase"] == "pending"

        # 1d. Authorize dispatch, execute TLS request with WriteGate & secret interpolation, seal response!
        paused_sealed = run_worker("main", fault="stop_after_response_seal")
        assert paused_sealed["paused"] is True and paused_sealed["status"] == 200, (
            paused_sealed,
            peer_counts,
            peer_errors,
            helper("inspect-capture", proxy_url, str(state_json), "main", "1001"),
        )
        assert peer_counts == {"/orders/ok": 1}
        snap = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap["has_response_seal"] is True and snap["effect_phase"] == "authorized" and not snap["completed"]

        # 1e. Drop first observe reply, recover observe, pause before correlated .reply transaction,
        # then drop first completion transaction settle reply and recover idempotently!
        with proxy_lock:
            drop_once.add("observe")
        failed_obs = run_worker("main", fault="stop_after_observe", expect_ok=False)
        assert failed_obs.returncode != 0
        assert dropped_counts.get("observe") == 1, (dropped_counts, failed_obs.stdout, failed_obs.stderr)

        paused_obs = run_worker("main", fault="stop_after_observe")
        assert paused_obs["paused"] is True and paused_obs["effect"] == effect_1
        snap = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap["effect_phase"] == "observed" and snap["outcome"] is None and not snap["completed"]

        paused_out = run_worker("main", fault="stop_after_outcome_before_reply")
        assert paused_out["paused"] is True
        snap = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap["outcome"] == "observed" and not snap["completed"]

        with proxy_lock:
            drop_once.add("completion_settle")
        failed_reply = run_worker("main", fault="none", expect_ok=False)
        assert failed_reply.returncode != 0
        assert dropped_counts.get("completion_settle") == 1, (dropped_counts, failed_reply.stdout, failed_reply.stderr)

        # The atomic completion transaction committed Model.completed=true, unlinked the active
        # capture, and enqueued the .reply before its HTTP response was dropped; recovery drains
        # any unfinished cleanup and performs zero duplicate .reply or HTTP send!
        recovered_after_drop = run_worker("main", fault="none")
        assert recovered_after_drop["outcome"] in ("observed", "idle")
        assert peer_counts == {"/orders/ok": 1}, "Recovery must not duplicate HTTP request"
        snap_done = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap_done["completed"] is True and snap_done["outcome"] == "observed"

        # Re-running worker must be a pure no-op (zero duplicate .reply, zero second send).
        idle_after = run_worker("main", fault="none")
        assert idle_after["outcome"] == "idle" and idle_after["settled"] == 0
        assert peer_counts == {"/orders/ok": 1}

        # 1f. Caller consumes correlated STE1 .reply, then replays capture with secret deleted!
        consumed_1 = helper("consume-reply", proxy_url, str(state_json), "1001", "observed")
        assert consumed_1["correlation"] == order_1["correlation"]
        assert consumed_1["effect"] == effect_1 and consumed_1["status"] == 200

        credential_file.unlink()
        expected_sha = hashlib.sha256(ok_response_body).hexdigest()
        replayed_1 = helper(
            "replay-and-retire", proxy_url, str(state_json),
            "1001", expected_sha, str(len(ok_response_body)),
        )
        assert replayed_1["replayed"] is True and replayed_1["retired"] is True
        assert peer_counts == {"/orders/ok": 1}, "Replay must never contact the HTTP peer"
        credential_file.write_bytes(SECRET_VALUE)
        credential_file.chmod(0o600)

        # ------------------------------------------------------------------
        # Journey 2: Worker SIGKILL after peer receipt before capture seal -> closed_unknown
        # across worker key/generation rotation, with ZERO duplicate send!
        # ------------------------------------------------------------------
        order_2 = helper(
            "commit-order", proxy_url, str(state_json),
            "main", "1002", "/orders/hang", "1", str(tls_cert), "localhost", str(peer_port),
        )
        state_now = json.loads(state_json.read_text())
        hang_cfg = make_worker_config(
            url=proxy_url,
            state=state_now,
            which_actor="main",
            activation_dir=activation_dir,
            ca_file=tls_cert,
            peer_port=peer_port,
            credential_file=credential_file,
            scope_target="/orders/hang",
            fault="none",
        )
        hang_cfg_path = root / "worker-hang.json"
        hang_cfg_path.write_text(json.dumps(hang_cfg))
        active_child = subprocess.Popen(
            [str(worker_bin), str(hang_cfg_path)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        assert hang_received.wait(timeout=120), (
            f"HTTPS peer did not receive /orders/hang; rc={active_child.poll()}, "
            f"stderr={active_child.stderr.read().decode() if active_child.poll() is not None else 'running'}"
        )
        assert peer_counts["/orders/hang"] == 1
        active_child.kill()
        assert active_child.wait(timeout=15) == -signal.SIGKILL
        active_child = None
        release_hang.set()

        # Rotate worker ownership back to principal 101 (generation 3) and recover!
        rotated_back = helper("own", proxy_url, str(state_json), "main", "101")
        assert rotated_back["principal"] == 101 and rotated_back["generation"] == 3
        settled_2 = run_worker("main", scope_target="/orders/hang", fault="none")
        assert settled_2["outcome"] == "closed_unknown" and settled_2["settled"] == 1
        assert peer_counts["/orders/hang"] == 1, "Unknown outcome recovery must NEVER resend!"

        snap_2 = helper("inspect-capture", proxy_url, str(state_json), "main", "1002")
        assert snap_2["effect_phase"] == "closed_unknown" and snap_2["outcome"] == "closed_unknown"
        assert snap_2["completed"] is True and snap_2["failure"] is not None
        assert SECRET_VALUE.decode() not in snap_2["failure"]

        consumed_2 = helper("consume-reply", proxy_url, str(state_json), "1002", "closed_unknown")
        assert consumed_2["correlation"] == order_2["correlation"]
        assert consumed_2["disposition"] == "closed_unknown"

        # ------------------------------------------------------------------
        # Journey 3: Pre-admission policy & credential rejection -> not_dispatched
        # ------------------------------------------------------------------
        order_3 = helper(
            "commit-order", proxy_url, str(state_json),
            "main", "1003", "/orders/forbidden", "1", str(tls_cert), "localhost", str(peer_port),
        )
        settled_3 = run_worker("main", scope_target="/orders/ok", fault="none")
        assert settled_3["outcome"] == "not_dispatched" and settled_3["effect"] is None
        assert peer_counts.get("/orders/forbidden", 0) == 0
        consumed_3 = helper("consume-reply", proxy_url, str(state_json), "1003", "not_dispatched")
        assert consumed_3["correlation"] == order_3["correlation"]
        assert consumed_3["diagnostic"] == "HttpRequestNotGranted"

        order_4 = helper(
            "commit-order", proxy_url, str(state_json),
            "main", "1004", "/orders/ok", "99", str(tls_cert), "localhost", str(peer_port),
        )
        settled_4 = run_worker("main", scope_target="/orders/ok", fault="none")
        assert settled_4["outcome"] == "not_dispatched" and settled_4["effect"] is None
        assert peer_counts["/orders/ok"] == 1
        snap_4 = helper("inspect-capture", proxy_url, str(state_json), "main", "1004")
        assert snap_4["admitted_effect"] is None and snap_4["completed"] is True
        assert SECRET_VALUE.decode() not in (snap_4["failure"] or "")
        consumed_4 = helper("consume-reply", proxy_url, str(state_json), "1004", "not_dispatched")
        assert consumed_4["correlation"] == order_4["correlation"]
        assert consumed_4["diagnostic"] == "HttpCredentialNotGranted"

        # ------------------------------------------------------------------
        # Journey 4: Unattempted caller termination -> cancel_effect (.cancelled)
        # ------------------------------------------------------------------
        helper(
            "commit-order", proxy_url, str(state_json),
            "cancel", "2001", "/orders/ok", "1", str(tls_cert), "localhost", str(peer_port),
        )
        paused_can = run_worker("cancel", scope_target="/orders/ok", fault="stop_after_admit")
        assert paused_can["paused"] is True and paused_can["effect"] is not None
        helper("terminate", proxy_url, str(state_json), "cancel")
        settled_can = run_worker("cancel", scope_target="/orders/ok", fault="none")
        assert settled_can["outcome"] == "cancelled" and settled_can["settled"] == 1
        assert peer_counts["/orders/ok"] == 1, "Cancelled effect must never dispatch"
        snap_can = helper("inspect-capture", proxy_url, str(state_json), "cancel", "2001")
        assert snap_can["effect_phase"] == "cancelled" and snap_can["outcome"] == "cancelled" and snap_can["completed"] is True

        assert not peer_errors, peer_errors
        assert not proxy_failures, proxy_failures
        assert_courier_disabled()
        stop_server(kill=False)

        print(
            json.dumps(
                {
                    "profile": "transactional_http_v1",
                    "source": provenance(ROOT),
                    "binaries": [identity(cli_src), identity(worker_bin), identity(helper_bin)],
                    "courier_disabled": True,
                    "provisioning_retries": setup_retries,
                    "provisioning_receipt_recovered": recovered_receipt.is_set(),
                    "peer_counts": peer_counts,
                    "dropped_replies_recovered": dropped_counts,
                    "journeys": ["rollback", "observed", "closed_unknown", "not_dispatched", "cancelled"],
                    "passed": True,
                }
            )
        )
        shutil.rmtree(root)
    finally:
        if active_child is not None and active_child.poll() is None:
            active_child.kill()
            active_child.wait(timeout=10)
        release_hang.set()
        if proxy_server is not None:
            proxy_server.shutdown()
            proxy_server.server_close()
        if proxy_thread is not None:
            proxy_thread.join(timeout=15)
        if peer_server is not None:
            peer_server.shutdown()
            peer_server.server_close()
        if peer_thread is not None:
            peer_thread.join(timeout=15)
        if server_proc is not None:
            owned = children(server_proc.pid)
            if server_proc.poll() is None:
                server_proc.kill()
            server_proc.wait(timeout=15)
            joined(owned)
            server_proc.stdout.close()
        for f in server_logs:
            f.close()
        if not os.environ.get("KEEP_TRANSIT_PROOF"):
            shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    main()
