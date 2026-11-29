"""Run the installed Ledger on signed catalog declarations and exact Queue receipts."""
import json
from pathlib import Path
import subprocess
import sys

from storage.tables.direct_table_service import run


def exercise(binary, caller, profile, url, restart):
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
    step("coordinator")
    send("ledger", 842001, "7")
    step("ledger")
    send("ledger", 842002, "5")
    step("ledger")
    observation(12, None)
    query = dict(**common, namespace=1, endpoint=url, registration=deployed["query"]["registration"],
                 operation=843000, table=inspect["table"])
    saved = invoke("--prepare-query", "prepare-query", query)
    receipt = invoke("--submit-query", "original-query", saved)
    assert receipt["next"] == receipt["first"] + 1
    send("requester", 842003, "-2")
    step("requester")
    restart()
    step("ledger")
    step("requester")
    observation(10, "10")
    assert receipt == invoke("--submit-query", "repeat-query", saved)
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


if __name__ == "__main__":
    node, caller, binary = sys.argv[1:]
    run(node, caller, "station-transaction",
        station_case=lambda *args: exercise(binary, *args))
