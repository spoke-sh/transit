"""Synthetic captures exercise the offline verifier without running Transit."""
import json
from pathlib import Path
import tempfile
import unittest

from runner import capture
from storage.tables import recovery_runs as runs


LOCK = "e" * 64
SOURCE = dict(revision=runs.ORIGINAL.revision, dirty=False, toolchain=dict(flake_lock_sha256=LOCK))
LANE = "interfaces-sql"
TASKS = ["test::first", "test::sql-sessions"]
ENVIRONMENT = {"shell": "default", "prepare": [["just", "ci::dependencies"]]}


def decisions(parameterized):
    outcomes = [
        ("insert", 1, [1, 1]), ("insert", 2, [1, 1]), ("update", 2, [1, 1]),
        ("update", 2, [1, 0]), ("update", 2, [2, 1]), ("update", 2, [0, 0]),
        ("delete", 2, [0, 0]), ("insert", 2, None), ("delete", 1, [1, 1]),
        ("insert", 2, [1, 1]), ("insert", 3, [1, 1]),
    ]
    return dict(profile="installed-sql-table-decisions", parameterized=parameterized,
                source=SOURCE.copy(), definition=runs.ORIGINAL.definition,
                node=dict(path="transit-token-contention-node", bytes=4, sha256="a" * 64),
                gateway=dict(path="transit", bytes=5, sha256="b" * 64),
                phases=dict(submit=dict(appends=11, file_syncs=1, immutable_puts=1), retry=dict(appends=0)),
                foreground_catalog=0, lost_replies=11, pending_scan=True, control_settlements=1,
                background_table_settlements=0, definition_refusals=dict(fresh=4, existing=6),
                decisions=[dict(token_byte=i, id=i + 1, action=action, data_operation=100 + i, live_rows=live,
                                position=dict(partition=2, next_lsn=i + 1), counts=counts,
                                rejection=None if counts else "duplicate_key")
                           for i, (action, live, counts) in enumerate(outcomes, 1)])


def truncate():
    return dict(profile="installed_table_truncate", original_counts=[2, 2], retained_rows=[2, 0],
                recovered_rows=[[3]], charged_decisions=13, stale_resets=3, lost_replies=1,
                denied_publication=True, denied_disclosure=True, stale_handle_rejected=True,
                postgres=True, mysql=True, console=True,
                binaries=dict(node=dict(path="transit-token-contention-node", bytes=4, sha256="a" * 64),
                              catalog=dict(path="transit-sql-catalog-proof", bytes=3, sha256="c" * 64),
                              ledger=dict(path="transit-sql-gateway-proof", bytes=6, sha256="d" * 64),
                              configuration_host=dict(path="transit-configuration-probe", bytes=8, sha256="e" * 64),
                              **{role: dict(path="transit", bytes=5, sha256="b" * 64)
                                 for role in ("gateway", "host", "console")}))


def race(winner):
    partition, position, action, catalog, table = {
        "a": ("2", 2, "row_delta", "13", "2"),
        "b": ("3", 2, "row_delta", "13", "2"),
        "q": ("1", 13, "catalog_ddl", "14", "1"),
    }[winner]
    return [["acquired", "720001"], ["slot", "720001", "0"],
            ["attempt", partition, str(position), action], ["paused"], ["blocked", "720002"],
            ["append", partition, str(position + 1), action], ["exit", "720001", catalog, table],
            ["acquired", "720002"], ["slot", "720002", "0"], ["exit", "720002", catalog, table]]


