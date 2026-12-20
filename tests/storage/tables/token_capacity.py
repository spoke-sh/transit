"""Admission, disclosure and recovery of signed requests under local capacity limits."""
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import subprocess

from runner.capture import identity, provenance
from runner.paths import ROOT
from storage.tables.token_contention import check_race, events, frames, overlap, read_pair, wait_event

CASES = ("account", "connect", "table", "aq", "qa")
RESERVATIONS = ("resident_bytes", "workspace_bytes", "participants", "statements", "savepoints")


@dataclass(frozen=True)
class Account:
    account: int
    token: int
    control: int
    slot: int
    lsn: int
    generation: int
    operation_id: int
    operation: int
    total: int
    operations: int
    reserved: int
    pending: int
    transactions: int
    resident_bytes: int
    workspace_bytes: int
    participants: int
    statements: int
    savepoints: int
    used: int
    peak: int
    limit: int


def samples(rows):
    found = [Account(*map(int, row[1:])) for row in rows if row[0] == "account"]
    assert found, rows
    for sample in found:
        assert 0 < sample.used <= sample.peak <= sample.limit, sample
    return found


def charges(row, account, total, bindings, pending, transaction=None):
    expected = (account, total, len(bindings), sum(item["budget"]["bytes"] for item in bindings), pending)
    assert (row.account, row.total, row.operations, row.reserved, row.pending) == expected, row
    assert row.transactions == int(transaction is not None), row
    for name in RESERVATIONS:
        assert getattr(row, name) == (transaction["limits"][name] if transaction else 0), row


def check_residents(before, after, lsn, inputs, transaction):
    assert len(before) == len(after) == 3
    for rows, decided in ((before, False), (after, True)):
        assert [r.control for r in rows] == [0, 0, 1], rows
        assert rows[0].slot != rows[1].slot
        for row in rows:
            assert row.lsn == lsn and row.token == 4, row
            assert row.generation == before[0].generation + int(decided), row
            assert (row.operation_id, row.operation) == ((5, 720001) if decided else (0, 0)), row
            bindings = inputs["seeds"] + [transaction] + ([inputs["winner"]] if decided else [])
            charges(row, 61, len(bindings), bindings, 2, transaction)
    assert {(r.control, r.slot) for r in before} == {(r.control, r.slot) for r in after}


def exercise(node, caller, url, proxy, profile, root, case, fault, restart):
    def command(phase, via_proxy=False):
        return [caller, proxy if via_proxy else url, "token-contention-" + phase, str(profile)]

    def call(phase, via_proxy=False):
        subprocess.run(command(phase, via_proxy), check=True, timeout=90)

    def residents():
        mark = len(events(root))
        read_pair(root, command("observe"))
        call("control")
        return samples(events(root)[mark:])

    call("last-" + case if case in ("aq", "qa") else "account" if case == "account" else "seed-aq")
    original = (root / "inputs.json").read_bytes()
    inputs = json.loads(original)
    definition = inputs["winner"]["key"]["definition"]
    restart()
    base = frames(root, definition)
    if case == "account":
        transaction = json.loads((root / "transaction.json").read_bytes())
        before = residents()
        call("combined")
        after = residents()
        check_residents(before, after, sum(part == 1 for part, _ in base), inputs, transaction)
        assert frames(root, definition).keys() - base.keys() == {(2, 2)}
        evidence = account_limits(root, definition, inputs, transaction, call, restart)
        evidence["residents"] = [vars(r) for r in after]
    elif case in ("aq", "qa"):
        evidence = final_slot(root, definition, inputs, case, base, command, call, fault, restart)
    else:
        evidence = revoke(root, definition, inputs, case, base, command, call, restart)
    assert (root / "inputs.json").read_bytes() == original
    print(json.dumps(dict(profile="installed-token-capacity", case=case, definition=definition,
                          source=provenance(ROOT), binaries=[identity(Path(path)) for path in (node, caller)],
                          inputs_sha256=hashlib.sha256(original).hexdigest(),
                          **evidence, passed=True)), flush=True)


