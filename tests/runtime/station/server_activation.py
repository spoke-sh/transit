"""Qualify server-hosted HTTP, gRPC, Flight, Query and Station activation, QueueWait, slot exhaustion and control reserve."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

import grpc
import pyarrow as pa
import pyarrow.flight as flight

from harness.processes import children, joined
from harness.services import free_port
from runner.paths import ROOT

HTTP_SECRET = b"fixture-server-activation-http-secret-v1"
GRPC_SECRET = b"Bearer fixture-server-activation-grpc-secret-v1"
FLIGHT_SECRET = b"Bearer fixture-server-activation-flight-secret-v1"
ALL_SECRETS = (HTTP_SECRET, GRPC_SECRET, FLIGHT_SECRET)


class CleanThreadingHTTPSServer(ThreadingHTTPServer):
    daemon_threads = False


def proc_cpu_ticks(pids):
    total = 0
    for pid in pids:
        stat_path = Path(f"/proc/{pid}/stat")
        if not stat_path.exists():
            continue
        try:
            raw = stat_path.read_text()
        except OSError:
            continue
        rparen = raw.rfind(")")
        if rparen < 0:
            continue
        fields = raw[rparen + 2 :].split()
        if len(fields) >= 13:
            # utime is field 14 (index 11 after comm/state), stime is field 15 (index 12)
            total += int(fields[11]) + int(fields[12])
    return total


def find_service_child(server_pid, service_name):
    needle = f"/station/{service_name}/config.json".encode()
    for pid in children(server_pid):
        cmdline_path = Path(f"/proc/{pid}/cmdline")
        if not cmdline_path.exists():
            continue
        try:
            if needle in cmdline_path.read_bytes():
                return pid
        except OSError:
            continue
    return None


def parse_node_requests(raw_lines):
    by_route = Counter()
    by_op = Counter()
    for line in raw_lines.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            doc = json.loads(line)
        except ValueError:
            continue
        ev = doc.get("event") if isinstance(doc.get("event"), dict) else doc
        if ev.get("name") not in ("transit.http.request", "transit.client.request"):
            continue
        route = ev.get("route", "unknown")
        op = ev.get("operation", "none")
        by_route[route] += 1
        by_op[f"{route}:{op}"] += 1
    return by_route, by_op


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: server_activation.py <transit-cli> <server-activation-helper>")
    cli_src, helper_bin = (Path(arg).resolve() for arg in sys.argv[1:3])

    root = Path(tempfile.mkdtemp(prefix="transit-server-activation-", dir="/var/tmp"))
    server_proc = None
    server_logs = []
    https_server = None
    https_thread = None
    grpc_server = None
    grpc_pool = None
    flight_peer = None
    rpc_proxy_sock = None
    rpc_proxy_stop = threading.Event()
    rpc_proxy_thread = None

    try:
        cli_bin = root / "transit"
        shutil.copy2(cli_src, cli_bin)

        seeds_dir = root / "seeds"
        seeds_dir.mkdir(mode=0o700)
        act_dir = root / "activations"
        act_dir.mkdir(mode=0o700)

        root_seed = seeds_dir / "root.seed"
        root_seed.write_text("11" * 32)
        root_seed.chmod(0o600)
        registrar_seed = seeds_dir / "registrar.seed"
        registrar_seed.write_text("22" * 32)
        registrar_seed.chmod(0o600)

        http_secret_file = seeds_dir / "http.secret"
        http_secret_file.write_bytes(HTTP_SECRET)
        http_secret_file.chmod(0o600)
        grpc_secret_file = seeds_dir / "grpc.secret"
        grpc_secret_file.write_bytes(GRPC_SECRET)
        grpc_secret_file.chmod(0o600)
        flight_secret_file = seeds_dir / "flight.secret"
        flight_secret_file.write_bytes(FLIGHT_SECRET)
        flight_secret_file.chmod(0o600)

        tls_key = root / "peer.key"
        tls_cert = root / "peer.pem"
        subprocess.run(
            [
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(tls_key), "-out", str(tls_cert), "-days", "1",
                "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
            ],
            check=True,
            capture_output=True,
        )

        proto_dir = ROOT / "packages/zig/transit-flight/proto"
        flight_pb = root / "flight.pb"
        subprocess.run(
            [
                "protoc", "-I", str(proto_dir), "--include_imports",
                f"--descriptor_set_out={flight_pb}",
                str(proto_dir / "Flight.proto"),
            ],
            check=True,
        )

        # 1. Start TLS HTTPS/1.1 peer with optional request gating
        http_lock = threading.Lock()
        http_counts = Counter()
        http_state = {
            "gated_prefix": None,
            "in_flight": 0,
            "max_in_flight": 0,
        }
        gate_entered = threading.Event()
        gate_release = threading.Event()

        class HttpsPeerHandler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_):
                pass

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length) if length else b""
                auth = self.headers.get("Authorization", "")
                if auth.encode() != b"Bearer " + HTTP_SECRET:
                    self.send_response(401)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                with http_lock:
                    http_counts[self.path] += 1
                    gated = http_state["gated_prefix"] is not None and self.path.startswith(http_state["gated_prefix"])
                    if gated:
                        http_state["in_flight"] += 1
                        if http_state["in_flight"] > http_state["max_in_flight"]:
                            http_state["max_in_flight"] = http_state["in_flight"]
                        gate_entered.set()
                if gated:
                    try:
                        gate_release.wait(timeout=60.0)
                    finally:
                        with http_lock:
                            http_state["in_flight"] -= 1
                reply = b"http-ack:" + body
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("X-Request-Id", self.path)
                self.send_header("Set-Cookie", "unallowlisted-secret=redacted")
                self.send_header("Content-Length", str(len(reply)))
                self.end_headers()
                try:
                    self.wfile.write(reply)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        https_server = CleanThreadingHTTPSServer(("127.0.0.1", 0), HttpsPeerHandler)
        ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ssl_ctx.load_cert_chain(certfile=str(tls_cert), keyfile=str(tls_key))
        https_server.socket = ssl_ctx.wrap_socket(https_server.socket, server_side=True)
        https_port = https_server.server_port
        https_thread = threading.Thread(target=https_server.serve_forever, daemon=True)
        https_thread.start()

        # 2. Start TLS HTTP/2 gRPC unary peer
        grpc_calls = []

        def unary_rpc(request_bytes, context):
            meta = dict(context.invocation_metadata())
            if meta.get("authorization") != GRPC_SECRET.decode():
                context.abort(grpc.StatusCode.UNAUTHENTICATED, "missing rpc secret")
            grpc_calls.append(request_bytes)
            context.send_initial_metadata((("x-peer-reply", "ok"), ("set-cookie", "omitted-grpc-cookie")))
            return request_bytes

        grpc_pool = ThreadPoolExecutor(max_workers=4)
        grpc_server = grpc.server(grpc_pool, options=(("grpc.so_reuseport", 0),))
        grpc_server.add_generic_rpc_handlers(
            (
                grpc.method_handlers_generic_handler(
                    "test.Peer",
                    {"Unary": grpc.unary_unary_rpc_method_handler(unary_rpc)},
                ),
            )
        )
        grpc_port = grpc_server.add_secure_port(
            "127.0.0.1:0",
            grpc.ssl_server_credentials(((tls_key.read_bytes(), tls_cert.read_bytes()),)),
        )
        grpc_server.start()

        # 3. Start TLS PyArrow FlightServerBase peer
        flight_calls = []

        class FlightAuth(flight.ServerMiddlewareFactory):
            def start_call(self, info, headers):
                if headers.get("authorization") != [FLIGHT_SECRET.decode()]:
                    raise flight.FlightUnauthenticatedError("flight secret required")

        class FlightPeer(flight.FlightServerBase):
            def do_get(self, context, ticket):
                assert ticket.ticket == b"server-activation-int64"
                flight_calls.append(ticket.ticket)
                schema = pa.schema([pa.field("id", pa.int64(), False), pa.field("value", pa.int64())])
                table = pa.Table.from_pylist(
                    [dict(id=i, value=None if i % 5 == 0 else 9007199254740993 + i) for i in range(6)],
                    schema=schema,
                )
                return flight.GeneratorStream(schema, iter(table.to_batches(max_chunksize=6)))

        flight_peer = FlightPeer(
            "grpc+tls://127.0.0.1:0",
            tls_certificates=[(tls_cert.read_bytes(), tls_key.read_bytes())],
            middleware={"auth": FlightAuth()},
        )
        flight_port = flight_peer.port

        # Transparent raw-TCP TLS forwarder so the single server-hosted `grpc-worker`
        # exercises both unary `grpcio` RPCs and PyArrow Flight `DoGet` streams.
        rpc_target = {"port": grpc_port}
        rpc_proxy_sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        rpc_proxy_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        rpc_proxy_sock.bind(("127.0.0.1", 0))
        rpc_proxy_sock.listen(16)
        rpc_port = rpc_proxy_sock.getsockname()[1]

        def pipe_tcp(src, dst):
            try:
                while True:
                    chunk = src.recv(16384)
                    if not chunk:
                        break
                    dst.sendall(chunk)
            except OSError:
                pass
            finally:
                try:
                    dst.shutdown(socket.SHUT_WR)
                except OSError:
                    pass

        def handle_rpc_conn(client_sock, target_port):
            upstream = None
            try:
                upstream = socket.create_connection(("127.0.0.1", target_port), timeout=10)
                t1 = threading.Thread(target=pipe_tcp, args=(client_sock, upstream), daemon=True)
                t2 = threading.Thread(target=pipe_tcp, args=(upstream, client_sock), daemon=True)
                t1.start()
                t2.start()
                t1.join()
                t2.join()
            except OSError:
                pass
            finally:
                try:
                    client_sock.close()
                except OSError:
                    pass
                if upstream is not None:
                    try:
                        upstream.close()
                    except OSError:
                        pass

        def accept_rpc_proxy():
            while not rpc_proxy_stop.is_set():
                try:
                    conn, _ = rpc_proxy_sock.accept()
                except OSError:
                    break
                threading.Thread(target=handle_rpc_conn, args=(conn, rpc_target["port"]), daemon=True).start()

        rpc_proxy_thread = threading.Thread(target=accept_rpc_proxy, daemon=True)
        rpc_proxy_thread.start()

        reserved = {19104, 19105, 19106, 19107, 19108, 19109, https_port, grpc_port, flight_port, rpc_port}
        ports = []
        while len(ports) < 4:
            candidate = free_port()
            if candidate not in reserved:
                reserved.add(candidate)
                ports.append(candidate)
        node_port, gateway_port, sat_node_port, sat_gateway_port = ports

        def invoke_helper(*args):
            proc = subprocess.run(
                [str(helper_bin), *(str(a) for a in args)],
                capture_output=True,
                text=True,
                timeout=1800,
            )
            if proc.returncode != 0:
                extra = ""
                for st_file in sorted(root.glob("installation-*/station/*/status.json")):
                    try:
                        extra += f"\n{st_file.parent.name}/status.json: {st_file.read_text()}"
                    except OSError:
                        pass
                if server_logs:
                    full_text = server_logs[-1][0].read_text(errors="replace")
                    transport_lines = [
                        ln for ln in full_text.splitlines()
                        if "transport.completed" in ln or "worker.retry" in ln or "server.retry" in ln or "service.exited" in ln
                    ]
                    if transport_lines:
                        extra += "\ntransport/retry_events:\n" + "\n".join(transport_lines[-20:])
                    extra += f"\nserver_stderr_tail:\n{full_text[-4000:]}"
                raise AssertionError(f"helper {args[0]} failed ({proc.returncode}):\nstdout={proc.stdout}\nstderr={proc.stderr[-3000:]}{extra}")
            for secret in ALL_SECRETS:
                assert secret.decode() not in proc.stdout and secret.decode() not in proc.stderr
            return json.loads(proc.stdout.strip().splitlines()[-1])

        # =====================================================================
        # SESSION A: 5-service `transit server` (`external.courier: false`)
        # =====================================================================
        inst_a = root / "installation-a"
        cfg_a = root / "transit-a.json"
        table_a = root / "table-a.json"
        boot_a = root / "boot-a.json"
        manifest_a = root / "station-services-a.json"
        state_a = root / "state-a.json"

        def write_cfg_a(*, with_table: bool, with_station: bool):
            doc = {
                "version": 1,
                "installation": str(inst_a),
                "realm": 78,
                "logging": {"format": "json", "level": "debug"},
                "ports": {"node": node_port, "gateway": gateway_port},
                "sql": {"native": {"local": False}},
                "applications": None,
                "storage": {"maintenance": {"collection_every_records": 16384}},
                "station": {"file": str(manifest_a) if with_station else None, "max_services": 16},
                "external": {
                    "listen": "127.0.0.1",
                    "root_seed_file": str(root_seed),
                    "request_timeout_ms": 30000,
                    "maintenance": {"interval_ms": 1000},
                    "courier": False,
                    "table_file": str(table_a) if with_table else None,
                },
            }
            cfg_a.write_text(json.dumps(doc))

        def assert_courier_absent(inst_dir, proc):
            assert not (inst_dir / "courier.seed").exists()
            assert not (inst_dir / "courier.json").exists()
            assert proc is not None and proc.poll() is None
            for cpid in children(proc.pid):
                cmd_path = Path(f"/proc/{cpid}/cmdline")
                cmdline = cmd_path.read_bytes() if cmd_path.exists() else b""
                assert b"courier.json" not in cmdline

        def start_server(cfg_path, inst_dir, port):
            nonlocal server_proc
            assert server_proc is None
            log_path = root / f"server-{len(server_logs)}.stderr"
            log_f = log_path.open("wb")
            server_logs.append((log_path, log_f))
            server_proc = subprocess.Popen(
                [str(cli_bin), "server", "--no-ui", "--config", str(cfg_path)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=log_f,
                cwd=root,
                env={"PATH": "/unavailable", "LANG": "C"},
            )
            line = server_proc.stdout.readline().decode()
            assert line, log_path.read_text(errors="replace")[-4000:]
            ready = json.loads(line)
            assert ready["ready"] is True and ready["profile"] == "external_workers_v1", ready
            assert_courier_absent(inst_dir, server_proc)
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            with opener.open(f"http://127.0.0.1:{port}/health", timeout=10) as resp:
                assert resp.status == 200
            return ready["native_url"], log_path

        def stop_server(*, expect_zero=True):
            nonlocal server_proc
            if server_proc is None:
                return
            owned = children(server_proc.pid)
            if server_proc.poll() is None:
                server_proc.terminate()
            rc = server_proc.wait(timeout=15)
            if expect_zero:
                assert rc == 0, f"expected clean SIGTERM exit 0, got {rc}"
            joined(owned, timeout=10)
            if server_proc.stdout:
                server_proc.stdout.close()
            server_proc = None

        # Step A.1: Bootstrap authority + provision catalog + write 5-service `station.file`
        write_cfg_a(with_table=False, with_station=False)
        url_a, _ = start_server(cfg_a, inst_a, node_port)
        invoke_helper("bootstrap-authority", url_a, root_seed, registrar_seed, seeds_dir, table_a, boot_a)
        stop_server()

        write_cfg_a(with_table=True, with_station=False)
        url_a, _ = start_server(cfg_a, inst_a, node_port)
        prov = invoke_helper(
            "provision-catalog",
            url_a,
            boot_a,
            tls_cert,
            http_secret_file,
            grpc_secret_file,
            flight_secret_file,
            flight_pb,
            https_port,
            rpc_port,
            flight_port,
            act_dir,
            manifest_a,
            state_a,
        )
        assert prov["services"] == 5
        # Exercise per-Queue `QueueWait` concurrent enqueue wakeup, delayed `visible_ms` wakeup,
        # `limits.waiters = 2` waiter-slot exhaustion (`ControlCapacity`), and abrupt TCP client
        # disconnect waiter-slot reclamation while all 4 global node `.wait` lanes are available.
        qwait_res = invoke_helper("exercise-queue-waits", url_a, state_a)
        assert qwait_res["queue_waits_ok"] is True

        raw_body = qwait_res["disconnect_wait_body"].encode()
        sock = socket.create_connection(("127.0.0.1", node_port), timeout=5)
        req_head = (
            f"POST /table/v1 HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{node_port}\r\n"
            f"Content-Type: application/json\r\n"
            f"x-transit-wait: 0/1000\r\n"
            f"Content-Length: {len(raw_body)}\r\n\r\n"
        ).encode()
        sock.sendall(req_head + raw_body)
        time.sleep(0.12)
        # Abruptly abort TCP connection with RST while parked inside `LocalLogWaits`!
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        sock.close()
        time.sleep(0.08)
        disc_res = invoke_helper("verify-disconnect", url_a, state_a, qwait_res["disconnect_claim_op"])
        assert disc_res["disconnect_reclaim_ok"] is True

        manifest_doc = json.loads(manifest_a.read_text())
        stop_server()

        # Verify an invalid worker manifest fails closed before freezing `station_manifest`!
        bad_doc = json.loads(manifest_a.read_text())
        bad_doc["services"][2]["worker"]["http"]["max_active_slots"] = 99
        manifest_a.write_text(json.dumps(bad_doc))
        write_cfg_a(with_table=True, with_station=True)
        bad_log = (root / "server-bad-manifest.stderr").open("wb")
        server_logs.append((root / "server-bad-manifest.stderr", bad_log))
        bad_proc = subprocess.Popen(
            [str(cli_bin), "server", "--no-ui", "--config", str(cfg_a)],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=bad_log,
            cwd=root,
            env={"PATH": "/unavailable", "LANG": "C"},
        )
        assert bad_proc.wait(timeout=30) != 0
        if bad_proc.stdout:
            bad_proc.stdout.close()
        rec_after_bad = json.loads((inst_a / "installation.json").read_text())
        assert rec_after_bad.get("station_manifest") is None
        manifest_a.write_text(json.dumps(manifest_doc))

        # Step A.2: Start full 5-service `transit server` (`external.courier = false`)
        write_cfg_a(with_table=True, with_station=True)
        url_a, active_log = start_server(cfg_a, inst_a, node_port)
        service_names = ("observer", "lifecycle", "http-worker", "grpc-worker", "query-worker")
        initial_boots = {}
        for sname in service_names:
            assert find_service_child(server_proc.pid, sname) is not None, f"missing child for {sname}"
            ready_deadline = time.monotonic() + 3.0
            st = None
            while time.monotonic() < ready_deadline:
                st = json.loads((inst_a / "station" / sname / "status.json").read_text())
                if st["ready"] is True:
                    break
                time.sleep(0.05)
            assert st is not None and st["ready"] is True, (sname, st)
            initial_boots[sname] = st["boot"]
        assert len({tuple(b) for b in initial_boots.values()}) == 1

        # Step A.3: 3.0-second Quiescent Idle Requests, WAL Frontier & CPU Scorecard
        # Wait 1.5s so all QueueWait workers reach their 1,000 ms steady-state renewal ceiling.
        time.sleep(1.5)
        tracked_pids = [server_proc.pid, *children(server_proc.pid)]
        assert len(tracked_pids) == 7, tracked_pids  # transit + transit-node + 5 StationRole services
        frontier_0 = invoke_helper("observe-idle-frontier", url_a, state_a)
        passes_0 = {
            sname: json.loads((inst_a / "station" / sname / "status.json").read_text())["completed_passes"]
            for sname in service_names
        }
        clk_tck = os.sysconf("SC_CLK_TCK")
        log_offset_0 = active_log.stat().st_size
        cpu_ticks_0 = proc_cpu_ticks(tracked_pids)
        idle_t0 = time.monotonic()
        time.sleep(3.0)
        idle_window_s = time.monotonic() - idle_t0
        cpu_ticks_1 = proc_cpu_ticks(tracked_pids)
        with active_log.open("rb") as f:
            f.seek(log_offset_0)
            idle_log_slice = f.read().decode(errors="replace")
        passes_1 = {
            sname: json.loads((inst_a / "station" / sname / "status.json").read_text())["completed_passes"]
            for sname in service_names
        }
        frontier_1 = invoke_helper("observe-idle-frontier", url_a, state_a)

        # Zero native `/v1/command` WAL writes AND zero direct data-plane KV/Queue WAL mutations across all 8 processes!
        assert frontier_1 == frontier_0, (frontier_0, frontier_1)
        idle_pass_deltas = {sname: passes_1[sname] - passes_0[sname] for sname in service_names}
        # Every QueueWait / 1 Hz service completes <= 8 passes in 3.0s (vs ~120 passes if busy-polling at 25 ms)!
        for sname, delta in idle_pass_deltas.items():
            assert passes_1[sname] >= 1 and 0 <= delta <= 8, (sname, delta, passes_1, idle_pass_deltas)
        assert sum(idle_pass_deltas.values()) >= 4, idle_pass_deltas

        idle_by_route, idle_by_op = parse_node_requests(idle_log_slice)
        idle_cpu_ms = ((cpu_ticks_1 - cpu_ticks_0) * 1000.0) / clk_tck
        assert idle_by_route["/v1/command"] == 0, f"expected 0 /v1/command writes while idle, got {idle_by_op}"
        assert idle_by_op["/v1/query:outputs"] == 0 and idle_by_op["/v1/query:delivery"] == 0, idle_by_op
        assert idle_by_route["/table/v1"] > 0 and idle_by_route["/v1/query"] > 0, idle_by_route

        # Step A.4: First-work wakeup & completion latency across HTTP, gRPC, Flight, and Query
        time.sleep(1.05)
        http_first = invoke_helper("first-work-http", url_a, state_a, tls_cert, https_port, "/first/http")
        assert http_first["http_ok"] is True and http_first["wake_ms"] < 950 and http_first["complete_ms"] < 300000, http_first
        assert http_counts["/first/http"] == 1

        rpc_target["port"] = grpc_port
        time.sleep(1.05)
        grpc_first = invoke_helper("first-work-grpc", url_a, state_a, tls_cert, rpc_port)
        assert grpc_first["grpc_ok"] is True and grpc_first["wake_ms"] < 950 and grpc_first["complete_ms"] < 300000, grpc_first
        assert len(grpc_calls) == 1

        rpc_target["port"] = flight_port
        time.sleep(1.05)
        flight_first = invoke_helper("first-work-flight", url_a, state_a, flight_pb, tls_cert, rpc_port)
        assert flight_first["flight_ok"] is True and flight_first["rows"] == 6 and flight_first["wake_ms"] < 950 and flight_first["complete_ms"] < 300000, flight_first
        assert len(flight_calls) == 1

        time.sleep(1.05)
        query_first = invoke_helper("first-work-query", url_a, state_a)
        assert query_first["query_ok"] is True and query_first["table_rows"] == 21 and query_first["kv_rows"] == 6
        assert query_first["wake_ms"] < 950 and query_first["complete_ms"] < 300000, query_first

        # Step A.6: Active-slot exhaustion (`max_active_slots = 2`) + `SIGKILL` replacement without replay dispatch
        gate_entered.clear()
        gate_release.clear()
        with http_lock:
            http_state["gated_prefix"] = "/gated/"
            http_state["in_flight"] = 0
            http_state["max_in_flight"] = 0

        invoke_helper("enqueue-http-batch", url_a, state_a, tls_cert, https_port, 4, "gated", "normal")
        assert gate_entered.wait(timeout=180.0), "http-worker did not enter gated HTTPS peer"
        time.sleep(0.25)

        sat_check = invoke_helper("inspect-http-saturation", url_a, state_a)
        # With `max_active_slots = 2`, at most 2 captures are active in `"HTAC"` while items 2..3 remain unleased!
        assert sat_check["htac_active"] == 2, sat_check
        with http_lock:
            assert http_state["max_in_flight"] <= 2, http_state
            assert sum(v for k, v in http_counts.items() if k.startswith("/gated/")) == 1, http_counts

        # SIGKILL `http-worker` while `/gated/0` is mid-flight: `transit server` must automatically
        # stop/join siblings and replace the group in-place with a fresh `boot` nonce!
        http_child_pid = find_service_child(server_proc.pid, "http-worker")
        assert http_child_pid is not None
        sibling_pids = [pid for pid in children(server_proc.pid) if pid != http_child_pid]
        os.kill(http_child_pid, signal.SIGKILL)
        with http_lock:
            http_state["gated_prefix"] = None
        gate_release.set()

        joined(sibling_pids, timeout=30)
        ready_line_2 = server_proc.stdout.readline().decode()
        assert ready_line_2, active_log.read_text(errors="replace")[-4000:]
        ready_2 = json.loads(ready_line_2)
        assert ready_2["ready"] is True and ready_2["profile"] == "external_workers_v1", ready_2
        assert_courier_absent(inst_a, server_proc)

        restarted_boot = json.loads((inst_a / "station/http-worker/status.json").read_text())["boot"]
        assert restarted_boot != initial_boots["http-worker"]
        batch_1 = invoke_helper("verify-http-batch", url_a, state_a, 1)
        assert batch_1["observed"] == 3 and batch_1["closed_unknown"] == 1 and batch_1["remaining_htac"] == 0, batch_1
        for idx in range(4):
            assert http_counts[f"/gated/{idx}"] == 1, (idx, http_counts)

        # Step A.7: Multi-page (`9 > 8` single-page `KV.scan` bound) `"HTAC"` recovery discovery with `max_active_slots = 2`
        # Prepare all 9 request captures while `http-worker` remains live and fresh, then pause `http-worker`
        # via SIGSTOP immediately before emitting the 3 actor turns + 9 `"HTAC"` records, and SIGKILL `http-worker`
        # so `transit server` automatically replaces the group and pages across 8 + 1 `"HTAC"` entries!
        http_child_pid_2 = find_service_child(server_proc.pid, "http-worker")
        assert http_child_pid_2 is not None
        invoke_helper("enqueue-http-batch", url_a, state_a, tls_cert, https_port, 9, "paged", "prelink", http_child_pid_2)
        pre_scan = invoke_helper("inspect-http-saturation", url_a, state_a)
        assert pre_scan["htac_active"] == 9 and pre_scan["scan_pages"] == 2, pre_scan

        sibling_pids_2 = [pid for pid in children(server_proc.pid) if pid != http_child_pid_2]
        os.kill(http_child_pid_2, signal.SIGKILL)
        joined(sibling_pids_2, timeout=30)
        ready_line_3 = server_proc.stdout.readline().decode()
        assert ready_line_3, active_log.read_text(errors="replace")[-4000:]
        ready_3 = json.loads(ready_line_3)
        assert ready_3["ready"] is True and ready_3["profile"] == "external_workers_v1", ready_3
        assert_courier_absent(inst_a, server_proc)

        restarted_boot_2 = json.loads((inst_a / "station/http-worker/status.json").read_text())["boot"]
        assert restarted_boot_2 != restarted_boot
        batch_2 = invoke_helper("verify-http-batch", url_a, state_a, 0)
        assert batch_2["observed"] == 9 and batch_2["closed_unknown"] == 0 and batch_2["remaining_htac"] == 0, batch_2
        for idx in range(9):
            assert http_counts[f"/paged/{idx}"] == 1, (idx, http_counts)

        # Step A.8: Joined `SIGTERM` shutdown while all 5 services are parked in `QueueWait` + clean restart
        time.sleep(1.1)
        stop_server(expect_zero=True)
        url_a, _ = start_server(cfg_a, inst_a, node_port)
        post_restart_http = invoke_helper("first-work-http", url_a, state_a, tls_cert, https_port, "/post-restart/http")
        assert post_restart_http["http_ok"] is True and http_counts["/post-restart/http"] == 1

        # Step A.9: Idle credential rotation withdrawal (`query-worker` principal 205 rotated while idle)
        time.sleep(0.5)
        owned_before_rot = children(server_proc.pid)
        invoke_helper("rotate-query-credential", url_a, boot_a, "rotate")
        assert server_proc.wait(timeout=45) != 0
        joined(owned_before_rot, timeout=20)
        if server_proc.stdout:
            server_proc.stdout.close()
        server_proc = None

        # =====================================================================
        # SESSION B: Independent control/recovery reserve under data saturation
        # =====================================================================
        inst_b = root / "installation-b"
        cfg_b = root / "transit-b.json"
        table_b = root / "table-b.json"
        sat_state = root / "sat-state.json"

        def write_cfg_b(*, with_table: bool, constrained: bool):
            doc = {
                "version": 1,
                "installation": str(inst_b),
                "realm": 78,
                "ports": {"node": sat_node_port, "gateway": sat_gateway_port},
                "sql": {"native": {"local": False}},
                "applications": None,
                "external": {
                    "listen": "127.0.0.1",
                    "root_seed_file": str(root_seed),
                    "request_timeout_ms": 30000,
                    "maintenance": {"interval_ms": 1000},
                    "courier": False,
                    "table_file": str(table_b) if with_table else None,
                },
            }
            if constrained:
                doc["storage"] = {
                    "requests": {
                        "request_bytes": 1048576,
                        "data_bytes": 1048576,
                        "control_bytes": 67108864,
                    },
                    "admission": {
                        "data_bytes": 1048576,
                        "control_bytes": 134217728,
                    },
                }
            cfg_b.write_text(json.dumps(doc))

        write_cfg_b(with_table=False, constrained=False)
        url_b, _ = start_server(cfg_b, inst_b, sat_node_port)
        invoke_helper("prepare-saturation-recovery", url_b, root_seed, registrar_seed, table_b)
        stop_server()

        write_cfg_b(with_table=True, constrained=False)
        url_b, _ = start_server(cfg_b, inst_b, sat_node_port)
        invoke_helper("stage-saturation-items", url_b, root_seed, table_b, sat_state)
        stop_server()

        write_cfg_b(with_table=True, constrained=True)
        url_b, _ = start_server(cfg_b, inst_b, sat_node_port)
        sat_res = invoke_helper("prove-saturation-recovery", url_b, sat_state)
        assert sat_res["saturation_recovery_ok"] is True
        assert sat_res["data_refusals"] > 0 and sat_res["control_refusals"] == 0, sat_res
        stop_server()

        # Verify zero secret leakage across all server stderr logs
        for log_path, log_f in server_logs:
            log_f.flush()
            raw_bytes = log_path.read_bytes()
            for secret in ALL_SECRETS:
                assert secret not in raw_bytes, f"secret leaked into {log_path}"

        scorecard = {
            "services": 5,
            "idle_window_s": round(idle_window_s, 3),
            "idle_cpu_ms": round(idle_cpu_ms, 2),
            "idle_frontier_unchanged": frontier_1 == frontier_0,
            "idle_pass_deltas": idle_pass_deltas,
            "idle_supervisor_requests_by_route": dict(idle_by_route),
            "idle_supervisor_requests_by_operation": dict(idle_by_op),
            "first_work_ms": {
                "http": http_first["wake_ms"],
                "grpc": grpc_first["wake_ms"],
                "flight": flight_first["wake_ms"],
                "query": query_first["wake_ms"],
            },
            "first_work_complete_ms": {
                "http": http_first["complete_ms"],
                "grpc": grpc_first["complete_ms"],
                "flight": flight_first["complete_ms"],
                "query": query_first["complete_ms"],
            },
            "queue_waits": {
                "wake_ms": qwait_res["wake_ms"],
                "delayed_ms": qwait_res["delayed_ms"],
            },
            "saturation": sat_res,
        }
        print(f"Server activation scorecard: {json.dumps(scorecard, sort_keys=True)}", flush=True)
    finally:
        if server_proc is not None:
            owned = children(server_proc.pid)
            if server_proc.poll() is None:
                server_proc.kill()
                server_proc.wait(timeout=10)
            for cpid in owned:
                try:
                    os.kill(cpid, signal.SIGKILL)
                except OSError:
                    pass
            if server_proc.stdout:
                server_proc.stdout.close()
        for _, log_f in server_logs:
            try:
                log_f.close()
            except OSError:
                pass
        rpc_proxy_stop.set()
        if rpc_proxy_sock is not None:
            try:
                rpc_proxy_sock.close()
            except OSError:
                pass
        if rpc_proxy_thread is not None:
            rpc_proxy_thread.join(timeout=3)
        if flight_peer is not None:
            try:
                flight_peer.shutdown()
            except Exception:
                pass
        if grpc_server is not None:
            grpc_server.stop(grace=None).wait(timeout=5)
        if grpc_pool is not None:
            grpc_pool.shutdown(wait=False)
        if https_server is not None:
            https_server.shutdown()
            https_server.server_close()
        if https_thread is not None:
            https_thread.join(timeout=5)
        if not os.environ.get("TRANSIT_KEEP_TMP"):
            shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    main()
