"""Drive a finite HTTP or gRPC declaration through its installed caller and worker."""
from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import secrets
import shutil
import struct
import subprocess
import sys

from activation import RequesterActivation
from declared import consume
from installation import directory, server_installation
from peer import start as start_peer

ROOT = Path(__file__).resolve().parents[2]


def frame(values):
    return b"".join(struct.pack("<I", len(value)) + value for value in values)


def rpc_payloads(work):
    from google.protobuf import descriptor_pb2, descriptor_pool, message_factory
    source = ROOT / "examples/station-grpc/exchange.proto"
    target = work / "descriptor.pb"
    subprocess.run(["protoc", "-I", source.parent, "--descriptor_set_out=" + str(target), source], check=True)
    descriptor = target.read_bytes()
    pool = descriptor_pool.DescriptorPool()
    for item in descriptor_pb2.FileDescriptorSet.FromString(descriptor).file:
        pool.Add(item)
    Message = message_factory.GetMessageClass(pool.FindMessageTypeByName("transit.examples.Message"))
    return (hashlib.sha256(descriptor).digest(),
            Message(body=b"hello\x00\xff", label="λ 🌐", sequence=2**64-1).SerializeToString(),
            Message(body=b"response\x00\xff", label="captured λ 🌐", sequence=2**64-1).SerializeToString())


