"""Fault selection and joined HTTP handler cleanup preserve real proof failures."""
import base64
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import replace
import hashlib
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, call, patch

from interfaces.board import board_relational
from storage.tables import append_interruption as interruption
from storage.tables import token_capacity as capacity
from storage.tables import token_decisions as decisions
from storage.tables import token_definitions as definitions
from storage.tables import token_contention as contention
from storage.tables import token_retention as retention
from storage.tables.direct_table_service import ApplicationFaults, FaultProxy


class TokenDecisionEvidence(unittest.TestCase):
    def test_definition_fault_withholds_only_the_selected_commit_once(self):
        fault = definitions.DecisionFault(None, None)
        binding = dict(key=dict(token=[2] * 16))
        request = dict(action=dict(client_token=dict(commit_table=binding)))
        receipt = dict(binding=binding, table_result=dict(committed={}))
        body = json.dumps(dict(result=dict(client_token=receipt)))
        with patch.object(fault, "refuse") as refuse:
            for token in (dict(bind=binding), dict(commit_table=dict(key=dict(token=[1] * 16)))):
                other = dict(action=dict(client_token=token))
                fault.before(other)
                self.assertFalse(fault.lose(other, body))
            refuse.assert_not_called()
            fault.before(request)
            with self.assertRaises(AssertionError):
                fault.lose(request, json.dumps(dict(result=dict(client_token=dict(binding={})))))
            self.assertTrue(fault.lose(request, body))
            fault.before(request)
            self.assertFalse(fault.lose(request, body))
            refuse.assert_called_once_with()
            self.assertEqual(fault.receipt, receipt)

    def test_unrelated_startup_failure_or_rewritten_history_cannot_prove_refusal(self):
        for reason, rewrite in (("DiskFull", False), ("IncompatibleDefinition", True)):
            with tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                wal = root / "native/wal"
                wal.mkdir(parents=True)
                marker = "ab" * 32
                (wal / ".definition").write_bytes(bytes.fromhex(marker))
                (wal / "part-2-0.twal").write_bytes(b"original")
                log = root / "node.log"
                log.write_text("service.failed IncompatibleDefinition\n")
                receipt = dict(binding=dict(key=dict(definition=marker)), position=dict(partition=2, next_lsn=1))

                def startup(reopen):
                    self.assertTrue(reopen)
                    with log.open("a") as output:
                        output.write("service.failed " + reason)
                    if rewrite:
                        (wal / "part-2-0.twal").write_bytes(b"")
                    raise RuntimeError("Service exited before readiness")

                with patch.object(definitions, "frames", return_value={(2, 0): None}), self.assertRaises(AssertionError):
                    definitions.reject_copies(root, receipt, startup)
                self.assertEqual((root / "original/wal/part-2-0.twal").read_bytes(), b"original")

    def test_each_attempt_requires_one_matching_return_and_frame(self):
        trace = [["attempt", "2", "7", "manifest_checkpoint"], ["append", "2", "8", "manifest_checkpoint"]]
        disk = {(2, 7): dict(kind="manifest_checkpoint")}
        decisions.reconcile(trace, disk)
        for bad in (trace[:1], trace[1:], trace * 2, trace + [["append", "1", "8", "catalog_ddl"]]):
            with self.assertRaises(AssertionError):
                decisions.reconcile(bad, disk)
        with self.assertRaises(AssertionError):
            decisions.reconcile(trace, {(2, 7): dict(kind="row_delta")})

    def test_a_catalog_settlement_or_extra_table_decision_fails_even_with_correct_counts(self):
        key = dict(account=[61], token=[1] * 16)
        binding = dict(action="delete", identity=dict(operation=751001))
        position = dict(partition=2, next_lsn=2)
        outcome = dict(position=position, matched=0, affected=0, live_rows=0)
        receipt = dict(binding=dict(key=key, intent=dict(table=dict(binding=binding))),
                       operation_id=1, position=position, table_result=dict(committed=outcome))
        create = dict(evidence=dict(decision=dict(mutation=dict(binding=dict(action="create"))), count=0))
        mutation = dict(binding=binding, transaction=None, outcome=outcome)
        record = dict(evidence=dict(decision=dict(mutation=mutation), count=1, through=2))
        disk = {(2, 0): create, (2, 1): record}
        extra = dict(evidence=dict(progress=dict(receipt=receipt, pending=False)))
        with patch.object(decisions, "cases", return_value=[dict(sql="DELETE", counts=(0, 0), rows=[])]):
            decisions.verify([receipt], disk)
            for change in ({(1, 0): extra}, {(2, 2): record}, {(2, 1): dict(evidence=dict(table="checkpoint"))}):
                with self.assertRaises(AssertionError):
                    decisions.verify([receipt], disk | change)

    def test_pending_scan_settlement_and_reply_loss_are_all_required(self):
        control = dict(operation_id=13)
        pages = [(0, [control], None)]
        progress = [dict(receipt=control, pending=pending) for pending in (True, False)]
        faults = [("delete", (9,) * 16)]
        decisions.recovery_evidence(pages, control, progress, faults, faults)
        for seen in ([], [(0, [], None)], [(0, [control], 13)], [(8, [control], None)]):
            with self.assertRaises(AssertionError):
                decisions.recovery_evidence(seen, control, progress, faults, faults)
        for records in (progress[:1], progress[1:], progress + progress[1:]):
            with self.assertRaises(AssertionError):
                decisions.recovery_evidence(pages, control, records, faults, faults)
        for lost in ([], faults * 2, [("insert", (9,) * 16)]):
            with self.assertRaises(AssertionError):
                decisions.recovery_evidence(pages, control, progress, lost, faults)


