"""Install finite RPC bindings on independent disk owners and replay after peer removal."""
from concurrent.futures import ThreadPoolExecutor
import base64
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
from runtime.station.transactional import CapacityProxy, wait_status
from runtime.station.capture_abi import public_capture
from storage.tables.direct_table_service import run


METHODS = (
    ("Unary", "unary", grpc.unary_unary_rpc_method_handler),
    ("Server", "server_streaming", grpc.unary_stream_rpc_method_handler),
    ("Client", "client_streaming", grpc.stream_unary_rpc_method_handler),
    ("Bidi", "bidi", grpc.stream_stream_rpc_method_handler),
)


def run_outbox(transit, base, url, phase, *, replacement=False):
    """Register only an actor and route. The role must discover the committed row."""
    def file(suffix):
        return Path(f"{base}.{suffix}")

    actor = json.loads(base.read_text())["actor"]
    binding = dict(actor=actor, route=json.loads(file("route").read_text()),
                   files=[dict(binding="peer", version=1, path=str(file("credential")))])
    boot = list(secrets.token_bytes(16))
    with CapacityProxy(url, queue_fault="idle") as proxy:
        config = dict(url=proxy.url, realm=42, principal=101, seed_file=str(file("seed")),
                      mode="rpc_outbox", rpc_outbox=binding, interval_ms=250,
                      request_timeout_ms=30000, status_file=str(file("role-status")), boot=boot)
        file("role").write_text(json.dumps(config))
        child = subprocess.Popen([transit, "__transit_role_v1", "station", str(file("role"))])
        try:
            wait_status(file("role-status"), child, lambda s: s["boot"] == boot and s["ready"], timeout=60)
            assert proxy.idle_wait.wait(timeout=45), "the registered actor did not enter Queue.wait"
            if not replacement:
                phase("freeze")
                wait_status(file("role-status"), child, lambda s: s["boot"] == boot and s["ready"]
                            and s["completed_passes"] == 1, timeout=180)
            else:
                assert json.loads(file("role-status").read_text())["completed_passes"] == 0
        finally:
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=15)


def installed_replay(library, host, file, url, expected, status):
    from catalog.tables.catalog_abi import Native, Port
    from query.unified.unified_abi import Failure

    reference = json.loads(file('replay').read_text())
    conn = reference.pop('connection')
    request = dict(open=dict(reference, policy='captured'))
    seed = file('seed').parent / 'caller.seed'
    seed.touch(mode=0o600)
    seed.write_text(bytes([47] * 32).hex())
    assert int(conn['principal']) != int(reference['capture']['writer'])
    for native in (True, False):
        client = Native(library, url, conn, seed_byte=47) if native else Port(host, seed.parent, url, conn)
        call = (lambda value: client.invoke(client.api.station_replay_call, value)) if native else (lambda value: client.exchange(dict(replay=value)))
        try:
            def refused(action):
                try:
                    call(action)
                except Failure:
                    return
                raise AssertionError('invalid capture replay accepted')
            refused(dict(open=dict(request['open'], chain='00'*32)))
            opened = call(request)['opened']
            scope = opened['scope']
            refused(dict(next=str(int(scope)+1)))
            body = bytearray()
            message_count = 0
            for ordinal in range(opened['coverage']['members']):
                member = call(dict(next=scope))['member']
                assert member['ordinal'] == ordinal
                kind = member['kind']['grpc']
                raw = base64.b64decode(member['bytes']['base64'], validate=True)
                if kind == 'response_body':
                    body.extend(raw)
                if kind == 'response_message':
                    message_count += 1
            complete = call(dict(next=scope))['complete']
            assert complete['coverage'] == opened['coverage']
            assert complete['terminal']['grpc']['status'] == status
            assert body == b''.join(expected) and message_count == len(expected)
            refused(dict(next=scope))
            assert call(dict(close=scope)) == {'closed': {}}
            replacement = call(request)['opened']
            assert replacement['scope'] != scope
            refused(dict(next=scope))
            call(dict(close=replacement['scope']))
        finally:
            client.close()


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
            phase("rpcretire")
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


