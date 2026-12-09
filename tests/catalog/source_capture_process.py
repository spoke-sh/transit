"""Kill the trusted sealed-input host at durable boundaries, then read its original."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
import urllib.request

from harness.processes import children, joined
from harness.services import free_port
from runner import capture
from runner.paths import ROOT

BOUNDARIES = ("reservation", "hold", "readiness", "seal", "decision",
              "release_pending", "release_accepted")


def kill_at(binary, state, boundary):
    marker = state / "boundary"
    marker.unlink(missing_ok=True)
    child = subprocess.Popen([str(binary), str(state), "run", boundary],
                             stdin=subprocess.PIPE)
    try:
        deadline = time.monotonic() + 120
        while not marker.exists():
            if child.poll() is not None:
                raise RuntimeError(f"host exited before {boundary}: {child.returncode}")
            if time.monotonic() >= deadline:
                raise TimeoutError(f"host did not reach {boundary}")
            time.sleep(0.05)
        assert marker.read_text() == boundary
        assert child.poll() is None, "marker must identify a live blocked process"
        child.kill()
        assert child.wait(timeout=10) == -signal.SIGKILL
        print(json.dumps({"boundary": boundary, "pid": child.pid,
                          "signal": "SIGKILL", "joined": True}), flush=True)
    finally:
        if child.poll() is None:
            child.kill()
        child.wait()
        child.stdin.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--kill-at", choices=BOUNDARIES)
    parser.add_argument("--state", type=Path)
    parser.add_argument("--server", type=Path)
    parser.add_argument("--artifact", type=Path,
                        default=ROOT / ".cache/verification/source-capture/process.json")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    if args.kill_at:
        kill_at(binary, args.state, args.kill_at)
        return

    directory = capture.directory(args.artifact)
    state = directory / "state"
    state.mkdir()

    server_proc = None
    server_logs = []

    def stop_upstream():
        nonlocal server_proc
        if server_proc is None:
            return
        owned = children(server_proc.pid)
        if server_proc.poll() is None:
            server_proc.terminate()
        server_proc.wait(timeout=20)
        joined(owned)
        server_proc.stdout.close()
        server_proc = None

    commands = [("prepare", [str(binary), str(state), "prepare", "finish"])]
    commands += [(boundary, [sys.executable, "-B", "tests/runner/launch.py",
                             "tests/catalog/source_capture_process.py", str(binary),
                             "--state", str(state), "--kill-at", boundary])
                 for boundary in BOUNDARIES]
    commands.append(("finish", [str(binary), str(state), "run", "finish"]))

    meta = {**capture.provenance(ROOT), "completed": False, "active_task": None,
            "expected_tasks": [name for name, _ in commands],
            "binary": capture.identity(binary), "result_count": 0}
    if args.server is not None:
        meta["server_binary"] = capture.identity(args.server.resolve(strict=True))
    results = []
    print(f"Capture process artifacts: {directory}", flush=True)

    try:
        if args.server is not None:
            srv_src = args.server.resolve(strict=True)
            srv_dir = directory / "upstream-server"
            srv_dir.mkdir()
            srv_bin = srv_dir / "transit"
            shutil.copy2(srv_src, srv_bin)
            root_seed = srv_dir / "root.seed"
            root_seed.write_text("11" * 32)
            root_seed.chmod(0o600)
            reg_seed = srv_dir / "registrar.seed"
            reg_seed.write_text("22" * 32)
            reg_seed.chmod(0o600)
            table_json = srv_dir / "table.json"
            install_dir = srv_dir / "installation"
            cfg_path = srv_dir / "transit.yaml"

            reserved = {19104, 19105, 19106, 19107, 19108, 19109}
            ports = []
            while len(ports) < 2:
                cand = free_port()
                if cand not in reserved:
                    reserved.add(cand)
                    ports.append(cand)
            node_port, gw_port = ports

            def start_upstream(with_table: bool):
                nonlocal server_proc
                assert server_proc is None
                cfg_path.write_text(json.dumps({
                    "version": 1,
                    "installation": str(install_dir),
                    "realm": 1,
                    "ports": {"node": node_port, "gateway": gw_port},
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
                }))
                log_f = (srv_dir / f"server-{len(server_logs)}.stderr").open("wb")
                server_logs.append(log_f)
                server_proc = subprocess.Popen(
                    [str(srv_bin), "server", "--no-ui", "--config", str(cfg_path)],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=log_f,
                    cwd=srv_dir,
                    env={"PATH": "/unavailable", "LANG": "C"},
                )
                line = server_proc.stdout.readline().decode()
                assert line, Path(log_f.name).read_text()
                ready_msg = json.loads(line)
                assert ready_msg["ready"] is True and ready_msg["profile"] == "external_workers_v1"
                assert not (install_dir / "courier.seed").exists()
                assert not (install_dir / "courier.json").exists()
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                with opener.open(f"http://127.0.0.1:{node_port}/health", timeout=10) as resp:
                    assert resp.status == 200
                return ready_msg["native_url"]

            native_url = start_upstream(with_table=False)
            (state / "server.json").write_text(json.dumps({
                "url": native_url,
                "root_seed_file": str(root_seed),
                "registrar_seed_file": str(reg_seed),
                "table_file": str(table_json),
            }))
            subprocess.run([str(binary), str(state), "bootstrap", "finish"], check=True, timeout=60)
            stop_upstream()
            start_upstream(with_table=True)

        for name, command in commands:
            meta["active_task"] = name
            capture.write_json(directory / "meta.json", meta)
            result = {"task": name}
            results.append(result)
            capture.write_json(directory / "results.json", results)
            capture.run(command, cwd=ROOT, log=directory / f"{name}.log",
                        result=result).check_returncode()
            capture.write_json(directory / "results.json", results)
            meta["result_count"] = len(results)
        report = json.loads((state / "result.json").read_text())
        expected = hashlib.sha256()
        chunk = bytes((i * 73 + 19) & 255 for i in range(65536))
        for _ in range(64):
            expected.update(chunk)
        assert report["phase"] == "released"
        assert report["evidence"]["body"] == {
            "bytes": 4 * 1024 * 1024, "sha256": list(expected.digest())}
        assert report["outcome"]["append"]["first"] == 0
        assert report["outcome"]["append"]["next"] == 1
        assert report["upstream"]["dependents"] == 0
        assert report["upstream"]["caller"] == "held"
        if args.server is not None:
            assert report["upstream"]["retired_after_caller_release"] is True
        assert 0 < report["data_peak_bytes"] <= 7 * 1024 * 1024
        assert 0 < report["adapter_peak_bytes"] <= 2 * 1024 * 1024
        meta.update(completed=True, active_task=None,
                    observation=capture.identity(state / "result.json"))
    finally:
        stop_upstream()
        for log_f in server_logs:
            log_f.close()
        capture.write_json(directory / "results.json", results)
        capture.write_json(directory / "meta.json", meta)
    capture.verify(directory)
    print("Seven real process deaths recovered one 4 MiB original capture and offset.")


if __name__ == "__main__":
    main()