class TokenCapacityEvidence(unittest.TestCase):
    def test_probe_records_are_independent_of_interleaved_node_logs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            line = b"TOKEN account 64 74 0 0 15 4 0 0 7 1 4608 0 0 0 0 0 0 0 272384 14780568 268435456\n"
            mixed = line.replace(b"14780568 ", b"147805682026-12-20T10:58:39Z WARN StorageQuota\n ")
            (root / "node.log").write_bytes(mixed + b"TOKEN stop before\n")
            trace = root / "token.events"
            trace.write_bytes(line)
            sample, = capacity.samples(contention.events(root))
            self.assertEqual((sample.account, sample.peak), (64, 14780568))
            with trace.open("ab") as stream:
                stream.write(b"TOKEN failed-recovery-sync\n")
            self.assertEqual(contention.events(root)[1:], [["failed-recovery-sync"]])
            for invalid in (line.rstrip(), mixed, b"TOKEN \n"):
                with self.subTest(invalid=invalid), self.assertRaises(AssertionError):
                    trace.write_bytes(invalid)
                    contention.events(root)

    def test_residents_must_refresh_at_a_fixed_catalog_position(self):
        binding = dict(budget=dict(bytes=512))
        inputs = dict(seeds=[binding] * 3, winner=binding)
        transaction = dict(**binding, limits=dict(resident_bytes=16, workspace_bytes=32,
                                                  participants=3, statements=4, savepoints=1))
        sample = capacity.Account(61, 4, 0, 0, 17, 1, 0, 0, 4, 4, 2048, 2,
                                  1, 16, 32, 3, 4, 1, 100, 120, 150)
        before = [sample, replace(sample, slot=1), replace(sample, control=1)]
        after = [replace(r, generation=2, operation_id=5, operation=720001,
                         total=5, operations=5, reserved=2560) for r in before]
        capacity.check_residents(before, after, 17, inputs, transaction)
        for changes in (dict(generation=1), dict(control=0), dict(lsn=18), dict(slot=1),
                        dict(operation=720002), dict(total=6), dict(operations=6),
                        dict(reserved=3072), dict(pending=3), dict(workspace_bytes=0)):
            with self.subTest(changes=changes), self.assertRaises(AssertionError):
                altered = after[:2] + [replace(after[2], **changes)]
                capacity.check_residents(before, altered, 17, inputs, transaction)
        with self.assertRaises(AssertionError):
            capacity.check_residents(before, [after[0], *after[::2]], 17, inputs, transaction)

    def test_pressure_must_overlap_real_control_and_release_every_byte(self):
        control = capacity.Account(61, 4, 1, 0, 17, 2, 5, 720001, 5, 5, 2560, 2,
                                   1, 16, 32, 3, 4, 1, 100, 120, 150)
        capacity.check_pressure(8, 16, 16, control, 0)
        for data in ((0, 16, 16, control, 0), (8, 8, 8, control, 0), (8, 16, 0, control, 0),
                     (8, 16, 16, None, 0), (8, 16, 16, replace(control, control=0), 0),
                     (8, 16, 16, control, 1)):
            with self.subTest(data=data), self.assertRaises(AssertionError):
                capacity.check_pressure(*data)

    def test_missed_or_misdirected_revocation_and_unbounded_recovery_fail(self):
        correct = [["materialized", "commit_table"], ["buffered"]]
        capacity.check_buffered(correct, "commit_table")
        for rows in ([], correct[:1], correct[::-1], correct * 2, [["materialized", "lookup"], ["buffered"]]):
            with self.assertRaises(AssertionError):
                capacity.check_buffered(rows, "commit_table")
        pools = {k: dict(memory=dict(used=1, peak=2, limit=3), refusals=0)
                 for k in ("data", "control", "maintenance", "collection")}
        pools["total"] = dict(memory=dict(used=4, peak=8, limit=12), refusals=0)
        capacity.admission(dict(admission=pools))
        pools["data"]["memory"]["peak"] = 4
        with self.assertRaises(AssertionError):
            capacity.admission(dict(admission=pools))