def interruptions(action):
    for point, barriers in (("before", 0), ("partial", 0), ("written", 0), ("synced", 1),
                            ("temporary", 2), ("replaced", 3), ("returned", 4), ("fail_sync", 0)):
        events = race("a")[:4 if point == "fail_sync" else 5]
        events.append(["frame", "2", "2", "0", "256", "a" * 64, "160", "b" * 64])
        if point == "fail_sync":
            events.extend([["failed-sync"], ["poisoned"], ["exit", "720001"]])
        events.extend([[step] for step in ["segment-sync", "meta-sync", "replaced", "publish-sync"][:barriers]])
        events.append(["stop", point])
        recovery = [["wal-directory-sync"]]
        if point not in ("before", "replaced", "returned"):
            recovery.insert(0, ["recovered-segment-sync"])
        errors = {"written": ["InputOutput"], "returned": ["CorruptWalFrame", "WalHistoryMissing"]}
        yield dict(profile="installed-append-interruption", point=point, events=events, recovery=recovery,
                   inputs_sha256=("a" if action == "insert" else "b") * 64,
                   frontier=3 if barriers >= 3 else 2, operation_id=4, rejected_opens=errors.get(point, []),
                   suffix_bytes={"before": 0, "partial": 160}.get(point, 256),
                   decisions=dict(table=1, catalog=0, retry=0), recovered_before_retry=point not in ("before", "partial"),
                   rebuild_killed=point == "returned", **(dict(action=action) if action else {}))


def direct_rows(merged):
    for order in ("aq", "qa", "ab", "ba"):
        queue = order == "qa"
        yield dict(profile="installed-token-contention", order=order, events=race(order[0]),
                   decisions=dict(table=int(not queue), catalog=int(queue), retry=0),
                   settlement_partitions=[1, 5] if queue else [], dropped=1, restarts=4,
                   account_usage=[dict(account=61, operations=17, pending=10), dict(account=62, operations=1, pending=0)],
                   history_pages=[[61, False, None, list(range(1, 9)), 8], [61, False, 8, list(range(9, 17)), 16],
                                  [61, False, 16, [17], None], [61, True, None, [1, 5, 6, 8, 10, 11, 12, 14], 14],
                                  [61, True, 14, [15, 17], None], [62, False, None, [1], None], [62, True, None, [], None]])
    for action in (("insert", "truncate") if merged else (None,)):
        yield from interruptions(action)
    yield dict(profile="installed-token-retention", owners=67, operations=70, pending=2, decision=5, trim_floor=11,
               inventory=dict(pages=9, seen=65), checkpoints=[4, 11, 18] if merged else [4, 11],
               stages=["suffix", "maintained"] + (["cleared"] * 2 if merged else []) +
                      ["renamed", "dropped", "reused", "reused", "reused", "grown"],
               rejected_opens=["MissingDataIndexObject", "ObjectDigestMismatch", "WalHistoryMissing"],
               sweeps=[dict(epoch=n, retained_objects=3, reclaimed_objects=1, reclaimed_bytes=4) for n in (1, 2)],
               **(dict(truncate_position=14) if merged else {}))
    pools = {name: dict(memory=dict(used=1, peak=2, limit=limit), refusals=0)
             for name, limit in zip(("total", "control", "data", "maintenance", "collection"), (8, 2, 2, 2, 2))}
    yield dict(profile="installed-token-capacity", case="memory", refusal="OutOfMemory", restored=True,
               memory=[dict(partitions=n, startup=pools, reconciled=pools, resident_peak=1, resident_limit=2)
                       for n in (1, 67)])
    yield dict(profile="installed-token-capacity", case="account", limits=["operations", "bytes", "pending"],
               released=dict(transactions=0, pending=1))
    for case in ("connect", "table"):
        yield dict(profile="installed-token-capacity", case=case, revoked=case, recovered=True,
                   buffered=["commit_table", "lookup", "operation", "list"])
    for case in ("aq", "qa"):
        yield dict(profile="installed-token-capacity", case=case, winner=case[0], race=race(case[0]),
                   catalog_limit=4, lost_replies=1)
    sql = decisions(False)
    for item in sql["decisions"]:
        item["id"] -= 1
        item["position"]["next_lsn"] += 1
    yield dict(profile="installed-direct-table-decisions", foreground_catalog=0, lost_operation=2,
               decisions=sql["decisions"], phases=dict(sql["phases"], refusal=dict(appends=0), reopen=dict(appends=0)),
               disk_refusals=["missing", "directory", "partition", "frame"],
               fresh_and_recovered_refusals=[prefix + reason for prefix in ("", "key.", "intent.table.", "intent.table.binding.")
                                             for reason in ("missing", "retired")])


