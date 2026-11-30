"""Exercise the registered query service on an isolated, retained installation."""
from contextlib import ExitStack
import base64
import ipaddress
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "examples"))
sys.path.insert(0, str(ROOT / "tests"))
from harness.services import free_ports
from server_config import configuration, ServerProcess, wait_started


def write(path, value):
    path.write_text(json.dumps(value))


def seed(path, value):
    path.touch(mode=0o600)
    path.write_text(bytes([value] * 32).hex())


def run(profile, kind, proof, example, transit):
    placed = profile != "local"
    reference = profile == "reference"
    with ExitStack() as cleanup:
        work = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="transit-state-query-")))
        for name in ("operator", "client", "client-data"):
            (work / name).mkdir(mode=0o700)
        operator = work / "operator"
        seed(operator / "root.seed", 17)
        seed(operator / "worker.seed", 31)
        seed(work / "client/requester.seed", 29)
        # These deterministic credentials belong only to the disposable fixture.
        placement = None
        tier = None
        if placed:
            from placement import Compose, Reference
            from storage.providers.cold_storage import ColdStore
            placement = Reference(work) if reference else Compose(work)
            cleanup.callback(placement.close)
            if reference:
                network = "kind"
            else:
                placement.prepare_storage_network()
                network = placement.project + "_storage"
            networks = json.loads(subprocess.check_output(["docker", "network", "inspect", network]))
            bridge = next(entry["Gateway"] for entry in networks[0]["IPAM"]["Config"] if entry.get("Gateway") and ipaddress.ip_address(entry["Gateway"]).version == 4)
            cold = cleanup.enter_context(ColdStore(bind_address=bridge))
            placement.cold_address, placement.cold_port = bridge, cold.port
            tier = cold.placement_config(work)
        node_port, result_port = free_ports(2)
        config = configuration(42, "/operator/root.seed" if placed else operator / "root.seed",
                               installation="/authority/installation" if placed else str(work / "installation"),
                               listen="0.0.0.0" if placed else "127.0.0.1", port=8080 if placed else node_port,
                               object_storage=tier, request_timeout_ms=30000)
        config["external"]["delivery"] = "actor_outboxes"
        path = operator / "node.json"
        write(path, config)
        if placed:
            placement.initialize()
        server = None
        generation = 0
        url = None

        def stop():
            nonlocal server
            if server is not None and server.poll() is None:
                if placed:
                    placement.stop_for_recovery("node", server)
                else:
                    server.kill()
                    server.wait(timeout=15)
            server = None

        def start():
            nonlocal server, generation, url
            generation += 1
            write(path, config)
            if placed:
                server = placement.start("node")
                url = placement.url("node")
            else:
                log = work / f"server-{generation}.log"
                output = cleanup.enter_context(log.open("w"))
                server = ServerProcess([transit, "server", "--no-ui", "--config", path], stdout=output, stderr=output)
                try:
                    wait_started(server, log.read_text, timeout=120)
                except (RuntimeError, TimeoutError):
                    print(log.read_text()[-2000:], file=sys.stderr)
                    raise
                url = f"http://127.0.0.1:{node_port}"

        cleanup.callback(stop)
        start()
        catalog = work / "profile.json"

        def fixture(stage):
            subprocess.run([proof, url, stage, catalog], check=True, timeout=240)

        fixture("provision")
        record = json.loads(catalog.read_bytes())
        table = dict(catalog=record["catalog"], registrar=dict(principal=0, seed_file=config["external"]["root_seed_file"]))
        if reference:
            placement.table_config(table)
        else:
            stop()
            write(operator / "table.json", table)
            config["external"]["table_file"] = "/operator/table.json" if placed else str(operator / "table.json")
        start()
        fixture("retained-input-example-" + kind)
        intent = json.loads(Path(str(catalog) + ".example-intent").read_bytes())
        recovery = work / "client-data/recovery.json"
        config_path = work / "client/config.json"

        def caller(mode="upload", change=None, expect=None):
            inside = placed and not reference
            host = placement.authority if inside else url
            endpoint = f"http://node:{result_port}" if inside else f"http://127.0.0.1:{result_port}"
            data = dict(url=host, endpoint=endpoint, seed_file="/client/requester.seed" if inside else str(work / "client/requester.seed"),
                        recovery_file="/runtime-data/recovery.json" if inside else str(recovery), mode=mode, intent=intent)
            if change:
                data["intent"] = dict(intent, **change)
            write(config_path, data)
            command = [*placement.command, "run", "--rm", "--no-deps", "-T", "client"] if inside else [example, config_path]
            result = subprocess.run(command, env=placement.env if inside else None, capture_output=True, text=True, timeout=180)
            if expect:
                assert result.returncode and result.stderr.strip().splitlines()[-1] in expect, result.stderr[-1000:]
                return
            if result.returncode:
                raise RuntimeError(result.stderr[-2000:])
            return [json.loads(line) for line in result.stdout.splitlines()]

        if not placed:
            from runtime.station.transactional import CapacityProxy
            # Stop the actual requester after the owner accepts its first upload
            # write and before the HTTP response reaches that process.
            def accepted_upload(request, response):
                mutation = request["action"].get("kv", {}).get("mutate")
                return mutation is not None and mutation["binding"]["target"] == intent["registration"]["upload"]["object"]

            with CapacityProxy(url, hold_direct=accepted_upload) as proxy:
                data = dict(url=proxy.url, endpoint=f"http://127.0.0.1:{result_port}",
                            seed_file=str(work / "client/requester.seed"), recovery_file=str(recovery), intent=intent)
                write(config_path, data)
                with subprocess.Popen([example, config_path], stdout=subprocess.DEVNULL) as interrupted:
                    try:
                        assert proxy.stopped.wait(30), "No accepted upload reached the fault boundary"
                        frozen = recovery.read_bytes()
                    finally:
                        interrupted.kill()
                        interrupted.wait(timeout=10)
                        proxy.resume.set()
        admission, = caller()
        if placed:
            frozen = recovery.read_bytes()
        assert recovery.read_bytes() == frozen and recovery.stat().st_mode & 0o777 == 0o600
        assert admission["job"] == intent["job"] and admission["receipt"]["append"]["operation"] == intent["enqueue"]
        caller(change=dict(statement=dict(intent["statement"], sql="SELECT 1")), expect={"error: RecoveryConfigurationChanged"})
        saved = recovery.with_suffix(".original")
        recovery.rename(saved)
        caller(expect={"error: MissingOriginalIntent"})
        saved.rename(recovery)
        assert caller() == [admission] and recovery.read_bytes() == frozen
        # The service starts only after a separate requester recovered the
        # original Queue operation. Any fresh append at this point is a failure.
        service = dict(name="query", mode="query_queue", principal=102, query_queue=intent["registration"],
                       query_result_port=result_port, query_result_container=placed and not reference,
                       request_timeout_ms=30000, interval_ms=100,
                       seed_file="/secrets/worker.seed" if reference else "/operator/worker.seed" if placed else str(operator / "worker.seed"))
        if placed and not reference:
            service["query_result_hosts"] = [f"node:{result_port}"]
        manifest = dict(version=1, realm=42, definition=intent["definition"], services=[service])
        if reference:
            secret = placement.get("secret", "server-root")
            secret["data"].update({"services.json": base64.b64encode(json.dumps(manifest).encode()).decode(),
                                   "worker.seed": base64.b64encode((operator / "worker.seed").read_bytes()).decode()})
            placement.kube("replace", "-f", "-", input=json.dumps(secret))
            placement.values["node"]["config"]["station"] = dict(file="/secrets/services.json")
            placement.deploy()
        else:
            stop()
            write(operator / "services.json", manifest)
            config["station"] = dict(file="/operator/services.json" if placed else str(operator / "services.json"))
        start()

        def forward():
            if reference:
                log = cleanup.enter_context((work / f"results-{generation}.log").open("w"))
                process = subprocess.Popen(["kubectl", *placement.context, "-n", placement.namespace, "port-forward",
                                            "deployment/node", f"{result_port}:{result_port}"], stdout=log, stderr=log)
                cleanup.callback(process.wait, 10)
                cleanup.callback(process.terminate)
                return process

        def complete():
            deadline = time.monotonic() + 180
            while True:
                try:
                    return caller("read")
                except RuntimeError as error:
                    last = str(error).strip().splitlines()[-1]
                    if last not in {"error: NotFound", "error: Conflict", "error: ConnectionRefused", "error: AuthorityUnavailable",
                                    "error: HttpConnectionClosing"} or time.monotonic() >= deadline:
                        raise
                    time.sleep(.1)

        forwarding = forward()
        pages = complete()
        expected = 12 if kind == "document" else 41
        assert len(pages) > 1 and pages[-1]["total"] == expected
        assert sum(len(page["cells"]) for page in pages) == expected
        for ordinal, page in enumerate(pages):
            assert page["ordinal"] == ordinal and page["complete_coverage"] == (ordinal == len(pages) - 1)
            assert page["schema"] == pages[0]["schema"] and page["basis"] == pages[0]["basis"]
        verify_rows(kind, [row for page in pages for row in page["cells"]])
        if forwarding:
            forwarding.terminate()
            forwarding.wait(timeout=10)
        stop()
        start()
        forward()
        assert complete() == pages and caller() == [admission] and recovery.read_bytes() == frozen
        fixture("retained-input-example-revoke")
        caller("read", expect={"error: AccessDenied", "error: Forbidden", "error: Rejected"})
        if placed:
            denied = [f"{bridge}:{cold.port}", "1.1.1.1:443"]
            assert placement.invoke("caller-probe", "probe", placement.authority, *denied) == dict(authority="reachable", denied=2)
        print(f"State query {profile}/{kind} recovered the same Queue receipt and {expected} rows in {len(pages)} verified batches. Revocation denied a repeat read.", flush=True)


def verify_rows(kind, rows):
    def atom(row, index):
        return row[index]["value"]["atom"]

    if kind == "table":
        assert [int(atom(row, 0)["signed"]) for row in rows] == [-(2**63), *range(1, 41)]
        assert int(atom(rows[1], 1)["signed"]) == 2**63 - 1
        for i, row in enumerate(rows):
            assert row[1] == ({"null": {}} if i % 5 == 0 else
                              {"value": {"atom": {"signed": str(2**63 - 1 if i == 1 else 9007199254740993)}}})
            assert atom(row, 2) == {"utf8": "query"}
            assert [atom(row[3]["value"]["list"], j)["utf8"] for j in range(2)] == ["東京", "Ada"]
    elif kind == "document":
        assert sorted((int(atom(row, 0)["signed"]), atom(row, 1)["utf8"]) for row in rows) == [(i, "東京") for i in range(12)]
    else:
        assert [bytes.fromhex(atom(row, 0)["binary"]) for row in rows] == [f"sample/{i:02}".encode() for i in range(41)]
        assert all(bytes.fromhex(atom(row, 1)["binary"]).decode() == "東京" for row in rows)