class TokenRetentionEvidence(unittest.TestCase):
    def test_trim_does_not_stop_an_unpublished_checkpoint(self):
        definition = bytes(32)

        def frame(lsn, complete):
            current = dict(partition=2, next_lsn=lsn + 1, history_floor=0, archive=dict(through=2),
                           recovery=dict(next_lsn=3) if complete else None,
                           maintenance=dict(archive_target=None if complete else dict(through_lsn=2)))
            data = json.dumps(dict(root=current)).encode()
            body = b"TACCEPT1" + definition + struct.pack("<I", len(data)) + data
            header = bytearray(128)
            header[:5] = b"TWAL\x01"
            struct.pack_into("<HQ", header, 6, 128, 2)
            struct.pack_into("<Q", header, 32, lsn)
            struct.pack_into("<I", header, 48, len(body))
            header[56:64] = hashlib.sha256(body).digest()[:8]
            return header + body + bytes(-len(body) % 64)

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            wal = root / "native/wal"
            wal.mkdir(parents=True)
            segment = wal / "part-2-2.twal"
            segment.write_bytes(frame(2, False) + frame(3, True))
            with patch.object(retention, "wal", return_value=(2, 3, 2)):
                with self.assertRaises(AssertionError):
                    retention.table_roots(root, definition.hex())

            # The physical completion frame is already visible, but the first
            # metadata poll still names the earlier, unfinished root.
            reopen = Mock()
            reopen.return_value.poll.return_value = None
            metadata = [(0, 2, 0), (2, 3, 2)] + [(2, 4, 2)] * 3
            with patch.object(retention, "wal", side_effect=metadata), patch.object(retention.time, "sleep") as wait:
                current = retention.archive(root, definition.hex(), reopen)
                self.assertEqual(current["next_lsn"], 4)
                self.assertEqual(reopen.call_args_list, [call("archive"), call()])
                wait.assert_called_once()

    def test_replacement_requires_trim_and_a_completed_sweep(self):
        current = dict(history_floor=0, next_lsn=12, archive=dict(through=9),
                       recovery=dict(next_lsn=10), maintenance=dict(archive_target=None))
        retention.check_trim(current, (9, 12, 9), 8)
        for broken in ((0, 12, 0), (9, 12, 4), (10, 12, 10)):
            with self.assertRaises(AssertionError):
                retention.check_trim(current, broken, 8)
        with self.assertRaises(AssertionError):
            retention.check_trim(dict(current, recovery=dict(next_lsn=7)), (9, 12, 9), 8)
        state = dict(phase="complete", aborted=False, cut=dict(storage_epoch=4),
                     cuts=dict(epoch=4, complete=True), inventory_end=25,
                     retained_objects=6, reclaimed_objects=1, reclaimed_bytes=3000)
        retention.check_sweep(state, 4)
        for broken in (dict(aborted=True), dict(phase="wait"), dict(reclaimed_objects=0),
                       dict(cuts=dict(epoch=4, complete=False)), dict(cut=dict(storage_epoch=5))):
            with self.assertRaises(AssertionError):
                retention.check_sweep(state | broken, 4)

    def test_owner_coverage_includes_retired_table(self):
        roots = {part: dict(client_index=dict(generation=generation, local_count=1))
                 for part, generation in ((4, 1), (2, 2), (6, 3))}
        retention.check_owners(roots, 3)
        for broken in ({4: roots[4], 6: roots[6]}, roots | {2: roots[6]},
                       roots | {2: dict(client_index=dict(generation=2, local_count=2))}):
            with self.assertRaises(AssertionError):
                retention.check_owners(broken, 3)

    def test_exact_receipt_and_charge_after_later_catalog_binding(self):
        binding = dict(key=dict(account=[61]), budget=dict(bytes=7))
        position = dict(partition=2, next_lsn=9)
        result = dict(position=position, matched=1, affected=1, live_rows=1)
        receipt = dict(binding=binding, position=position, operation_id=4, table_result=dict(committed=result))
        retention.check_receipt(receipt, receipt, binding, 9)
        with self.assertRaises(AssertionError):
            retention.check_receipt(receipt, dict(receipt, operation_id=5), binding, 9)
        with self.assertRaises(AssertionError):
            retention.check_receipt(receipt, receipt, binding, 10)
        contention.check_usage(["usage 61 5 35 2 0".split()], [binding] * 5, 2)
        for broken in ("usage 61 6 42 2 0", "usage 61 5 42 2 0", "usage 61 5 35 3 0"):
            with self.assertRaises(AssertionError):
                contention.check_usage([broken.split()], [binding] * 5, 2)


