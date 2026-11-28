"""Install finite RPC bindings on independent disk owners and replay after peer removal."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import secrets
import signal
import struct
import subprocess
import sys

import grpc

from runner.paths import ROOT
from runtime.station.transactional import CapacityProxy
from storage.tables.direct_table_service import run


METHODS = (
    ("Unary", "unary", grpc.unary_unary_rpc_method_handler),
    ("Server", "server_streaming", grpc.unary_stream_rpc_method_handler),
    ("Client", "client_streaming", grpc.stream_unary_rpc_method_handler),
    ("Bidi", "bidi", grpc.stream_stream_rpc_method_handler),
)


def qualify(worker, method, shape, handler_type, caller, profile, url, restart, *, status=grpc.StatusCode.OK, interrupt=False):
    base = Path(f"{profile}.station-rpc")
    def file(suffix):
        return Path(str(base) + "." + suffix)
    def phase(name):
        subprocess.run([caller, url, f"station-transaction-{name}-rpc", str(profile)], check=True, timeout=180)

    digest = hashlib.sha256((ROOT / "tests/fixtures/grpc/peer.pb").read_bytes()).digest()
    # Valid test.Payload wire bytes with a 5000-byte bytes field and an empty message.
    payload = b"\x12\x88\x27" + bytes(i % 251 for i in range(5000))
    tx = [payload] if shape in ("unary", "server_streaming") else [b"", payload, b"\x18\x07"]
    rx = [payload] if shape in ("unary", "client_streaming") else [b"\x18\x09", b"", payload]
    secret = secrets.token_hex(16)
    file("credential").touch(mode=0o600)
    file("credential").write_text(secret)
    file("secret-sha256").write_bytes(hashlib.sha256(secret.encode()).digest())
    file("seed").touch(mode=0o600)
    file("seed").write_text(bytes([29] * 32).hex())
    def messages(items):
        return b"".join(struct.pack("<I", len(item)) + item for item in items)
    file("batch").write_bytes(b"GRB1" + struct.pack("<I", len(tx)) + messages(tx))
    file("expected").write_bytes(messages(rx))
    file("status").write_text(str(status.value[0]))
    method_path = "/test.Peer/" + method
    file("metadata").write_text(json.dumps(dict(version=1, method=method_path, shape=shape,
        descriptor_digest=digest.hex(), metadata=[dict(name="authorization", value=dict(secret=dict(binding="peer", version=1)))]),
        separators=(",", ":")))

    seen = []
    def peer(request, context):
        values = [request] if shape in ("unary", "server_streaming") else list(request)
        seen.append(values)
        if values != tx or ("authorization", secret) not in list(context.invocation_metadata()):
            context.abort(grpc.StatusCode.PERMISSION_DENIED, "invalid binding")
        context.send_initial_metadata((("x-private", secret),))
        context.set_code(status)
        context.set_trailing_metadata((("x-replay", "exact"),))
        return rx[0] if shape in ("unary", "client_streaming") else iter(rx)

    with ThreadPoolExecutor(max_workers=1) as pool:
        server = grpc.server(pool)
        server.add_generic_rpc_handlers((grpc.method_handlers_generic_handler("test.Peer", {method: handler_type(peer)}),))
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(file("key")),
                        "-out", str(file("pem")), "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost"],
                       check=True, capture_output=True, timeout=20)
        tls = grpc.ssl_server_credentials(((file("key").read_bytes(), file("pem").read_bytes()),))
        port = server.add_secure_port("127.0.0.1:0", tls)
        server.start()
        try:
            file("route").write_text(json.dumps(dict(endpoint=dict(host="localhost", address="127.0.0.1", port=port,
                    ca_file=str(file("pem")), timeout_ms=60000), revision=1,
                scope=dict(method=method_path, shape=shape, descriptor_digest=list(digest), metadata=["authorization"]),
                credentials=[dict(binding="peer", version=1, metadata="authorization")], response_metadata=["x-replay"])))
            for name in ("setup", "stage", "freeze", "attach"):
                phase(name)
            assert not seen
            restart()
            if interrupt:
                with CapacityProxy(url, ("dispatch", "before")) as proxy:
                    config = json.loads(file("worker").read_text())
                    file("proxy").write_text(json.dumps(config | {"url": proxy.url}))
                    with subprocess.Popen([worker, "--transactional", str(file("proxy"))]) as child:
                        try:
                            assert proxy.stopped.wait(timeout=60)
                        finally:
                            child.kill()
                            assert child.wait(timeout=15) == -signal.SIGKILL
                assert not seen
            else:
                subprocess.run([worker, "--transactional", str(file("worker"))], check=True, timeout=180)
                assert seen == [tx]
        finally:
            server.stop(0).wait(timeout=10)
    file("credential").unlink()
    file("pem").unlink()
    restart()
    subprocess.run([worker, "--transactional", str(file("worker"))], check=True, timeout=60)
    if interrupt:
        phase("rpcunknown")
        assert not seen
        print("Transactional RPC reserved before first send settled closed_unknown without peer or credentials.", flush=True)
        return
    phase("rpcverify")
    assert seen == [tx]
    print(f"Transactional RPC {shape} ({status.name}): one authenticated call, exact messages and trailers, offline retained replay passed.", flush=True)


def qualify_flight(worker, caller, profile, url, restart):
    import pyarrow as pa
    import pyarrow.flight as flight

    base = Path(f"{profile}.station-flight")
    def file(suffix):
        return Path(str(base) + "." + suffix)
    def phase(name):
        subprocess.run([caller, url, f"station-transaction-{name}-flight", str(profile)], check=True, timeout=180)
    proto = ROOT / "packages/zig/transit-flight/proto"
    subprocess.run(["protoc", "-I", str(proto), "--include_imports", "--descriptor_set_out=" + str(file("descriptor")),
                    str(proto / "Flight.proto")], check=True, timeout=20)
    digest = hashlib.sha256(file("descriptor").read_bytes()).digest()
    secret = secrets.token_hex(16)
    for name, value in (("credential", secret), ("seed", bytes([29] * 32).hex())):
        file(name).touch(mode=0o600)
        file(name).write_text(value)
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(file("key")),
                    "-out", str(file("pem")), "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost"],
                   check=True, capture_output=True, timeout=20)
    calls = []
    class Authentication(flight.ServerMiddlewareFactory):
        def start_call(self, info, headers):
            if headers.get("authorization") != [secret]:
                raise flight.FlightUnauthenticatedError("credential required")
    class Peer(flight.FlightServerBase):
        def do_get(self, context, ticket):
            calls.append(ticket.ticket)
            assert ticket.ticket == b"finite-int64"
            schema = pa.schema([pa.field("id", pa.int64(), nullable=False), pa.field("value", pa.int64())])
            table = pa.Table.from_pylist([dict(id=i, value=None if i % 5 == 0 else 9007199254740993 + i)
                                          for i in range(41)], schema=schema)
            return flight.GeneratorStream(schema, iter(table.to_batches(max_chunksize=8)))
    peer = Peer("grpc+tls://127.0.0.1:0", tls_certificates=[(file("pem").read_bytes(), file("key").read_bytes())],
                middleware={"auth": Authentication()})
    try:
        file("route").write_text(json.dumps(dict(endpoint=dict(host="localhost", address="127.0.0.1",
                port=peer.port, ca_file=str(file("pem")), timeout_ms=60000), revision=1,
            scope=dict(method="/arrow.flight.protocol.FlightService/DoGet", shape="server_streaming",
                       descriptor_digest=list(digest), metadata=["authorization"]),
            credentials=[dict(binding="peer", version=1, metadata="authorization")])))
        for name in ("setup", "stage", "freeze", "attach"):
            phase(name)
        assert not calls
        restart()
        subprocess.run([worker, "--transactional", str(file("worker"))], check=True, timeout=180)
        assert calls == [b"finite-int64"]
    finally:
        peer.shutdown()
    file("credential").unlink()
    file("pem").unlink()
    restart()
    phase("flightverify")
    assert calls == [b"finite-int64"]
    print("Transactional Flight DoGet: 41 exact nullable int64 rows, six batches and verified completion after removing peer and credentials.", flush=True)


if __name__ == "__main__":
    node, caller, worker = sys.argv[1:]
    for method, shape, handler in METHODS:
        run(node, caller, "station-transaction",
            station_case=lambda *args: qualify(worker, method, shape, handler, *args))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify(
        worker, *METHODS[1], *args, status=grpc.StatusCode.PERMISSION_DENIED))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify(
        worker, *METHODS[0], *args, interrupt=True))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify_flight(worker, *args))
