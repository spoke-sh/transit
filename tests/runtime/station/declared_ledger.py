"""Run the installed Ledger on signed catalog declarations and exact Queue receipts."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import sys

from harness.services import free_port
from runtime.station.transactional import CapacityProxy, wait_status
from storage.tables.direct_table_service import run


def exercise(binary, server, caller, profile, url, restart):
    root = Path(profile).parent

    def invoke(flag, name, value, failure=None):
        path = root / f"ledger-{name}.json"
        path.write_text(json.dumps(value))
        result = subprocess.run([binary, flag, str(path)], capture_output=True,
                                text=True, timeout=150)
        if failure:
            assert result.returncode and failure in result.stderr, (name, result.stderr)
            return
        if result.returncode:
            raise RuntimeError(f"{flag} ({name}) exited {result.returncode}: {result.stderr}")
        return json.loads(result.stdout) if result.stdout.strip() else None

    subprocess.run([caller, url, "station-transaction-ledger-setup", str(profile)], check=True)
    setup = json.loads(Path(f"{profile}.example-ledger-deployment").read_text())
    connection = setup["connection"]
    seed = root / "ledger.seed"
    seed.touch(mode=0o600)
    seed.write_text(bytes([29] * 32).hex())
    common = dict(url=url, seed_file=str(seed), connection=connection, definition=setup["definition"])
    roles = dict(zip(("ledger", "requester", "coordinator"), setup["pids"], strict=True))
    workers = {name: dict(pid=pid, principal=connection["principal"]) for name, pid in roles.items()}
    config = dict(**common, namespace=1, first_object=840000, first_operation=841000, placement="fixed",
                  query_worker=dict(principal=connection["principal"], role=connection["role"]),
                  operator_role=connection["role"], observer=102, operator=connection["principal"], workers=workers)
    deployed = invoke("--declare-resources", "deployment", config)
    assert invoke("--declare-resources", "deployment", config) == deployed
    actors = {}
    for role, declaration in deployed["declarations"].items():
        actors[role] = dict(url=url, seed_file=str(seed), realm=connection["scope"]["realm"],
                            pid=roles[role], generation=1, principal=connection["principal"],
                            declaration=declaration)
        invoke("--declare", role, actors[role])
    inspect = dict(**common, namespace=1, table=deployed["resources"]["ledger"]["table"]["definition"],
                   requester_state=deployed["resources"]["requester"]["state"]["definition"],
                   coordinator_state=deployed["resources"]["coordinator"]["state"]["definition"], ledger_pid=roles["ledger"])

    def observation(balance, answer):
        value = invoke("--inspect", "inspect", inspect)
        assert value["balance"] == balance and value["answer"] == answer, value

    def send(role, operation, payload):
        target = deployed["declarations"][role]["application"][role]
        value = dict(**common, destination=target, operation=operation, payload=payload)
        first = invoke("--enqueue", str(operation), value)
        assert first["next"] == first["first"] + 1
        assert first == invoke("--enqueue", str(operation), value)
        return first

    def step(role):
        invoke("--once", role, actors[role])

    observation(None, None)
    invoke("--once", "idle", actors["ledger"], "NoPendingInput")
    send("coordinator", 842000, "init")
    refused = []
    def refuse_state_read(envelope):
        action = envelope["action"]
        get = action.get("kv", {}).get("get") if isinstance(action, dict) else None
        if get and get["object"] == inspect["coordinator_state"]["object"]:
            if not refused:
                refused.append(get)
                return True
            if len(refused) == 1:
                assert get == refused[0], "The refused registry point read changed during retry"
                refused.append(get)
        return False
    # Drop the first successful BEGIN and batch replies after the owner has
    # acknowledged them. The same live turn must resolve both original writes.
    lost = {}
    confirmed = set()
    def lose_reply(envelope, reply):
        action = envelope["action"]
        transaction = action.get("transaction", {}) if isinstance(action, dict) else {}
        for kind in ("begin", "batch"):
            if kind not in transaction or kind in confirmed:
                continue
            value = (transaction[kind], reply["result"]["transaction"])
            if kind in lost:
                assert lost[kind] == value, f"The repeated {kind} changed its binding or outcome"
                confirmed.add(kind)
                return False
            lost[kind] = value
            return True
        return False
    with CapacityProxy(url, before_direct=refuse_state_read, hold_direct=lose_reply) as proxy:
        proxy.resume.set()  # Close the two selected connections immediately.
        invoke("--once", "coordinator-recovery", dict(actors["coordinator"], url=proxy.url))
        assert proxy.refusals == 1 and len(refused) == 2
        assert confirmed == {"begin", "batch"}
    send("ledger", 842001, "7")
    step("ledger")
    send("ledger", 842002, "5")
    step("ledger")
    observation(12, None)
    result_port = free_port()
    status = root / "ledger-query-status.json"

    @contextmanager
    def query_worker():
        path = root / "ledger-query-service.json"
        boot = list(os.urandom(16))
        path.write_text(json.dumps(dict(mode="query_queue", query_queue=deployed["query"]["registration"],
                                       query_result_port=result_port, url=url, realm=connection["scope"]["realm"],
                                       principal=connection["principal"], seed_file=str(seed), interval_ms=250,
                                       request_timeout_ms=30000, status_file=str(status), boot=boot)))
        child = subprocess.Popen([server, "__transit_role_v1", "station", str(path)])
        try:
            wait_status(status, child, lambda s: s["boot"] == boot and s["ready"], timeout=120)
            yield child
        finally:
            child.kill()
            child.wait(timeout=15)

    query = dict(**common, namespace=1, endpoint=f"http://127.0.0.1:{result_port}", registration=deployed["query"]["registration"],
                 operation=843000, table=inspect["table"])
    saved = invoke("--prepare-query", "prepare-query", query)
    receipt = invoke("--submit-query", "original-query", saved)
    assert receipt["next"] == receipt["first"] + 1
    with query_worker() as child:
        wait_status(status, child, lambda s: s["completed_passes"] == 1, timeout=180)
        original_result = invoke("--query-result", "initial-result", saved)
        assert original_result["job"] == saved["request"]["slot"]["job"]
        assert original_result["rows"] == 1 and original_result["balance"] == 12
    send("requester", 842003, "-2")
    step("requester")
    restart()
    def ledger_decided(envelope, reply):
        action = envelope["action"]
        if not isinstance(action, dict) or "settle" not in action.get("transaction", {}):
            return False
        result = reply["result"]["transaction"]
        return result.get("status", {}).get("observation", {}).get("decided", {}).get("outcome") == "committed"

    with CapacityProxy(url, hold_direct=ledger_decided) as proxy:
        path = root / "ledger-interrupted.json"
        path.write_text(json.dumps({**actors["ledger"], "url": proxy.url}))
        child = subprocess.Popen([binary, "--once", str(path)])
        try:
            assert proxy.stopped.wait(150), "Ledger never reached its committed transaction"
            observation(10, None)
        finally:
            child.kill()
            child.wait(timeout=15)
    restart()
    step("ledger")
    step("requester")
    observation(10, "10")
    assert receipt == invoke("--submit-query", "repeat-query", saved)
    with query_worker():
        assert invoke("--query-result", "reopened-result", saved) == original_result
    invoke("--once", "stale", {**actors["ledger"], "generation": 2}, "Stale")
    send("requester", 842004, "lookup")
    step("requester")
    step("coordinator")
    step("requester")
    step("ledger")
    step("requester")
    observation(10, "10")
    observed = invoke("--inspect", "inspect", inspect)
    assert observed["route"]["destination"] == roles["ledger"] and observed["child"]["phase"] == "watching"
    pending = send("ledger", 842005, "4")
    subprocess.run([caller, url, "station-transaction-ledger-retire", str(profile)], check=True)
    for attempt in range(2):
        invoke("--once", "retired", actors["ledger"], "RetiredProcess")
        assert send("ledger", 842005, "4") == pending
        observation(10, "10")
        if attempt == 0:
            restart()
    print("Ledger recovered its original signed Arrow result and preserved the pending Queue input and Table after PID retirement.")


if __name__ == "__main__":
    node, caller, binary, server = sys.argv[1:]
    run(node, caller, "station-transaction",
        station_case=lambda *args: exercise(binary, server, *args))