class AppendInterruptionEvidence(unittest.TestCase):
    def test_exact_barrier_and_lost_caller(self):
        trace = [line.split() for line in (
            "acquired 720001", "slot 720001 0", "attempt 2 2 row_delta", "paused",
            "blocked 720002", "frame 2 2 512 256 full 160 prefix", "segment-sync",
            "meta-sync", "replaced", "stop replaced")]
        self.assertEqual(interruption.check_trace("replaced", trace), trace[5])
        for broken in (trace[:4] + trace[5:], trace[:-1], trace[:-1] + [["stop", "temporary"]],
                       trace[:7] + trace[8:], trace + [["append", "2", "3", "row_delta"]]):
            with self.subTest(broken=broken), self.assertRaises(AssertionError):
                interruption.check_trace("replaced", broken)

    def test_sync_failure_requires_both_watcher_and_request(self):
        request = [line.split() for line in (
            "acquired 720001", "slot 720001 0", "attempt 2 2 row_delta", "paused",
            "frame 2 2 512 256 full 160 prefix", "failed-sync", "poisoned", "exit 720001 13 1")]
        watcher = [["stop", "fail_sync"]]
        for i in (6, 7, 8):
            interruption.check_trace("fail_sync", request[:i] + watcher + request[i:])
        for broken in (request, request[:6] + watcher + request[7:], request + watcher * 2):
            with self.assertRaises(AssertionError):
                interruption.check_trace("fail_sync", broken)

    def test_reconciliation_rejects_false_absence_and_missing_sync(self):
        synced = [["recovered-segment-sync"], ["wal-directory-sync"]]
        self.assertFalse(interruption.check_recovery("written", synced, b"AB", b"A", b"AB"))
        self.assertTrue(interruption.check_recovery("partial", synced, b"A", b"A", b"AB"))
        for evidence, observed in ((synced, b"A"), (synced[::-1], b"AB"), (synced[1:], b"AB")):
            with self.assertRaises(AssertionError):
                interruption.check_recovery("written", evidence, observed, b"A", b"AB")

    def test_one_decision_and_one_new_charge(self):
        before = {(1, 0): (4, b"a")}
        after = {**before, (2, 2): (3, b"b")}
        position = dict(partition=2, next_lsn=3)
        binding = dict(key=dict(account=[61]), budget=dict(bytes=10))
        result = dict(position=position, matched=1, affected=1, live_rows=1)
        receipt = dict(binding=binding, operation_id=4, position=position, table_result=dict(committed=result))
        interruption.check_decision(before, after, receipt, binding)
        with self.assertRaises(AssertionError):
            interruption.check_decision(before, after, receipt, binding, reset=True)
        for invalid in (before, {**after, (2, 3): (3, b"b")}, {**after, (1, 1): (4, b"c")}):
            with self.assertRaises(AssertionError):
                interruption.check_decision(before, invalid, receipt, binding)
        with self.assertRaises(AssertionError):
            contention.check_usage(["usage 61 4 30 1 0".split()], [binding] * 4, 1)