def stage(directory, index, content):
    path = directory / f"{index:03}.log"
    path.write_bytes(content)
    diagnostics = dict(artifact=capture.identity(path), bytes=len(content), retained_bytes=len(content), omitted_bytes=0)
    return dict(completed=True, exit_code=0, log=path.name, diagnostics=diagnostics)


class LaneCapture(unittest.TestCase):
    lane = LANE
    tasks = TASKS
    build = runs.ORIGINAL

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.run = self.root / "runs" / (self.lane + "-example")
        self.run.mkdir(parents=True)
        (self.run.parent / "zig-dependencies-example").mkdir()
        prep = self.root / "preparation"
        prep.mkdir()
        shell = ["nix", "develop", ".#default", "--option", "eval-cache", "false", "--command"]
        env = [*shell, "env", "TMPDIR=/tmp/example"]
        commands = [
            ("clone", ["git", "clone", "--quiet", "--local", "--no-hardlinks", "--no-checkout", "repo", "src"]),
            ("checkout", ["git", "checkout", "--quiet", "--detach", self.build.revision]),
            ("shell", [*shell, "true"]),
            ("dependencies", [*env, "just", "ci::dependencies"]),
            ("checks", [*env, "python3", "-B", "tests/runner/ci.py", self.lane]),
        ]
        source = dict(SOURCE, revision=self.build.revision)
        self.prep = dict(source, completed=True, selection=self.lane, shell="default", phases=[
            dict(stage(prep, i, b""), phase=name, command=cmd) for i, (name, cmd) in enumerate(commands, 1)])
        self.meta = dict(source, completed=True, tier=self.lane, selection=None, run_directory="runs/" + self.run.name,
                         active_task=None, result_count=len(self.tasks), expected_tasks=self.tasks)
        self.results = [dict(stage(self.run, i, b""), lane=self.lane, task=t, command=["just", t])
                        for i, t in enumerate(self.tasks, 1)]

    def verify(self, inventory=None, build=None):
        if inventory is None:
            inventory = {"lanes": {self.lane: self.tasks}, "environments": {self.lane: ENVIRONMENT}}
        capture.write_json(self.root / "preparation.json", self.prep)
        capture.write_json(self.run / "meta.json", self.meta)
        capture.write_json(self.run / "results.json", self.results)
        return runs.inspect_lane(self.root, self.lane, inventory, LOCK, build or self.build)

    def fail_last_task(self):
        self.prep["completed"] = False
        self.prep["phases"][-1]["exit_code"] = 1
        self.meta["completed"] = False
        self.results[-1]["exit_code"] = 1
        ci = self.root / "src/.cache/ci"
        ci.mkdir(parents=True)
        self.run.parent.rename(ci / "runs")
        self.run = ci / "runs" / self.run.name

    def write_records(self, task, rows):
        content = b'other checks\n{"profile": "unrelated"}\n'
        content += b"".join(json.dumps(row).encode() + b"\n" for row in rows)
        index = self.tasks.index(task)
        self.results[index].update(stage(self.run, index + 1, content))


