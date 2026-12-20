"""Recover the original SQL Table result while other pending work really settles."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import http.client
import json
from pathlib import Path
import ssl
import struct
import threading

from interfaces.sql_sessions.native import Client
from interfaces.sql_sessions.transactions import command, rows
from query.logical.fuze_types import descriptor
from runner.capture import identity, provenance
from runner.paths import ROOT
from storage.tables.token_contention import events
from storage.tables.token_definitions import RETIRED
from storage.tables.token_decisions import cases, phase, reconcile, records, recovery_evidence, verify


CREATE = [200] * 16
CONTROL = [201] * 16


class Recovery:
    """Hold the accepted CREATE reply until its submitting gateway has died."""
    def __init__(self, replacement):
        self.replacement = replacement
        self.bound = threading.Event()
        self.release = threading.Event()
        self.settled = threading.Event()
        self.pages = []
        self.receipts = {}
        self.control = None
        self.failure = None

    def observe(self, proxy, table, response):
        token = table.get("client_token", {})
        if "commit_table" in token:
            receipt = response["client_token"]
            key = tuple(token["commit_table"]["key"]["token"])
            assert receipt["binding"] == token["commit_table"]
            assert self.receipts.setdefault(key, receipt) == receipt
        if "bind" in token and token["bind"]["key"]["token"] == CONTROL:
            assert proxy is not self.replacement and self.control is None
            self.control = response["client_token"]
            assert self.control["table_result"] is None and self.control["binding"] == token["bind"]
            self.bound.set()
            assert self.release.wait(90), "Gateway replacement never released the first reply"
        # Only a request from the new gateway can prove background recovery.
        if proxy is not self.replacement:
            return
        progress = table.get("client_progress", {})
        if self.bound.is_set() and "list" in progress and progress["list"]["pending"]:
            query = progress["list"]
            page = response["client_progress"]["page"]
            self.pages.append((query["after"], [s["receipt"] for s in page["entries"] if s], page["next"]))
        if "update" in progress and progress["update"]["key"]["token"] == CONTROL:
            state = response["client_progress"]["state"]
            if state["receipt"] == self.control and not state["pending"]:
                self.settled.set()

    def replace(self, client, restart):
        with ThreadPoolExecutor(max_workers=1) as pool:
            submission = pool.submit(client.execute, "CREATE TABLE recovery_marker (k BIGINT PRIMARY KEY)", CONTROL)
            try:
                assert self.bound.wait(30), "Expected a Catalog binding for the recovery control"
                restart(replacement=self.replacement)
            finally:
                self.release.set()
            try:
                submission.result(timeout=10)
            except (http.client.RemoteDisconnected, ConnectionResetError, ssl.SSLEOFError):
                pass
            else:
                raise AssertionError("The killed submitter delivered a response")
        assert self.settled.wait(90), "No background settlement of the pending control"


def parameter(value):
    kind = descriptor("int64")
    return (b"FVL1" + struct.pack("<H", len(kind)) + kind + b"\x01\x03" + struct.pack("<q", value)).hex()


def prepare(client, case, key):
    # A transient handle alone cannot identify a durable request. Check the
    # inferred type and refusal once, before submitting the original text.
    handle = client.call(dict(prepare=dict(sql=case["sql"])))["described"]
    assert handle["parameters"] == [descriptor("int64").hex()]
    client.call(dict(execute=dict(statement=handle["statement"], parameters=[parameter(case["value"])], token=key)),
                error="SqlTokenRequiresText")
    client.call(dict(release=handle["statement"]))


def submission(case, key):
    params = [parameter(case["value"])] if "value" in case else []
    return dict(execute=dict(sql=case["sql"], token=key, parameters=params))


def execute(client, case, key):
    return client.call(submission(case, key))["operation"]


def incompatible(client, case, key, identity=None):
    assert client.definition != RETIRED
    actions = [submission(case, key), dict(status=dict(token=key))]
    if identity is not None:
        actions.append(dict(status=dict(operation=identity)))
    for action in actions:
        for code, change in (("MissingField", dict(omit_definition=True)),
                             ("InvalidJsonShape", dict(patch=dict(definition=RETIRED)))):
            denied = client.call(action, error=code, **change)["err"]
            assert denied["operation"] is None
    return 2 * len(actions)


def internal_accounts(key):
    # AccountIdentity.internal and ReadCache.key use purpose-specific accounts.
    scope = {name: key[name] for name in ("definition", "connection", "account")}
    route = hashlib.sha256(json.dumps(scope, separators=(",", ":")).encode()).digest()[:24]
    prefix = b"transit.sql.internal.v1\0" + bytes(key["account"])
    return {int.from_bytes(tag, "big"): list(hashlib.sha256(prefix + purpose).digest())
            for tag, purpose in ((b"SQA1", b"activation"), (b"SQR1", b"read-cache" + route))}


def run(root, port, restart, faults, replacement, binaries, stop_owners, parameterized):
    probe = Recovery(replacement)
    faults.decision_probe = replacement.decision_probe = probe
    first = Client(root, port).open()
    created, _ = command(first, "CREATE TABLE decision_rows (k BIGINT PRIMARY KEY, v BIGINT)", token=CREATE)
    expected = cases(parameterized=parameterized)
    saved = []
    wanted_losses = []
    start = len(events(root))
    fresh = incompatible(first, expected[1], [2] * 16)
    # A parse failure and a recorded duplicate key have distinct WAL effects.
    refused = first.call(dict(execute=dict(sql="SELECT;", token=[202] * 16)), error="InvalidSqlSyntax")["err"]
    assert refused["diagnostic"]["outcome"] == "not_submitted" and refused["operation"] is None
    for i, case in enumerate(expected, 1):
        key = [i] * 16
        action = case["sql"].split()[0].lower()
        if parameterized:
            prepare(first, case, key)
        wanted_losses.append((action, tuple(key)))
        faults.drop_commit = wanted_losses[-1]
        op = execute(first, case, key)
        assert faults.commit_reply_losses == wanted_losses
        assert op["phase"] == "terminal" and op["token"] == key
        assert op["outcome"] == ("rejected" if case["counts"] is None else "applied")
        assert (op["matched"], op["changed"]) == (case["counts"] or (0, 0)), (i, op["matched"], op["changed"])
        assert op["identity"]["id"] == created["identity"]["id"] + i
        assert op["identity"]["id"] == probe.receipts[tuple(key)]["operation_id"]
        saved.append(op)
        if action == "delete" and case["counts"] == (1, 1):
            # The key that caused the refusal is now free.
            for earlier, old in zip(expected, saved):
                if earlier["counts"] is None:
                    assert execute(first, earlier, old["token"]) == old
    submitted = len(events(root))
    assert faults.split_table_writes == 0
    probe.replace(first, restart)
    first.http.close()
    recovered = len(events(root))
    second = Client(root, port).open()
    existing = incompatible(second, expected[1], saved[1]["token"], saved[1]["identity"])
    marker = second.call(dict(status=dict(token=CONTROL)))["operation"]
    assert marker["phase"] == "terminal" and marker["outcome"] == "applied"
    for case, op in zip(expected, saved, strict=True):
        assert second.call(dict(status=dict(token=op["token"])))["operation"] == op
        assert second.call(dict(status=dict(operation=op["identity"])))["operation"] == op
        assert execute(second, case, op["token"]) == op
    second.call(dict(execute=dict(sql="DELETE FROM decision_rows WHERE k = 1", token=saved[0]["token"])),
                error="SqlTokenConflict")
    if parameterized:
        second.call(dict(execute=dict(sql=expected[0]["sql"], token=saved[0]["token"], parameters=[parameter(4)])),
                    error="SqlTokenConflict")
    history = []
    after = 0
    while True:
        page = second.call(dict(operations=dict(after=after)))["operations"]
        history.extend(page["entries"])
        if page["next"] is None:
            break
        assert after < page["next"] <= marker["identity"]["id"]
        after = page["next"]
    assert history == [created, *saved, marker]
    retried = len(events(root))
    current, _ = rows(second, "SELECT k, v FROM decision_rows")
    assert sorted(map(tuple, current)) == expected[-1]["rows"]
    second.close()
    stop_owners()
    if probe.failure is not None:
        raise probe.failure
    assert faults.split_table_writes == replacement.split_table_writes == 0
    assert set(probe.receipts) == {tuple(op["token"]) for op in saved}
    trace = events(root)
    disk = records(root, binaries["node"], first.definition)
    reconcile(trace, disk)
    receipts = [probe.receipts[tuple(op["token"])] for op in saved]
    # Activation and read-cache metadata have independent internal accounts.
    # Include their actual WAL records, outside the foreground DML interval.
    formats = internal_accounts(receipts[0]["binding"]["key"])
    ddl = {tuple(CREATE): created["identity"]["id"], tuple(CONTROL): marker["identity"]["id"]}
    summary = verify(receipts, disk, ddl, formats)
    controls = [entry["evidence"]["progress"] for _, entry in sorted(disk.items())
                if entry["evidence"].get("progress")]
    metadata = [b["intent"]["external"]["record"]["format"].to_bytes(4, "big").decode()
                for p in controls if "external" in (b := p["receipt"]["binding"])["intent"]]
    recovery_evidence(probe.pages, probe.control, controls, faults.commit_reply_losses, wanted_losses)
    counts = dict(submit=phase(trace[start:submitted]), recovery=phase(trace[submitted:recovered]),
                  retry=phase(trace[recovered:retried]))
    assert counts["submit"]["appends"] == len(expected)
    assert counts["submit"]["file_syncs"] > 0 and counts["submit"]["immutable_puts"] > 0
    assert counts["retry"]["appends"] == 0
    print(json.dumps(dict(profile="installed-sql-table-decisions", parameterized=parameterized, source=provenance(ROOT),
                          definition=first.definition, node=identity(Path(binaries["node"])),
                          gateway=identity(Path(binaries["gateway"])), decisions=summary, phases=counts,
                          definition_refusals=dict(fresh=fresh, existing=existing),
                          internal_progress=metadata, lost_replies=len(wanted_losses), pending_scan=True, control_settlements=1,
                          foreground_catalog=0, background_table_settlements=0)), flush=True)
