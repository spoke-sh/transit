"""An explicitly associated native resource bounds suspension and survives restart."""
import json
import time

from interfaces.inspection.inspection import System


def run(server, cli):
    with System(server, cli, clock_error_ms=10000, request_timeout_ms=5000, server=server) as s:
        deadline = int(time.time() * 1000) + 120000
        pid = s.command({"create": {"required": [b"data".hex(), None, None, None]}})
        resource = s.command({"create_resource": {"writer": pid, "deadline_ms": deadline, "history_ms": 0}})
        s.command({"grant_resource": {"resource": resource, "subject": 0, "permissions": 7}})
        s.command({"associate": {"pid": pid, "name": b"data".hex(), "resource": resource}})
        s.command({"initialize": {"pid": pid, "expected_generation": 1}})
        s.command({"own": {"pid": pid, "worker": 0, "expected_generation": 2}})

        def query(kind, **values):
            # Reclamation can publish between acquiring and validating a
            # current read. Restart only that read; retain no mixed-cut values.
            until = time.monotonic() + 5
            while True:
                status, response = s.native_query({'resource': resource}, status=None)
                if status == 200:
                    metadata = response['body']['resource']
                    break
                assert status == 409 and response == {'err': 'Conflict'} and time.monotonic() < until, (status, response)
                time.sleep(.025)
            if kind == 'resources': return {'resources': [metadata]}
            return s.native_query({'entries': {'resource': resource, 'revision': metadata['revision'], **values}})['body']['entries']['page']

        def rejection(command, name):
            body = s.post("/v1/command", s.signed(command, s.sequence + 1), 422)
            assert body["err"] == name, body

        def accept(generation, position, total):
            process = s.native_query({"process": pid})["body"]["process"]["process"]
            revision = query("resources")["resources"][0]["revision"]
            view = s.command({"open_view": dict(pid=pid, generation=generation, input=position,
                             expected_revision=process["revision"], resource=resource, revision=revision,
                             deadline_ms=int(time.time() * 1000) + 30000)})
            s.command({"turn": dict(pid=pid, generation=generation, input=position,
                       expected_revision=process["revision"], views=[view, None, None, None], write_view=view,
                       mutations=[dict(key=b"balance".hex(), value=bytes([total]).hex()), None, None, None])})
            entry = query("entries")["entries"][0]
            assert entry["key"] == b"balance".hex() and entry["value"] == bytes([total]).hex(), entry

        accept(3, s.command({"send": {"pid": pid, "value": b"7".hex()}}), 7)
        captured = query("entries")
        s.authority.kill(); s.authority.wait(timeout=10)
        s.restart_authority()
        assert query("entries") == captured
        rejection({"suspend": {"pid": pid, "expected_generation": 3,
            "resume_before_ms": deadline + 1}}, "StateResourceExpired")
        s.command({"suspend": {"pid": pid, "expected_generation": 3,
            "resume_before_ms": int(time.time() * 1000) + 30000}})
        pending = s.command({"send": {"pid": pid, "value": b"5".hex()}})
        s.command({"resume": {"pid": pid, "expected_generation": 4}})
        s.command({"own": {"pid": pid, "worker": 0, "expected_generation": 5}})
        accept(6, pending, 12)
        # Separate admission's deadline refusal from asynchronous reclamation.
        # The former fixture started maintenance only after this assertion. The
        # composed server always owns maintenance, so begin a fresh bounded
        # interval before suspension, then restore the 25 ms cleanup cadence.
        s.server.config['external']['maintenance'] = {'interval_ms': 60000}
        s.server.path.write_text(json.dumps(s.server.config))
        s.restart_authority()
        # Admission must also fit the full configured uncertainty bound, not
        # just the smaller error reported by a particular developer machine.
        bound = int(time.time() * 1000) + 15000
        s.command({"suspend": {"pid": pid, "expected_generation": 6, "resume_before_ms": bound}})
        # The profile admits up to 10s of trusted-clock uncertainty. Wait beyond
        # that full bound; local wall time alone is not proof of known expiry.
        while int(time.time() * 1000) <= bound + 10050: time.sleep(.05)
        # PID-owned required state shares the expired suspension horizon; that
        # dependency is checked before the resume transition's own deadline.
        rejection({"resume": {"pid": pid, "expected_generation": 7}}, "DeadlineExpired")
        # Native local storage has one physical owner. Maintenance runs within
        # that node; a second process cannot open the same durable directory.
        # The server already owns a separately authorized maintenance identity.
        s.server.config['external']['maintenance'] = {'interval_ms': 25}
        s.server.path.write_text(json.dumps(s.server.config))
        s.restart_authority()
        maintenance = s.authority
        until = time.monotonic() + 15
        while query("resources")["resources"][0]["phase"] != "reclaimed":
            assert time.monotonic() < until and maintenance.poll() is None
            time.sleep(.1)
        assert s.inspect("process", pid)["processes"][0]["lifecycle"] == "expired"
        rejection({"own": {"pid": pid, "worker": 0, "expected_generation": 6}}, "RetiredProcess")
        s.authority.kill(); s.authority.wait(timeout=10)
        s.restart_authority()
        assert query("resources")["resources"][0]["phase"] == "reclaimed"
        rejection({"own": {"pid": pid, "worker": 0, "expected_generation": 6}}, "RetiredProcess")
    print("Explicit PID dependency survived recovery, constrained suspension, and remained reclaimed after expiry and restart")