class RecoveryRuns(LaneCapture):
    def setUp(self):
        super().setUp()
        self.rows = [decisions(False), decisions(True)]
        self.write_log()

    def write_log(self):
        self.write_records(runs.SQL, self.rows)

    def merged_sql(self, build=runs.MERGED):
        self.prep["revision"] = self.meta["revision"] = build.revision
        self.prep["phases"][1]["command"][-1] = build.revision
        # No dependency on the order in which Zig runs the installations.
        self.rows.insert(0, truncate())
        for row in self.rows:
            row.update(source=dict(SOURCE, revision=build.revision), definition=build.definition)
        self.write_log()

    def test_matching_definitions_do_not_make_the_sql_captures_interchangeable(self):
        self.merged_sql(runs.ADMITTED)
        report = self.verify(build=runs.ADMITTED)
        self.assertEqual(report["reset_cases"], ["installed_table_truncate"])
        with self.assertRaisesRegex(ValueError, "source"):
            self.verify(build=runs.MERGED)
        self.rows[1]["source"]["revision"] = runs.MERGED.revision
        self.write_log()
        with self.assertRaisesRegex(ValueError, "source"):
            self.verify(build=runs.ADMITTED)

    def test_merged_sql_requires_exact_build_and_separate_reset_summary(self):
        with self.assertRaisesRegex(ValueError, "source"):
            self.verify(build=runs.MERGED)
        self.merged_sql()
        with self.assertRaisesRegex(ValueError, "source"):
            self.verify()
        report = self.verify(build=runs.MERGED)
        self.assertEqual(report["reset_cases"], ["installed_table_truncate"])
        self.assertEqual(len(report["cases"]), 2)
        self.assertEqual(report["reset_binaries"], self.rows[0]["binaries"])
        self.rows[0] = self.rows[1]
        self.write_log()
        with self.assertRaisesRegex(ValueError, "duplicate"):
            self.verify(build=runs.MERGED)
        self.rows.pop(0)
        self.write_log()
        with self.assertRaisesRegex(ValueError, "missing cases.*installed_table_truncate"):
            self.verify(build=runs.MERGED)

    def test_reset_rejections_even_with_valid_capture_digests(self):
        self.merged_sql()
        row = self.rows[0]
        binaries = row["binaries"]
        for record, field, value, reason in [
            (self.prep["phases"][1], "command", ["git", "checkout", "--quiet", "--detach", runs.ORIGINAL.revision], "checkout"),
            (row["source"], "revision", runs.ORIGINAL.revision, "source"),
            (row, "definition", runs.ORIGINAL.definition, "definition"),
            (binaries["node"], "sha256", "f" * 64, "conflicting binaries"),
            (binaries["host"], "bytes", 6, "conflicting reset"),
            (binaries["ledger"], "path", "transit", "binary identity"),
            (binaries["configuration_host"], "sha256", "invalid", "binary identity"),
            (row, "binaries", dict(binaries, extra=binaries["host"]), "roles"),
            (row, "original_counts", [1, 1], "counts"),
            (row, "retained_rows", [2, False], "rows"),
            (row, "recovered_rows", [[2]], "rows"),
            (row, "lost_replies", True, "lost_replies"),
            (row, "charged_decisions", 12, "charged_decisions"),
            (row, "stale_resets", 2, "stale_resets"),
            *((row, key, False, key) for key in ("denied_publication", "denied_disclosure",
                                                "console", "mysql", "postgres", "stale_handle_rejected")),
        ]:
            with self.subTest(field=field):
                original = record[field]
                record[field] = value
                self.write_log()
                with self.assertRaisesRegex(ValueError, reason):
                    self.verify(build=runs.MERGED)
                record[field] = original

    def test_failed_session_with_reset_cannot_contribute_cases(self):
        self.merged_sql()
        self.fail_last_task()
        report = self.verify(build=runs.MERGED)
        self.assertFalse(report["completed"])
        self.assertNotIn("reset_cases", report)
        self.assertNotIn("cases", report)

    def test_complete(self):
        report = self.verify()
        self.assertTrue(report["completed"])
        self.assertEqual(report["passed_tasks"], 2)
        self.assertEqual(report["binaries"][1], self.rows[0]["gateway"])
        self.assertEqual(report["cases"], ["installed-sql-table-decisions/False", "installed-sql-table-decisions/True"])
        self.assertEqual(report["sha256"]["002.log"], self.results[1]["diagnostics"]["artifact"]["sha256"])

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
        inventory = {"lanes": {LANE: tasks}, "environments": {LANE: ENVIRONMENT}}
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
        row = next(r for r in interruptions(None) if r["point"] == "partial")
        runs.check_interruption(row, "partial")
        with self.assertRaises(AssertionError):
            runs.check_interruption(row, "written")
        with self.assertRaisesRegex(ValueError, "barriers"):
            runs.check_interruption(dict(row, recovery=[["wal-directory-sync"]]), "partial")
        with self.assertRaisesRegex(ValueError, "recovery"):
            runs.check_interruption(dict(row, recovered_before_retry=True), "partial")

    def test_direct_inventory_requires_distinct_schedules(self):
        profiles = runs.profiles(runs.DIRECT, runs.ORIGINAL)
        self.assertEqual([len(cases) for field, cases, check in profiles.values()], [4, 8, 1, 6, 1])
        row = dict(profile="installed-token-capacity", source=SOURCE, definition=runs.ORIGINAL.definition,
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

    def direct(self, rows, build=runs.MERGED):
        path = self.run / "001.log"
        tools = [self.rows[0]["node"], dict(path="transit-direct-table-proof", bytes=7, sha256="f" * 64)]
        with path.open("w") as log:
            for row in rows:
                print(json.dumps(dict(row, binaries=tools, source=dict(SOURCE, revision=build.revision),
                                      definition=build.definition, passed=True)), file=log)
        return runs.check_cases(path, runs.DIRECT, LOCK, build)

    def test_complete_direct_inventories_cannot_be_interchanged(self):
        original = list(direct_rows(False))
        merged = list(direct_rows(True))
        historical = self.direct(original, runs.ORIGINAL)
        self.assertEqual(len(historical["cases"]), 20)
        self.assertNotIn("reset_cases", historical)
        report = self.direct(reversed(merged))
        self.assertEqual(len(report["cases"]), 20)
        self.assertEqual(len(report["reset_cases"]), 8)
        self.assertIn("installed-append-interruption/truncate/returned", report["reset_cases"])
        self.assertEqual(report["retention"], dict(decision=5, checkpoints=[4, 11, 18], truncate_position=14))
        # Even with relabelled source metadata, the schedule shapes must disagree.
        with self.assertRaisesRegex(ValueError, "unexpected interruption action"):
            self.direct(merged, runs.ORIGINAL)
        with self.assertRaisesRegex(ValueError, "action"):
            self.direct(original)

    def test_merged_interruption_requires_both_actions_at_each_point(self):
        rows = list(direct_rows(True))
        reset = next(r for r in rows if r.get("action") == "truncate" and r["point"] == "partial")
        for field, value, reason in [
            ("action", "insert", "duplicate"), ("action", "reset", "unexpected"),
            ("inputs_sha256", "a" * 64, "reused inputs"), ("recovered_before_retry", True, "recovery"),
            ("recovery", [["wal-directory-sync"]], "barriers"), ("suffix_bytes", 256, "barriers"),
            ("decisions", dict(table=1, catalog=0, retry=1), "retry"),
            ("decisions", dict(table=True, catalog=0, retry=False), "decision"),
            ("events", [event if event[0] != "frame" else [*event[:5], "bad", *event[6:]]
                        for event in reset["events"]], "WAL frame"),
        ]:
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, reason):
                self.direct([dict(row, **{field: value}) if row is reset else row for row in rows])
        rows.remove(reset)
        with self.assertRaisesRegex(ValueError, "missing cases.*truncate.*partial"):
            self.direct(rows)

    def test_merged_retention_requires_both_sides_of_reset(self):
        rows = list(direct_rows(True))
        retained = next(r for r in rows if r["profile"] == "installed-token-retention")
        for field, value in [
            ("checkpoints", [4, 11]), ("checkpoints", [4, 14, 18]), ("checkpoints", [4, 11, 14]),
            ("truncate_position", 10), ("stages", retained["stages"][:2] + retained["stages"][3:]),
            ("sweeps", retained["sweeps"][:1] * 2), ("inventory", dict(pages=9, seen=64)),
        ]:
            with self.subTest(field=field, value=value), self.assertRaisesRegex(ValueError, "retention"):
                self.direct([dict(row, **{field: value}) if row is retained else row for row in rows])