class TokenContentionEvidence(unittest.TestCase):
    def test_race_requires_contention_publication_and_exactly_one_winner(self):
        before = {(1, 0): None, (2, 0): None}
        race = [line.split() for line in (
            "acquired 720001", "slot 720001 0", "attempt 2 1 row_delta", "paused",
            "blocked 720002", "append 2 2 row_delta", "exit 720001 1 2",
            "acquired 720002", "slot 720002 0", "exit 720002 1 2")]
        lost = [dict(position=dict(partition=2, next_lsn=2))]
        self.assertEqual(contention.check_race("aq", race, before, lost), (2, 1))
        for broken in (race[:4] + race[5:], race[:4] + [race[5], race[4]] + race[6:],
                       race[:5] + race[6:], race + [race[5]],
                       race + [["append", "1", "2", "catalog_ddl"]],
                       race[:-1] + [["exit", "720002", "1", "1"]]):
            with self.subTest(broken=broken), self.assertRaises(AssertionError):
                contention.check_race("aq", broken, before, lost)
        for replies in ([], lost * 2, [dict(position=dict(partition=3, next_lsn=2))]):
            with self.subTest(replies=replies), self.assertRaises(AssertionError):
                contention.check_race("aq", race, before, replies)

    def test_history_holes_duplicates_and_account_drift(self):
        entries = [dict(intent={"table": {}}, key=dict(account=[61]), budget=dict(bytes=512))] * 9
        pages = [(61, False, None, list(range(1, 9)), 8), (61, False, 8, [9], None),
                 (61, True, None, [1], None), (62, False, None, [1], None), (62, True, None, [], None)]
        contention.check_pages(pages, entries)
        for broken in (pages[1:], pages[:1] + pages, pages[:1] + [(61, False, 8, [8], None)] + pages[2:]):
            with self.assertRaises(AssertionError):
                contention.check_pages(broken, entries)
        usage = "usage 61 9 4608 1 0".split()
        contention.check_usage([usage], entries, 1)
        for field in range(1, 6):
            broken = usage.copy()
            broken[field] = str(int(broken[field]) + 1)
            with self.assertRaises(AssertionError):
                contention.check_usage([broken], entries, 1)


