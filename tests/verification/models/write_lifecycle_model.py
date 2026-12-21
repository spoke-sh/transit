"""Finite SQL write lifecycle/token safety and fail-closed negative controls."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import subprocess
import time

from runner.paths import ROOT
from verification.models.tlc_support import complete, run_traces

MODELS = Path(__file__).resolve().parent
ACTIONS = {"Init", "Freeze", "Accept", "Commit", "Retry", "Cancel", "Observe",
           "LaterInsert", "Crash", "Recover", "Fence", "Execution", "Inspection",
           "LoseReply", "Cleanup", "Submit1", "Submit2", "LoseReply1", "LoseReply2", "Rebind"}
GUARDS = {
    "CheckOriginal": "OriginalApplication", "CheckBasis": "FrozenSelection",
    "CheckAtomic": "AtomicVisibility", "CheckCounts": "TruthfulCounts",
    "CheckFence": "FencedPublication", "CheckPolicy": "AuthorizedPublication",
    "CheckDisclosure": "AuthorizedDisclosure", "CheckStable": "StableDecision",
    "CheckRetention": "RetainedHistory", "CheckDurability": "DurablePublication",
}
TOKEN_GUARDS = {"CheckScope": "AccountTokenUnique", "CheckFingerprint": "FingerprintConflict",
                "CheckBinding": "FrozenObject", "CheckRecovery": "RetainedIdentity",
                "CheckAccount": "AccountIsolation"}


def counterexample(code, output, expected, allowed=ACTIONS):
    violation = re.search(r"Error: Invariant (\w+) is violated\.", output)
    states = [int(n) for n in re.findall(r"^State (\d+): ", output, re.M)]
    actions = re.findall(r'^/\\ last = "([^"]+)"$', output, re.M)
    if (code != 12 or not violation or violation[1] != expected or len(actions) < 2 or
            actions[0] != "Init" or states != list(range(1, len(actions) + 1)) or
            not set(actions) <= allowed or "Finished in " not in output):
        raise AssertionError(f"missing complete {expected} counterexample: {output[-4000:]}")
    return actions


def configure(module, **values):
    config = (MODELS / f"{module}.cfg").read_text()
    for key, value in values.items():
        literal = json.dumps(value).upper() if isinstance(value, bool) else json.dumps(value)
        config, count = re.subn(rf'(?m)^    {key} = .+$', f'    {key} = {literal}', config)
        if count != 1:
            raise AssertionError(f"missing/duplicate configuration field {key}")
    return config


def run_tlc(module, config, directory, seconds):
    directory.mkdir()
    shutil.copyfile(MODELS / f"{module}.tla", directory / f"{module}.tla")
    (directory / "model.cfg").write_text(config)
    command = ["tlc", "-workers", "1", "-seed", "1", "-fp", "0",
               "-metadir", str(directory / "states"), "-config", "model.cfg", f"{module}.tla"]
    (directory / "command.json").write_text(json.dumps(command) + "\n")
    try:
        result = subprocess.run(command, cwd=directory, capture_output=True, text=True,
                                env=os.environ | {"JAVA_TOOL_OPTIONS": "-Xmx512m"}, timeout=seconds)
    except subprocess.TimeoutExpired as failure:
        (directory / "tlc.log").write_bytes((failure.stdout or b"") + (failure.stderr or b""))
        raise RuntimeError(f"{directory.name}: incomplete exploration after timeout") from failure
    output = result.stdout + result.stderr
    (directory / "tlc.log").write_text(output)
    return result.returncode, output


def runner_controls():
    finished = ("Model checking completed. No error has been found.\n"
                "10 states generated, 2 distinct states found, 0 states left on queue")
    assert complete(0, finished) == (10, 2)
    trace = ('Error: Invariant AtomicVisibility is violated.\n'
             'State 1: <Initial predicate>\n/\\ last = "Init"\n'
             'State 2: <Commit>\n/\\ last = "Commit"\nFinished in 1s')
    assert counterexample(12, trace, "AtomicVisibility") == ["Init", "Commit"]
    for code, output in ((1, trace), (12, trace.replace('"Commit"', '"Unknown"')),
                         (12, trace.replace("State 2:", "State 3:")),
                         (12, trace.replace("Finished in 1s", "")),
                         (12, trace.replace("AtomicVisibility", "WrongInvariant"))):
        try:
            counterexample(code, output, "AtomicVisibility")
        except AssertionError:
            continue
        raise AssertionError("malformed counterexample accepted")
    for code, output in ((1, finished), (0, finished.replace("0 states left", "1 states left")),
                         (0, finished.splitlines()[0])):
        try:
            complete(code, output)
        except AssertionError:
            continue
        raise AssertionError("incomplete exploration accepted")


# Check the split installation and the candidate separately. Only the latter
# has a missing Table suffix or allocates IDs across different log owners.
ROUTING_PROFILES = ("same", "tables", "queue", "accounts", "distinct", "history", "quota", "policy")
ROUTING_GUARDS = (
    ("tables", "CheckScope", "UniqueWinner"),
    ("queue", "CheckScope", "UniqueWinner"),
    ("tables", "CheckFingerprint", "FingerprintConflict"),
    ("same", "CheckOriginal", "OriginalOnly"),
    ("same", "CheckCounts", "TruthfulCounts"),
    ("policy", "CheckFence", "Fenced"),
    ("policy", "CheckDisclosure", "CurrentRights"),
    ("policy", "CheckStable", "StableOutcome"),
    ("quota", "CheckQuota", "Quota"),
    ("distinct", "CheckOrder", "OrderedHistory"),
    ("tables", "CheckReady", "IndexComplete"),
    ("queue", "CheckSerialization", "UniqueWinner"),
)
CANDIDATE_ONLY = {"CheckOrder", "CheckReady", "CheckSerialization"}
ROUTING_ACTIONS = {"Init", "Replace", "RebuildA", "RebuildB", "RebuildCatalog",
                   "Inspect", "Revoke", "Respond", "Denied", "Cancel", "LoseReply",
                   "LaterInsert", "Retry"} | {
    f"{action}{i}" for action in ("Stage", "Select", "Admit", "Duplicate", "Conflict", "Commit", "Settle")
    for i in range(1, 4)}


def routing_checks(destination, seconds, evidence):
    traces = {}
    for combined in (False, True):
        path = "combined" if combined else "split"
        for scenario in (*ROUTING_PROFILES, "fair"):
            name = f"routing-{path}-{scenario}"
            config = configure("WriteRouting", Scenario="queue" if scenario == "fair" else scenario,
                               Combined=combined)
            if scenario == "fair":
                config = config.replace("SPECIFICATION Spec", "SPECIFICATION FairSpec") + "\nPROPERTY Recovered\n"
            code, output = run_tlc("WriteRouting", config, destination / name, seconds)
            generated, distinct = complete(code, output)
            evidence["checks"].append({"name": name, "status": "exhausted",
                                       "generated": generated, "distinct": distinct})

    for scenario, guard, invariant in ROUTING_GUARDS:
        name = f"routing-{scenario}-{guard}"
        local = destination / name
        combined = guard in CANDIDATE_ONLY
        config = configure("WriteRouting", Scenario=scenario, Combined=combined, **{guard: False})
        code, output = run_tlc("WriteRouting", config, local, seconds)
        actions = counterexample(code, output, invariant, ROUTING_ACTIONS)
        (local / "counterexample.json").write_text(json.dumps({
            "violation": invariant, "actions": actions, "combined": combined,
            "owner": "candidate only" if combined else "split"
        }, indent=2) + "\n")
        evidence["checks"].append({"name": name, "status": "detected", "invariant": invariant})
        if not combined:
            traces[(scenario, guard)] = actions
    return traces


def replay_routing(binary, traces, destination, seconds):
    # Fixed fixture data-operation IDs. SQL operation IDs are independently
    # checked for stable lookup and order by the adapter, never guessed as LSNs.
    first = {"replies": [101, 0], "refusal": "none", "keys": [[101, 0], [0, 0]],
             "enqueued": 0, "history": [101, 0], "charged": [1, 0]}
    conflict = first | {"refusal": "ClientTokenConflict"}
    expected = {
        "CheckScope": conflict, "CheckFingerprint": conflict,
        "CheckOriginal": first | {"replies": [101, 101]},
        "CheckCounts": first | {"keys": [[101, 103], [0, 0]]},
        "CheckFence": first | {"replies": [0, 0], "keys": [[0, 0], [0, 0]], "history": [0, 0],
                                "charged": [0, 0], "refusal": "StaleWriterEpoch"},
        "CheckDisclosure": first | {"refusal": "CatalogDenied"},
        "CheckStable": first,
        "CheckQuota": first | {"refusal": "ClientTokenCapacity"},
    }
    cases = [([f"Route{scenario.capitalize()}", *events], expected[guard])
             for (scenario, guard), events in traces.items()]

    # The shortest TLC violations admit caller 1 first. Also force the reverse
    # order, lose the Catalog reply and recover before the rival submits.
    reverse = ["Init", "Stage1", "Stage2", "LoseBinding2", "RebuildCatalog",
               "Admit1", "Admit2", "Commit2"]
    second = conflict | {"replies": [0, 102], "history": [102, 0]}
    both = first | {"replies": [101, 102], "history": [101, 102]}
    cases.extend([
        (["RouteTables", *reverse], second | {"keys": [[0, 0], [102, 0]]}),
        (["RouteQueue", *reverse], second | {"keys": [[0, 0], [0, 0]], "enqueued": 1}),
        (["RouteSame", *reverse], second | {"replies": [102, 102], "refusal": "none"}),
        (["RouteAccounts", *reverse], both | {"keys": [[101, 102], [0, 0]], "charged": [1, 1]}),
        (["RouteDistinct", *reverse], both | {"keys": [[101, 0], [102, 0]], "charged": [2, 0],
                                               "history": [102, 101]}),
        (["RouteQueue", "Init", "Stage1", "Stage2", "LoseBinding1", "RebuildCatalog",
          "Admit2", "Admit1", "Commit1", "LoseReply", "Retry"], conflict),
    ])
    # Commit the Table token and mutation together on physical disk. Lose
    # the reply, close all owners and reopen before releasing the competitor.
    forward = ["Init", "Stage1", "Stage2", "LoseBinding1", "RebuildCatalog",
               "Admit2", "Admit1", "Commit1"]
    disk_cases = [
        (["Joined", "RouteQueue", *forward], conflict),
        (["Joined", "RouteQueue", *reverse], second | {"keys": [[0, 0], [0, 0]], "enqueued": 1}),
        (["Joined", "RouteDistinct", *forward], both | {"keys": [[101, 0], [102, 0]], "charged": [2, 0]}),
        (["Joined", "RouteQuota", *forward], first | {"refusal": "ClientTokenCapacity"}),
        (["Joined", "RouteSame", *forward], first | {"replies": [101, 101]}),
        (["Joined", "RoutePolicy", *forward, "Inspect", "Revoke", "Respond"], first | {"replies": [101, 101], "refusal": "CatalogDenied"}),
    ]
    cases.extend(disk_cases)
    directory = destination / "routing-replay"
    directory.mkdir()
    actual = run_traces(binary, [events for events, _ in cases], directory, seconds)
    (directory / "replay-results.json").write_text(json.dumps(actual, indent=2) + "\n")
    for (events, oracle), result in zip(cases, actual, strict=True):
        if result != oracle:
            raise AssertionError(f"routing replay {events}: {result} != {oracle}")
    return {"split_counterexamples": len(traces), "additional_histories": len(cases) - len(traces) - len(disk_cases), "disk_histories": len(disk_cases),
            "candidate_only": sorted(CANDIDATE_ONLY)}


def process_loss(binary, destination, seconds):
    directory = destination / "process-loss"
    directory.mkdir()
    killed = []
    for step in ("seed", "before", "absent", "durable", "rebuild", "verify"):
        command = [binary, "crash", directory, step]
        if step in ("seed", "absent", "verify"):
            subprocess.run(command, timeout=seconds, check=True)
            continue
        with subprocess.Popen(command, stdout=subprocess.PIPE) as child:
            try:
                if not select.select([child.stdout], [], [], seconds)[0]:
                    raise TimeoutError(f"no WAL interruption at {step}")
                if os.read(child.stdout.fileno(), 64) != step.encode():
                    raise AssertionError(f"wrong or missing WAL interruption at {step}")
            finally:
                child.kill()
                child.wait(timeout=seconds)
            if child.returncode != -signal.SIGKILL:
                raise AssertionError(f"writer survived {step} or exited on its own")
        killed.append(step)
    shutil.rmtree(directory)
    return killed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", help="built TablePartition trace adapter")
    parser.add_argument("--seconds", type=int, default=60)
    args = parser.parse_args()
    if args.seconds <= 0:
        parser.error("--seconds must be positive")
    if not shutil.which("tlc"):
        raise SystemExit("TLC missing: use nix develop --command just test::write-lifecycle-model")
    runner_controls()
    destination = ROOT / ".cache/verification/write-lifecycle-model" / (
        time.strftime("%Y%m%dT%H%M%S") + f"-{os.getpid()}")
    destination.mkdir(parents=True)
    sources = [MODELS / name for name in ("WriteLifecycle.tla", "WriteLifecycle.cfg",
               "WriteTokens.tla", "WriteTokens.cfg", "write_lifecycle_model.py", "tlc_support.py", "write_lifecycle_state.zig")]
    sources += [MODELS / name for name in ("WriteRouting.tla", "WriteRouting.cfg")]
    sources += [ROOT / "packages/zig/transit-catalog/src" / name for name in
                ("DirectCatalog.zig", "DirectCatalogStore.zig", "DirectClientToken.zig",
                 "DirectQueue.zig", "DirectWorkloadIntent.zig")]
    sources += [ROOT / "packages/zig/transit-storage/src" / name for name in
                ("TablePartition.zig", "LocalWal.zig", "TableDmlIntent.zig")]
    evidence = {"version": 1, "status": "inconclusive", "conditional_liveness": ["EligibleProgress", "LearnableOutcome", "Recovered"],
                "implementation_replay": False, "tool": str(Path(shutil.which("tlc")).resolve()),
                "revision": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                "dirty": bool(subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT, text=True)),
                "sources": {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},
                "checks": []}
    traces = {}
    try:
        routing = routing_checks(destination, args.seconds, evidence)
        replay = replay_routing(args.binary, routing, destination, args.seconds)
        replay["process_kills"] = process_loss(args.binary, destination, args.seconds)
        profiles = [(kind, variant, path) for path in ("split", "combined")
                    for kind in ("insert", "update", "delete", "truncate")
                    for variant in (("normal", "noop", "empty", "invalid") if kind == "update"
                                    else ("normal", "empty") if kind != "insert" else ("normal", "invalid"))]
        for kind, variant, path in profiles:
            name = f"{path}-{kind}-{variant}"
            code, output = run_tlc("WriteLifecycle", configure("WriteLifecycle", Kind=kind, Variant=variant, Path=path), destination / name, args.seconds)
            generated, states = complete(code, output)
            evidence["checks"].append({"name": name, "status": "exhausted", "generated": generated, "distinct": states})
        fair = configure("WriteLifecycle").replace("SPECIFICATION Spec", "SPECIFICATION FairSpec")
        fair += "\nPROPERTIES EligibleProgress LearnableOutcome\n"
        code, output = run_tlc("WriteLifecycle", fair, destination / "fair-update", args.seconds)
        generated, states = complete(code, output)
        evidence["checks"].append({"name": "fair-update", "status": "exhausted", "generated": generated, "distinct": states})
        token_profiles = {"same": {}, "conflict": {"Fingerprint2": 2},
                          "tables": {"Table2": 2, "Fingerprint2": 2},
                          "accounts": {"Account2": 2}, "tokens": {"Token2": 2}}
        for name, fields in token_profiles.items():
            config = configure("WriteTokens", **({"Table2": 1, "Fingerprint2": 1} | fields))
            code, output = run_tlc("WriteTokens", config, destination / f"tokens-{name}", args.seconds)
            generated, states = complete(code, output)
            evidence["checks"].append({"name": f"tokens-{name}", "status": "exhausted", "generated": generated, "distinct": states})
        token_traces = {}
        for module, guards in (("WriteLifecycle", GUARDS), ("WriteTokens", TOKEN_GUARDS)):
            for guard, invariant in guards.items():
                name = f"{module}-{guard}"
                local = destination / name
                fields = {guard: False}
                if guard == "CheckAccount":
                    fields |= {"Account2": 2, "Table2": 1, "Fingerprint2": 1}
                code, output = run_tlc(module, configure(module, **fields), local, args.seconds)
                actions = counterexample(code, output, invariant)
                (local / "counterexample.json").write_text(json.dumps({"violation": invariant, "actions": actions,
                    "implementation_replay": True}, indent=2) + "\n")
                evidence["checks"].append({"name": name, "status": "detected", "invariant": invariant})
                if module == "WriteLifecycle":
                    traces[guard] = actions
                else:
                    mode = "TokenIsolation" if guard == "CheckAccount" else "TokenConflict"
                    token_traces[guard] = [mode, *actions]
        resets = {
            "CheckResetFrontier": ("empty", "ResetFrontier"),
            "CheckBasis": ("normal", "FrozenSelection"),
            "CheckSavedCounts": ("normal", "TruthfulCounts"),
        }
        for guard, (variant, invariant) in resets.items():
            name = f"truncate-{guard}"
            local = destination / name
            config = configure("WriteLifecycle", Kind="truncate", Variant=variant, Path="combined", **{guard: False})
            code, output = run_tlc("WriteLifecycle", config, local, args.seconds)
            actions = counterexample(code, output, invariant)
            (local / "counterexample.json").write_text(json.dumps({"violation": invariant, "actions": actions,
                "implementation_replay": True}, indent=2) + "\n")
            evidence["checks"].append({"name": name, "status": "detected", "invariant": invariant})
            traces[name] = ["EmptyTruncate" if variant == "empty" else "Truncate", *actions]
        traces["reset-reopen"] = ["Truncate", "Init", "Freeze", "Commit", "LaterInsert", "Cleanup",
                                  "Crash", "Recover", "Retry", "Observe"]
        # These expected projections are independent, fixed fixture oracles.
        # The replay does not execute a second implementation of the TLA model.
        committed = {"rows": [2, 2, 0], "decision": "committed", "matched": 2, "changed": 2}
        expected = {key: committed for key in GUARDS}
        expected["CheckBasis"] = {"rows": [1, 1, 1], "decision": "rejected", "matched": 0, "changed": 0}
        for key in ("CheckFence", "CheckPolicy"):
            expected[key] = {"rows": [1, 1, 0], "decision": "admitted", "matched": 0, "changed": 0,
                             "last_error": "StaleWriterEpoch" if key == "CheckFence" else "PermissionDenied"}
        expected["CheckDisclosure"] = {"rows": [1, 1, 0], "decision": "not_observed", "matched": 0,
                                       "changed": 0, "last_error": "PermissionDenied"}
        expected["truncate-CheckResetFrontier"] = dict(rows=[0, 0, 0], decision="committed", matched=0,
                                                       changed=0, advanced=True, retained_rows=0, lost_reply=True)
        expected["truncate-CheckBasis"] = expected["CheckBasis"]
        expected["truncate-CheckSavedCounts"] = expected["reset-reopen"] = dict(
            rows=[0, 0, 1], decision="committed", matched=2, changed=2, lost_reply=True)
        expected_tokens = {
            "CheckScope": {"replies": [1, 3], "unique_tokens": 1, "last_error": "ClientTokenConflict"},
            "CheckFingerprint": {"replies": [1, 3], "unique_tokens": 1, "last_error": "ClientTokenConflict"},
            "CheckBinding": {"replies": [1, 0], "target1": 1, "unique_tokens": 1, "last_error": "none"},
            "CheckRecovery": {"replies": [1, 0], "retained": True, "unique_tokens": 1, "last_error": "none"},
            "CheckAccount": {"replies": [1, 2], "unique_tokens": 2, "last_error": "none"},
        }
        all_traces = list(traces.values()) + list(token_traces.values())
        replayed = run_traces(args.binary, all_traces, destination, args.seconds)
        replayed_lifecycle = replayed[:len(traces)]
        replayed_tokens = replayed[len(traces):]
        for (guard, events), actual in zip(traces.items(), replayed_lifecycle, strict=True):
            for field, value in expected[guard].items():
                if actual[field] != value:
                    raise AssertionError(f"{guard} replay {events}: {actual} != {expected[guard]}")
            if actual["retained_rows"] != expected[guard].get("retained_rows", 2):
                raise AssertionError("retained snapshot changed")
        for (guard, events), actual in zip(token_traces.items(), replayed_tokens, strict=True):
            for field, value in expected_tokens[guard].items():
                if actual[field] != value:
                    raise AssertionError(f"{guard} token replay {events}: {actual} != {expected_tokens[guard]}")
        (destination / "replay-results.json").write_text(json.dumps(replayed, indent=2) + "\n")
        evidence["implementation_replay"] = {"routing": replay, "selected_lifecycle_counterexamples": len(traces),
                                              "tokens": len(token_traces), "truncate": len(resets) + 1, "finite_edge_correspondence": False}
        evidence["binary_sha256"] = hashlib.sha256(Path(args.binary).read_bytes()).hexdigest()
        evidence["config_sha256"] = {cfg.parent.name: hashlib.sha256(cfg.read_bytes()).hexdigest()
                                     for cfg in sorted(destination.glob("*/model.cfg"))}
        evidence["status"] = "passed"
        print(f"Write lifecycle TLC: {len(profiles) + len(token_profiles) + 2 * len(ROUTING_PROFILES)} finite profiles exhausted; "
              f"{len(GUARDS) + len(TOKEN_GUARDS) + len(ROUTING_GUARDS) + len(resets)} negative controls detected. Combined Table receipts replayed on disk. Table resets replayed against TablePartition.")
        print(f"Evidence: {destination.relative_to(ROOT)}")
    finally:
        (destination / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")


if __name__ == "__main__":
    main()
