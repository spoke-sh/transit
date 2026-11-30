"""Persistent Station example through the same local/Compose/reference entry point."""
from runner.paths import ROOT
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.request
import uuid

sys.path.insert(0, str(ROOT / "launchers"))
from common import HTTP, run, write
from station_example import LedgerObservationUnavailable, StationInstallation
from interfaces.deployment.launchers import ports


def exercise(profile, name=None, base=None, existing=False):
    from local import Local
    from compose import Compose
    from station_reference import StationReference
    installation = StationInstallation(profile, name or "station-" + secrets.token_hex(3), base or ports())
    launcher = {"local": Local, "compose": Compose, "reference": StationReference}[profile](installation)
    env = {key: value for key, value in os.environ.items() if not key.startswith("TRANSIT_") and key not in ("LOG_LEVEL", "LOG_FORMAT")}

    def invoke(action, *arguments):
        command = [sys.executable, "-B", ROOT / "launchers/main.py", profile, action, "--name", installation.name, *arguments]
        result = subprocess.run(list(map(str, command)), env=env, capture_output=True, text=True, timeout=1200)
        if result.returncode: raise RuntimeError(result.stdout[-2000:] + result.stderr[-3000:])
        return result.stdout

    def total():
        return installation.ledger_observation()['balance']

    def settled(expected):
        observation = installation.ledger_observation()
        return observation['balance'] == expected and observation['answer'] == str(expected)

    def await_value(predicate, description, seconds=60):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                if predicate(): return
            except LedgerObservationUnavailable:
                pass
            time.sleep(.2)
        raise AssertionError(description)

    def query_result():
        try:
            result = installation.query_result('send-proof-query')
        except RuntimeError as error:
            # The original Query may still be uploading/publishing its first page.
            if not any(word in str(error) for word in ('NotFound', 'Conflict', 'IncompleteQueryResult', 'QueryNotFound')):
                raise
            return None
        assert result['rows'] == 1 and result['balance'] == 10, result
        return result

    def board(path, body=None):
        for _ in range(60):
            try:
                headers = dict(installation.board_headers)
                if body is not None:
                    headers.update(Origin=installation.origin, **{'Content-Type': 'application/json'})
                request = urllib.request.Request(installation.board_url + "/api/v1/" + path, headers=headers,
                                                 data=json.dumps(body).encode() if body is not None else None)
                with HTTP.open(request, timeout=8) as response:
                    return json.load(response)
            except urllib.error.HTTPError as error:
                if error.code not in (409, 429, 503): raise
                time.sleep(.2)
        raise AssertionError("Board observation did not settle")

    def actor(role):
        declared = json.loads((installation.path / 'table/declared.json').read_text())['declarations'][role]['actor']
        value = board('station/actor', dict(definition=declared['definition'], pid=str(declared['pid']),
                                            control=dict(named=dict(namespace=1, name=role + '_control'))))
        assert int(value['pid']) == declared['pid'] and value['progress']['initialized']
        for name in ('control', 'state', 'table'):
            assert int(value[name]['object']['object']) == declared[name]['object']['object']
        for name in ('inbox', 'outbox', 'journal'):
            cut = value[name] if name == 'journal' else value[name]['cut']
            assert int(cut['target']['interpretation']['object']['object']) == declared[name]['interpretation']['object']['object']
        return value

    try:
        if not existing:
            installation.artifacts.initialize()
            invoke("up", "--example", "station", "--base-port", str(installation.base_port), "--detach")
        await_value(lambda: total() == 12, "Initial direct Table operations did not complete")
        records = installation.records()
        before = {role: installation.process(role) for role in installation.workloads}
        invoke("send", "lookup", "--request-id", "proof-lookup")
        await_value(lambda: (installation.ledger_observation()['route'] or {}).get('destination') == records['ledger']['pid'],
                    "Registry lookup did not commit its fixed-PID route")
        invoke("send", "-2", "--request-id", "proof-delta")
        invoke("send", "-2", "--request-id", "proof-delta")
        await_value(lambda: settled(10), "Original delta/retry did not settle its audit and reply")
        if profile == "local":
            from runtime.delivery.courier_readiness import ReadinessOutage
            fault = ReadinessOutage(installation, launcher)
            started_reply = None
            reply_seconds = None
            passed = False
            try:
                with fault:
                    invoke("send", "query", "--request-id", "proof-query")
                    started_reply = time.monotonic()
                    deadline = started_reply + 60
                    recovery = fault.recover(deadline)
                    # Server role replacement and subsequent reply completion
                    # have independent fixed deadlines.
                    assert time.monotonic() < deadline, "Query worker replacement exceeded its original deadline"
                    resumed = time.monotonic()
                    completion_deadline = resumed + 60
                    await_value(query_result,
                                "Arrow reply did not complete", seconds=max(0, completion_deadline-time.monotonic()))
                    reply_seconds = time.monotonic() - started_reply
                    assert time.monotonic() < completion_deadline, "Arrow reply exceeded its completion deadline"
                    recovery['query_completion_seconds'] = round(time.monotonic()-resumed, 3)
                    passed = True
            finally:
                # Record only after the timed schedule and cleanup. A reply
                # observed after cleanup's restart cannot turn failure into a pass.
                readiness = {"version": 1, "profile": profile, "installation": installation.name,
                             "artifact_provenance": installation.artifacts.read("selected")["provenance"],
                             "replacement_deadline_seconds": 60, "completion_deadline_seconds": 60,
                             "query_submitted": started_reply is not None,
                             "reply_seconds": reply_seconds, "passed_before_cleanup": passed,
                             "recovery": fault.recovery, "fault": "server_owned_query_worker_killed",
                             "cleanup_restart_started": fault.cleanup_restart_started,
                             "cleanup_restart_completed": fault.cleanup_restart_completed}
                write(ROOT / ".cache/m9/station-local-readiness.json", readiness)
                print("Station query worker readiness recovery: " + json.dumps(readiness), flush=True)
        else:
            invoke("send", "query", "--request-id", "proof-query")
            await_value(query_result, "Arrow reply did not complete")
        if profile == "reference":
            process = installation.process("ledger")
            worker = process["binding"]["activation"]["worker_incarnation"]
            pods = json.loads(launcher.kube("get", "pods", "-o", "json", capture=True))["items"]
            pod = next(p for p in pods if list(uuid.UUID(p["metadata"]["uid"]).bytes) == worker)
            launcher.kube("delete", "pod", pod["metadata"]["name"], "--grace-period=0", "--force")
            invoke("send", "3", "--request-id", "proof-after-loss")
            await_value(lambda: total() == 13, "Substrate Station worker did not recover", seconds=240)
            replacement = installation.process("ledger")
            assert replacement["binding"]["incarnation"] == process["binding"]["incarnation"]
            assert replacement["binding"]["activation"]["worker_incarnation"] != worker
        else:
            invoke("restart", "ledger")
            invoke("send", "3", "--request-id", "proof-after-loss")
            await_value(lambda: total() == 13, "Station replacement did not recover")
        recovered = installation.process("ledger")
        assert recovered["pid"] == before["ledger"]["pid"] and recovered["generation"] > before["ledger"]["generation"]
        from interfaces.deployment.launcher_updates import candidate
        before_upgrade = {role: installation.process(role) for role in installation.workloads}
        candidate(installation, "example-station-ledger")
        invoke("update", "ledger", "--no-build")
        upgraded = {role: installation.process(role) for role in installation.workloads}
        for role, previous in before_upgrade.items():
            current = upgraded[role]
            assert current["pid"] == previous["pid"] and current["generation"] > previous["generation"]
            if profile == "reference":
                assert current["binding"]["workload"] != previous["binding"]["workload"]
                assert current["binding"]["incarnation"] == previous["binding"]["incarnation"]
        assert "no changes" in invoke("update", "ledger", "--no-build")
        invoke("send", "1", "--request-id", "proof-after-upgrade")
        await_value(lambda: settled(14), "Upgraded workers did not preserve Tables/calls")
        recovered = installation.process("ledger")
        observed_actors = {role: actor(role) for role in records}
        for role, state in observed_actors.items():
            assert int(state['activation']['generation']) == upgraded[role]['generation']
            assert int(state['progress']['completed']) > 0
        original_result = query_result()
        assert original_result is not None
        assert board(f'processes/{recovered["pid"]}')["observation"]["processes"][0]["generation"] == recovered["generation"]
        # A stopped installation starts with fresh ownership while retaining its
        # PIDs, associated resources, Table rows, registry and captured result.
        invoke("down")
        invoke("up", "--detach")
        assert installation.records() == records
        await_value(lambda: total() == 14, "Station state lost on stop/start")
        assert query_result() == original_result
        supervision = None
        if profile == "reference":
            # Exercise the server-owned actuator through a real provider stop,
            # native retry and fresh activation, keeping the same poisoned head.
            previous = installation.process("ledger")
            failed_input = installation.enqueue("proof-supervised-failure", "ledger", "invalid")
            deadline = time.monotonic() + 240
            previous_worker = previous["binding"]["activation"]["worker_incarnation"]
            retried = None

            def retry_recorded():
                nonlocal retried
                current = installation.process("ledger")
                if current["generation"] <= previous["generation"]:
                    return False
                if current["failure"] is None or current["binding"]["last_worker_incarnation"] != previous_worker:
                    retried = current
                    return True
                return False

            await_value(retry_recorded, "Provider stop and native retry did not settle",
                        seconds=max(0, deadline-time.monotonic()))
            replaced_capacity = False
            if retried["binding"]["last_worker_incarnation"] == previous_worker:
                # Native retry requires a confirmed stop, but Substrate may
                # cold-boot on the same pod. That pod remains fenced. Supply
                # fresh test-owned placement explicitly; Station credentials
                # and the runtime controller have no pod-deletion authority.
                assert retried["owner"] is None and retried["binding"]["activation"] is None
                pods = json.loads(launcher.kube("get", "pods", "-o", "json", capture=True))["items"]
                pod = next((p for p in pods if list(uuid.UUID(p["metadata"]["uid"]).bytes) == previous_worker), None)
                if pod is not None:
                    launcher.kube("delete", "pod", pod["metadata"]["name"], "--grace-period=0", "--force")
                    replaced_capacity = True

            def exhausted():
                child = installation.ledger_observation()['child']
                return child and child['attempts'] == 1 and child['phase'] == 'exhausted'

            await_value(exhausted, "Provider-bound retry did not exhaust its one attempt",
                        seconds=max(0, deadline-time.monotonic()))
            failed = installation.process("ledger")
            assert failed["pid"] == previous["pid"] and failed["generation"] > previous["generation"]
            blocked = actor("ledger")["progress"]
            saved_input = json.loads(installation.request_path('proof-supervised-failure').read_text())
            assert blocked["blocked"] and int(blocked["input"]["operation"]["operation"]) == saved_input["operation"]
            assert int(blocked["input"]["ordinal"]) == 0
            assert int(blocked["failure"]) == installation.ledger_observation()["child"]["failure"]
            # The original input remains blocked at the replacement generation.
            incarnation = failed["binding"]["last_worker_incarnation"]
            assert incarnation is not None and incarnation != previous["binding"]["activation"]["worker_incarnation"]
            supervision = {"input": failed_input, "attempts": 1, "phase": "exhausted",
                           "test_replaced_worker_capacity": replaced_capacity, "retried": retried,
                           "before": previous, "after": failed}
        evidence = ROOT / ".cache/m9" / ("station-" + profile + "-evidence.json")
        write(evidence, {"profile": profile, "processes": records, "before": before,
                         "recovered": recovered, "upgraded": upgraded, "actors": observed_actors,
                         "retained_query": original_result, "total": 14, "supervision": supervision})
        invoke("down")
        invoke("reset")
    except BaseException:
        print("Station launcher evidence retained at " + str(installation.path), file=sys.stderr)
        raise
    print(f"Station {profile}: registry/call/Arrow exchange, same-PID recovery and upgrades across three workers, Board provenance and persistent stop/start passed")


if __name__ == "__main__":
    exercise(*sys.argv[1:])
