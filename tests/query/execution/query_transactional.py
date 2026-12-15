"""Qualify retained Table, KV and relational query jobs across restarts and faults with courier disabled."""
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

from harness.processes import children, joined
from harness.services import free_port


class CleanThreadingHTTPServer(ThreadingHTTPServer):
    daemon_threads = False


def make_query_host_config(
    *,
    url: str,
    state: dict,
    activation_dir: Path,
    mode: str = "drain",
    fault: str = "none",
    generation_override: int | None = None,
    seed_override: Path | None = None,
) -> dict:
    boot = state["bootstrap"]
    cat = boot["catalog"]
    return {
        "url": url,
        "realm": 73,
        "principal": 102,
        "seed_file": str(seed_override) if seed_override is not None else boot["worker_seed_file"],
        "pid": state["worker_pid"],
        "generation": generation_override if generation_override is not None else state["worker_generation"],
        "activation_directory": str(activation_dir),
        "interval_ms": 20,
        "idle_max_interval_ms": 200,
        "request_timeout_ms": 15000,
        "tables": {
            "url": url,
            "scope": cat["scope"],
            "branch": cat["branch"],
            "audience": cat["audience"],
        },
        "role": {
            "transactional_query_v1": {
                "mode": mode,
                "storage": state["storage"],
                "work_queue": state["work_queue"],
                "account": state["account"],
                "lease_ms": 30000,
                "fault": fault,
            }
        },
    }


def reserve_ports(exclude: set[int], count: int = 2) -> list[int]:
    ports = []
    while len(ports) < count:
        candidate = free_port()
        if candidate not in exclude:
            exclude.add(candidate)
            ports.append(candidate)
    return ports


