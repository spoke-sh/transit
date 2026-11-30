"""Install declared workers and exercise service-owned local supervision."""
import ctypes
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time

from harness.processes import children, command, joined
from interfaces.installation.server_applications import Applications
from interfaces.installation.server_application_faults import post
from runner.paths import ROOT

sys.path.insert(0, str(ROOT / "launchers"))
from authorization import Changes, grant_station_resources
from common import write
from station_example import LedgerObservationUnavailable, ledger_command


def run(server, worker, cli):
    assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
    fixture = Applications(server, server, server)
    fixture.config["executables"] = {}
    fixture.config["applications"]["request_timeout_ms"] = 30_000
    fixture.config["sql"]["native"] = {"local": False}
    fixture.path.write_text(json.dumps(fixture.config))
    success = False
    try:
        fixture.start()
        fixture.ready()
        exercise(fixture, str(Path(worker).resolve()), cli)
        success = True
    finally:
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)
        else:
            print("Failed local Station evidence retained:", fixture.root, flush=True)


def exercise(fixture, worker, cli):
    root = fixture.root
    record = fixture.record()
    realm, port = fixture.config["realm"], fixture.config["ports"]["node"]
    connection = record["default_table"]["connection"]
    definition = record["definition"]
    names = ("ledger", "requester", "coordinator")
    root_seed = fixture.installation / "root.seed"
    operator_seed = root / "ledger-operator.seed"
    write(operator_seed, os.urandom(32).hex())

    def native(mode, value):
        path = root / "native-request.json"
        write(path, dict(version=1, definition=definition, realm=realm, principal=0, **value))
        return json.loads(subprocess.check_output([cli, "native", mode, root_seed, path], timeout=10))

    def query(kind):
        return post(port, "/v1/query", native("sign-query", dict(kind=kind)), retry_unavailable=True)

    def submit(name, action):
        path = root / "requests" / (name + ".json")
        if not path.exists():
            sequence = query({"capabilities": {}})["principal_sequence"] + 1
            write(path, native("sign", dict(sequence=sequence, command=action)))
        frozen = json.loads(path.read_text())
        return post(port, "/v1/command", frozen, retry_unavailable=True)["position"]

    def ledger(flag, name, value):
        path = root / (name + ".json")
        write(path, value)
        return ledger_command(worker, flag, path)

    def until(observe, description, seconds=90):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            assert fixture.process.poll() is None
            try:
                current = observe()
                if current:
                    return current
            except LedgerObservationUnavailable:
                pass
            time.sleep(.1)
        raise AssertionError((description, fixture.status("supervision")))

    changes = Changes(root / "policy", submit, query)
    owner = record["authorization_steps"][0]
    roles = {}
    for name in (*names, "operator", "query", "viewer", "observer", "lifecycle"):
        roles[name] = changes.apply(name + "-role", {"create_role": {
            "name": ("supervision/" + name).encode().hex(), "login": name == "operator"}})
        for label, target in zip(("database", "namespace"), record["authorization_steps"][6:8], strict=True):
            changes.apply(name + "-" + label, {"grant": dict(object=dict(kind="domain", id=target),
                                                              grantee=roles[name], privileges=1)})
    for name in (*names, "query", "operator"):
        changes.apply(name + "-placement", {"membership": dict(member=owner, role=roles[name], inherit=True, set=True)})
    operator = 44002
    public = json.loads(subprocess.check_output([cli, "native", "public-key", operator_seed]))
    changes.apply("operator-credential", {"bind_credential": dict(principal=operator, role=roles["operator"], public_key=public)})
    base = dict(url=f"http://127.0.0.1:{port}", definition=definition)
    planned = dict(**base, seed_file=str(fixture.installation / "caller.seed"), connection=connection,
                   namespace=1, first_object=1000, first_operation=1000, owners={name: roles[name] for name in names},
                   operator_role=roles["operator"], query_worker=dict(principal=operator, role=roles["query"]))
    data = ledger("--provision-data", "data-plan", planned)
    assert data == ledger("--provision-data", "data-plan", planned)
    grant_station_resources(changes, data, roles)
    resources = data["resources"]
    inboxes = {name: resources[name]["inbox"]["target"] for name in names}
    workers = []
    for name in names:
        config = dict(definition=definition, namespace=1, audience=connection["audience"], data_role=roles[name],
                      resources=resources[name], inboxes=inboxes, timers=data["timers"]["target"], observer="observer",
                      operator=operator)
        workers.append(dict(name=name, contract="station-ledger-v1", artifact=dict(path=worker),
                            configuration=json.dumps(config, separators=(",", ":")), accesses=[]))
    child = dict(supervisor="coordinator", state=resources["coordinator"]["state"]["definition"],
                 worker="ledger", control=resources["ledger"]["control"]["definition"])
    services = [dict(name="observer", mode="observe", watches=[dict(child=dict(child, inbox=inboxes["coordinator"])),
                    dict(timers=data["timers"]["target"])], audience=connection["audience"]),
                dict(name="lifecycle", mode="lifecycle", watches=[dict(child=dict(child, inbox=None))],
                     audience=connection["audience"])]
    path = root / "supervision.json"
    write(path, dict(version=1, application="supervision", roles=workers, resources=[], callers=[], station=services))
    fixture.app("install", "--file", path, "--operation", "install-supervision")

    def waiting():
        status = fixture.status("supervision")
        assert all(role["state"] != "failed" for role in status["roles"]), status
        return status if status["installed"] and all(not service["ready"] and service["error_name"] for service in status["services"]) else None

    status = until(waiting, "Allocated service identities never reported their missing data policy")
    principals = {entry["name"]: entry["principal"] for entry in status["roles"] + status["services"]}
    pids = {entry["name"]: entry["pid"] for entry in status["roles"]}
    private = {}
    cursor = None
    while True:
        page = changes.read({"roles": cursor})["body"]["roles"]
        for row in page["records"]:
            if row and row["native"] and row["enabled"] and not row["retired"]:
                for name, principal in principals.items():
                    if bytes.fromhex(row["name"]).decode() == f"native/{principal}/{row['id']}":
                        private[name] = row["id"]
        cursor = page["next"]
        if cursor is None:
            break
    assert private.keys() == principals.keys(), private
    # The actor selects its data role for its execution-fenced operations.
    # Authorize that role only on the PID returned for this installed worker.
    for name in names:
        changes.apply("execute-" + name, {"grant": dict(object=dict(kind="process", id=pids[name]),
                                                        grantee=roles[name], privileges=88)})
    edges = {}
    for name in (*names, "lifecycle", "observer"):
        edges[name] = changes.apply("bind-" + name, {"membership": dict(member=private[name], role=roles[name],
                                                                         inherit=True, set=name in names)})
    initial = fixture.active("supervision")
    assert all(service["ready"] for service in initial["services"]), initial
    caller = dict(**base, connection=dict(connection, principal=operator, role=roles["operator"]),
                  seed_file=str(operator_seed))
    inspect = dict(**caller, namespace=1, table=resources["ledger"]["table"]["definition"],
                   requester_state=resources["requester"]["state"]["definition"], ledger_pid=pids["ledger"],
                   coordinator_state=resources["coordinator"]["state"]["definition"])

    def enqueue(name, number, value):
        return ledger("--enqueue", f"input-{number}", dict(**caller, destination=dict(pid=pids[name], inbox=inboxes[name]),
                                                          operation=number, payload=value))

    enqueue("coordinator", 2000, "init")
    until(lambda: ledger("--inspect", "inspection", inspect)["child"], "The supervisor did not register its installed child")
    enqueue("ledger", 2001, "7")
    until(lambda: ledger("--inspect", "inspection", inspect)["balance"] == 7, "Installed ledger did not commit its Table")
    observer = next(pid for pid in children(fixture.process.pid) if "/station/observer/config.json" in command(pid))
    os.kill(observer, signal.SIGKILL)
    until(lambda: any(pid != observer and "/station/observer/config.json" in command(pid) for pid in children(fixture.process.pid)),
          "Observer process was never replaced")
    until(lambda: all(item["ready"] for item in fixture.status("supervision")["services"]), "Replacement observer never authenticated")

    child_host = next(pid for pid in children(fixture.process.pid) if "/ledger.bootstrap.json" in command(pid))
    original = enqueue("ledger", 2002, "invalid")
    def exhausted():
        child_status = ledger("--inspect", "inspection", inspect)["child"]
        return child_status if child_status and child_status["phase"] == "exhausted" and child_status["attempts"] == 1 else None
    failed = until(exhausted, "The original invalid Queue input did not exhaust its one authorized retry")
    assert enqueue("ledger", 2002, "invalid") == original
    joined([child_host])
    directory = fixture.installation / "applications/supervision/station/lifecycle"
    stopped = json.loads((directory / "stopped.json").read_text())
    assert stopped == json.loads((directory / "stop.json").read_text())
    assert stopped["pid"] == pids["ledger"] and stopped["generation"] < failed["generation"]
    previous = next(row["generation"] for row in fixture.status("supervision")["roles"] if row["name"] == "coordinator")
    fixture.stop(kill=True)
    fixture.start()
    fixture.ready()
    def replacement():
        status = fixture.status("supervision")
        parent = next(row for row in status["roles"] if row["name"] == "coordinator")
        return status if parent["state"] == "ready" and parent["generation"] > previous else None
    resumed = until(replacement, "Restart did not retain and reactivate the supervisor")
    assert principals == {row["name"]: row["principal"] for row in resumed["roles"] + resumed["services"]}
    assert pids == {row["name"]: row["pid"] for row in resumed["roles"]}
    assert exhausted() == failed and enqueue("ledger", 2002, "invalid") == original
    changes.apply("revoke-observation", {"revoke_membership": {"id": edges["observer"], "option": "inherit"}})
    until(lambda: all(not item["ready"] and item["error_name"] for item in fixture.status("supervision")["services"]),
          "Idle revocation did not withdraw service readiness")
    fixture.stop()
    fixture.start()
    fixture.ready()
    assert all(not row["ready"] and row["error_name"] for row in fixture.status("supervision")["services"])
    print("Local installation retained actor and service identities, joined one retry of the original Queue input, and preserved revocation.")