def qualify(worker, method, shape, handler_type, caller, profile, url, restart, *, status=grpc.StatusCode.OK, interrupt=False, outbox=None, bindings=None, consumer=None, board=None, browser=False, retry=False, policy_consumer=None, fault=None):
    if consumer and (outbox or interrupt or bindings):
        raise ValueError("An installed caller requires its own uninterrupted Exchange")
    if policy_consumer and (not retry or consumer or outbox or interrupt or bindings):
        raise ValueError("Policy callers require an explicit independent RPC retry")
    if fault is not None and (fault not in ("published", "retirement") or outbox or interrupt or retry):
        raise ValueError("Invalid notification fault schedule")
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
    metadata = [dict(name="authorization", value=dict(secret=dict(binding="peer", version=1))),
                dict(name="x-original-bin", value=dict(literal_hex="00ff80"))]
    if retry:
        metadata.append(dict(name="idempotency-key", value=dict(literal_hex=b"original-application-key".hex())))
    file("metadata").write_text(json.dumps(dict(version=1, method=method_path, shape=shape,
        descriptor_digest=digest.hex(), metadata=metadata),
        separators=(",", ":")))

    seen = []
    def peer(request, context):
        values = [request] if shape in ("unary", "server_streaming") else list(request)
        seen.append(values)
        headers = list(context.invocation_metadata())
        if values != tx or ("authorization", secret) not in headers or ("x-original-bin", bytes([0, 255, 128])) not in headers:
            context.abort(grpc.StatusCode.PERMISSION_DENIED, "invalid binding")
        if retry and ("idempotency-key", "original-application-key") not in headers:
            context.abort(grpc.StatusCode.PERMISSION_DENIED, "missing original idempotency key")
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
                scope=dict(method=method_path, shape=shape, descriptor_digest=list(digest), metadata=[item["name"] for item in metadata]),
                retry_policy=dict(id=11, revision=1, key_metadata="idempotency-key") if retry else None,
                credentials=[dict(binding="peer", version=1, metadata="authorization")], response_metadata=["x-replay"])))
            phase("setup")
            if policy_consumer:
                phase("proposal")
                policy_consumer("attempts", url, base)
            if consumer:
                phase("proposal")
                consumer("prepare", url, base)
                phase("attach")
            elif bindings and not outbox:
                phase("proposal")
                public_capture(*bindings, file, url)
                phase("attach")
            else:
                for name in (("stage",) if outbox else ("stage", "freeze", "attach")):
                    phase(name)
            assert not seen
            restart()
            if outbox:
                run_outbox(outbox, base, url, phase)
                assert seen == [tx]
            elif fault:
                notification_fault(worker, url, file, phase, fault, restart, seen, tx)
            elif interrupt:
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
                if retry:
                    if policy_consumer:
                        policy_consumer("followup", url, base)
                    phase("rpcretry")
                    assert seen == [tx]
                    restart()
                    subprocess.run([worker, "--transactional", str(file("child-worker"))], check=True, timeout=180)
                    assert seen == [tx, tx]
        finally:
            server.stop(0).wait(timeout=10)
    file("credential").unlink()
    file("pem").unlink()
    restart()
    if outbox:
        run_outbox(outbox, base, url, phase, replacement=True)
    else:
        subprocess.run([worker, "--transactional", str(file("worker"))], check=True, timeout=60)
    if interrupt:
        phase("rpcunknown")
        assert not seen
        print("Transactional RPC reserved before first send settled closed_unknown without peer or credentials.", flush=True)
        return
    phase("rpcverify")
    if retry:
        subprocess.run([worker, "--transactional", str(file("child-worker"))], check=True, timeout=60)
        phase("rpcretryfinish")
        assert seen == [tx, tx]
        print("Explicit gRPC retry preserved the key and messages across two distinct native effects and offline recovery.", flush=True)
        return
    if consumer:
        consumer("replay", url, base)
        if fault != "retirement":
            consumer("complete", url, base)
    if fault == "retirement":
        phase("rpcretired")

    if bindings:
        installed_replay(*bindings, file, url, rx, status.value[0])
        public_capture(*bindings, file, url, complete=True)
    if board:
        from interfaces.board.station_capture import inspect
        inspect(board, profile, url, file, phase, state_name="actor_state_rpc", status=status.value[0],
                terminal_code=status.value[0]+1, browser=browser)
    assert seen == [tx]
    print(f"Transactional RPC {shape} ({status.name}): one authenticated call, exact messages and trailers, offline retained replay passed.", flush=True)


def qualify_flight(worker, caller, profile, url, restart, *, outbox=None):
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
                       descriptor_digest=list(digest), metadata=["authorization", "x-original-bin"]),
            credentials=[dict(binding="peer", version=1, metadata="authorization")])))
        for name in (("setup", "stage") if outbox else ("setup", "stage", "freeze", "attach")):
            phase(name)
        assert not calls
        restart()
        if outbox:
            run_outbox(outbox, base, url, phase)
        else:
            subprocess.run([worker, "--transactional", str(file("worker"))], check=True, timeout=180)
        assert calls == [b"finite-int64"]
    finally:
        peer.shutdown()
    file("credential").unlink()
    file("pem").unlink()
    restart()
    if outbox:
        run_outbox(outbox, base, url, phase, replacement=True)
    phase("flightverify")
    assert calls == [b"finite-int64"]
    print("Transactional Flight DoGet: 41 exact nullable int64 rows, six batches and verified completion after removing peer and credentials.", flush=True)


if __name__ == "__main__":
    node, caller, worker, transit, library, host = sys.argv[1:7]
    if sys.argv[7:]:
        flag, board = sys.argv[7:]
        assert flag in ("--board","--browser")
        method, shape, handler = next(case for case in METHODS if case[1] == "unary")
        run(node, caller, "station-transaction", station_case=lambda *args:
            qualify(worker, method, shape, handler, *args, bindings=(library, host), board=board, browser=flag == "--browser"))
        sys.exit(0)
    for method, shape, handler in METHODS:
        run(node, caller, "station-transaction",
            station_case=lambda *args: qualify(worker, method, shape, handler, *args, bindings=(library, host) if shape == "unary" else None))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify(
        worker, *METHODS[1], *args, status=grpc.StatusCode.PERMISSION_DENIED))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify(
        worker, *METHODS[0], *args, interrupt=True))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify(worker, *METHODS[0], *args, retry=True))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify_flight(worker, *args))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify(
        worker, *METHODS[3], *args, outbox=transit))
    run(node, caller, "station-transaction", station_case=lambda *args: qualify_flight(worker, *args, outbox=transit))
