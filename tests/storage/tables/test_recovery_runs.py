"""Synthetic captures exercise the offline verifier without running Transit."""
import json
from pathlib import Path
import tempfile
import unittest

from runner import capture
from storage.tables import recovery_runs as runs


LOCK = "e" * 64
SOURCE = dict(revision=runs.REVISION, dirty=False, toolchain=dict(flake_lock_sha256=LOCK))
LANE = "interfaces-sql"
TASKS = ["test::first", "test::sql-sessions"]
INVENTORY = {"lanes": {LANE: TASKS},
             "environments": {LANE: {"shell": "default", "prepare": [["just", "ci::dependencies"]]}}}


def decisions(parameterized):
    outcomes = [
        ("insert", 1, [1, 1]), ("insert", 2, [1, 1]), ("update", 2, [1, 1]),
        ("update", 2, [1, 0]), ("update", 2, [2, 1]), ("update", 2, [0, 0]),
        ("delete", 2, [0, 0]), ("insert", 2, None), ("delete", 1, [1, 1]),
        ("insert", 2, [1, 1]), ("insert", 3, [1, 1]),
    ]
    return dict(profile="installed-sql-table-decisions", parameterized=parameterized,
                source=SOURCE.copy(), definition=runs.DEFINITION,
                node=dict(path="transit-token-contention-node", bytes=4, sha256="a" * 64),
                gateway=dict(path="transit", bytes=5, sha256="b" * 64),
                phases=dict(submit=dict(appends=11, file_syncs=1, immutable_puts=1), retry=dict(appends=0)),
                foreground_catalog=0, lost_replies=11, pending_scan=True, control_settlements=1,
                background_table_settlements=0, definition_refusals=dict(fresh=4, existing=6),
                decisions=[dict(token_byte=i, id=i + 1, action=action, data_operation=100 + i, live_rows=live,
                                position=dict(partition=2, next_lsn=i + 1), counts=counts,
                                rejection=None if counts else "duplicate_key")
                           for i, (action, live, counts) in enumerate(outcomes, 1)])


def stage(directory, index, content):
    path = directory / f"{index:03}.log"
    path.write_bytes(content)
    diagnostics = dict(artifact=capture.identity(path), bytes=len(content), retained_bytes=len(content), omitted_bytes=0)
    return dict(completed=True, exit_code=0, log=path.name, diagnostics=diagnostics)