class ApplicationFaultSelection(unittest.TestCase):
    def test_physical_admission_loses_only_the_retained_original_reply(self):
        faults = ApplicationFaults()
        key = {"token": [9] * 16}
        effect = {"descriptor": {"program": {"object": {"object": 748020}},
                                 "input": {"operation": {"operation": 748103}}},
                  "phase": "dispatching"}
        def encode(value):
            return {"base64": base64.b64encode(json.dumps(value).encode()).decode()}
        staged = {"binding": {"key": key}, "format": 0xC1454631,
                  "bytes": encode({"payload": encode(effect)})}
        def reply(phase):
            return json.dumps({"result": {"client_progress": {"state": {
                "original": {"phase": phase}}}}}).encode()
        self.assertIsNone(faults.select({"action": {"client_progress": {
            "stage_original": staged}}}, reply("ready")))
        self.assertFalse(faults.passed)
        other = {"action": {"client_progress": {"retain_original": {
            "key": {"token": [10] * 16}}}}}
        self.assertIsNone(faults.select(other, reply("retained")))
        retained = {"action": {"client_progress": {"retain_original": {"key": key}}}}
        with self.assertRaises(AssertionError):
            faults.select(retained, reply("ready"))
        self.assertFalse(faults.passed)
        self.assertEqual(faults.select(retained, reply("retained")), "physical_effect_admission")
        self.assertIsNone(faults.select(retained, reply("retained")))
        self.assertEqual(faults.passed, {"physical_effect_admission"})

    def test_unexpected_physical_refusal_reaches_the_original_caller(self):
        effect = {"descriptor": {"program": {"object": {"object": 748020}},
                                 "input": {"operation": {"operation": 748100}}},
                  "phase": "finished", "outcome": {"not_dispatched": "budget"}}
        def encode(value):
            return {"base64": base64.b64encode(json.dumps(value).encode()).decode()}
        envelope = {"action": {"client_progress": {"advance": {
            "format": 0xC1454631, "bytes": encode({"payload": encode(effect)})}}}}
        response = json.dumps({"result": {"client_progress": {"state": {"pending": False}}}}).encode()
        faults = ApplicationFaults()
        self.assertIsNone(faults.select(envelope, response))
        self.assertFalse(faults.passed)

    def test_original_stage_and_progress_bind_the_same_attachment_once(self):
        key = {"token": [7] * 16}
        payload = {
            "lease": {"target": {"object": {"object": 733020}}, "epoch": 1},
            "claim": {"operation": {"operation": 13}},
            "execution": {"phase": "evaluate", "transaction": None},
        }
        encoded = {"base64": base64.b64encode(json.dumps(payload).encode()).decode()}
        for action, identity in (("stage_original", {"binding": {"key": key}}),
                                 ("advance", {"key": key})):
            with self.subTest(action=action):
                faults = ApplicationFaults()
                work = dict(identity, format=0x41505731, bytes=encoded)
                self.assertIsNone(faults.select({"action": {"client_progress": {action: work}}}, b"{}"))
                response = json.dumps({"result": {"client_progress": {"state": {"original": {"phase": "attached"}}}}}).encode()
                other = {"action": {"client_progress": {"attach_original": {"key": {"token": [8] * 16}}}}}
                self.assertIsNone(faults.select(other, response))
                request = {"action": {"client_progress": {"attach_original": {"key": key}}}}
                self.assertEqual(faults.select(request, response), "attachment")
                self.assertIsNone(faults.select(request, response))
                self.assertEqual(faults.passed, {"attachment"})


