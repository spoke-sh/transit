"""Provision the signed fixture declarations on a real retained Transit server."""
from contextlib import ExitStack, contextmanager
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "examples"))
sys.path.insert(0, str(ROOT / "tests"))
from harness.services import free_ports
from server_config import ServerProcess, configuration, wait_started
from storage.tables.direct_table_maintenance import directory


@contextmanager
def local_server(server, provisioner, protocol):
    with directory("exchange-" + protocol) as location:
        with server_installation(Path(location), server, provisioner, None, False) as (profile, address, restart):
            yield profile, address(), restart


@contextmanager
def server_installation(root, server, provisioner, placement, reference):
    with ExitStack() as cleanup:
        operator = root / "operator"
        operator.mkdir(mode=0o700, exist_ok=True)
        seed = operator / "root.seed"
        seed.touch(mode=0o600)
        seed.write_text("11" * 32)
        port, = free_ports(1)
        url = f"http://127.0.0.1:{port}"
        settings = configuration(42, "/operator/root.seed" if placement else seed,
                                 installation="/authority/installation" if placement else root / "installation",
                                 port=8080 if placement else port, listen="0.0.0.0" if placement else "127.0.0.1",
                                 request_timeout_ms=60000)
        settings["external"]["delivery"] = "actor_outboxes"
        config = operator / "node.json"
        profile = root / "profile.json"
        child = None
        generation = 0

        def stop():
            nonlocal child
            if child is not None and child.poll() is None:
                if reference:
                    placement.stop_for_recovery("node", child)
                else:
                    child.kill()
                    child.wait(timeout=30)
            child = None

        def restart():
            nonlocal child, generation, url
            stop()
            generation += 1
            config.write_text(json.dumps(settings))
            if placement:
                if generation == 1:
                    placement.initialize()
                elif reference and placement.get("deployment", "node")["spec"]["replicas"] == 0:
                    placement.kube("scale", "deployment/node", "--replicas=1", "--current-replicas=0")
                child = placement.start("node")
                url = placement.url("node")
            else:
                log = root / f"server-{generation}.log"
                with log.open("w") as output:
                    child = ServerProcess([server, "server", "--no-ui", "--config", config],
                                          stdout=output, stderr=subprocess.STDOUT)
                wait_started(child, log.read_text, timeout=120)

        cleanup.callback(stop)
        restart()
        subprocess.run([provisioner, url, "provision", profile], check=True, timeout=240)
        catalog = json.loads(profile.read_bytes())["catalog"]
        table = dict(catalog=catalog, registrar=dict(principal=0, seed_file="/operator/root.seed" if placement else str(seed)))
        stop()
        if reference:
            placement.table_config(table)
        else:
            (operator / "table.json").write_text(json.dumps(table))
            settings["external"]["table_file"] = "/operator/table.json" if placement else str(operator / "table.json")
        restart()
        yield profile, lambda: url, restart