class RecoveryRuns(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.run = self.root / "runs" / (LANE + "-example")
        self.run.mkdir(parents=True)
        (self.run.parent / "zig-dependencies-example").mkdir()
        prep = self.root / "preparation"
        prep.mkdir()
        shell = ["nix", "develop", ".#default", "--option", "eval-cache", "false", "--command"]
        env = [*shell, "env", "TMPDIR=/tmp/example"]
        commands = [
            ("clone", ["git", "clone", "--quiet", "--local", "--no-hardlinks", "--no-checkout", "repo", "src"]),
            ("checkout", ["git", "checkout", "--quiet", "--detach", runs.REVISION]),
            ("shell", [*shell, "true"]),
            ("dependencies", [*env, "just", "ci::dependencies"]),
            ("checks", [*env, "python3", "-B", "tests/runner/ci.py", LANE]),
        ]
        self.prep = dict(SOURCE, completed=True, selection=LANE, shell="default", phases=[
            dict(stage(prep, i, b""), phase=name, command=cmd) for i, (name, cmd) in enumerate(commands, 1)])
        self.meta = dict(SOURCE, completed=True, tier=LANE, selection=None, run_directory="runs/" + self.run.name,
                         active_task=None, result_count=2, expected_tasks=TASKS)
        self.rows = [decisions(False), decisions(True)]
        self.results = [dict(stage(self.run, i, b""), lane=LANE, task=t, command=["just", t])
                        for i, t in enumerate(TASKS, 1)]
        self.write_log()

    def write_log(self):
        content = b'other checks\n{"profile": "unrelated"}\n'
        content += b"".join(json.dumps(row).encode() + b"\n" for row in self.rows)
        self.results[1].update(stage(self.run, 2, content))

    def verify(self, inventory=INVENTORY):
        capture.write_json(self.root / "preparation.json", self.prep)
        capture.write_json(self.run / "meta.json", self.meta)
        capture.write_json(self.run / "results.json", self.results)
        return runs.inspect_lane(self.root, LANE, inventory, LOCK)

    def test_complete(self):
        report = self.verify()
        self.assertTrue(report["completed"])
        self.assertEqual(report["passed_tasks"], 2)
        self.assertEqual(report["binaries"][1], self.rows[0]["gateway"])
        self.assertEqual(report["cases"], ["installed-sql-table-decisions/False", "installed-sql-table-decisions/True"])
        self.assertEqual(report["sha256"]["002.log"], self.results[1]["diagnostics"]["artifact"]["sha256"])

    def fail_last_task(self):
        self.prep["completed"] = False
        self.prep["phases"][-1]["exit_code"] = 1
        self.meta["completed"] = False
        self.results[-1]["exit_code"] = 1
        ci = self.root / "src/.cache/ci"
        ci.mkdir(parents=True)
        self.run.parent.rename(ci / "runs")
        self.run = ci / "runs" / self.run.name

    def test_failed_session_cannot_contribute_cases_even_with_both_records(self):
        self.fail_last_task()
        report = self.verify()
        self.assertFalse(report["completed"])
        self.assertEqual(report["failed_task"], runs.SQL)
        self.assertEqual(report["passed_tasks"], 1)
        self.assertNotIn("cases", report)
        self.assertNotIn("binaries", report)

    def test_later_timeout_keeps_table_diagnostics_without_passing_the_lane(self):
        failed = "test::later"
        tasks = [*TASKS, failed]
        inventory = dict(INVENTORY, lanes={LANE: tasks})
        self.meta.update(result_count=3, expected_tasks=tasks)
        self.results.append(dict(stage(self.run, 3, b"timeout"), lane=LANE, task=failed, command=["just", failed]))
        self.fail_last_task()
        report = self.verify(inventory)
        self.assertFalse(report["completed"])
        self.assertEqual(report["failed_task"], failed)
        self.assertEqual(report["passed_tasks"], 2)
        self.assertEqual(len(report["cases"]), 2)
        (self.run / "003.log").write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "damaged"):
            self.verify(inventory)
        self.results[-1]["exit_code"] = 0
        with self.assertRaisesRegex(ValueError, "failed task"):
            self.verify(inventory)

    def test_capture_identity_and_preparation(self):
        for record, field, value, reason in [
            (self.prep, "dirty", True, "dirty"), (self.meta, "revision", "foreign", "source"),
            (self.prep, "toolchain", {"flake_lock_sha256": "foreign"}, "lock"),
            (self.prep["phases"][3], "exit_code", 1, "failed preparation"),
            (self.prep["phases"][4], "command", ["true"], "preparation command"),
            (self.meta, "selection", ["test::sql-sessions"], "scoped"),
            (self.meta, "expected_tasks", TASKS[1:], "inventory"),
            (self.results[1]["diagnostics"], "omitted_bytes", 1, "incomplete"),
        ]:
            with self.subTest(field=field):
                original = record[field]
                record[field] = value
                with self.assertRaisesRegex(ValueError, reason):
                    self.verify()
                record[field] = original

    def test_failed_task_or_tampered_artifact(self):
        self.results[0]["exit_code"] = 1
        with self.assertRaises(AssertionError):
            self.verify()
        self.results[0]["exit_code"] = 0
        (self.run / "001.log").write_bytes(b"changed")
        with self.assertRaises(AssertionError):
            self.verify()

    def test_wrong_order_even_if_the_capture_agrees_with_itself(self):
        self.meta["expected_tasks"] = TASKS[::-1]
        self.results.reverse()
        with self.assertRaisesRegex(ValueError, "inventory"):
            self.verify()

    def test_two_attempts_cannot_supply_one_lane(self):
        (self.run.parent / (LANE + "-second")).mkdir()
        with self.assertRaisesRegex(ValueError, "exactly one"):
            self.verify()

    def test_ambiguous_fields(self):
        text = json.dumps(self.rows[0]).replace('"appends": 0', '"appends": 1, "appends": 0')
        self.results[1].update(stage(self.run, 2, text.encode()))
        with self.assertRaisesRegex(ValueError, "duplicate JSON field"):
            self.verify()

    def test_duplicate_cannot_replace_missing_parameterized_installation(self):
        self.rows[1] = decisions(False)
        self.write_log()
        with self.assertRaisesRegex(ValueError, "duplicate"):
            self.verify()
        self.rows.pop()
        self.write_log()
        with self.assertRaisesRegex(ValueError, "missing cases.*True"):
            self.verify()

    def test_conflicting_evidence_even_when_log_hash_matches(self):
        row = self.rows[1]
        for record, field, value, reason in [
            (row["source"], "revision", "foreign", "source"),
            (row, "definition", "foreign", "definition"),
            (row["node"], "sha256", "c" * 64, "binaries"),
            (row, "parameterized", 1, "unexpected"),
            (row["decisions"][3], "counts", [1, 1], "token 4"),
            (row["decisions"][3], "counts", [True, False], "token 4"),
            (row["decisions"][7], "rejection", None, "token 8"),
            (row["phases"]["retry"], "appends", 1, "append count"),
            (row, "pending_scan", False, "settlement"),
            (row, "lost_replies", 10, "lost replies"),
        ]:
            with self.subTest(field=field):
                original = record[field]
                record[field] = value
                self.write_log()
                with self.assertRaisesRegex(ValueError, reason):
                    self.verify()
                record[field] = original

    def test_interruption_requires_the_actual_fault_and_recovery(self):
        row = dict(events=[["acquired", "720001"], ["slot", "720001", "0"],
                           ["attempt", "2", "2", "row_delta"], ["paused"], ["blocked", "720002"],
                           ["frame", "2", "2", "0", "256", "a" * 64, "160", "b" * 64], ["stop", "partial"]],
                   frontier=2, operation_id=4, suffix_bytes=160,
                   recovery=[["recovered-segment-sync"], ["wal-directory-sync"]],
                   decisions=dict(table=1, catalog=0, retry=0), recovered_before_retry=False,
                   rebuild_killed=False, rejected_opens=[])
        runs.check_interruption(row, "partial")
        with self.assertRaises(AssertionError):
            runs.check_interruption(row, "written")
        with self.assertRaisesRegex(ValueError, "barriers"):
            runs.check_interruption(dict(row, recovery=[["wal-directory-sync"]]), "partial")
        with self.assertRaisesRegex(ValueError, "recovery"):
            runs.check_interruption(dict(row, recovered_before_retry=True), "partial")

    def test_direct_inventory_requires_distinct_schedules(self):
        profiles = runs.PROFILES[runs.DIRECT]
        self.assertEqual([len(cases) for field, cases, check in profiles.values()], [4, 8, 1, 6, 1])
        row = dict(profile="installed-token-capacity", source=SOURCE, definition=runs.DEFINITION,
                   binaries=[self.rows[0]["node"], dict(path="transit-direct-table-proof", bytes=7, sha256="f" * 64)],
                   case="connect", revoked="connect", recovered=True, passed=True,
                   buffered=["commit_table", "lookup", "operation", "list"])
        path = self.run / "001.log"
        path.write_text((json.dumps(row) + "\n") * 2)
        with self.assertRaisesRegex(ValueError, "duplicate installed-token-capacity/connect"):
            runs.check_cases(path, runs.DIRECT, LOCK)
        path.write_text(json.dumps(dict(row, case="table")))
        with self.assertRaisesRegex(ValueError, "missing revocation"):
            runs.check_cases(path, runs.DIRECT, LOCK)


if __name__ == "__main__":
    unittest.main()