def run_session_a(cli_bin: Path, query_host_bin: Path, helper_bin: Path, base_dir: Path) -> None:
    root = base_dir / "session-a"
    root.mkdir(mode=0o700)
    activation_dir = root / "worker-activations"
    activation_dir.mkdir(mode=0o700)

    root_seed = root / "operator-root.seed"
    root_seed.write_text("11" * 32)
    root_seed.chmod(0o600)
    registrar_seed = root / "table-registrar.seed"
    registrar_seed.write_text("22" * 32)
    registrar_seed.chmod(0o600)
    owner_seed = root / "owner-100.seed"
    requester_seed = root / "requester-101.seed"
    worker_seed = root / "worker-102.seed"

    reserved = {19104, 19105, 19106, 19107, 19108, 19109}
    node_port, gateway_port = reserve_ports(reserved, 2)
    installation_dir = root / "installation"
    config_path = root / "transit.yaml"
    table_json = root / "table.json"
    boot_json = root / "bootstrap.json"
    state_json = root / "session-state.json"

    server_proc = None
    server_logs = []
    worker_proc = None
    worker_stderr_file = None

    def write_server_config(with_table: bool) -> None:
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

    def assert_courier_disabled() -> None:
        assert not (installation_dir / "courier.seed").exists(), "courier.seed must not exist"
        assert not (installation_dir / "courier.json").exists(), "courier.json must not exist"
        assert server_proc is not None and server_proc.poll() is None
        for pid in children(server_proc.pid):
            cmdline = Path(f"/proc/{pid}/cmdline").read_bytes() if Path(f"/proc/{pid}/cmdline").exists() else b""
            assert b"courier.json" not in cmdline, f"Unexpected courier process: {cmdline!r}"

    def start_server(with_table: bool) -> str:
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

    def stop_server() -> None:
        nonlocal server_proc
        if server_proc is None:
            return
        owned = children(server_proc.pid)
        if server_proc.poll() is None:
            server_proc.terminate()
        server_proc.wait(timeout=20)
        assert server_proc.returncode == 0, Path(server_logs[-1].name).read_text()
        joined(owned)
        server_proc.stdout.close()
        server_proc = None

    worker_stderr_path = root / "query-host-service.stderr"

    def helper(*args: str) -> dict:
        try:
            res = subprocess.run(
                [str(helper_bin), *args],
                capture_output=True,
                text=True,
                timeout=180,
            )
        except subprocess.TimeoutExpired as exc:
            w_err = worker_stderr_path.read_text() if worker_stderr_path.exists() else ""
            w_rc = worker_proc.poll() if worker_proc is not None else None
            raise AssertionError(
                f"helper {args} timed out:\nstdout={exc.stdout}\nstderr={exc.stderr}\n"
                f"worker_rc={w_rc}\nworker_stderr=\n{w_err}"
            ) from exc
        w_err = worker_stderr_path.read_text() if worker_stderr_path.exists() else ""
        w_rc = worker_proc.poll() if worker_proc is not None else None
        assert res.returncode == 0, (
            f"helper {args} failed:\nstdout={res.stdout}\nstderr={res.stderr}\n"
            f"worker_rc={w_rc}\nworker_stderr=\n{w_err}"
        )
        return json.loads(res.stdout.strip().splitlines()[-1])

    try:
        native_url = start_server(with_table=False)
        helper(
            "bootstrap-authority",
            native_url,
            str(root_seed),
            str(registrar_seed),
            str(owner_seed),
            str(requester_seed),
            str(worker_seed),
            str(table_json),
            str(boot_json),
        )
        stop_server()

        native_url = start_server(with_table=True)
        helper("provision-session", native_url, str(boot_json), str(state_json), "none")

        # Launch live background transit-query-host (`mode = service` with DirectQueue QueueWait wakeup).
        state = json.loads(state_json.read_text())
        service_cfg_path = root / "query-host-service.json"
        service_cfg_path.write_text(
            json.dumps(
                make_query_host_config(
                    url=native_url,
                    state=state,
                    activation_dir=activation_dir,
                    mode="service",
                )
            )
        )
        worker_stderr_path = root / "query-host-service.stderr"
        worker_stderr_file = worker_stderr_path.open("wb")
        worker_proc = subprocess.Popen(
            [str(query_host_bin), str(service_cfg_path)],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=worker_stderr_file,
            cwd=root,
            env={"PATH": "/unavailable", "LANG": "C", "LOG_FORMAT": "json"},
        )
        deadline = time.monotonic() + 30.0
        ready_seen = False
        while time.monotonic() < deadline:
            assert worker_proc.poll() is None, worker_stderr_path.read_text()
            if worker_stderr_path.exists():
                for raw_line in worker_stderr_path.read_text().splitlines():
                    if raw_line.strip().startswith("{"):
                        rec = json.loads(raw_line)
                        assert rec["service_name"] == "transit-query-host"
                        ev = rec.get("event", {})
                        if ev.get("name") == "service.ready" and ev.get("operation") == "transactional_query_v1":
                            ready_seen = True
                            break
            if ready_seen:
                break
            time.sleep(0.025)
        assert ready_seen, f"transit-query-host did not emit service.ready:\n{worker_stderr_path.read_text()}"

        s1 = helper("scenario-1", native_url, str(state_json))
        assert s1["scenario_1"] == "ok" and s1["chunks"] == 3 and s1["bundle_bytes"] > 4096
        s2 = helper("scenario-2", native_url, str(state_json))
        assert s2["scenario_2"] == "ok" and s2["rows_201"] == 20 and s2["segments_201"] == 3
        s3 = helper("scenario-3", native_url, str(state_json))
        assert s3["scenario_3"] == "ok" and s3["decoded_rows"] == 3 and s3["declared_rows"] == 10
        s4 = helper("scenario-4", native_url, str(state_json))
        assert s4["scenario_4"] == "ok" and s4["self_join_unique_pins"] == 1

        assert worker_proc.poll() is None, worker_stderr_path.read_text()
        assert_courier_disabled()
    finally:
        if worker_proc is not None:
            if worker_proc.poll() is None:
                worker_proc.terminate()
            worker_proc.wait(timeout=15)
        if worker_stderr_file is not None:
            worker_stderr_file.close()
        if server_proc is not None:
            owned = children(server_proc.pid)
            if server_proc.poll() is None:
                server_proc.terminate()
            server_proc.wait(timeout=20)
            joined(owned)
            server_proc.stdout.close()
        for f in server_logs:
            f.close()


