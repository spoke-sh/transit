"""Database-owned SQL recovery: exact admission, lost commits, fencing and reads."""
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from harness.services import free_port, wait_ready
from runner.capture import identity, provenance
from runner.paths import ROOT


def run(node, catalog, gateway):
    node, catalog, gateway = [str(Path(p).resolve()) for p in (node, catalog, gateway)]
    with tempfile.TemporaryDirectory(prefix='transit-sql-database-', dir='/var/tmp', delete=False) as directory:
        root = Path(directory)
        installation_identity = dict(source=provenance(ROOT),
            binaries=[identity(Path(binary)) for binary in (node, catalog, gateway)])
        (root/'identity.json').write_text(json.dumps(installation_identity))
        http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        port = free_port()
        direct = f'http://127.0.0.1:{port}'
        public = json.loads(subprocess.check_output([catalog, 'public'], timeout=10))
        config = root/'node.json'
        settings = dict(profile='native_v1', genesis=dict(realm=46, root_key=public,
                        max_clock_error_ms=10000), local_directory=str(root/'native'),
                        port=port, resident_pages=8, request_timeout_ms=10000)
        config.write_text(json.dumps(settings))
        armed = None
        accepted = None
        committed = None
        committed_saved = None
        recovered = False
        repeated = False
        saved_recoveries = 0
        capacity_binding = capacity_receipt = None
        capacity_armed = False
        capacity_repeats = 0
        foreground_binding = foreground_receipt = foreground_saved = foreground_result = None
        foreground_repeats = 0
        catalog_winners = {}
        sends = turns = table_calls = 0
        upstream_calls = 0
        failures = []
        upstream = threading.local()
        # Serialize the fault boundary with subsequent requests: a caller whose
        # transport deadline expires before commit must not recover/settle that
        # commit before the supervisor has killed both processes.
        requests = threading.Lock()
        commit_cut = threading.Event()
        commit_fault_active = False

        class Proxy(BaseHTTPRequestHandler):
            protocol_version = 'HTTP/1.1'
            def setup(self):
                super().setup()
                self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            def log_message(self, *_): pass
            def do_POST(self):
                if commit_fault_active:
                    with requests:
                        if commit_cut.is_set():
                            self.close_connection = True
                            return
                        self.forward()
                else:
                    self.forward()
            def forward(self):
                nonlocal armed, accepted, committed, recovered, repeated, sends, turns, table_calls
                nonlocal saved_recoveries, committed_saved
                nonlocal upstream_calls
                nonlocal capacity_binding, capacity_receipt, capacity_repeats, capacity_armed
                nonlocal foreground_binding, foreground_receipt, foreground_saved, foreground_result, foreground_repeats
                body = self.rfile.read(int(self.headers['Content-Length']))
                upstream_calls += 1
                connection = getattr(upstream, 'conn', None)
                if connection is None:
                    connection = upstream.conn = HTTPConnection('127.0.0.1', port, timeout=15)
                try:
                    request = json.loads(body)
                    saved_request = request.get('action', {}).get('commit_saved') if self.path == '/table/v1' else None
                    combined = request.get('action', {}).get('client_token', {}).get('commit_table') if self.path == '/table/v1' else None
                    if combined and armed in ('settlement', 'foreground-before', 'foreground-after'):
                        # Pending and settlement faults require a split winner.
                        # Let a signed caller bind the same staged intent first.
                        # Forward the original combined request unmodified.
                        path = root/'competing-binding.json'
                        path.write_text(json.dumps(combined))
                        try:
                            winner = call(gateway, 'competing-bind')
                        finally:
                            path.unlink()
                        catalog_winners[armed] = winner['operation']
                    if armed == 'foreground-before' and saved_request:
                        # A storage epoch fence can refuse a private candidate
                        # after the SQL token was accepted, before Table commit.
                        foreground_saved = saved_request
                        armed = None
                        data, status = b'{"err":"Conflict"}', 409
                    else:
                        connection.request('POST', self.path, body, {'Content-Type': 'application/json'})
                        response = connection.getresponse()
                        data, status = response.read(), response.status
                    if self.path == '/v1/command':
                        command = request['request']['command']
                        sends += int('send' in command)
                        turns += int('turn' in command or 'turn_with_versions' in command)
                    if self.path == '/table/v1':
                        table_calls += 1
                        action = request['action']
                        operation = action.get('operation')
                        saved = action.get('commit_saved')
                        binding = action.get('client_token', {}).get('bind')
                        settlement = action.get('client_progress', {}).get('update')
                        if status == 200 and combined:
                            receipt = json.loads(data)['result']['client_token']
                            assert receipt['binding'] == combined
                            if armed in catalog_winners:
                                assert receipt['table_result'] is None
                                assert int(receipt['operation_id']) == catalog_winners[armed]
                            else:
                                assert receipt['table_result']['committed']['position'] == receipt['position']
                        if status == 200 and binding and armed in ('foreground-before', 'foreground-after'):
                            assert foreground_binding is None, 'Foreground recovery admitted a second SQL token'
                            foreground_binding = binding
                            foreground_receipt = json.loads(data)['result']['client_token']
                        if saved and foreground_saved is not None:
                            assert saved == foreground_saved, 'Foreground recovery changed the frozen intent'
                            if status == 200:
                                outcome = json.loads(data)['result']
                                if foreground_result is not None:
                                    assert outcome == foreground_result, 'Foreground recovery replaced the original outcome'
                                foreground_result = outcome
                                foreground_repeats += 1
                        if status == 200 and saved and armed == 'foreground-after':
                            # The same refusal may follow acceptance. Recover
                            # the original receipt rather than submit SQL again.
                            foreground_saved = saved
                            foreground_result = json.loads(data)['result']
                            armed = None
                            data, status = b'{"err":"Conflict"}', 409
                        if status == 200 and combined:
                            if capacity_armed:
                                # Acceptance happened, but its response looks
                                # temporarily unavailable. The runtime may only
                                # repeat this exact frozen binding and token.
                                capacity_binding = combined
                                capacity_receipt = json.loads(data)['result']['client_token']
                                capacity_armed = False
                                status, data = 503, b'{"err":"HttpCapacity"}'
                            elif capacity_binding is not None and combined['key'] == capacity_binding['key']:
                                assert combined == capacity_binding
                                assert json.loads(data)['result']['client_token'] == capacity_receipt
                                capacity_repeats += 1
                        if status == 200 and operation and committed and operation['binding'] == committed[0]:
                            if operation['command'] == 'inspect':
                                assert json.loads(data)['result'] == committed[1]
                                recovered = True
                            if operation['command'] == 'execute': repeated = True
                        if status == 200 and saved and committed and saved['binding'] == committed[0]:
                            # commit_saved is independently idempotent. Resolve
                            # the original frozen request and require its exact
                            # durable result, then check rows/counts below.
                            assert saved == committed_saved
                            assert json.loads(data)['result'] == committed[1]
                            recovered = True
                            saved_recoveries += 1
                        if status == 200 and armed == 'admission' and (binding or combined):
                            result = json.loads(data)
                            accepted = result['result']['client_token']
                            armed = None
                            result['context'][0] ^= 1
                            data = json.dumps(result).encode()
                        if status == 200 and armed == 'settlement' and settlement and not settlement['pending']:
                            armed = None
                            result = json.loads(data)
                            result['context'][0] ^= 1
                            data = json.dumps(result).encode()
                        if status == 200 and armed == 'commit' and ((operation and operation['command'] == 'execute') or saved):
                            result = json.loads(data)
                            outcome = result['result'].get('ddl', result['result'].get('rows', {}))
                            if 'committed' in outcome:
                                committed = (operation or saved)['binding'], result['result']
                                committed_saved = saved
                                # Exercise the original race deliberately: the
                                # five-second client deadline expires before it
                                # learns the commit. Later recovery requests are
                                # held by requests until the crash cut is armed.
                                self.connection.settimeout(10)
                                try:
                                    assert self.connection.recv(1, socket.MSG_PEEK) == b'', 'caller did not abandon lost reply'
                                except ConnectionResetError:
                                    pass
                                armed = None
                                self.close_connection = True
                                commit_cut.set()
                                return
                    self.send_response(status)
                    self.send_header('Content-Length', str(len(data)))
                    self.send_header('Content-Type', 'application/json')
                    self.end_headers()
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    connection.close()
                    upstream.conn = None
                except BaseException as error:
                    connection.close()
                    upstream.conn = None
                    failures.append(repr(error))
        def start_proxy():
            server = ThreadingHTTPServer(('127.0.0.1', 0), Proxy)
            # server_close joins every handler after the helper closes its
            # sockets, including attempts queued behind the commit boundary.
            server.daemon_threads = False
            serving = threading.Thread(target=server.serve_forever, daemon=True)
            serving.start()
            return server, serving, f'http://127.0.0.1:{server.server_port}'
        proxy, thread, url = start_proxy()
        log = (root/'node.log').open('w+')
        authority = None
        started = time.monotonic()
        try:
            subprocess.run([node, str(config), '--initialize'], stdout=log, stderr=subprocess.STDOUT, check=True, timeout=30)
            def start():
                # The old process closed every upstream keep-alive socket.
                process = subprocess.Popen([node, str(config)], stdout=log, stderr=subprocess.STDOUT)
                wait_ready(http, process, direct+'/health')
                return process
            def call(binary, mode, *args, fail=False):
                result = subprocess.run([binary, url, mode, str(root), *map(str, args)], capture_output=True, text=True, timeout=300)
                if fail:
                    assert result.returncode != 0, f'{mode}: missing fault'
                    return
                assert result.returncode == 0, f'{mode}: {result.stderr[-12000:]}'
                return json.loads(result.stdout)
            def crash_after_commit(label):
                nonlocal armed, proxy, thread, url, commit_fault_active
                assert not commit_cut.is_set()
                commit_fault_active = True
                armed = 'commit'
                with (root/f'{label}-fault.log').open('w+') as output:
                    worker = subprocess.Popen([gateway, url, 'run', str(root)],
                                              stdout=output, stderr=subprocess.STDOUT)
                    try:
                        deadline = time.monotonic() + 300
                        while not commit_cut.wait(.05):
                            assert worker.poll() is None, f'{label}: helper exited before commit fault'
                            assert time.monotonic() < deadline, f'{label}: commit fault did not fire'
                        assert armed is None and committed
                        assert not recovered and not repeated, 'commit recovered before process death'
                    finally:
                        worker.kill(); worker.wait(timeout=10)
                authority.kill(); authority.wait(timeout=10)
                # Join all old connections before reopening admission; no
                # delayed pre-crash request may reach the replacement authority.
                proxy.shutdown(); proxy.server_close(); thread.join(timeout=5)
                assert not thread.is_alive()
                commit_cut.clear()
                commit_fault_active = False
                proxy, thread, url = start_proxy()
            authority = start()
            call(catalog, 'provision')
            authority.terminate(); authority.wait(timeout=10)
            settings['table'] = json.loads((root/'catalog-node.json').read_text())
            config.write_text(json.dumps(settings))
            authority = start()
            call(catalog, 'initialize')
            call(gateway, 'provision')
            cancelled = call(gateway, 'enqueue', 1, 'CREATE TABLE cancelled_data (id BIGINT NOT NULL, PRIMARY KEY (id))')
            call(gateway, 'cancel', cancelled['operation'])
            call(gateway, 'run')
            assert call(gateway, 'status', cancelled['operation'])['summary'] == 'cancelled'
            sql = 'CREATE TABLE wire_data (id BIGINT NOT NULL, value BIGINT NOT NULL, PRIMARY KEY (id))'
            armed = 'admission'
            call(gateway, 'enqueue', 2, sql, fail=True)
            assert armed is None and accepted
            created = call(gateway, 'enqueue', 2, sql)
            assert created['operation'] == int(accepted['operation_id'])
            call(gateway, 'enqueue', 2, sql+' ', fail=True)
            assert call(gateway, 'status', created['operation'])['summary'] == 'none'
            assert call(gateway, 'replace')['stale_rejected']
            crash_after_commit('ddl')
            authority = start()
            call(gateway, 'run')
            assert recovered and not repeated
            assert call(gateway, 'status', created['operation'])['summary'] == 'applied'
            assert call(catalog, 'inspect', 'wire_data')['count'] == 0
            inserted = call(gateway, 'enqueue', 3, 'INSERT INTO wire_data (id, value) VALUES (1, 10), (2, 20), (3, 30)')
            recovered = repeated = False
            crash_after_commit('insert')
            authority = start()
            call(gateway, 'replace')
            call(gateway, 'run')
            assert recovered and not repeated
            result = call(gateway, 'status', inserted['operation'])
            assert (result['summary'], result['matched'], result['changed']) == ('applied', 3, 3), result
            assert call(catalog, 'inspect', 'wire_data')['count'] == 3
            assert call(gateway, 'read', 'postgres', 'SELECT value FROM wire_data WHERE id = $1', 2)['rows'] == [[20]]
            assert call(gateway, 'read', 'postgres', 'SELECT value FROM wire_data WHERE id = $1', 'null')['rows'] == []
            assert call(gateway, 'read', 'mysql', 'SELECT `value` FROM `wire_data` WHERE `id` = ?', 3)['rows'] == [[30]]
            grouped = 'SELECT `a`.`id`, SUM(`b`.`value`) AS `total` FROM `wire_data` `a` JOIN `wire_data` `b` ON `a`.`id` = `b`.`id` GROUP BY `a`.`id`'
            assert call(gateway, 'read', 'mysql', grouped)['rows'] == [[1, 10], [2, 20], [3, 30]]
            updated = call(gateway, 'enqueue', 4, 'UPDATE wire_data SET value = 10 WHERE id = 1')
            call(gateway, 'run')
            result = call(gateway, 'status', updated['operation'])
            assert (result['matched'], result['changed']) == (1, 0), result
            history = call(gateway, 'history')
            assert history == dict(count=31, pages=4, empty_scheduling_indexes=True), history
            capacity_armed = True
            result = call(gateway, 'runtime', 'UPDATE wire_data SET value = 21 WHERE id = 2')
            assert (result['outcome']['state'], result['outcome']['matched'], result['outcome']['changed']) == ('applied', 1, 1), result
            assert result['pending'] is False, result
            armed = 'admission'
            uncertain = call(gateway, 'runtime-uncertain', 'UPDATE wire_data SET value = 21 WHERE id = 2')
            assert armed is None and uncertain == dict(uncertain_decision_recovered=True, pending=False), uncertain
            armed = 'settlement'
            settled = call(gateway, 'runtime-settlement', 'UPDATE wire_data SET value = 21 WHERE id = 2')
            assert armed is None and settled['pending'] is False, settled
            assert settled['operation'] == catalog_winners['settlement']
            assert (settled['outcome']['state'], settled['outcome']['matched'], settled['outcome']['changed']) == ('applied', 1, 0), settled
            for boundary, value in (('before', 22), ('after', 21)):
                foreground_binding = foreground_receipt = foreground_saved = foreground_result = None
                foreground_repeats = 0
                armed = 'foreground-'+boundary
                result = call(gateway, 'runtime-settlement', f'UPDATE wire_data SET value = {value} WHERE id = 2')
                assert armed is None and foreground_binding and foreground_saved and foreground_result
                assert foreground_binding['intent']['table'] == foreground_saved
                assert result['operation'] == int(foreground_receipt['operation_id']) == catalog_winners['foreground-'+boundary]
                assert (result['outcome']['state'], result['outcome']['matched'], result['outcome']['changed']) == ('applied', 1, 1), result
                assert result['pending'] is False and foreground_repeats >= 1, result
                assert call(gateway, 'read', 'mysql', 'SELECT value FROM wire_data WHERE id = ?', 2)['rows'] == [[value]]
            foreground_saved = None
            values = ', '.join(f'({i}, {i * 10})' for i in range(4, 71))
            seeded = call(gateway, 'enqueue', 9001, f'INSERT INTO wire_data (id, value) VALUES {values}')
            call(gateway, 'run')
            result = call(gateway, 'status', seeded['operation'])
            assert (result['summary'], result['matched'], result['changed']) == ('applied', 67, 67), result
            call(gateway, 'app-config', 5432)
            framing = call(gateway, 'session-framing')
            assert framing == dict(framing_refusals=17, exact_repeats=15, advanced_recoveries=2, revoked_results=3), framing
            staged = call(gateway, 'workload-stage')
            assert staged == dict(workloads=5, pending=True), staged
            original_bindings = (root/'sql-workload-bindings.json').read_bytes()
            authority.kill(); authority.wait(timeout=10)
            authority = start()
            workload_first = call(gateway, 'workload-read')
            assert workload_first == dict(workloads=5, rows=116, batches=8,
                                         originals_verified=False, revoked_terminals=5), workload_first
            original_observations = (root/'sql-workload-observations.json').read_bytes()
            authority.kill(); authority.wait(timeout=10)
            authority = start()
            workload_recovered = call(gateway, 'workload-read')
            assert workload_recovered == dict(workloads=5, rows=116, batches=8,
                                             originals_verified=True, revoked_terminals=5), workload_recovered
            assert original_bindings == (root/'sql-workload-bindings.json').read_bytes()
            assert original_observations == (root/'sql-workload-observations.json').read_bytes()
            with subprocess.Popen([gateway, url, 'idle', str(root)], stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True) as idle:
                deadline = time.monotonic() + 60
                while not (root/'idle-ready').exists():
                    assert idle.poll() is None, idle.stderr.read() if idle.poll() is not None else ''
                    assert time.monotonic() < deadline, 'recovery did not park after startup discovery'
                    time.sleep(.01)
                before_idle = upstream_calls
                output, errors = idle.communicate(timeout=10)
                assert idle.returncode == 0, errors
                assert json.loads(output) == dict(parked=True)
                idle_requests = upstream_calls - before_idle
                assert idle_requests == 0, (before_idle, upstream_calls)
            assert call(gateway, 'cancel-cleanup') == dict(cleanup_cancelled=True, joined=True)
            assert sends == turns == 0, 'SQL database work dispatched Station messages or turns'
            assert capacity_repeats == 1, capacity_repeats
            assert not failures, failures
            print(json.dumps(dict(profile='native_sql_database', identity=installation_identity, exact_token_recovery=True,
                                  committed_reply_timeout_crashes=2,
                                  fenced_replacements=2, direct_outcome_recovered=recovered,
                                  explicit_execute_repeated=repeated, saved_receipt_recoveries=saved_recoveries,
                                  exact_counts=True, history=history,
                                  framing=framing, exact_capacity_retries=capacity_repeats, cleanup_cancelled_and_joined=True,
                                  workload_recovery=workload_recovered, workload_process_deaths=2,
                                  settled_idle_upstream_requests=idle_requests,
                                  lost_table_decision_recovered=True, lost_settlement_reply_recovered=True,
                                  competing_catalog_winners=len(catalog_winners),
                                  foreground_conflicts_recovered_before_and_after_commit=True,
                                  station_sends=sends, station_turns=turns,
                                  table_requests=table_calls, seconds=round(time.monotonic()-started, 3))))
        finally:
            if authority is not None:
                authority.kill(); authority.wait(timeout=10)
            proxy.shutdown(); proxy.server_close(); thread.join(timeout=5)
            if sys.exc_info()[0]:
                log.flush(); log.seek(0); sys.stderr.write(log.read()[-6000:])
                if failures: print(failures, file=sys.stderr)
                print(f'Failed SQL recovery fixture retained privately at {root}', file=sys.stderr)
            log.close()
            if not sys.exc_info()[0]:
                shutil.rmtree(root)

if __name__ == '__main__': run(*sys.argv[1:])
