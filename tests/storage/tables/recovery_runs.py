"""Check complete local Table recovery captures against a selected, frozen Transit build."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
from typing import NamedTuple

from runner import capture
from runner.paths import ROOT
from storage.tables import append_interruption, token_capacity, token_decisions


# The reviewer selects the proof inputs. Neither the capture nor the verifier
# checkout can choose the source, definition or required schedules.
class Build(NamedTuple):
    revision: str
    definition: str

    def read(self, path):
        return subprocess.check_output(["git", "show", f"{self.revision}:{path}"], cwd=ROOT)


ORIGINAL = Build("cc8817bccb5831254f79da4b1a797e35dbb060d0",
                 "b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7")
MERGED = Build("7ba7b89415272dd81f3b55e43b773d5e17735696",
               "c91aa27a48e682603e99e3017f62d3da6f1eaab3197164394cefd581c8a54908")
# Disk admission changes the tested checkout even though the installed
# schedules and protocol definition are the same.
ADMITTED = Build("5b30b916a6a0466658e66dd11ecc94e404c2a212", MERGED.definition)
RESET_BUILDS = (MERGED, ADMITTED)
BUILDS = {build.revision: build for build in (ORIGINAL, *RESET_BUILDS)}
DIRECT = "test::direct-table-service"
SQL = "test::sql-sessions"
STATION = "test::station-transaction"
EXCHANGE = "test::exchange-storage"
TASKS = {"storage-query": DIRECT, "interfaces-sql": SQL}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unique_fields(pairs):
    record = dict(pairs)
    require(len(record) == len(pairs), "ambiguous duplicate JSON field")
    return record


def read_record(path):
    return json.loads(path.read_bytes(), object_pairs_hook=unique_fields)


def check_source(source, lock, build):
    require(source["revision"] == build.revision and source["dirty"] is False, "wrong or dirty Transit source")
    require(source["toolchain"]["flake_lock_sha256"] == lock, "wrong flake lock")


def check_preparation(root, lane, environment, lock, build):
    preparation = read_record(root / "preparation.json")
    check_source(preparation, lock, build)
    complete = preparation["completed"]
    require(type(complete) is bool and preparation["selection"] == lane and
            preparation["shell"] == environment["shell"], "incomplete or mismatched preparation")
    phases = preparation["phases"]
    steps = ["clone", "checkout", "shell", *["dependencies"] * len(environment["prepare"]), "checks"]
    require([p["phase"] for p in phases] == steps, "wrong preparation phases")
    require(phases[0]["command"][:-2] == ["git", "clone", "--quiet", "--local", "--no-hardlinks", "--no-checkout"]
            and phases[1]["command"] == ["git", "checkout", "--quiet", "--detach", build.revision], "wrong checkout")
    shell = ["nix", "develop", ".#" + environment["shell"], "--option", "eval-cache", "false", "--command"]
    require(phases[2]["command"] == [*shell, "true"], "wrong shell")
    commands = [*environment["prepare"], ["python3", "-B", "tests/runner/ci.py", lane]]
    for phase, command in zip(phases[3:], commands, strict=True):
        args = phase["command"]
        require(args[:len(shell) + 1] == [*shell, "env"] and args[len(shell) + 1].startswith("TMPDIR=") and
                args[len(shell) + 2:] == command, "wrong preparation command")
    for index, phase in enumerate(phases, 1):
        success = phase["phase"] != "checks" or complete
        require(phase["completed"] is True and type(phase["exit_code"]) is int and
                (phase["exit_code"] == 0) == success, "failed preparation phase or conflicting status")
        name = f"{index:03}.log"
        require(phase["log"] == name and phase["diagnostics"]["artifact"] ==
                capture.identity(root / "preparation" / name), "damaged preparation log")
    return complete


def inspect_lane(root, lane, inventory, lock, build=ORIGINAL):
    require(__debug__, "verification requires Python assertions")
    complete = check_preparation(root, lane, inventory["environments"][lane], lock, build)
    # ci_clean copies successful runs out of the checkout. A stopped run
    # remains in place and can only supply diagnostics about its prefix.
    ci = root if complete else root / "src/.cache/ci"
    # Dependency preparation has its own sibling directory under runs/.
    runs = list((ci / "runs").glob(lane + "-*"))
    require(len(runs) == 1, f"expected exactly one {lane} capture")
    run = runs[0]
    meta = read_record(run / "meta.json")
    check_source(meta, lock, build)
    require(meta["completed"] is complete and meta["active_task"] is None and meta["tier"] == lane and
            meta["selection"] is None and meta["run_directory"] == str(run.relative_to(ci)),
            "incomplete, wrong or scoped lane")
    tasks = inventory["lanes"][lane]
    require(meta["expected_tasks"] == tasks, "wrong task inventory")
    # capture.verify also handles check-module reports. Only accept its CI path here.
    require(not (run / "report.json").exists(), "unexpected check report in lane")
    results = read_record(run / "results.json")
    if complete:
        capture.verify(run)
    else:
        require(0 < len(results) == meta["result_count"] <= len(tasks) and
                results[-1]["exit_code"] != 0 and all(r["exit_code"] == 0 for r in results[:-1]),
                "expected an executed prefix ending in one failed task")
    files = [root / "preparation.json", run / "meta.json", run / "results.json"]
    passed = len(results) if complete else len(results) - 1
    report = {"completed": complete, "expected_tasks": len(tasks), "passed_tasks": passed}
    for index, row in enumerate(results, 1):
        task = tasks[index - 1]
        require(row["completed"] is True and row["lane"] == lane and row["command"] == ["just", task] and
                row["task"] == task and type(row["exit_code"]) is int and
                row["log"] == row["diagnostics"]["artifact"]["path"] == f"{index:03}.log",
                f"wrong task or log for {task}")
        log = row["diagnostics"]
        path = run / row["log"]
        if not complete:
            require(capture.identity(path) == log["artifact"], f"damaged {task} log")
        if row["exit_code"] != 0:
            report.update(failed_task=task, exit_code=row["exit_code"])
            files.append(path)
        elif task == TASKS[lane] or (build in RESET_BUILDS and task in (STATION, EXCHANGE)):
            require(type(log["omitted_bytes"]) is int and log["omitted_bytes"] == 0 and
                    log["bytes"] == log["retained_bytes"] == log["artifact"]["bytes"],
                    f"incomplete {task} log")
            if task == STATION:
                report["station"] = check_station(path, lock, build)
            elif task == EXCHANGE:
                report["exchange"] = check_exchange(path)
            else:
                report.update(check_cases(path, task, lock, build))
            files.append(path)
    report["sha256"] = {path.name: capture.identity(path)["sha256"] for path in files}
    return report


def check_decisions(row, sql):
    expected = token_decisions.cases()
    phases = row["phases"]
    appends = [row["foreground_catalog"], phases["submit"]["appends"], phases["retry"]["appends"]]
    require(all(type(n) is int for n in appends) and appends == [0, 11, 0],
            "unexpected Table, Catalog or retry append count")
    require(phases["submit"]["file_syncs"] > 0 and phases["submit"]["immutable_puts"] > 0,
            "missing physical submit evidence")
    if sql:
        require(row["pending_scan"] is True and row["control_settlements"] == 1 and
                row["lost_replies"] == 11 and row["background_table_settlements"] == 0,
                "missing lost replies or incorrect background settlement")
        require(row["definition_refusals"] == {"fresh": 4, "existing": 6}, "missing SQL definition refusal")
    else:
        require(phases["refusal"]["appends"] == phases["reopen"]["appends"] == 0 and
                row["lost_operation"] == 2, "unexpected direct recovery")
        require(row["disk_refusals"] == ["missing", "directory", "partition", "frame"] and
                row["fresh_and_recovered_refusals"] == [
                    prefix + variant for prefix in ("", "key.", "intent.table.", "intent.table.binding.")
                    for variant in ("missing", "retired")], "missing direct definition refusal")
    decisions = row["decisions"]
    require(len(decisions) == len(expected) == 11, "missing Table decision")
    operations = [d["data_operation"] for d in decisions]
    require(all(type(op) is int and op > 0 for op in operations) and len(set(operations)) == 11,
            "invalid or duplicate data operation")
    for i, (actual, case) in enumerate(zip(decisions, expected), 1):
        counts = case["counts"]
        if counts is not None:
            require(isinstance(actual["counts"], list) and all(type(n) is int for n in actual["counts"]),
                    f"invalid counts for token {i}")
        require(actual["token_byte"] == i and actual["id"] == i + int(sql) and
                actual["action"] == case["sql"].split()[0].lower() and
                actual["position"] == dict(partition=2, next_lsn=i + (1 if sql else 2)) and
                actual["live_rows"] == len(case["rows"]) and
                actual["counts"] == (list(counts) if counts else None) and
                actual["rejection"] == ("duplicate_key" if counts is None else None),
                f"wrong Table outcome for token {i}")


def check_race(events, order):
    # The installed schedules start with 13 Catalog records and two per Table.
    partition = {"q": "1", "a": "2", "b": "3"}[order[0]]
    queue = partition == "1"
    kind = "catalog_ddl" if queue else "row_delta"
    end = ["14", "1"] if queue else ["13", "2"]
    require(events == [
        ["acquired", "720001"], ["slot", "720001", "0"],
        ["attempt", partition, "13" if queue else "2", kind], ["paused"], ["blocked", "720002"],
        ["append", partition, "14" if queue else "3", kind], ["exit", "720001", *end],
        ["acquired", "720002"], ["slot", "720002", "0"], ["exit", "720002", *end]
    ], "wrong lock contention or append")


def check_appends(row, queue=False):
    counts = row["decisions"]
    require(counts == dict(table=int(not queue), catalog=int(queue), retry=0) and
            all(type(n) is int for n in counts.values()), "incorrect decision or retry append count")


def check_contention(row, order):
    queue = order == "qa"
    check_race(row["events"], order)
    check_appends(row, queue)
    require(row["settlement_partitions"] == ([1, 5] if queue else []) and
            row["dropped"] == 1 and row["restarts"] == 4, "incorrect contention winner or retry")
    require([(a["account"], a["operations"], a["pending"]) for a in row["account_usage"]] ==
            [(61, 17, 10), (62, 1, 0)], "wrong account usage")
    require(row["history_pages"] == [
        [61, False, None, list(range(1, 9)), 8], [61, False, 8, list(range(9, 17)), 16],
        [61, False, 16, [17], None], [61, True, None, [1, 5, 6, 8, 10, 11, 12, 14], 14],
        [61, True, 14, [15, 17], None], [62, False, None, [1], None], [62, True, None, [], None]
    ], "wrong account history")


def check_interruption(row, point):
    frame = append_interruption.check_trace(point, row["events"])
    check_appends(row)
    require(128 < int(frame[6]) < int(frame[4]) and int(frame[4]) % 64 == 0 and
            all(re.fullmatch("[0-9a-f]{64}", digest) for digest in (frame[5], frame[7])),
            "invalid full or partial WAL frame")
    suffix = {"before": 0, "partial": int(frame[6])}.get(point, int(frame[4]))
    recovery = [["wal-directory-sync"]]
    if point in ("partial", "written", "synced", "temporary", "fail_sync"):
        recovery.insert(0, ["recovered-segment-sync"])
    require(row["frontier"] == (3 if point in ("replaced", "returned") else 2) and
            row["operation_id"] == 4 and row["suffix_bytes"] == suffix and row["recovery"] == recovery,
            "wrong WAL frontier, suffix or recovery barriers")
    errors = {"written": ["InputOutput"], "returned": ["CorruptWalFrame", "WalHistoryMissing"]}
    require(row["recovered_before_retry"] is (point not in ("before", "partial")) and
            row["rebuild_killed"] is (point == "returned") and
            row["rejected_opens"] == errors.get(point, []), "wrong interrupted append recovery")


def check_retention(row, build):
    stages = ["suffix", "maintained"]
    checkpoints = row["checkpoints"]
    require(all(type(n) is int and n > 0 for n in [*checkpoints, row["decision"], row["trim_floor"]]),
            "invalid retention positions")
    if build in RESET_BUILDS:
        stages.extend(["cleared", "cleared"])
        reset = row["truncate_position"]
        require(len(checkpoints) == 3 and type(reset) is int and checkpoints[1] < reset < checkpoints[2],
                "missing checkpoints around reset")
    else:
        require(len(checkpoints) == 2 and "truncate_position" not in row, "unexpected reset history")
    stages.extend(["renamed", "dropped", "reused", "reused", "reused", "grown"])
    sweeps = row["sweeps"]
    require(len(sweeps) == 2 and all(type(s[key]) is int and s[key] > 0 for s in sweeps
                                     for key in ("epoch", "retained_objects", "reclaimed_objects", "reclaimed_bytes"))
            and sweeps[0]["epoch"] < sweeps[1]["epoch"], "incomplete or repeated retention sweep")
    require(row["inventory"] == dict(pages=9, seen=65) and row["owners"] == 67 and
            row["operations"] == 70 and row["pending"] == 2 and row["trim_floor"] >= row["decision"] and
            row["stages"] == stages and checkpoints[0] < row["decision"] <= checkpoints[1] and
            row["rejected_opens"] == ["MissingDataIndexObject", "ObjectDigestMismatch", "WalHistoryMissing"],
            "incomplete receipt retention")


def check_capacity(row, case):
    if case in ("connect", "table"):
        require(row["revoked"] == case and row["recovered"] is True and
                row["buffered"] == ["commit_table", "lookup", "operation", "list"], "missing revocation")
    elif case in ("aq", "qa"):
        check_race(row["race"], case)
        require(row["winner"] == case[0] and row["catalog_limit"] == 4 and row["lost_replies"] == 1,
                "incorrect final-slot admission")
    elif case == "account":
        require(row["limits"] == ["operations", "bytes", "pending"] and
                row["released"]["transactions"] == 0 and row["released"]["pending"] == 1,
                "incorrect reservation release")
    else:
        require([m["partitions"] for m in row["memory"]] == [1, 67] and
                row["restored"] is True and row["refusal"] == "OutOfMemory", "missing recovery memory control")
        for m in row["memory"]:
            for phase in ("startup", "reconciled"):
                token_capacity.admission({"admission": m[phase]})
            require(0 < m["resident_peak"] <= m["resident_limit"], "resident recovery exceeded budget")


INTERRUPTION = "installed-append-interruption"
RETENTION = "installed-token-retention"
TRUNCATE = "installed_table_truncate"


def check_truncate(row):
    for field, expected in (("charged_decisions", 13), ("stale_resets", 3), ("lost_replies", 1)):
        require(type(row[field]) is int and row[field] == expected, f"incorrect reset count: {field}")
    for field, expected in (("original_counts", [2, 2]), ("retained_rows", [2, 0])):
        require(row[field] == expected and all(type(n) is int for n in row[field]), f"incorrect reset {field}")
    require(row["recovered_rows"] == [[3]] and type(row["recovered_rows"][0][0]) is int, "incorrect recovered rows")
    for field in ("denied_publication", "denied_disclosure", "stale_handle_rejected", "postgres", "mysql", "console"):
        require(row[field] is True, f"missing reset check: {field}")


def profiles(task, build):
    # A case is local to its driver. On reset builds each WAL point
    # occurs twice, once per action. Never match just the first occurrence.
    if task == DIRECT:
        cases = {
            "installed-token-contention": ("order", ("aq", "qa", "ab", "ba"), check_contention),
            INTERRUPTION: ("point", append_interruption.POINTS, check_interruption),
            RETENTION: (None, (None,), lambda row, _: check_retention(row, build)),
            "installed-token-capacity": ("case", token_capacity.CASES, check_capacity),
            "installed-direct-table-decisions": (None, (None,), lambda row, _: check_decisions(row, False)),
        }
        if build in RESET_BUILDS:
            points = tuple((action, point) for action in ("insert", "truncate") for point in append_interruption.POINTS)
            cases[INTERRUPTION] = (("action", "point"), points, lambda row, case: check_interruption(row, case[1]))
        return cases
    cases = {
        "installed-sql-table-decisions": ("parameterized", (False, True), lambda row, _: check_decisions(row, True)),
    }
    if build in RESET_BUILDS:
        cases[TRUNCATE] = (None, (None,), lambda row, _: check_truncate(row))
    return cases


RESET_BINARIES = {
    "node": "transit-token-contention-node",
    "catalog": "transit-sql-catalog-proof",
    "ledger": "transit-sql-gateway-proof",
    "configuration_host": "transit-configuration-probe",
    "host": "transit",
    "gateway": "transit",
    "console": "transit",
}


def check_binary(tool, name):
    require(tool["path"] == name and type(tool["bytes"]) is int and tool["bytes"] > 0 and
            re.fullmatch("[0-9a-f]{64}", tool["sha256"]), f"invalid binary identity for {name}")


def log_records(path):
    with path.open("rb") as log:
        for line in log:
            if line.lstrip().startswith(b"{"):
                yield json.loads(line, object_pairs_hook=unique_fields)


# The schedule belongs to the pinned build. A later checkout may have a
# different case order, replacement principals or interruption boundaries.
STATION_FAULTS = ("head", "begin", "claim", "input", "acquire", "dispatch",
                  "draft", "staged", "executed", "decision", "cleared")
STATION_RECOVERY = ("small", "large", *STATION_FAULTS, "poison", "exception",
                    "capacity", "stop", "stale")
STATION_SERVICES = {"calls": 1202, "timers_pool": 1209, "services": 1210, "server_services": 1214}


def check_station(path, lock, build):
    summaries = (row for row in log_records(path) if row.get("profile") == "private_transactional_station")
    row = next(summaries, None)
    require(row is not None and next(summaries, None) is None, "expected exactly one Station summary")
    check_source(row["source"], lock, build)
    require(row["complete"] is True and row["passed"] is True, "incomplete or failed Station schedule")
    tools = row["binaries"]
    roles = ("native-authority-fixture", "transit-direct-table-proof", "transit")
    require(isinstance(tools, list) and len(tools) == len(roles), "wrong Station binaries")
    for tool, role in zip(tools, roles, strict=True):
        check_binary(tool, role)
    cases = [*STATION_RECOVERY, *STATION_SERVICES]
    require([item["case"] for item in row["outcomes"]] == cases, "wrong Station case inventory or order")
    for index, item in enumerate(row["outcomes"]):
        case = item["case"]
        require(item["passed"] is True and item["original_binding_unchanged"] is True and
                item["worker_sigkill"] is (case in STATION_FAULTS or case == "server_services") and
                type(item["owner_sigkill_restarts"]) is int and
                item["owner_sigkill_restarts"] == (1 if case in STATION_SERVICES else 2) and
                type(item["replacement_principal"]) is int and
                item["replacement_principal"] == STATION_SERVICES.get(case, 1000 + index),
                f"incorrect Station recovery for {case}")
    return {"cases": cases, "binaries": tools}


# These are the structured completions emitted by the pinned Exchange driver.
# A start banner or a collection from a different installation cannot stand in
# for a completion at its place in the schedule.
EXCHANGE_COLLECTIONS = {"capture_collection": 1, "lifecycle_collection": 3}
EXCHANGE_STEPS = (
    "retention-prepare", "capture_collection", "retention-recover",
    "lifecycle-gc-setup", "lifecycle-await-expiry", "lifecycle_collection", "lifecycle-verify-gc",
    "lifecycle-setup", "conflicts", "growth", "growth-read", "access-prepare",
    "access-first-metadata", "access-first-stream", "access-terminal-metadata", "access-terminal-stream",
    "access-empty-metadata", "access-empty-stream", "tamper-corrupt", "tamper-missing",
    "tamper-substitute", "tamper-reorder", "tamper-prefix", "tamper-allocation",
)


def check_exchange(path):
    keys = {"capture_phase", *EXCHANGE_COLLECTIONS}
    records = (row for row in log_records(path) if keys.intersection(row))
    phases = []
    collections = {}
    peak = 0
    for step in EXCHANGE_STEPS:
        row = next(records, None)
        key = step if step in EXCHANGE_COLLECTIONS else "capture_phase"
        require(row is not None and keys.intersection(row) == {key}, f"expected Exchange step {step}")
        if key == "capture_phase":
            require(row[key] == step, f"expected Exchange phase {step}")
            size = row["allocator_peak_bytes"]
            live = row["allocator_live_bytes"]
            require(type(size) is int and 0 < size <= 32 * 1024 * 1024 and type(live) is int and live == 0,
                    f"invalid Exchange memory evidence for {step}")
            peak = max(peak, size)
            phases.append(step)
        else:
            summary = row[key]
            require(summary["phase"] == "complete" and summary["aborted"] is False and
                    type(summary["reclaimed_objects"]) is int and
                    summary["reclaimed_objects"] >= EXCHANGE_COLLECTIONS[key], f"incomplete Exchange {key}")
            collections[key] = summary["reclaimed_objects"]
    require(next(records, None) is None, "unexpected extra Exchange record")
    return {"phases": phases, "reclaimed_objects": collections, "allocator_peak_bytes": peak}


def check_binaries(row, task):
    if row["profile"] == TRUNCATE:
        roles = row["binaries"]
        require(roles.keys() == RESET_BINARIES.keys(), "wrong reset binary roles")
        for role, name in RESET_BINARIES.items():
            check_binary(roles[role], name)
        require(roles["host"] == roles["gateway"] == roles["console"], "conflicting reset executables")
        return [roles["node"], roles["gateway"]]
    tools = [row["node"], row["gateway"]] if task == SQL else row["binaries"]
    caller = "transit" if task == SQL else "transit-direct-table-proof"
    require(len(tools) == 2, "wrong binary count")
    check_binary(tools[0], "transit-token-contention-node")
    check_binary(tools[1], caller)
    return tools


def case_key(row, field):
    if isinstance(field, tuple):
        return tuple(row[key] for key in field)
    require(row["profile"] != INTERRUPTION or "action" not in row, "unexpected interruption action")
    return row[field] if field else None


def check_cases(path, task, lock, build=ORIGINAL):
    expected = profiles(task, build)
    missing = {(profile, case) for profile, (_, cases, _) in expected.items() for case in cases}
    report = {"cases": []}
    if build in RESET_BUILDS:
        report["reset_cases"] = []
    inputs = {}
    with path.open("rb") as log:
        for line_number, line in enumerate(log, 1):
            if not line.lstrip().startswith(b"{") or b'"profile"' not in line:
                continue
            row = json.loads(line, object_pairs_hook=unique_fields)
            profile = row.get("profile", "")
            if not profile.startswith(("installed-", "installed_")):
                continue
            require(profile in expected, f"unexpected installed profile on line {line_number}")
            field, cases, check = expected[profile]
            label = profile
            try:
                case = case_key(row, field)
                require(type(case) is type(cases[0]) and case in cases, "unexpected case")
                if field:
                    label += "/" + ("/".join(case) if isinstance(case, tuple) else str(case))
                require((profile, case) in missing, f"duplicate {label}")
                missing.remove((profile, case))
                check_source(row["source"], lock, build)
                require(row["definition"] == build.definition, "wrong definition")
                tools = check_binaries(row, task)
                require(report.setdefault("binaries", tools) == tools, "conflicting binaries")
                require(row.get("passed", profile.endswith("-decisions") or profile == TRUNCATE) is True,
                        "missing or failed outcome")
                check(row, case)
                if build in RESET_BUILDS and profile == INTERRUPTION:
                    digest = row["inputs_sha256"]
                    require(re.fullmatch("[0-9a-f]{64}", digest) and
                            inputs.setdefault(digest, row["action"]) == row["action"],
                            "invalid or reused inputs across actions")
                if profile == TRUNCATE:
                    report["reset_binaries"] = row["binaries"]
                if build in RESET_BUILDS and profile == RETENTION:
                    report["retention"] = {key: row[key] for key in ("decision", "checkpoints", "truncate_position")}
            except AssertionError:
                raise ValueError(f"{label} failed schedule assertions on line {line_number}") from None
            except (ValueError, KeyError, IndexError, TypeError, AttributeError) as error:
                raise ValueError(f"{label} on line {line_number}: {error}") from None
            reset = profile == TRUNCATE or (profile == INTERRUPTION and row.get("action") == "truncate")
            report["reset_cases" if reset else "cases"].append(label)
    require(not missing, f"missing cases: {sorted(missing)}")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--revision", choices=BUILDS, default=ORIGINAL.revision,
                        help="exact tested build (default: original single-decision build)")
    parser.add_argument("storage", type=Path, help="saved clean storage-query directory")
    parser.add_argument("sql", type=Path, help="saved clean interfaces-sql directory")
    args = parser.parse_args()
    build = BUILDS[args.revision]
    source = capture.provenance(ROOT)
    report = {"verifier": {k: source[k] for k in ("revision", "dirty")},
              "tested": build.revision, "definition": build.definition, "lanes": {}, "errors": {}}
    inventory = json.loads(build.read("tests/runner/suite.json"))
    lock = hashlib.sha256(build.read("flake.lock")).hexdigest()
    report["flake_lock_sha256"] = lock
    for lane, root in (("storage-query", args.storage), ("interfaces-sql", args.sql)):
        try:
            result = inspect_lane(root, lane, inventory, lock, build)
            report["lanes"][lane] = result
            if not result["completed"]:
                report["errors"][lane] = f"{result['failed_task']} failed with exit {result['exit_code']}"
        except AssertionError:
            report["errors"][lane] = "incomplete, failed or damaged CI capture"
        except (OSError, ValueError, IndexError, KeyError, TypeError, AttributeError) as error:
            report["errors"][lane] = str(error)
    print(json.dumps(report, indent=2))
    return int(bool(report["errors"]))


if __name__ == "__main__":
    raise SystemExit(main())
