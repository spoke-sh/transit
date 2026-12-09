"""Qualify an installed transactional gRPC journey across all four shapes and retry followups with native courier disabled."""
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

import grpc
from google.protobuf import descriptor_pb2, descriptor_pool, message_factory

from harness.processes import children, joined
from harness.services import free_port
from runner.capture import identity, provenance
from runner.paths import ROOT

SECRET_VALUE = b"fixture-transactional-grpc-secret-v1"
COOKIE_SECRET = b"fixture-peer-grpc-cookie-secret"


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
    descriptor_digest,
    scope_method="/test.Peer/Unary",
    scope_shape="unary",
    with_retry=False,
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
        "profile": "transactional_grpc_v1",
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
        "lease_ms": 100 if fault in ("stop_after_pending", "stop_after_admit_no_ack") else 60000,
        "endpoint_revision": 1,
        "endpoint": {
            "host": "localhost",
            "address": "127.0.0.1",
            "port": peer_port,
            "tls": True,
            "ca_file": str(ca_file),
            "timeout_ms": 240000,
            "limits": {
                "message_bytes": 16384,
                "request_bytes": 65536,
                "response_bytes": 262144,
                "request_messages": 64,
                "response_messages": 64,
                "metadata_bytes": 8192,
            },
        },
        "response_metadata": ["x-repeat", "x-binary-bin"],
        "credentials": [
            {
                "binding": "peer",
                "version": 1,
                "metadata": "authorization",
                "file": str(credential_file),
            }
        ],
        "retry_policy": {"id": 1, "revision": 1, "key_metadata": "idempotency-key"} if with_retry else None,
        "scope": {
            "method": scope_method,
            "shape": scope_shape,
            "descriptor_digest": descriptor_digest,
            "metadata": ["authorization", "idempotency-key", "x-repeat", "x-binary-bin"],
        },
        "mode": mode,
        "poll_interval_ms": 25,
        "max_steps": 32,
        "request_timeout_ms": 30000,
        "fault": fault,
    }


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: grpc_transactional.py <transit-cli> <grpc-worker> <proof-helper>")
    cli_src, worker_bin, helper_bin = (Path(arg).resolve() for arg in sys.argv[1:4])

    descriptor_bytes = (ROOT / "tests/fixtures/grpc/peer.pb").read_bytes()
    descriptor_digest = list(hashlib.sha256(descriptor_bytes).digest())
    descriptors = descriptor_pool.DescriptorPool()
    for file_proto in descriptor_pb2.FileDescriptorSet.FromString(descriptor_bytes).file:
        descriptors.Add(file_proto)
    Payload = message_factory.GetMessageClass(descriptors.FindMessageTypeByName("test.Payload"))
    payload = Payload(text="café 🌐", blob=bytes(range(256)), sequence=2**64 - 1).SerializeToString(
        deterministic=True
    )

    root = Path(tempfile.mkdtemp(prefix="transit-grpc-tx-proof-", dir="/var/tmp"))
    server_proc = None
    server_logs = []
    peer_server = None
    peer_pool = None
    proxy_server = None
    proxy_thread = None
    active_child = None
    release_hang = threading.Event()

    try:
        cli_bin = root / "transit"
        shutil.copy2(cli_src, cli_bin)
        activation_dir = root / "worker-activations"
        activation_dir.mkdir(mode=0o700)

        payload_file = root / "payload.pb"
        payload_file.write_bytes(payload)

        root_seed = root / "operator-root.seed"
        root_seed.write_text("11" * 32)
        root_seed.chmod(0o600)
        registrar_seed = root / "table-registrar.seed"
        registrar_seed.write_text("22" * 32)
        registrar_seed.chmod(0o600)
        w1_seed = root / "worker-101.seed"
        w2_seed = root / "worker-102.seed"
        credential_file = root / "grpc-bearer.secret"
        credential_file.write_bytes(b"Bearer " + SECRET_VALUE)
        credential_file.chmod(0o600)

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
        peer_errors = []

        def check_invocation(context, shape_label):
            fields = list(context.invocation_metadata())
            assert ("authorization", "Bearer " + SECRET_VALUE.decode()) in fields, fields
            assert [(k, v) for k, v in fields if k == "x-repeat"] == [
                ("x-repeat", "first"),
                ("x-repeat", "second"),
            ], fields
            assert ("x-binary-bin", b"\x00\xff") in fields, fields
            idem = next(v for k, v in fields if k == "idempotency-key")
            with peer_lock:
                count = peer_counts.get(idem, 0) + 1
                peer_counts[idem] = count
            context.send_initial_metadata(
                (
                    ("x-repeat", "one"),
                    ("x-repeat", "two"),
                    ("set-cookie", COOKIE_SECRET.decode()),
                )
            )
            context.set_trailing_metadata((("x-binary-bin", b"\x00\xff"),))
            return idem, count

        def unary_rpc(request, context):
            try:
                idem, count = check_invocation(context, "unary")
                assert request == payload
                if idem == "rpc-hang-2001" and count == 1:
                    hang_received.set()
                    release_hang.wait(timeout=120)
            except BaseException as exc:
                peer_errors.append(repr(exc))
                raise
            if idem == "rpc-deny-1005":
                context.abort(grpc.StatusCode.PERMISSION_DENIED, "policy denied")
            return payload

        def server_rpc(request, context):
            try:
                check_invocation(context, "server_streaming")
                assert request == payload
                yield b""
                yield payload
                yield payload
            except BaseException as exc:
                peer_errors.append(repr(exc))
                raise

        def client_rpc(requests, context):
            try:
                check_invocation(context, "client_streaming")
                items = list(requests)
                assert items == [payload, payload, payload]
                return payload
            except BaseException as exc:
                peer_errors.append(repr(exc))
                raise

        def bidi_rpc(requests, context):
            try:
                check_invocation(context, "bidi")
                items = list(requests)
                assert items == [b"", payload]
                for item in items:
                    yield item
            except BaseException as exc:
                peer_errors.append(repr(exc))
                raise

        peer_pool = ThreadPoolExecutor(max_workers=4)
        peer_server = grpc.server(peer_pool, options=(("grpc.so_reuseport", 0),))
        peer_server.add_generic_rpc_handlers(
            (
                grpc.method_handlers_generic_handler(
                    "test.Peer",
                    {
                        "Unary": grpc.unary_unary_rpc_method_handler(unary_rpc),
                        "Server": grpc.unary_stream_rpc_method_handler(server_rpc),
                        "Client": grpc.stream_unary_rpc_method_handler(client_rpc),
                        "Bidi": grpc.stream_stream_rpc_method_handler(bidi_rpc),
                    },
                ),
            )
        )
        peer_port = peer_server.add_secure_port(
            "127.0.0.1:0",
            grpc.ssl_server_credentials(((tls_key.read_bytes(), tls_cert.read_bytes()),)),
        )
        peer_server.start()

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
        native_url = None

        def write_server_config(with_table: bool):
            cfg = {
                "version": 1,
                "installation": str(installation_dir),
                "realm": 74,
                "ports": {"node": node_port, "gateway": gateway_port},
                "sql": {"native": {"local": False}},
                "applications": None,
                "external": {
                    "listen": "127.0.0.1",
                    "root_seed_file": str(root_seed),
                    "request_timeout_ms": 30000,
                    "maintenance": {"interval_ms": 250},
                    "courier": False,
                    "table_file": str(table_json) if with_table else None,
                },
            }
            config_path.write_text(json.dumps(cfg))

        def assert_courier_disabled():
            assert not (installation_dir / "courier.seed").exists()
            assert not (installation_dir / "courier.json").exists()
            assert server_proc is not None and server_proc.poll() is None
            for pid in children(server_proc.pid):
                cmdline = Path(f"/proc/{pid}/cmdline").read_bytes() if Path(f"/proc/{pid}/cmdline").exists() else b""
                assert b"courier.json" not in cmdline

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

        proxy_lock = threading.Lock()
        drop_once = set()
        dropped_counts = {}
        proxy_failures = []

        class TransitProxyHandler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_):
                pass

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length) if length else b""
                try:
                    assert SECRET_VALUE not in body
                    assert COOKIE_SECRET not in body
                    assert base64.b64encode(SECRET_VALUE) not in body
                    assert base64.b64encode(b"Bearer " + SECRET_VALUE) not in body
                    assert base64.b64encode(COOKIE_SECRET) not in body

                    headers = {"Content-Type": "application/json"}
                    for h_name in ("x-transit-control", "x-transit-wait"):
                        if h_name in self.headers:
                            headers[h_name] = self.headers[h_name]

                    conn = HTTPConnection("127.0.0.1", node_port, timeout=30)
                    try:
                        conn.request("POST", self.path, body, headers)
                        resp = conn.getresponse()
                        data = resp.read()
                    finally:
                        conn.close()

                    assert SECRET_VALUE not in data
                    assert COOKIE_SECRET not in data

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

        def run_worker(
            which_actor="main",
            scope_method="/test.Peer/Unary",
            scope_shape="unary",
            with_retry=False,
            fault="none",
            mode="drain",
            expect_ok=True,
            target_url=None,
        ):
            state = json.loads(state_json.read_text())
            w_cfg = make_worker_config(
                url=target_url or native_url,
                state=state,
                which_actor=which_actor,
                activation_dir=activation_dir,
                ca_file=tls_cert,
                peer_port=peer_port,
                credential_file=credential_file,
                descriptor_digest=descriptor_digest,
                scope_method=scope_method,
                scope_shape=scope_shape,
                with_retry=with_retry,
                fault=fault,
                mode=mode,
            )
            cfg_file = root / f"worker-{which_actor}-{fault}.json"
            cfg_file.write_text(json.dumps(w_cfg))
            res = subprocess.run(
                [str(worker_bin), str(cfg_file)],
                capture_output=True,
                text=True,
                timeout=360,
            )
            if not expect_ok:
                assert res.returncode != 0, res
                return res
            assert res.returncode == 0, f"worker ({which_actor}, {fault}) failed:\nstdout={res.stdout}\nstderr={res.stderr}"
            for line in res.stderr.splitlines():
                if line.strip().startswith("{"):
                    rec = json.loads(line)
                    assert rec["service_name"] == "transit-station-grpc-worker"
                assert SECRET_VALUE.decode() not in line
                assert COOKIE_SECRET.decode() not in line
            return json.loads(res.stdout.strip())

        def reprovision_installation(label: str):
            nonlocal installation_dir, config_path, table_json, boot_json, state_json, activation_dir, native_url
            stop_server(kill=False)
            sub = root / f"inst-{label}"
            sub.mkdir(mode=0o700)
            installation_dir = sub / "installation"
            config_path = sub / "transit.yaml"
            table_json = sub / "table.json"
            boot_json = sub / "bootstrap.json"
            state_json = sub / "fixture-state.json"
            activation_dir = sub / "worker-activations"
            activation_dir.mkdir(mode=0o700)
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
            native_url = start_server(with_table=True)
            helper("provision-objects", native_url, str(boot_json), str(state_json))

        # Reprovision fresh disk installations across independent schedule groups
        # (matching station/transactional.py) so completed fault-schedule journals
        # do not accumulate across unrelated schedules.
        reprovision_installation("fault-lifecycle")

        # ------------------------------------------------------------------
        # Journey 0: Pre-commit caller SIGKILL at .staged rolls back >4 writes, >256B & outbox!
        # ------------------------------------------------------------------
        staged_marker = root / "rollback-staged.json"
        active_child = subprocess.Popen(
            [
                str(helper_bin), "commit-call", native_url, str(state_json),
                "rollback", "900", "/test.Peer/Unary", "unary", "single",
                str(payload_file), "rpc-rollback-900", "1", "none",
                str(tls_cert), "localhost", str(peer_port), str(staged_marker),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        deadline = time.monotonic() + 120.0
        while not staged_marker.exists():
            assert active_child.poll() is None, active_child.stderr.read().decode()
            assert time.monotonic() < deadline
            time.sleep(0.025)
        active_child.kill()
        assert active_child.wait(timeout=15) == -signal.SIGKILL
        active_child = None

        helper("own", native_url, str(state_json), "rollback", "102")
        helper("verify-rollback", native_url, str(state_json), "900")
        assert peer_counts == {}, peer_counts

        # ------------------------------------------------------------------
        # Journey 1a: Full fault-injected Unary journey through secret-auditing proxy
        # across worker rotation, dropped replies, server SIGKILL replacement, Replay & Retirement!
        # ------------------------------------------------------------------
        call_1 = helper(
            "commit-call", proxy_url, str(state_json),
            "main", "1001", "/test.Peer/Unary", "unary", "single",
            str(payload_file), "rpc-1001", "1", "none",
            str(tls_cert), "localhost", str(peer_port),
        )
        assert call_1["committed"] is True

        paused_pending = run_worker("main", fault="stop_after_pending", target_url=proxy_url)
        assert paused_pending["paused"] is True and paused_pending["effect"] is None
        assert peer_counts == {}

        rotated = helper("own", proxy_url, str(state_json), "main", "102")
        assert rotated["principal"] == 102 and rotated["generation"] == 2

        with proxy_lock:
            drop_once.add("admit_effect")
        failed_admit = run_worker("main", fault="stop_after_admit_no_ack", expect_ok=False, target_url=proxy_url)
        assert failed_admit.returncode != 0
        assert dropped_counts.get("admit_effect") == 1

        paused_no_ack = run_worker("main", fault="stop_after_admit_no_ack", target_url=proxy_url)
        effect_1 = paused_no_ack["effect"]
        assert effect_1 is not None
        snap = helper("inspect-capture", proxy_url, str(state_json), "main", "1001")
        assert snap["admitted_effect"] == effect_1 and not snap["acknowledged"]

        paused_admitted = run_worker("main", fault="stop_after_admit", target_url=proxy_url)
        assert paused_admitted["effect"] == effect_1
        assert peer_counts == {}

        # Replace transit server (SIGKILL + restart) with courier=false before dispatch!
        stop_server(kill=True)
        native_url = start_server(with_table=True)
        assert_courier_disabled()

        paused_sealed = run_worker("main", fault="stop_after_response_seal", target_url=proxy_url)
        assert paused_sealed["paused"] is True and paused_sealed["status"] == 0, paused_sealed
        assert peer_counts == {"rpc-1001": 1}

        with proxy_lock:
            drop_once.add("observe")
        failed_obs = run_worker("main", fault="stop_after_observe", expect_ok=False, target_url=proxy_url)
        assert failed_obs.returncode != 0
        assert dropped_counts.get("observe") == 1

        paused_obs = run_worker("main", fault="stop_after_observe", target_url=proxy_url)
        assert paused_obs["paused"] is True and paused_obs["effect"] == effect_1

        paused_out = run_worker("main", fault="stop_after_outcome_before_reply", target_url=proxy_url)
        assert paused_out["paused"] is True

        with proxy_lock:
            drop_once.add("completion_settle")
        failed_reply = run_worker("main", fault="none", expect_ok=False, target_url=proxy_url)
        assert failed_reply.returncode != 0
        assert dropped_counts.get("completion_settle") == 1

        recovered_after_drop = run_worker("main", fault="none", target_url=proxy_url)
        assert recovered_after_drop["outcome"] in ("observed", "idle")
        assert peer_counts == {"rpc-1001": 1}

        idle_after = run_worker("main", fault="none", target_url=proxy_url)
        assert idle_after["outcome"] == "idle" and idle_after["settled"] == 0

        consumed_1 = helper("consume-reply", proxy_url, str(state_json), "1001", "observed")
        assert consumed_1["correlation"] == call_1["correlation"]
        assert consumed_1["effect"] == effect_1 and consumed_1["status"] == 0
        assert consumed_1["sent_messages"] == 1 and consumed_1["received_messages"] == 1

        credential_file.unlink()
        replayed_1 = helper(
            "replay-and-retire", proxy_url, str(state_json),
            "1001", "0", "1", hashlib.sha256(payload).hexdigest(),
        )
        assert replayed_1["replayed"] is True and replayed_1["retired"] is True
        assert peer_counts == {"rpc-1001": 1}
        credential_file.write_bytes(b"Bearer " + SECRET_VALUE)
        credential_file.chmod(0o600)

        # ------------------------------------------------------------------
        # Journey 1b: Server streaming, Client streaming, Bidi streaming (with
        # 0-byte empty protobuf messages), and non-OK gRPC status 7 (PERMISSION_DENIED)!
        # ------------------------------------------------------------------
        reprovision_installation("shapes-status")
        shape_cases = [
            ("1002", "/test.Peer/Server", "server_streaming", "single", "rpc-1002", 0, 3, b"" + payload + payload),
            ("1003", "/test.Peer/Client", "client_streaming", "triple", "rpc-1003", 0, 1, payload),
            ("1004", "/test.Peer/Bidi", "bidi", "empty_and_payload", "rpc-1004", 0, 2, b"" + payload),
            ("1005", "/test.Peer/Unary", "unary", "single", "rpc-deny-1005", 7, 0, b""),
        ]
        for oid, method, shape, mspec, idem, exp_status, exp_recv, exp_concat in shape_cases:
            helper(
                "commit-call", native_url, str(state_json),
                "main", oid, method, shape, mspec,
                str(payload_file), idem, "1", "none",
                str(tls_cert), "localhost", str(peer_port),
            )
            settled_shape = run_worker("main", scope_method=method, scope_shape=shape, fault="none")
            assert settled_shape["outcome"] == "observed" and settled_shape["status"] == exp_status
            assert peer_counts[idem] == 1
            consumed_shape = helper("consume-reply", native_url, str(state_json), oid, "observed")
            assert consumed_shape["status"] == exp_status and consumed_shape["received_messages"] == exp_recv
            replayed_shape = helper(
                "replay-only", native_url, str(state_json),
                oid, str(exp_status), str(exp_recv), hashlib.sha256(exp_concat).hexdigest(),
            )
            assert replayed_shape["replayed"] is True

        # ------------------------------------------------------------------
        # Journey 2: Mid-flight SIGKILL -> closed_unknown (zero resend) + explicit
        # idempotent .retry followup pinning root via .descendant hold!
        # ------------------------------------------------------------------
        reprovision_installation("unknown-retry-reject-cancel")
        call_2001 = helper(
            "commit-call", native_url, str(state_json),
            "main", "2001", "/test.Peer/Unary", "unary", "single",
            str(payload_file), "rpc-hang-2001", "1", "retry",
            str(tls_cert), "localhost", str(peer_port),
        )
        state_now = json.loads(state_json.read_text())
        hang_cfg = make_worker_config(
            url=native_url,
            state=state_now,
            which_actor="main",
            activation_dir=activation_dir,
            ca_file=tls_cert,
            peer_port=peer_port,
            credential_file=credential_file,
            descriptor_digest=descriptor_digest,
            scope_method="/test.Peer/Unary",
            scope_shape="unary",
            with_retry=True,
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
            f"gRPC peer did not receive rpc-hang-2001; rc={active_child.poll()}, "
            f"stderr={active_child.stderr.read().decode() if active_child.poll() is not None else 'running'}"
        )
        assert peer_counts["rpc-hang-2001"] == 1
        active_child.kill()
        assert active_child.wait(timeout=15) == -signal.SIGKILL
        active_child = None
        release_hang.set()

        rotated_back = helper("own", native_url, str(state_json), "main", "101")
        assert rotated_back["principal"] == 101 and rotated_back["generation"] == 2
        settled_2001 = run_worker("main", scope_method="/test.Peer/Unary", with_retry=True, fault="none")
        assert settled_2001["outcome"] == "closed_unknown" and settled_2001["settled"] == 1
        assert peer_counts["rpc-hang-2001"] == 1, "Unknown outcome recovery must NEVER resend!"

        consumed_2001 = helper("consume-reply", native_url, str(state_json), "2001", "closed_unknown")
        assert consumed_2001["correlation"] == call_2001["correlation"]

        # Negative followup checks: .reconcile and changed payload are refused!
        helper(
            "check-followup-refusals", native_url, str(state_json),
            "2001", str(payload_file), "rpc-hang-2001",
            str(tls_cert), "localhost", str(peer_port),
        )

        # Commit explicit idempotent .retry followup 2002; proves 2001's Retirement
        # refuses with ExchangeDependency even after 2001's .caller hold is released!
        retry_2002 = helper(
            "commit-retry-followup", native_url, str(state_json),
            "2001", "2002", str(payload_file), "rpc-hang-2001",
            str(tls_cert), "localhost", str(peer_port),
        )
        assert retry_2002["root_retirement_blocked_by_descendant"] is True

        settled_2002 = run_worker("main", scope_method="/test.Peer/Unary", with_retry=True, fault="none")
        assert settled_2002["outcome"] == "observed" and settled_2002["status"] == 0
        assert peer_counts["rpc-hang-2001"] == 2

        # Now that 2002 settled and released its .descendant hold on 2001, 2001 retires cleanly!
        retired_root = helper("retire-only", native_url, str(state_json), "2001")
        assert retired_root["retired"] is True

        consumed_2002 = helper("consume-reply", native_url, str(state_json), "2002", "observed")
        assert consumed_2002["correlation"] == retry_2002["correlation"] and consumed_2002["status"] == 0
        replayed_2002 = helper(
            "replay-and-retire", native_url, str(state_json),
            "2002", "0", "1", hashlib.sha256(payload).hexdigest(),
        )
        assert replayed_2002["replayed"] is True and replayed_2002["retired"] is True

        # ------------------------------------------------------------------
        # Journey 3: Pre-admission policy & credential rejection -> not_dispatched
        # ------------------------------------------------------------------
        call_3001 = helper(
            "commit-call", native_url, str(state_json),
            "main", "3001", "/test.Peer/Forbidden", "unary", "single",
            str(payload_file), "rpc-forbidden-3001", "1", "none",
            str(tls_cert), "localhost", str(peer_port),
        )
        settled_3001 = run_worker("main", scope_method="/test.Peer/Unary", fault="none")
        assert settled_3001["outcome"] == "not_dispatched" and settled_3001["effect"] is None
        assert peer_counts.get("rpc-forbidden-3001", 0) == 0
        consumed_3001 = helper("consume-reply", native_url, str(state_json), "3001", "not_dispatched")
        assert consumed_3001["correlation"] == call_3001["correlation"]
        assert consumed_3001["diagnostic"] == "GrpcRequestNotGranted"

        call_3002 = helper(
            "commit-call", native_url, str(state_json),
            "main", "3002", "/test.Peer/Unary", "unary", "single",
            str(payload_file), "rpc-ungranted-3002", "99", "none",
            str(tls_cert), "localhost", str(peer_port),
        )
        settled_3002 = run_worker("main", scope_method="/test.Peer/Unary", fault="none")
        assert settled_3002["outcome"] == "not_dispatched" and settled_3002["effect"] is None
        assert peer_counts.get("rpc-ungranted-3002", 0) == 0
        consumed_3002 = helper("consume-reply", native_url, str(state_json), "3002", "not_dispatched")
        assert consumed_3002["correlation"] == call_3002["correlation"]
        assert consumed_3002["diagnostic"] == "GrpcCredentialNotGranted"

        # ------------------------------------------------------------------
        # Journey 4: Unattempted caller termination -> cancel_effect (.cancelled)
        # ------------------------------------------------------------------
        helper(
            "commit-call", native_url, str(state_json),
            "cancel", "4001", "/test.Peer/Unary", "unary", "single",
            str(payload_file), "rpc-cancel-4001", "1", "none",
            str(tls_cert), "localhost", str(peer_port),
        )
        paused_can = run_worker("cancel", scope_method="/test.Peer/Unary", fault="stop_after_admit")
        assert paused_can["paused"] is True and paused_can["effect"] is not None
        helper("terminate", native_url, str(state_json), "cancel")
        settled_can = run_worker("cancel", scope_method="/test.Peer/Unary", fault="none")
        assert settled_can["outcome"] == "cancelled" and settled_can["settled"] == 1
        assert peer_counts.get("rpc-cancel-4001", 0) == 0
        snap_can = helper("inspect-capture", native_url, str(state_json), "cancel", "4001")
        assert snap_can["effect_phase"] == "cancelled" and snap_can["outcome"] == "cancelled" and snap_can["completed"] is True

        assert not peer_errors, peer_errors
        assert not proxy_failures, proxy_failures
        assert_courier_disabled()
        stop_server(kill=False)

        print(
            json.dumps(
                {
                    "profile": "transactional_grpc_v1",
                    "source": provenance(ROOT),
                    "binaries": [identity(cli_src), identity(worker_bin), identity(helper_bin)],
                    "courier_disabled": True,
                    "peer_counts": peer_counts,
                    "dropped_replies_recovered": dropped_counts,
                    "shapes": ["unary", "server_streaming", "client_streaming", "bidi"],
                    "journeys": [
                        "rollback",
                        "observed",
                        "non_ok_status",
                        "closed_unknown",
                        "explicit_retry_followup",
                        "not_dispatched",
                        "cancelled",
                    ],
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
            peer_server.stop(grace=None).wait(timeout=10)
        if peer_pool is not None:
            peer_pool.shutdown(wait=True)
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