def run(profile="local", bootstrap=False, protocol="http", binaries=None):
    if protocol not in ("http", "grpc") or profile not in ("local", "compose", "reference"):
        raise ValueError("Unknown Exchange placement")
    reference = profile == "reference"
    binaries = binaries or {name: str(ROOT / "zig-out/bin" / name) for name in (
        "transit", "transit-direct-table-proof", "transit-client-host",
        "example-station-" + protocol, "transit-station-" + protocol + "-worker")}
    app = [binaries["example-station-" + protocol]]
    connector = binaries["transit-station-" + protocol + "-worker"]
    proof = binaries["transit-direct-table-proof"]
    with directory(protocol + "-" + profile) as location, ExitStack() as cleanup:
        work = Path(location)
        for role in ("operator", "caller", "connector", "peer"):
            (work / role).mkdir(mode=0o700)
        placement = None
        if profile == "compose":
            from exchange.compose import Compose
            placement = Compose(work, protocol)
        elif reference:
            from exchange.reference import Reference
            placement = Reference(work, protocol)
        if placement:
            cleanup.callback(placement.close)
        catalog, address, restart = cleanup.enter_context(server_installation(
            work, binaries["transit"], proof, placement, reference))
        case = "rpc" if protocol == "grpc" else "http_success"
        prefix = Path(f"{catalog}.station-{case}")
        def file(suffix):
            return Path(f"{prefix}.{suffix}")
        def phase(stage):
            subprocess.run([proof, address(), f"station-transaction-{stage}-{case}", catalog], check=True, timeout=180)

        secret = secrets.token_hex(16)
        file("credential").touch(mode=0o600)
        file("credential").write_text(secret)
        file("seed").touch(mode=0o600)
        file("seed").write_text("1d" * 32)
        cert, key = work / "peer/ca.pem", work / "peer/tls.key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                        "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                        "-keyout", key, "-out", cert], check=True, capture_output=True, timeout=30)
        shutil.copyfile(cert, file("pem"))
        if protocol == "grpc":
            descriptor, request, response = rpc_payloads(work)
        else:
            request = b"\xff" * 1024
            response = bytes((i * 7 + 11) % 256 for i in range(8193))
        target = "/committed"
        peer_config = dict(protocol=protocol, target=target, secret=secret, request=request.hex(),
                           payload=response.hex(), certificate=str(cert), private_key=str(key))
        seen = []
        if placement:
            (work / "peer/config.json").write_text(json.dumps(peer_config | dict(
                requests="/peer-output/requests.json" if reference else "/peer/requests.json",
                certificate="/peer/ca.pem", private_key="/peer/tls.key")))
            peer = placement.start("peer")
            peer_ip, peer_port = placement.address("peer", "effect"), 8443
            isolated = [f"{peer_ip}:{peer_port}", "1.1.1.1:443"]
            assert placement.invoke("caller-probe", "probe", placement.authority, *isolated) == dict(authority="reachable", denied=2)
        else:
            peer = start_peer(peer_config, requests=seen)
            peer_ip, peer_port = "127.0.0.1", peer.server_port

        def stop_peer():
            nonlocal peer
            if peer is None: return
            if placement:
                placement.stop_peer(peer)
            else:
                peer.shutdown()
                peer.server_close()
            peer = None
        cleanup.callback(stop_peer)
        if protocol == "grpc":
            method = "/transit.examples.Exchange/Exchange"
            metadata = [dict(name="authorization", value=dict(secret=dict(binding="peer", version=1)))]
            file("metadata").write_text(json.dumps(dict(version=1, method=method, shape="bidi",
                descriptor_digest=descriptor.hex(), metadata=metadata), separators=(",", ":")))
            file("route").write_text(json.dumps(dict(endpoint=dict(host="localhost", address=peer_ip, port=peer_port,
                ca_file=str(file("pem")), timeout_ms=60000), revision=1, scope=dict(method=method, shape="bidi",
                descriptor_digest=list(descriptor), metadata=["authorization"]), credentials=[dict(binding="peer",
                version=1, metadata="authorization")], response_metadata=["x-replay"])))
            file("batch").write_bytes(b"GRB1" + struct.pack("<I", 2) + frame([request, b""]))
            file("secret-sha256").write_bytes(hashlib.sha256(secret.encode()).digest())
            file("expected").write_bytes(frame([response, b""]))
            file("status").write_text("0")
        else:
            file("endpoint").write_text(json.dumps(dict(address=peer_ip, port=peer_port)))
            file("expected").write_bytes(frame([response]))
            file("status").write_text("200")
        phase("setuphandoff")
        phase("proposal")
        activation = RequesterActivation(work / "activation", binaries["transit-client-host"], work / "operator/root.seed",
                                        file("example-requester.seed"), address, placement if reference else None) if bootstrap or reference else None

        replaced_requester = False

        def execute(config):
            nonlocal replaced_requester
            is_requester = "call" in config["action"] and config["action"]["call"]["step"] != "accept"
            if activation and is_requester:
                result = activation.execute(app, config)
                if reference and not replaced_requester and result.returncode == 0 and config["action"]["call"]["step"] == "request":
                    placement.kill_caller_worker()
                    replaced_requester = True
                return result
            if placement and not reference:
                # Each short-lived caller mounts only the signer for this action.
                shutil.copyfile(config["seed_file"], work / "caller/seed.key")
                (work / "caller/seed.key").chmod(0o600)
                config = dict(config, url=placement.authority, seed_file="/caller/seed.key")
                (work / "caller/config.json").write_text(json.dumps(config))
                return subprocess.run([*placement.command, "run", "--rm", "--no-deps", "-T", "caller"],
                                      env=placement.env, capture_output=True, text=True, timeout=180)
            path = work / "operator/action.json"
            path.write_text(json.dumps(config))
            return subprocess.run([*app, path], capture_output=True, text=True, timeout=180)

        def exchange(action):
            consume(protocol, action, address(), prefix, execute)
        exchange("prepare")
        binding = json.loads(file("binding").read_bytes())
        proposal = json.loads(file("proposal").read_bytes())
        if protocol == "grpc":
            route = json.loads(file("route").read_bytes())
            files = [dict(binding="peer", version=1, path=str(file("credential")))]
        else:
            route = dict(endpoint=dict(host="localhost", address=peer_ip, port=peer_port, tls=True,
                                       ca_file=str(file("pem")), timeout_ms=30000), revision=1,
                         scope=dict(method="POST", target=target, headers=["Authorization"]),
                         credentials=[dict(binding="peer", version=1, header="Authorization")])
            files = [dict(binding="peer", version=1, header="Authorization", file=str(file("credential")))]
        schedule = dict(definition=binding["actor"]["definition"], actor=binding["actor"], capture=proposal["capture"],
                        seed_file=str(file("seed")), route=route, files=files)

        def outbox(operation, **extra):
            path = work / "operator/outbox.json"
            path.write_text(json.dumps(dict(schedule, url=address(), **extra)))
            output = subprocess.run([*app, operation, path], text=True, capture_output=True, timeout=180)
            if output.returncode:
                raise RuntimeError("Outbox scheduling failed: " + output.stderr[-800:])
            return json.loads(output.stdout)

        selected = outbox("--select-outbox")
        config = selected["worker"]
        restart()
        if placement:
            shutil.copyfile(file("seed"), work / "connector/seed.key")
            (work / "connector/seed.key").chmod(0o600)
            shutil.copyfile(file("pem"), work / "connector/ca.pem")
            shutil.copyfile(file("credential"), work / "connector/credential")
            (work / "connector/credential").chmod(0o600)
            binding = config["binding"]
            route = binding if protocol == "http" else binding["route"]
            route["endpoint"]["ca_file"] = "/connector/ca.pem"
            files = binding["files"] if protocol == "http" else config["files"]
            for item in files:
                item["file" if protocol == "http" else "path"] = "/connector/credential"
            config.update(url=placement.authority, seed_file="/connector/seed.key")
            (work / "connector/config.json").write_text(json.dumps(config))

        def drive():
            if reference:
                placement.invoke("connector", "--transactional", "/connector/config.json")
            elif placement:
                placement.call("run", "--rm", "--no-deps", "-T", "connector", "--transactional", "/connector/config.json", timeout=180)
            else:
                file("worker").write_text(json.dumps(dict(config, url=address())))
                subprocess.run([connector, "--transactional", file("worker")], check=True, timeout=180)
        drive()
        observed = placement.peer_requests() if placement else seen
        assert observed == [target if protocol == "http" else method], observed
        stop_peer()
        file("credential").unlink()
        file("pem").unlink()
        if placement:
            (work / "connector/credential").unlink()
            (work / "connector/ca.pem").unlink()
        restart()
        drive()
        phase("httpreplay" if protocol == "http" else "rpcverify")
        exchange("replay")
        exchange("complete")
        assert outbox("--finish-outbox", activation=selected["activation"]) == dict(finished=True)
        if protocol == "http":
            phase("httpverifyexample")
        print(f"{protocol} {profile} recovered one peer call, the correlated reply and the complete offline transcript.", flush=True)