class BoardReplyLoss(unittest.TestCase):
    def setUp(self):
        self.fault = board_relational.ReplyFault()
        self.owner = dict(operation=42)
        self.action = dict(query=dict(open=dict(id="cc")))
        self.pin = dict(pin=dict(owner=self.owner))
        self.reply = json.dumps(dict(context=[1], result=self.pin)).encode()
        self.record = dict(input=self.action["query"]["open"], state="acquiring",
                           pins=[dict(operation=42, handle=None)])
        self.timeout = dict(diagnostic=dict(code="catalog.direct_outcome_unknown", outcome="unknown",
                                            cause="AuthorityTimeout", identity=dict(id="42")))

    def test_timeout_before_acceptance_cannot_move_the_fault_to_recovery(self):
        waiting = threading.Event()

        class ObservedReply(Future):
            def result(self, timeout):
                waiting.set()
                return super().result(timeout)

        request = Mock(return_value=self.timeout)
        saved = Mock(return_value=self.record)
        respond = Mock(side_effect=BrokenPipeError)
        with patch.object(board_relational, "Future", ObservedReply), ThreadPoolExecutor(1) as worker:
            interrupted = worker.submit(self.fault.lose, "pin", self.action, request, saved)
            self.assertTrue(waiting.wait(2))
            saved.assert_not_called()
            self.assertFalse(self.fault.intercept({"pin_status": {}}, 200, self.reply, respond))
            self.assertTrue(self.fault.intercept(self.pin, 200, self.reply, respond))
            self.assertEqual(json.loads(respond.call_args.args[1])["context"], [0])
            self.assertEqual(interrupted.result(timeout=2), (self.record, self.pin))
        request.assert_called_once_with(self.action, 503)
        self.assertFalse(self.fault.intercept(self.pin, 200, self.reply, respond))
        respond.assert_called_once()
        self.assertEqual(self.fault.accepted, ["pin"])

    def test_missing_or_misdirected_acceptance_cannot_prove_reply_loss(self):
        with patch.object(board_relational, "REQUEST_TIMEOUT", 0):
            with self.assertRaisesRegex(AssertionError, "No accepted pin"):
                self.fault.lose("pin", self.action, Mock(return_value=self.timeout), Mock())

        fault = board_relational.ReplyFault()

        def other_owner(*_):
            fault.intercept(dict(pin=dict(owner=dict(operation=43))), 200, self.reply, Mock())
            return self.timeout

        with self.assertRaises(AssertionError):
            fault.lose("pin", self.action, other_owner, lambda: self.record)


class ProxyCleanup(unittest.TestCase):
    def test_caller_timeout_waits_for_response_and_error_handlers(self):
        for handler_error in (False, True):
            with self.subTest(handler_error=handler_error):
                entered = threading.Event()
                release = threading.Event()
                closing = threading.Event()
                closed = threading.Event()
                workers, errors, outcomes = [], [], []
                original = subprocess.TimeoutExpired("saved-workload-caller", 180)

                class Handler(BaseHTTPRequestHandler):
                    def log_message(self, *_):
                        pass

                    def do_GET(self):
                        workers.append(threading.current_thread())
                        entered.set()
                        if not release.wait(5):
                            raise AssertionError("test did not release the handler")
                        if handler_error:
                            raise BrokenPipeError("caller disconnected before its response")
                        self.send_response(204)
                        self.end_headers()

                class RecordingProxy(FaultProxy):
                    def handle_error(self, *_):
                        # Real handlers report errors from their worker thread;
                        # that reporting must finish before fixture teardown.
                        errors.append(sys.exception())

                server = RecordingProxy(("127.0.0.1", 0), Handler)
                serving = threading.Thread(target=server.serve_forever)
                serving.start()
                client = HTTPConnection("127.0.0.1", server.server_port, timeout=5)

                def fail_caller():
                    try:
                        try:
                            raise original
                        finally:
                            server.shutdown()
                            closing.set()
                            server.server_close()
                            serving.join(timeout=5)
                    except BaseException as error:
                        outcomes.append(error)
                    finally:
                        closed.set()

                cleanup = threading.Thread(target=fail_caller)
                try:
                    client.request("GET", "/")
                    self.assertTrue(entered.wait(5))
                    if handler_error:
                        client.close()
                    cleanup.start()
                    self.assertTrue(closing.wait(5))
                    self.assertFalse(closed.wait(.05), "fixture closed with a live request")
                    release.set()
                    cleanup.join(timeout=5)
                    self.assertFalse(cleanup.is_alive())
                    self.assertFalse(serving.is_alive())
                    self.assertFalse(workers[0].is_alive())
                    self.assertEqual(outcomes, [original])
                    if handler_error:
                        self.assertEqual(len(errors), 1)
                        self.assertIsInstance(errors[0], BrokenPipeError)
                    else:
                        self.assertEqual(errors, [])
                        self.assertEqual(client.getresponse().status, 204)
                finally:
                    release.set()
                    client.close()
                    if cleanup.ident is not None:
                        cleanup.join(timeout=5)
                    server.shutdown()
                    server.server_close()
                    serving.join(timeout=5)


if __name__ == "__main__":
    unittest.main()