def revoke(root, definition, inputs, right, base, command, call, restart):
    deny, restore = "auth-deny-" + right, "auth-restore-" + right
    call(deny)
    call("auth-commit_table")
    call(restore)
    mark = len(events(root))
    call("checkpoint")
    for row in samples(events(root)[mark:]):
        charges(row, 61, 3, inputs["seeds"], 1)
    assert frames(root, definition) == base

    actions = ("commit_table", "lookup", "operation", "list")
    for action in actions:
        mark = len(events(root))
        (root / "revoke").touch()
        child = subprocess.Popen(command("auth-" + action))
        try:
            wait_event(root, mark, "buffered", child)
            call(deny)
            (root / "release").touch()
            assert child.wait(timeout=35) == 0
        finally:
            if child.poll() is None:
                (root / "release").touch()
                child.kill()
                child.wait(timeout=15)
        trace = events(root)[mark:]
        assert [r[1] for r in trace if r[0] == "materialized"] == [action], trace
        for check in (*actions, "inspect"):
            call("auth-" + check)
        call(restore)
        if action == "commit_table":
            call("live")
            decided = frames(root, definition)
            assert base.items() <= decided.items() and decided.keys() - base.keys() == {(2, 2)}
        else:
            call("recover")
    restart()
    mark = len(events(root))
    call("recover")
    call("retry")
    assert frames(root, definition) == decided
    for row in samples(events(root)[mark:]):
        charges(row, 61, 4, inputs["seeds"] + [inputs["winner"]], 1)
    return dict(revoked=right, buffered=actions, recovered=True)


def final_slot(root, definition, inputs, order, base, command, call, fault, restart):
    assert inputs["winner"]["key"]["account"] == [61] * 32
    assert inputs["rival"]["key"]["account"] == [62] * 32
    assert len(inputs["seeds"]) == 3
    call("checkpoint")
    race = overlap(root, command, "capacity-rival")
    partition, lsn = check_race(order, race, base, fault.dropped)
    decided = frames(root, definition)
    assert base.items() <= decided.items() and decided.keys() - base.keys() == {(partition, lsn)}
    assert fault.dropped[0]["binding"] == inputs["winner"]
    queue = order == "qa"
    for step in ("live", "recover", "settled"):
        if step == "settled" and queue:
            call("settle")
        if step != "live":
            restart()
        mark = len(events(root))
        call(step)
        assert json.loads((root / "observed.json").read_bytes()) == fault.dropped[0]
        call("at-limit")
        observations = samples(events(root)[mark:])
        assert {row.account for row in observations} == {61, 62}
        settled = step == "settled" and queue
        for row in observations:
            if row.account == 61:
                charges(row, 61, 4, inputs["seeds"] + [inputs["winner"]], 1 + int(queue and not settled))
            else:
                charges(row, 62, 4, [], 0)
                assert row.operation_id == row.operation == 0
        current = frames(root, definition)
        assert decided.items() <= current.items()
        assert sorted(part for part, _ in current.keys() - decided.keys()) == ([1, 5] if settled else [])
    return dict(race=race, catalog_limit=4, lost_replies=len(fault.dropped), winner=order[0])


def account_limits(root, definition, inputs, transaction, call, restart):
    primary = inputs["seeds"] + [transaction, inputs["winner"]]
    pending = json.loads((root / "pending.json").read_bytes())
    assert transaction["budget"]["limits"]["pending"] == 2
    assert pending["key"]["token"] != inputs["winner"]["key"]["token"]
    call("limits")
    pairs = json.loads((root / "limits.json").read_bytes())
    independent = {}
    for account, pair in zip((63, 64), pairs, strict=True):
        accepted, refused = pair["accepted"], pair["refused"]
        limits = accepted["budget"]["limits"]
        assert limits == refused["budget"]["limits"]
        assert limits["pending"] > 0
        if account == 63:
            assert limits["operations"] == 1
            assert limits["bytes"] >= accepted["budget"]["bytes"] + refused["budget"]["bytes"]
        else:
            assert limits["operations"] > 1 and limits["bytes"] == accepted["budget"]["bytes"]
        independent[account] = [accepted]
    baseline = frames(root, definition)
    for cold in (False, True):
        if cold:
            restart()
        mark = len(events(root))
        call("account-refuse")
        call("account-cancel")
        call("account-open")
        call("control")
        rows = samples(events(root)[mark:])
        assert {r.account for r in rows} == {61, 63, 64}
        for row in rows:
            if row.account == 61:
                charges(row, 61, 7, primary, 2, transaction)
            else:
                charges(row, row.account, 7, independent[row.account], 0)
        assert frames(root, definition) == baseline
    call("account-abort")
    settled = frames(root, definition)
    call("account-abort")
    mark = len(events(root))
    call("observe")
    released, = samples(events(root)[mark:])
    charges(released, 61, 7, primary, 1)
    assert frames(root, definition) == settled
    call("account-reuse")
    complete = frames(root, definition)
    restart()
    mark = len(events(root))
    call("account-closed")
    call("account-abort")
    call("account-reuse")
    rows = samples(events(root)[mark:])
    assert {r.account for r in rows} == {61, 63, 64}
    for row in rows:
        if row.account == 61:
            charges(row, 61, 8, primary + [pending], 2)
        else:
            charges(row, row.account, 8, independent[row.account], 0)
    assert frames(root, definition) == complete
    return dict(limits=["operations", "bytes", "pending"], released=vars(released))