def run_session_b(cli_bin: Path, query_host_bin: Path, helper_bin: Path, base_dir: Path) -> None:
    root = base_dir / "session-b"
    root.mkdir(mode=0o700)
    activation_dir = root / "worker-activations"
    activation_dir.mkdir(mode=0o700)
    stale_activation_dir = root / "stale-activations"
    stale_activation_dir.mkdir(mode=0o700)

    root_seed = root / "operator-root.seed"
    root_seed.write_text("11" * 32)
    root_seed.chmod(0o600)
    registrar_seed = root / "table-registrar.seed"
    registrar_seed.write_text("22" * 32)
    registrar_seed.chmod(0o600)
    owner_seed = root / "owner-100.seed"
    requester_seed = root / "requester-101.seed"
    worker_seed = root / "worker-102.seed"
    stale_worker_seed = root / "worker-102-stale.seed"

    reserved = {19104, 19105, 19106, 19107, 19108, 19109}
    node_port, gateway_port = reserve_ports(reserved, 2)
    installation_dir = root / "installation"
    config_path = root / "transit.yaml"
    table_json = root / "table.json"
    boot_json = root / "bootstrap.json"
    state_json = root / "session-state.json"

    server_proc = None
    server_logs = []
    proxy_server = None
    proxy_thread = None

    def write_server_config(with_table: bool) -> None:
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

    def assert_courier_disabled() -> None:
        assert not (installation_dir / "courier.seed").exists(), "courier.seed must not exist"
        assert not (installation_dir / "courier.json").exists(), "courier.json must not exist"
        assert server_proc is not None and server_proc.poll() is None
        for pid in children(server_proc.pid):
            cmdline = Path(f"/proc/{pid}/cmdline").read_bytes() if Path(f"/proc/{pid}/cmdline").exists() else b""
            assert b"courier.json" not in cmdline, f"Unexpected courier process: {cmdline!r}"

    def start_server(with_table: bool) -> str:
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

    def stop_server(kill: bool = False) -> None:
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
    drop_reply_once: set[str] = set()
    drop_request_once: set[str] = set()
    dropped_counts: dict[str, int] = {}
    proxy_failures: list[str] = []

    def classify_table_action(body: bytes, path: str) -> str | None:
        if path != "/table/v1" or not body:
            return None
        parsed = json.loads(body.decode())
        act = parsed.get("action", {})
        if not isinstance(act, dict):
            return None
        if "pin" in act:
            return "table_pin"
        if "release" in act:
            return "table_release"
        kv_act = act.get("kv")
        if isinstance(kv_act, dict):
            if "capture_pin" in kv_act:
                return "kv_capture_pin"
            if "release" in kv_act:
                return "kv_release"
        return None

    class TransitProxyHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            body = self.rfile.read(length) if length else b""
            try:
                tag = classify_table_action(body, self.path)
                with proxy_lock:
                    if tag is not None and tag in drop_request_once:
                        drop_request_once.remove(tag)
                        key = f"req:{tag}"
                        dropped_counts[key] = dropped_counts.get(key, 0) + 1
                        self.close_connection = True
                        return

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

                should_drop_reply = False
                if resp.status == 200 and tag is not None:
                    with proxy_lock:
                        if tag in drop_reply_once:
                            drop_reply_once.remove(tag)
                            key = f"reply:{tag}"
                            dropped_counts[key] = dropped_counts.get(key, 0) + 1
                            should_drop_reply = True

                if should_drop_reply:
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

    try:
        proxy_server = CleanThreadingHTTPServer(("127.0.0.1", 0), TransitProxyHandler)
        proxy_url = f"http://127.0.0.1:{proxy_server.server_port}"
        proxy_thread = threading.Thread(target=proxy_server.serve_forever)
        proxy_thread.start()

        def helper(*args: str) -> dict:
            res = subprocess.run(
                [str(helper_bin), *args],
                capture_output=True,
                text=True,
                timeout=180,
            )
            assert res.returncode == 0, f"helper {args} failed:\nstdout={res.stdout}\nstderr={res.stderr}"
            return json.loads(res.stdout.strip().splitlines()[-1])

        host_run_seq = 0

        def run_query_host(
            *,
            fault: str = "none",
            expect_ok: bool = True,
            bump_before: bool = False,
            act_dir: Path = activation_dir,
            generation_override: int | None = None,
            seed_override: Path | None = None,
        ) -> subprocess.CompletedProcess[str]:
            nonlocal host_run_seq
            if bump_before:
                helper("bump-worker-generation", proxy_url, str(state_json))
            state = json.loads(state_json.read_text())
            host_run_seq += 1
            cfg_file = root / f"query-host-{host_run_seq}-{fault}.json"
            cfg_file.write_text(
                json.dumps(
                    make_query_host_config(
                        url=proxy_url,
                        state=state,
                        activation_dir=act_dir,
                        mode="drain",
                        fault=fault,
                        generation_override=generation_override,
                        seed_override=seed_override,
                    )
                )
            )
            res = subprocess.run(
                [str(query_host_bin), str(cfg_file)],
                capture_output=True,
                text=True,
                timeout=180,
                env={"PATH": "/unavailable", "LANG": "C", "LOG_FORMAT": "json"},
            )
            if not expect_ok:
                assert res.returncode != 0, f"expected failure for ({fault}), got 0:\nstderr={res.stderr}"
                return res
            assert res.returncode == 0, f"query-host ({fault}) failed:\nstdout={res.stdout}\nstderr={res.stderr}"
            for line in res.stderr.splitlines():
                if line.strip().startswith("{"):
                    rec = json.loads(line)
                    assert rec["service_name"] == "transit-query-host"
            return res

        # Bootstrap Session B with unlimited payload_stream retention.
        native_url = start_server(with_table=False)
        helper(
            "bootstrap-authority",
            native_url,
            str(root_seed),
            str(registrar_seed),
            str(owner_seed),
            str(requester_seed),
            str(worker_seed),
            str(table_json),
            str(boot_json),
        )
        stop_server(kill=False)

        start_server(with_table=True)
        helper("provision-session", proxy_url, str(boot_json), str(state_json), "none")

        # ------------------------------------------------------------------
        # Scenario 5a: Table .pin & .release reply loss, FreshOwnershipRequired,
        # worker key/epoch + generation rotation, live Table mutation & server SIGKILL!
        # ------------------------------------------------------------------
        helper("s5-setup", proxy_url, str(state_json))
        run_query_host(fault="stop_after_pin_prepare")
        s5_prep = helper("s5-assert-pin-state", proxy_url, str(state_json), "501", "acquiring", "acquiring", "false")
        assert s5_prep["remote_pinned"] is False

        # Re-running OS worker with same (pid, generation) and same activation_dir must fail FreshOwnershipRequired!
        dup_act = run_query_host(fault="none", expect_ok=False, bump_before=False)
        assert "FreshOwnershipRequired" in dup_act.stderr, dup_act.stderr

        # Drop Table .pin reply!
        with proxy_lock:
            drop_reply_once.add("table_pin")
        run_query_host(fault="stop_after_pin_acquire", expect_ok=False, bump_before=True)
        assert dropped_counts.get("reply:table_pin") == 1, dropped_counts

        # Mutate fault_tbl live AND rotate worker Ed25519 key (epoch 1 -> 2) + worker_pid generation (2 -> 3)!
        rot = helper("s5-mutate-table-and-rotate-worker", proxy_url, str(state_json), str(stale_worker_seed))
        assert rot["worker_epoch"] > 1 and rot["worker_generation"] == 3

        # Stale generation (generation = 2) with rotated key and fresh activation_dir must fail StaleActivation!
        stale_gen = run_query_host(
            fault="none",
            expect_ok=False,
            act_dir=stale_activation_dir,
            generation_override=2,
        )
        assert "StaleActivation" in stale_gen.stderr, stale_gen.stderr

        # Stale worker key (epoch = 1) with current generation = 3 and fresh activation_dir must fail AccessDenied/Rejected!
        stale_key = run_query_host(
            fault="none",
            expect_ok=False,
            act_dir=stale_activation_dir,
            seed_override=stale_worker_seed,
        )
        assert stale_key.returncode != 0

        # Replacement generation-3 worker with rotated epoch-2 key recovers exact original 20-row Table cut and captures segment 0!
        run_query_host(fault="stop_after_segment", bump_before=False)
        s5_seg0 = helper("s5-assert-pin-state", proxy_url, str(state_json), "501", "acquiring", "capturing", "true")
        assert s5_seg0["basis_rows"] == 20 and s5_seg0["remote_pinned"] is True

        # SIGKILL transit server mid-job and restart with courier=false!
        stop_server(kill=True)
        start_server(with_table=True)
        assert_courier_disabled()

        # Resume after server SIGKILL up to closing-before-release!
        run_query_host(fault="stop_after_closing_before_release", bump_before=True)
        s5_closing = helper("s5-assert-pin-state", proxy_url, str(state_json), "501", "closing", "captured", "true")
        assert s5_closing["pin_phase"] == "closing" and s5_closing["remote_pinned"] is True

        # Drop Table .release reply: job reaches .complete while pin stays .closing (remote pin already released on server),
        # then retry_cleanup settles .closing -> .closed idempotently!
        with proxy_lock:
            drop_reply_once.add("table_release")
        run_query_host(fault="none", bump_before=True)
        assert dropped_counts.get("reply:table_release") == 1, dropped_counts
        s5_after_drop_rel = helper("s5-assert-pin-state", proxy_url, str(state_json), "501", "closing", "complete", "false")
        assert s5_after_drop_rel["pin_phase"] == "closing" and s5_after_drop_rel["remote_pinned"] is False

        helper("enqueue-retry-cleanup", proxy_url, str(state_json), "501", "52900")
        run_query_host(fault="none", bump_before=True)
        helper("s5-assert-pin-state", proxy_url, str(state_json), "501", "closed", "complete", "false")

        # Verify Job 501 exact 20 original rows and enqueue KV Job 502!
        helper("s5-verify-table-result-and-enqueue-kv", proxy_url, str(state_json))

        # ------------------------------------------------------------------
        # Scenario 5b: KV .capture_pin reply loss, revoked KV READ during .closing,
        # requester key rotation, and DirectReadDelegation.Closure settlement!
        # ------------------------------------------------------------------
        run_query_host(fault="stop_after_pin_prepare", bump_before=True)
        with proxy_lock:
            drop_reply_once.add("kv_capture_pin")
        run_query_host(fault="stop_after_pin_acquire", expect_ok=False, bump_before=True)
        assert dropped_counts.get("reply:kv_capture_pin") == 1, dropped_counts

        # Mutate fault_kv AFTER dropped .capture_pin reply, then capture original 12-entry cut;
        # drop the initial kv_release REQUEST so job reaches .complete with pin = .closing & remote_pinned = True!
        helper("s5-mutate-kv", proxy_url, str(state_json))
        with proxy_lock:
            drop_request_once.add("kv_release")
        run_query_host(fault="none", bump_before=True)
        assert dropped_counts.get("req:kv_release") == 1, dropped_counts
        helper("s5-assert-pin-state", proxy_url, str(state_json), "502", "closing", "complete", "true")

        # Revoke KV READ while pin is .closing: retry_cleanup leaves pin .closing without spinning!
        helper("s5-revoke-kv-read", proxy_url, str(state_json))
        helper("enqueue-retry-cleanup", proxy_url, str(state_json), "502", "54800")
        run_query_host(fault="none", bump_before=True)
        helper("s5-assert-pin-state", proxy_url, str(state_json), "502", "closing", "complete", "denied")

        # Restore KV READ + rotate requester Ed25519 key (epoch 1 -> 2):
        # Result.open/page succeeds with rotated key, while retry_cleanup with stale epoch-1 delegation stays .closing!
        helper("s5-restore-kv-rotate-requester-and-verify", proxy_url, str(state_json))
        run_query_host(fault="none", bump_before=True)
        helper("s5-assert-pin-state", proxy_url, str(state_json), "502", "closing", "complete", "true")

        # Enqueue authorize_cleanup with Closure signed by rotated epoch-2 requester key -> settles .closing -> .closed!
        helper("s5-enqueue-closure", proxy_url, str(state_json))
        run_query_host(fault="none", bump_before=True)
        helper("s5-assert-pin-state", proxy_url, str(state_json), "502", "closed", "complete", "false")

        # ------------------------------------------------------------------
        # Scenario 6: Mid-capture cancel, 4 post-buffer revocation surfaces,
        # and explicit retire DirectStream segment reclamation!
        # ------------------------------------------------------------------
        helper("s6-enqueue-cancel-target", proxy_url, str(state_json))
        run_query_host(fault="stop_after_segment", bump_before=True)
        helper("s6-enqueue-cancel", proxy_url, str(state_json))
        run_query_host(fault="none", bump_before=True)
        helper("s6-verify-cancelled-and-prepare-revocation", proxy_url, str(state_json))

        # Execute LIMIT 0 Job 602 and 20-row Job 603 on rev_tbl.
        run_query_host(fault="none", bump_before=True)

        # Verify all 4 post-buffer revocation hooks + live StreamRead pins, and enqueue retire for all 5 jobs!
        s6_rev = helper("s6-verify-post-buffer-revocation-and-enqueue-retire", proxy_url, str(state_json))
        assert (
            s6_rev["post_buffer_revocations_verified"] == 4
            and s6_rev["live_pins_verified"] is True
        ), s6_rev

        # Drain job result-segment StreamRead pins via transit-query-host, then drain upload StreamRead pins and prove GC!
        run_query_host(fault="none", bump_before=True)
        s6_gc = helper("s6-drain-uploads-and-verify-stream-gc", proxy_url, str(state_json))
        assert (
            s6_gc["retired_jobs"] == 5
            and s6_gc["retired_uploads"] == 5
            and s6_gc["stream_cut_next_lsn"] > 0
        ), s6_gc

        assert not proxy_failures, proxy_failures
        assert_courier_disabled()
        stop_server(kill=False)
    finally:
        if proxy_server is not None:
            proxy_server.shutdown()
            proxy_server.server_close()
        if proxy_thread is not None:
            proxy_thread.join(timeout=10)
        if server_proc is not None:
            owned = children(server_proc.pid)
            if server_proc.poll() is None:
                server_proc.kill()
            server_proc.wait(timeout=20)
            joined(owned)
            server_proc.stdout.close()
        for f in server_logs:
            f.close()


def main() -> None:
    if len(sys.argv) != 4:
        raise SystemExit("usage: query_transactional.py <transit-cli> <query-host> <proof-helper>")
    cli_src, query_host_bin, helper_bin = (Path(arg).resolve() for arg in sys.argv[1:4])

    base_dir = Path(tempfile.mkdtemp(prefix="transit-query-tx-proof-", dir="/var/tmp"))
    try:
        cli_bin = base_dir / "transit"
        shutil.copy2(cli_src, cli_bin)
        run_session_a(cli_bin, query_host_bin, helper_bin, base_dir)
        run_session_b(cli_bin, query_host_bin, helper_bin, base_dir)
    finally:
        shutil.rmtree(base_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