def station_summary(build):
    names = ("small large head begin claim input acquire dispatch draft staged executed decision cleared "
             "poison exception capacity stop stale calls timers_pool services server_services").split()
    principals = [*range(1000, 1018), 1202, 1209, 1210, 1214]
    tools = ("native-authority-fixture", "transit-direct-table-proof", "transit")
    return dict(profile="private_transactional_station", source=dict(SOURCE, revision=build.revision),
                complete=True, passed=True,
                binaries=[dict(path=name, bytes=7, sha256=digest * 64) for name, digest in zip(tools, "abc", strict=True)],
                outcomes=[dict(case=name, worker_sigkill=2 <= i <= 12 or i == 21,
                               owner_sigkill_restarts=2 if i < 18 else 1, replacement_principal=principals[i],
                               original_binding_unchanged=True, passed=True) for i, name in enumerate(names)])


def exchange_records():
    phases = ["retention-prepare", "retention-recover", "lifecycle-gc-setup", "lifecycle-await-expiry",
              "lifecycle-verify-gc", "lifecycle-setup", "conflicts", "growth", "growth-read", "access-prepare"]
    phases.extend(f"access-{kind}-{source}" for kind in ("first", "terminal", "empty")
                  for source in ("metadata", "stream"))
    phases.extend(f"tamper-{kind}" for kind in ("corrupt", "missing", "substitute", "reorder", "prefix", "allocation"))
    records = [dict(capture_phase=name, allocator_peak_bytes=32 * 1024 * 1024, allocator_live_bytes=0)
               for name in phases]
    records.insert(1, dict(capture_collection=dict(phase="complete", aborted=False, reclaimed_objects=1)))
    records.insert(5, dict(lifecycle_collection=dict(phase="complete", aborted=False, reclaimed_objects=3)))
    return records


