"""Qualify outbound Arrow Flight DoGet and offline Replay over transactional_grpc_v1 with courier disabled."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request

import pyarrow as pa
import pyarrow.flight as flight

from harness.processes import children, joined
from harness.services import free_port
from runner.paths import ROOT

FLIGHT_SECRET = b"Bearer fixture-transactional-flight-secret"


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: flight_transactional.py <transit-cli> <grpc-worker> <flight-helper>")
    cli_src, worker_bin, helper_bin = (Path(arg).resolve() for arg in sys.argv[1:4])

    root = Path(tempfile.mkdtemp(prefix="transit-flight-tx-proof-", dir="/var/tmp"))
    server_proc = None
    server_logs = []
    peer = None

    try:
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
        worker_seed = root / "worker-101.seed"
        secret_file = root / "flight.secret"
        secret_file.write_bytes(FLIGHT_SECRET)
        secret_file.chmod(0o600)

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
        descriptor_pb = root / "flight.pb"
        subprocess.run(
            [
                "protoc", "-I", str(proto_dir), "--include_imports",
                f"--descriptor_set_out={descriptor_pb}",
                str(proto_dir / "Flight.proto"),
            ],
            check=True,
        )

        calls = []

        class Authentication(flight.ServerMiddlewareFactory):
            def start_call(self, info, headers):
                if headers.get("authorization") != [FLIGHT_SECRET.decode()]:
                    raise flight.FlightUnauthenticatedError("credential required")

        class Peer(flight.FlightServerBase):
            def do_get(self, context, ticket):
                assert ticket.ticket == b"finite-int64"
                calls.append(ticket.ticket)
                schema = pa.schema([pa.field("id", pa.int64(), False), pa.field("value", pa.int64())])
                table = pa.Table.from_pylist(
                    [
                        dict(id=i, value=None if i % 5 == 0 else 9007199254740993 + i)
                        for i in range(41)
                    ],
                    schema=schema,
                )
                return flight.GeneratorStream(schema, iter(table.to_batches(max_chunksize=8)))

        peer = Peer(
            "grpc+tls://127.0.0.1:0",
            tls_certificates=[(tls_cert.read_bytes(), tls_key.read_bytes())],
            middleware={"auth": Authentication()},
        )

        reserved = {19104, 19105, 19106, 19107, 19108, 19109, peer.port}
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
                "realm": 75,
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

        def helper(*args):
            res = subprocess.run(
                [str(helper_bin), *args],
                capture_output=True,
                text=True,
                timeout=180,
            )
            assert res.returncode == 0, f"helper {args} failed:\nstdout={res.stdout}\nstderr={res.stderr}"
            return json.loads(res.stdout.strip().splitlines()[-1])

        native_url = start_server(with_table=False)
        helper(
            "bootstrap-authority",
            native_url,
            str(root_seed),
            str(registrar_seed),
            str(worker_seed),
            str(table_json),
            str(boot_json),
        )
        stop_server(kill=False)

        native_url = start_server(with_table=True)
        helper("provision-objects", native_url, str(boot_json), str(state_json))
        helper("commit-doget", native_url, str(state_json), str(descriptor_pb), str(tls_cert), str(peer.port))
        assert calls == []

        state = json.loads(state_json.read_text())
        worker_cfg = {
            "profile": "transactional_grpc_v1",
            "definition": state["definition"],
            "url": native_url,
            "connection": state["actor"]["connection"],
            "seed_file": str(worker_seed),
            "caller_pid": state["actor"]["pid"],
            "generation": state["generation"],
            "code": 1,
            "workload": None,
            "activation_directory": str(activation_dir),
            "exclusive_activation": False,
            "namespace": 1,
            "metadata": state["metadata"],
            "staging": state["staging"],
            "stream": state["stream"],
            "outbox": state["actor"]["outbox"],
            "reply_inbox": state["actor"]["inbox"],
            "lease_ms": 60000,
            "endpoint_revision": 1,
            "endpoint": {
                "host": "localhost",
                "address": "127.0.0.1",
                "port": peer.port,
                "tls": True,
                "ca_file": str(tls_cert),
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
            "response_metadata": [],
            "credentials": [
                {
                    "binding": "peer",
                    "version": 1,
                    "metadata": "authorization",
                    "file": str(secret_file),
                }
            ],
            "retry_policy": None,
            "scope": {
                "method": "/arrow.flight.protocol.FlightService/DoGet",
                "shape": "server_streaming",
                "descriptor_digest": list(hashlib.sha256(descriptor_pb.read_bytes()).digest()),
                "metadata": ["authorization"],
            },
            "mode": "drain",
            "poll_interval_ms": 25,
            "max_steps": 16,
            "request_timeout_ms": 30000,
            "fault": "none",
        }
        worker_cfg_path = root / "flight-worker.json"
        worker_cfg_path.write_text(json.dumps(worker_cfg))
        res = subprocess.run(
            [str(worker_bin), str(worker_cfg_path)],
            capture_output=True,
            text=True,
            timeout=360,
        )
        assert res.returncode == 0, f"worker failed:\nstdout={res.stdout}\nstderr={res.stderr}"
        assert FLIGHT_SECRET.decode() not in res.stdout + res.stderr
        worker_out = json.loads(res.stdout.strip())
        assert worker_out["outcome"] == "observed" and worker_out["status"] == 0, (
            f"worker_out={worker_out}\nstderr={res.stderr}"
        )
        assert len(calls) == 1

        # Shut down PyArrow Flight peer, delete secret file, SIGKILL transit server, and restart!
        peer.shutdown()
        peer = None
        secret_file.unlink()
        stop_server(kill=True)
        native_url = start_server(with_table=True)
        assert_courier_disabled()

        replay_out = helper("consume-and-replay", native_url, str(state_json))
        assert replay_out == {"complete": True, "rows": 41, "batches": 6, "retired": True}, replay_out
        assert len(calls) == 1

        stop_server(kill=False)
        print(
            "Transactional Flight: authorized TLS DoGet with courier disabled, six exact int64/null batches, "
            "correlated reply, network-free/secretless Replay after server SIGKILL restart, and capture retirement passed.",
            flush=True,
        )
        shutil.rmtree(root)
    finally:
        if peer is not None:
            peer.shutdown()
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
