"""Admission, disclosure and recovery of signed requests under local capacity limits."""
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import subprocess

from runner.capture import identity, provenance
from runner.paths import ROOT
from storage.tables.token_contention import events, frames, read_pair

CASES = ("account",)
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

    call("account")
    original = (root / "inputs.json").read_bytes()
    inputs = json.loads(original)
    definition = inputs["winner"]["key"]["definition"]
    transaction = json.loads((root / "transaction.json").read_bytes())
    restart()
    base = frames(root, definition)
    before = residents()
    call("combined")
    after = residents()
    check_residents(before, after, sum(part == 1 for part, _ in base), inputs, transaction)
    assert frames(root, definition).keys() - base.keys() == {(2, 2)}
    assert (root / "inputs.json").read_bytes() == original
    print(json.dumps(dict(profile="installed-token-capacity", case=case, definition=definition,
                          source=provenance(ROOT), binaries=[identity(Path(path)) for path in (node, caller)],
                          inputs_sha256=hashlib.sha256(original).hexdigest(),
                          residents=[vars(r) for r in after], passed=True)), flush=True)