class StorageRuns(LaneCapture):
    lane = "storage-query"
    tasks = [runs.DIRECT, runs.EXCHANGE, runs.STATION]
    build = runs.ADMITTED

    def setUp(self):
        super().setUp()
        self.station = station_summary(self.build)
        tools = [dict(path="transit-token-contention-node", bytes=9, sha256="d" * 64), self.station["binaries"][1]]
        self.write_records(runs.DIRECT, [dict(row, binaries=tools, source=self.station["source"],
                                             definition=self.build.definition, passed=True) for row in direct_rows(True)])
        self.write_records(runs.EXCHANGE, exchange_records())
        self.write_records(runs.STATION, [self.station])

    def test_storage_coverage_and_task_digests_are_separate(self):
        report = self.verify()
        self.assertEqual((len(report["cases"]), len(report["reset_cases"])), (20, 8))
        self.assertEqual(report["station"]["cases"], [row["case"] for row in self.station["outcomes"]])
        self.assertEqual(report["station"]["binaries"], self.station["binaries"])
        self.assertEqual(report["exchange"]["phases"], [r["capture_phase"] for r in exchange_records()
                                                       if "capture_phase" in r])
        self.assertEqual(report["exchange"]["reclaimed_objects"], {"capture_collection": 1, "lifecycle_collection": 3})
        self.assertEqual(report["exchange"]["allocator_peak_bytes"], 32 * 1024 * 1024)
        for result in self.results:
            self.assertEqual(report["sha256"][result["log"]], result["diagnostics"]["artifact"]["sha256"])

    def test_station_rejects_partial_success_and_conflicting_summaries(self):
        row = self.station
        cases = row["outcomes"]
        for summaries, reason in [
            ([], "exactly one"), ([row, row], "exactly one"),
            ([dict(row, complete=False, outcomes=cases[19:20])], "incomplete"),
            ([dict(row, passed=False)], "failed"),
            ([dict(row, outcomes=cases[19:20])], "inventory"),
            ([dict(row, outcomes=cases[:-1] + cases[19:20])], "inventory"),
            ([dict(row, outcomes=cases[::-1])], "order"),
            ([dict(row, source=SOURCE)], "source"),
            ([dict(row, source=dict(SOURCE, revision=runs.MERGED.revision))], "source"),
            ([dict(row, binaries=row["binaries"][:-1])], "binaries"),
            ([dict(row, binaries=row["binaries"][::-1])], "binary identity"),
        ]:
            self.write_records(runs.STATION, summaries)
            with self.subTest(reason=reason), self.assertRaisesRegex(ValueError, reason):
                self.verify()

    def test_station_rejects_changed_recovery_with_matching_hashes(self):
        for field, value in (("passed", 1), ("original_binding_unchanged", False), ("worker_sigkill", True),
                             ("replacement_principal", 1202), ("owner_sigkill_restarts", True)):
            row = station_summary(self.build)
            row["outcomes"][19][field] = value
            self.write_records(runs.STATION, [row])
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "timers_pool"):
                self.verify()

    def test_failed_station_task_cannot_supply_coverage(self):
        self.fail_last_task()
        report = self.verify()
        self.assertEqual(report["failed_task"], runs.STATION)
        self.assertIn("exchange", report)
        self.assertEqual(len(report["cases"]), 20)
        self.assertNotIn("station", report)

    def test_failed_exchange_and_unreached_station_cannot_supply_coverage(self):
        self.results.pop()
        self.meta["result_count"] = 2
        self.fail_last_task()
        report = self.verify()
        self.assertEqual(report["failed_task"], runs.EXCHANGE)
        self.assertEqual(len(report["cases"]), 20)
        self.assertNotIn("exchange", report)
        self.assertNotIn("station", report)

    def test_reject_truncated_task_logs_with_valid_hashes(self):
        for result in self.results[1:]:
            with self.subTest(task=result["task"]):
                result["diagnostics"]["omitted_bytes"] = 1
                with self.assertRaisesRegex(ValueError, "incomplete .* log"):
                    self.verify()
                result["diagnostics"]["omitted_bytes"] = 0

    def test_exchange_requires_exact_phase_and_collection_order(self):
        rows = exchange_records()
        for records in (rows[3:7], rows[:-1], rows + rows[-1:], rows[:4] + rows[5:],
                        rows[:5] + [rows[1]] + rows[6:], rows[:7] + [rows[8], rows[7]] + rows[9:],
                        rows[:3] + [dict(rows[3], **rows[5])] + rows[4:]):
            self.write_records(runs.EXCHANGE, records)
            with self.assertRaisesRegex(ValueError, "Exchange"):
                self.verify()

    def test_exchange_rejects_unfinished_collection_and_invalid_memory(self):
        rows = exchange_records()
        lifecycle = rows[5]["lifecycle_collection"]
        for row, field, value in [
            (rows[1]["capture_collection"], "reclaimed_objects", 0),
            (lifecycle, "aborted", True), (lifecycle, "aborted", 0),
            (lifecycle, "phase", "mark"), (lifecycle, "reclaimed_objects", 2),
            (rows[3], "allocator_live_bytes", 1), (rows[3], "allocator_live_bytes", False),
            (rows[7], "allocator_peak_bytes", True), (rows[7], "allocator_peak_bytes", 0),
            (rows[-1], "allocator_peak_bytes", 32 * 1024 * 1024 + 1),
        ]:
            with self.subTest(field=field, value=value):
                original = row[field]
                row[field] = value
                self.write_records(runs.EXCHANGE, rows)
                with self.assertRaisesRegex(ValueError, "Exchange"):
                    self.verify()
                row[field] = original


if __name__ == "__main__":
    unittest.main()
