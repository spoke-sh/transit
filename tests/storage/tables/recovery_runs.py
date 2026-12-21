"""Check complete local Table recovery captures against the original single-decision build."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

from runner import capture
from runner.paths import ROOT
from storage.tables import append_interruption, token_capacity, token_decisions


# Historical proof inputs only. Never infer the tested source from the verifier checkout.
REVISION = "cc8817bccb5831254f79da4b1a797e35dbb060d0"
DEFINITION = "b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7"
DIRECT = "test::direct-table-service"
SQL = "test::sql-sessions"
TASKS = {"storage-query": DIRECT, "interfaces-sql": SQL}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def pinned(path):
    return subprocess.check_output(["git", "show", f"{REVISION}:{path}"], cwd=ROOT)


def unique_fields(pairs):
    record = dict(pairs)
    require(len(record) == len(pairs), "ambiguous duplicate JSON field")
    return record


def read_record(path):
    return json.loads(path.read_bytes(), object_pairs_hook=unique_fields)


def check_source(source, lock):
    require(source["revision"] == REVISION and source["dirty"] is False, "wrong or dirty Transit source")
    require(source["toolchain"]["flake_lock_sha256"] == lock, "wrong flake lock")


def check_preparation(root, lane, environment, lock):
    preparation = read_record(root / "preparation.json")
    check_source(preparation, lock)
    complete = preparation["completed"]
    require(type(complete) is bool and preparation["selection"] == lane and
            preparation["shell"] == environment["shell"], "incomplete or mismatched preparation")
    phases = preparation["phases"]
    steps = ["clone", "checkout", "shell", *["dependencies"] * len(environment["prepare"]), "checks"]
    require([p["phase"] for p in phases] == steps, "wrong preparation phases")
    require(phases[0]["command"][:-2] == ["git", "clone", "--quiet", "--local", "--no-hardlinks", "--no-checkout"]
            and phases[1]["command"] == ["git", "checkout", "--quiet", "--detach", REVISION], "wrong checkout")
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


def inspect_lane(root, lane, inventory, lock):
    require(__debug__, "verification requires Python assertions")
    complete = check_preparation(root, lane, inventory["environments"][lane], lock)
    # ci_clean copies successful runs out of the checkout. A stopped run
    # remains in place and can only supply diagnostics about its prefix.
    ci = root if complete else root / "src/.cache/ci"
    # Dependency preparation has its own sibling directory under runs/.
    runs = list((ci / "runs").glob(lane + "-*"))
    require(len(runs) == 1, f"expected exactly one {lane} capture")
    run = runs[0]
    meta = read_record(run / "meta.json")
    check_source(meta, lock)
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
        elif task == TASKS[lane]:
            require(log["omitted_bytes"] == 0 and log["bytes"] == log["retained_bytes"] == log["artifact"]["bytes"],
                    f"incomplete {task} log")
            report.update(check_cases(path, task, lock))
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


def check_contention(row, order):
    queue = order == "qa"
    check_race(row["events"], order)
    require(row["decisions"] == dict(table=int(not queue), catalog=int(queue), retry=0) and
            row["settlement_partitions"] == ([1, 5] if queue else []) and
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
    suffix = {"before": 0, "partial": int(frame[6])}.get(point, int(frame[4]))
    recovery = [["wal-directory-sync"]]
    if point in ("partial", "written", "synced", "temporary", "fail_sync"):
        recovery.insert(0, ["recovered-segment-sync"])
    require(row["frontier"] == (3 if point in ("replaced", "returned") else 2) and
            row["operation_id"] == 4 and row["suffix_bytes"] == suffix and row["recovery"] == recovery,
            "wrong WAL frontier, suffix or recovery barriers")
    errors = {"written": ["InputOutput"], "returned": ["CorruptWalFrame", "WalHistoryMissing"]}
    require(row["decisions"] == dict(table=1, catalog=0, retry=0) and
            row["recovered_before_retry"] is (point not in ("before", "partial")) and
            row["rebuild_killed"] is (point == "returned") and
            row["rejected_opens"] == errors.get(point, []), "wrong interrupted append recovery")


def check_retention(row):
    require(row["inventory"] == dict(pages=9, seen=65) and row["owners"] == 67 and
            row["operations"] == 70 and row["pending"] == 2 and row["trim_floor"] >= row["decision"] and
            len(row["sweeps"]) == 2 and all(s["retained_objects"] > 0 and s["reclaimed_objects"] > 0 and
                                            s["reclaimed_bytes"] > 0 for s in row["sweeps"]) and
            row["stages"] == ["suffix", "maintained", "renamed", "dropped", "reused", "reused", "reused", "grown"]
            and row["checkpoints"][0] < row["decision"] <= row["checkpoints"][1] and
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


# Each key is local to one installed driver. The SQL driver emits two independent
# installations, even though their Table outcomes have the same expected values.
PROFILES = {
    DIRECT: {
        "installed-token-contention": ("order", ("aq", "qa", "ab", "ba"), check_contention),
        "installed-append-interruption": ("point", append_interruption.POINTS, check_interruption),
        "installed-token-retention": (None, (None,), lambda row, _: check_retention(row)),
        "installed-token-capacity": ("case", token_capacity.CASES, check_capacity),
        "installed-direct-table-decisions": (None, (None,), lambda row, _: check_decisions(row, False)),
    },
    SQL: {
        "installed-sql-table-decisions": ("parameterized", (False, True), lambda row, _: check_decisions(row, True)),
    },
}


def check_binaries(row, task):
    if task == SQL:
        tools = [row["node"], row["gateway"]]
        caller = "transit"
    else:
        tools = row["binaries"]
        caller = "transit-direct-table-proof"
    require([t["path"] for t in tools] == ["transit-token-contention-node", caller], "wrong binary names")
    for tool in tools:
        require(type(tool["bytes"]) is int and tool["bytes"] > 0 and re.fullmatch("[0-9a-f]{64}", tool["sha256"]),
                "invalid binary identity")
    return tools


def check_cases(path, task, lock):
    profiles = PROFILES[task]
    missing = {(profile, case) for profile, (_, cases, _) in profiles.items() for case in cases}
    binaries = None
    observed = []
    with path.open("rb") as log:
        for line_number, line in enumerate(log, 1):
            if not line.lstrip().startswith(b"{") or b'"profile"' not in line:
                continue
            row = json.loads(line, object_pairs_hook=unique_fields)
            profile = row.get("profile", "")
            if not profile.startswith("installed-"):
                continue
            require(profile in profiles, f"unexpected installed profile on line {line_number}")
            field, cases, check = profiles[profile]
            case = row[field] if field else None
            require(type(case) is type(cases[0]) and case in cases, f"unexpected {profile} case on line {line_number}")
            label = f"{profile}/{case}" if field else profile
            require((profile, case) in missing, f"duplicate {label} on line {line_number}")
            missing.remove((profile, case))
            try:
                check_source(row["source"], lock)
                require(row["definition"] == DEFINITION, "wrong definition")
                tools = check_binaries(row, task)
                require(binaries is None or tools == binaries, "conflicting binaries")
                binaries = tools
                require(row.get("passed", profile.endswith("-decisions")) is True, "missing or failed outcome")
                check(row, case)
            except AssertionError:
                raise ValueError(f"{label} failed schedule assertions on line {line_number}") from None
            except (ValueError, KeyError, IndexError, TypeError) as error:
                raise ValueError(f"{label} on line {line_number}: {error}") from None
            observed.append(label)
    require(not missing, f"missing cases: {sorted(missing)}")
    return {"binaries": binaries, "cases": observed}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("storage", type=Path, help="saved clean storage-query directory")
    parser.add_argument("sql", type=Path, help="saved clean interfaces-sql directory")
    args = parser.parse_args()
    source = capture.provenance(ROOT)
    report = {"verifier": {k: source[k] for k in ("revision", "dirty")},
              "tested": REVISION, "definition": DEFINITION, "lanes": {}, "errors": {}}
    inventory = json.loads(pinned("tests/runner/suite.json"))
    lock = hashlib.sha256(pinned("flake.lock")).hexdigest()
    report["flake_lock_sha256"] = lock
    for lane, root in (("storage-query", args.storage), ("interfaces-sql", args.sql)):
        try:
            result = inspect_lane(root, lane, inventory, lock)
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
