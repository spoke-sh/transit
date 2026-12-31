"""Independent byte expectations and a broken-codec control for payload reports."""
import copy
import hashlib
import io
import json
from contextlib import redirect_stdout
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

import pyarrow as pa
from performance.console.console_latency import override, representation_sample, local_trace
from performance.console import command_timing, gate, resources, startup_capture, startup_review, statements, table_baseline
from performance.mutations.mutation_latency import distribution
from performance.console.startup import timings as startup_timings, run as startup_run


class ReadWork(unittest.TestCase):
    def rows(self):
        from performance.console import read_work as work
        cut = 0
        for index, (cycle, case) in enumerate(work.EXPECTED, 1):
            ticket = f'{index:032x}'
            row = dict.fromkeys(work.FIELDS, 0)
            empty = dict.fromkeys(work.IO, 0)
            ops = {key: dict(dict.fromkeys(work.TIMING, 0), io=empty.copy()) for key in work.OPERATIONS}
            row.update(ordinal=index, activation=7, session=8, ticket=ticket,
                       requests=1, finished=1, execute=1, authorization=1,
                       background=dict(empty, file_sync=1, file_ok=1), unassigned=empty.copy(),
                       owners={key: empty.copy() for key in work.OWNERS}, operations=ops)
            ops['other']['calls'] = 1
            if case.startswith('select_'):
                if case in ('select_cold', 'select_after_write', 'select_after_update', 'select_after_delete'):
                    cut += 1
                    row['first' if cut == 1 else 'replace'] = 1
                    for key in ('pin', 'stage', 'bind' if cut == 1 else 'update'):
                        ops[key]['calls'] = 1
                    ops['release']['calls'] = int(cut > 1)
                    for owner in ('table', 'catalog', 'inventory', 'objects'):
                        for field in ('writes', 'logical', 'written_bytes', 'payload_bytes',
                                      'file_sync', 'file_ok', 'dir_sync', 'dir_ok'):
                            row['owners'][owner][field] = 1
                            ops['pin']['io'][field] += 1
                else:
                    row['borrow'] = 1
                ops['scan']['calls'] = 1
                ops['inspect']['calls'] = int(cut == 1 and case == 'select_cold')
                row.update(cut=cut, changed_lsn=cut, closed=1, close_result=1,
                           slot_inspect=int(case == 'select_cold'))
            row['children'] = row['joined'] = sum(x['calls'] for x in ops.values())
            yield [cycle, case, ticket, row, 8]

    def test_transaction_dispatch_windows(self):
        from performance.console import read_work, sql_work
        _, _, ticket, row, _ = next(self.rows())
        calls = {key: dict.fromkeys(sql_work.ACTIONS, 0) for key in sql_work.SCOPES}
        calls['foreground']['lookup'] = 1
        tx = dict.fromkeys(sql_work.FIELDS, 0)
        tx['stages'] = {key: dict.fromkeys(sql_work.COST, 0) for key in sql_work.STAGES}
        tx['stages']['other'].update(syncs=8, wal=4)
        window = dict(work=row, calls=calls, transaction=tx)

        def accept(item, total=1, native=True, verifier=None, inner=None):
            sql_work.check(verifier or read_work.Verifier({}), ticket, item,
                           {'local:table': total, 'local:other': 8}, native, False,
                           inner={'local:table': total if inner is None else inner})
        verifier = read_work.Verifier({})
        accept(window, verifier=verifier)
        accept(window, total=2, inner=1)
        for invalid in (dict(total=0), dict(total=2), dict(native=False), dict(verifier=verifier)):
            with self.assertRaises(ValueError):
                accept(window, **invalid)
        for field in ['lost', 'joined', 'finished', 'execute']:
            with self.assertRaises(ValueError):
                accept(dict(window, work=dict(row, **{field: row[field]+1})))
        wire = dict(window, work=dict(row, requests=0, finished=0, execute=0), transaction=dict(tx, wire=1))
        accept(wire, native=False)
        with self.assertRaises(ValueError):
            accept(wire)
        for field in ['selected', 'retained', 'allowance', 'prepared', 'released', 'decided', 'drained']:
            with self.assertRaises(ValueError):
                accept(dict(window, transaction=dict(tx, **{field: 1})))
        for field in ['syncs', 'sync_ns', 'wal', 'elapsed_ns']:
            invalid = copy.deepcopy(window)
            invalid['transaction']['stages']['selection'][field] = 1
            with self.assertRaises(ValueError):
                accept(invalid)
        calls['unassigned']['bind'] = True
        with self.assertRaises(ValueError):
            accept(window, total=2)

    def verify(self, rows, binary='a'):
        from performance.console.read_work import Verifier
        verifier = Verifier({'node': 'a'})
        for args in rows:
            verifier.accept(*args)
        verifier.complete({'node': binary})

    def test_attribution_requires_exact_join_and_completion(self):
        rows = list(self.rows())
        self.assertEqual(len(rows), 159)
        self.verify(rows)
        for bad in (rows[:-1], rows[:1] + rows, [rows[1], rows[0], *rows[2:]], rows + rows[:1]):
            with self.assertRaises(ValueError):
                self.verify(bad)
        with self.assertRaises(ValueError):
            self.verify(rows, binary='b')
        for key in ('activation', 'session', 'ticket', 'ordinal', 'lost', 'children',
                    'finished', 'execute', 'closed', 'cut', 'changed_lsn', 'confirmed', 'slot_inspect', 'close_result'):
            with self.subTest(key=key), self.assertRaises(ValueError):
                bad = copy.deepcopy(rows[:2])
                bad[1][3][key] = 0 if bad[1][3][key] else 1
                self.verify(bad + rows[2:])

    def test_lost_observation_or_interrupted_oracle_cannot_complete(self):
        from performance.console.read_work import Driver
        with tempfile.TemporaryDirectory() as root:
            for index, failure in enumerate(('lost', 'prefix', 'private', 'overflow', 'refusal')):
                with self.subTest(failure=failure), redirect_stdout(io.StringIO()) as output:
                    driver = Driver(Path(root) / str(index), {'cli': __file__}, False)
                    driver.begin(0, 'select_cold')
                    row = next(self.rows())[3]
                    row['ticket'] = driver.marker.read_text()
                    if failure == 'lost':
                        probe = Mock()
                        probe.snapshot.side_effect = EOFError('private')
                        driver.interrupt(probe)
                    else:
                        driver.stop()
                        if failure == 'refusal':
                            row['operations']['pin']['failures'] = 1
                            row['finished'] = 0
                        if failure == 'private':
                            row['sql'] = 'private'
                        driver.result.write_text('x' * 16385 if failure == 'overflow' else json.dumps(row))
                        if failure == 'prefix':
                            driver.collect({'local:table': 8})
                            self.assertEqual(output.getvalue(), '')
                        else:
                            with self.assertRaises(ValueError):
                                driver.collect({'local:table': 8})
                        driver.interrupt(Mock())
                    diagnostic = json.loads(output.getvalue())
                    self.assertEqual(diagnostic['outcome'], 'interrupted')
                    if failure == 'refusal':
                        self.assertEqual(diagnostic['operations']['pin']['failures'], 1)
                    elif failure != 'prefix':
                        self.assertEqual(diagnostic['lost'], 1)
                    self.assertNotIn('private', output.getvalue())

    def test_silent_storage_probe_cannot_prove_an_acquisition(self):
        rows = list(self.rows())
        cold, warm = rows[0][3], rows[1][3]
        cold['owners'] = warm['owners']
        cold['operations']['pin']['io'] = warm['operations']['pin']['io']
        with self.assertRaisesRegex(ValueError, 'Missing storage work'):
            self.verify(rows)

    def test_correct_process_sum_does_not_prove_foreground_work(self):
        rows = list(self.rows())
        warm = rows[1][3]
        for key in ('file_sync', 'file_ok'):
            warm['background'][key] = 0
            warm['operations']['other']['io'][key] = warm['owners']['table'][key] = 1
        with self.assertRaisesRegex(ValueError, 'Warm read'):
            self.verify(rows)


def export_timings(entries):
    with tempfile.TemporaryDirectory() as temporary:
        path = Path(temporary) / 'startup.jsonl'
        path.write_text(''.join(json.dumps(entry) + '\n' for entry in entries))
        return startup_timings(path)


class StartupReview(unittest.TestCase):
    def test_collector_stops_at_failure_and_preserves_original_bytes(self):
        def launch(args, *, cwd, stdout, stderr):
            self.assertEqual(cwd, source)
            self.assertEqual(args[2:4], ['tests/runner/launch.py', 'tests/performance/console/console_latency.py'])
            self.assertEqual(args[4:7], [str(binary)] * 3)
            debug = '--startup-debug' in args
            self.assertEqual('--startup-commands' in args, debug)
            stdout.write(b'prefix' if debug else b'complete')
            stderr.write(b'private')
            return subprocess.CompletedProcess(args, int(debug))

        with tempfile.TemporaryDirectory() as tmp, patch.object(startup_capture, 'admission') as lock, \
                patch.object(startup_capture.os, 'sched_getaffinity', return_value=set(range(4))), \
                patch.object(subprocess, 'check_output', side_effect=['pin', b''] * 3), \
                patch.object(subprocess, 'run', side_effect=launch) as run:
            source = Path(tmp) / 'source'
            binary = Path(tmp) / 'cli'
            binary.write_bytes(b'cli')
            capture = Path(tmp) / 'output'
            sha = hashlib.sha256(b'cli').hexdigest()
            with self.assertRaisesRegex(ValueError, 'digest'):
                startup_capture.collect(capture, source, binary, 'pin', 'foreign')
            with self.assertRaisesRegex(ValueError, '2-debug exited 1'):
                startup_capture.collect(capture, source, binary, 'pin', sha, commands=True)
            lock.assert_called_once_with('exclusive')
            self.assertEqual(run.call_count, 2)
            failed = capture / '2-debug'
            self.assertEqual(json.loads((failed / 'result.json').read_text()),
                             dict(exit_code=1, sha256=hashlib.sha256(b'prefix').hexdigest()))
            self.assertEqual((failed / 'stderr').read_bytes(), b'private')
            with self.assertRaises(FileExistsError):
                startup_capture.collect(capture, source, binary, 'pin', sha)
            self.assertEqual((failed / 'startup.jsonl').read_bytes(), b'prefix')

    def sample(self, index=0, debug=True, retry=False):
        # Construct raw events independently of the reader, then exercise the real exporter.
        events = []

        def span(kind, number, parent, operation, duration, outcome='ok'):
            event = dict(name=f'server.startup.{kind}', outcome=outcome, operation=operation)
            events.append(dict(span_id=f'{number:016x}', parent_span_id=f'{parent:016x}',
                               event=event, duration_ns=duration))

        if retry:
            prior = ['configuration', 'installation', 'storage', 'storage', 'node', 'journal_recovery',
                     'application_recovery']
            for i, name in enumerate(prior, 110):
                span('phase', i, 101, name, 1)
            span('work', 103, 102, 'native_submit', 7, 'timeout')
            span('phase', 102, 101, 'provisioning', 10, 'failed')
            span('complete', 101, 0, None, 11 + len(prior), 'failed')
        names = ['retry_delay'] if retry else ['configuration', 'installation', 'storage']
        names += ['storage', 'node', 'journal_recovery', 'application_recovery', 'provisioning']
        if index == 0:
            names.append('node_restart')
        names += ['board_provisioning', 'workers', 'table_readiness', 'configuration_checkpoint',
                  'gateway', 'sql_setup', 'board', 'sql_readiness']
        for i, name in enumerate(names, 2):
            if debug and name == 'provisioning' and index == 0:
                span('work', 40, i, 'native_submit', 12)
                span('work', 41, i, 'native_submit', 11)
            if debug and name == 'sql_setup':
                span('work', 42, 43, 'native_submit', 8)
                span('work', 43, i, 'sql_enrollment', 19)
            span('phase', i, 1, name, 30)
        span('complete', 1, 0, None, 30 * len(names) + 2)
        trace = export_timings(events)
        return dict(phase='startup', index=index, profile='fresh' if not index else 'restart',
                    verified_rows=int(bool(index)), ui=True, outcome='ok', ready_ns=600,
                    verification_ns=50, first_verified_result_ns=651, **trace)

    def command_sample(self):
        row = self.sample(retry=True)
        for i, attempt in enumerate(row['attempts']):
            attempt['trace_id'] = ('a' if i == 0 else 'b') * 32
            for phase in row['phases']:
                if phase['parent_span_id'] == attempt['span_id']:
                    phase['trace_id'] = attempt['trace_id']
        for work in row['work']:
            work['trace_id'] = 'b' * 32
        clients, nodes = [], []
        for i, (work, result) in enumerate(zip(row['work'], ('commit', 'duplicate', 'commit')), 1):
            trace = work['trace_id'] = ('a' if i == 1 else 'b') * 32
            key = dict(trace=trace, client=f'{i + 300:016x}')
            clients.append(dict(key, work=work['span_id'], duration_ns=6,
                                outcome='uncertain' if i == 1 else 'receipt'))
            attempts = [dict(index=0, result=result, duration_ns=9,
                             stages=[1, 1, 1, 1, None, None] if i == 2 else [1, 1, 1, 1, 2, 2])]
            if i == 3:
                attempts[0]['index'] = 1
                attempts.insert(0, dict(attempts[0], index=0, result='conflict'))
            nodes.append(dict(key, instance=1, duration_ns=5 + len(attempts) * 9,
                              lane_ns=1, validate_ns=1, reply_ns=2, attempts=attempts, outcome='receipt'))
        row['commands'] = dict(instances=2, clients=clients, nodes=nodes[::-1])
        return row

    def test_command_accounting_keeps_timeouts_duplicates_and_repreparation(self):
        row = self.command_sample()
        failed, success = startup_review.attribute(row, True, commands=True)
        original = failed['phases'][-1]['commands']['native_submit']
        self.assertEqual(original['client_uncertain'], 1)
        self.assertEqual(original['engine_commit'], 1)
        self.assertEqual(original['append_ns'], 2)
        provision, = [p for p in success['phases'] if p['operation'] == 'provisioning']
        measured = provision['commands']['native_submit']
        self.assertEqual(measured['calls'], 2)
        self.assertEqual(measured['engine_duplicate'], 1)
        self.assertEqual(measured['engine_conflict'], 1)
        self.assertEqual(measured['engine_commit'], 1)
        self.assertEqual(measured['authenticate_calls'], 3)
        self.assertEqual(measured['append_calls'], 2)
        self.assertEqual(measured['prepare_ns'], 4)
        self.assertEqual(measured['engine_other_ns'], 7)
        self.assertEqual(measured['handler_other_ns'], 2)
        self.assertNotIn('trace', json.dumps(success))
        with self.assertRaises(ValueError):
            startup_review.attribute(row, True)

    def test_command_refusal_and_exhaustion_have_no_receipt(self):
        for count in (0, 8):
            row = self.command_sample()
            node = row['commands']['nodes'][-1]
            node.update(outcome='rejected', duration_ns=4 + count * 9,
                        attempts=[dict(node['attempts'][0], index=i, result='conflict') for i in range(count)])
            row['commands']['clients'][0]['outcome'] = 'rejected'
            row['work'][0]['outcome'] = 'rejected'
            failed, _ = startup_review.attribute(row, True, commands=True)
            calls = failed['phases'][-1]['commands']['native_submit']
            self.assertEqual(calls['node_rejected'], 1)
            self.assertEqual(calls['engine_conflict'], count)
            self.assertEqual(calls['engine_commit'], 0)
            self.assertEqual(calls['append_calls'], count)

    def test_command_buffer_excludes_unrelated_traces_and_rejects_loss(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = command_timing.prepare(Path(tmp))
            row = self.command_sample()
            detail = row['commands']
            related = detail['nodes']
            unrelated = dict(related[0], trace='d' * 32)
            with path.open('r+b') as output:
                output.write(command_timing.HEADER.pack(4, 2, 0, 0))
                for node in [related[0], unrelated, *related[1:]]:
                    output.write((json.dumps(node) + '\n').encode().ljust(4096, b'\0'))
            self.assertEqual(command_timing.collect(path, detail['clients'], row['attempts']), detail)
            for used, instances, lost in [(5, 2, 0), (4, 0, 0), (257, 2, 0), (4, 2, 1)]:
                with path.open('r+b') as output:
                    output.write(command_timing.HEADER.pack(used, instances, lost, 0))
                with self.assertRaises(ValueError):
                    command_timing.collect(path, [], row['attempts'])
            path.write_bytes(b'')
            with self.assertRaises(ValueError):
                command_timing.collect(path, [], row['attempts'])

    def test_reject_incomplete_or_ambiguous_command_capture(self):
        for fault in ('missing', 'duplicate', 'wrong_trace', 'malformed', 'instance', 'order', 'outcome',
                      'mixed', 'wrong_phase', 'different_attempt',
                      'stages', 'duration', 'engine', 'gap', 'overflow', 'wrong_work', 'extra'):
            row = self.command_sample()
            nodes, clients = row['commands']['nodes'], row['commands']['clients']
            attempt = nodes[0]['attempts'][0]
            if fault == 'missing':
                nodes.pop()
                clients.pop()
            elif fault == 'duplicate':
                nodes[0] = nodes[1]
            elif fault == 'wrong_trace':
                clients[1]['trace'] = 'c' * 32
            elif fault == 'malformed':
                nodes[0]['client'] = clients[2]['client'] = '0' * 16
            elif fault == 'instance':
                nodes[0]['instance'] = 3
            elif fault == 'mixed':
                nodes[0]['instance'] = 2
            elif fault == 'wrong_phase':
                row['phases'][0]['trace_id'] = 'b' * 32
            elif fault == 'different_attempt':
                nodes[0]['trace'] = clients[2]['trace'] = row['work'][2]['trace_id'] = 'a' * 32
            elif fault == 'order':
                attempt['index'] = 1
            elif fault == 'outcome':
                attempt['result'] = 'commit'
            elif fault == 'stages':
                nodes[1]['attempts'][0]['stages'][4] = 1
            elif fault == 'duration':
                nodes[0]['lane_ns'] = 50
            elif fault == 'engine':
                attempt['duration_ns'] = 1
            elif fault == 'gap':
                attempt['stages'][1] = None
            elif fault == 'overflow':
                nodes[0]['attempts'] *= 5
            elif fault == 'wrong_work':
                clients[0]['work'] = row['work'][-1]['span_id']
            elif fault == 'extra':
                clients[1]['work'] = clients[0]['work']
            with self.subTest(fault=fault), self.assertRaises(ValueError):
                startup_review.attribute(row, True, commands=True)

    def test_repeated_labels_keep_attempts_phases_and_nested_costs_separate(self):
        row = self.sample(retry=True)
        failed, success = startup_review.attribute(row, True)
        self.assertEqual(failed['outcome'], 'failed')
        self.assertEqual(failed['phases'][-1]['work']['native_submit'],
                         dict(count=1, failed=1, duration_ns=7, exclusive_ns=7))
        self.assertEqual(success['unattributed_ns'], 2)
        phases = {p['operation']: p for p in success['phases']}
        provision = phases['provisioning']
        self.assertEqual(provision['remainder_ns'], 7)
        self.assertEqual(provision['work']['native_submit'],
                         dict(count=2, failed=0, duration_ns=23, exclusive_ns=23))
        setup = phases['sql_setup']
        self.assertEqual(setup['remainder_ns'], 11)
        self.assertEqual(setup['work']['sql_enrollment']['exclusive_ns'], 11)
        self.assertEqual(setup['work']['native_submit']['exclusive_ns'], 8)
        self.assertNotIn('span_id', json.dumps(success))
        for debug in (False, True):
            result, = startup_review.attribute(self.sample(1, debug), debug)
            provision = next(p for p in result['phases'] if p['operation'] == 'provisioning')
            self.assertEqual(provision['work'], {} if debug else None)
            self.assertEqual(provision['remainder_ns'], 30 if debug else None)

    def test_reject_damaged_spans_and_missing_provisioning_detail(self):
        row = self.sample()
        for field, key, bad in (
            ('phases', 'span_id', row['attempts'][0]['span_id']),
            ('phases', 'parent_span_id', '0' * 16),
            ('phases', 'operation', 'unknown'),
            ('work', 'parent_span_id', row['work'][0]['span_id']),
            ('work', 'parent_span_id', '0' * 16),
            ('work', 'operation', 'unknown'),
            ('work', 'duration_ns', -1),
            ('work', 'duration_ns', 31),
            ('work', 'exclusive_ns', 11),
            ('attempts', 'unattributed_ns', 3),
            ('attempts', 'outcome', 'failed'),
        ):
            damaged = copy.deepcopy(row)
            damaged[field][0][key] = bad
            with self.subTest(field=field, key=key, bad=bad), self.assertRaises(ValueError):
                startup_review.attribute(damaged, True)
        for damage in ('loss', 'totals', 'count', 'depth', 'missing'):
            damaged = copy.deepcopy(row)
            if damage == 'loss':
                damaged['losses']['suppressed'] = 1
            elif damage == 'totals':
                damaged['work_totals']['native_submit']['exclusive_ns'] += 1
            elif damage == 'count':
                damaged['work'] *= 513
            elif damage == 'depth':
                parent = damaged['work'][0]
                for n in range(16):
                    parent = dict(parent, span_id=f'{n + 200:016x}', parent_span_id=parent['span_id'],
                                  duration_ns=0, exclusive_ns=0)
                    damaged['work'].append(parent)
            else:
                damaged = self.sample(1)
                damaged['index'] = 0
            with self.subTest(damage=damage), self.assertRaisesRegex(ValueError, {
                'depth': 'depth', 'count': 'inventory', 'missing': 'provisioning',
                'totals': 'totals', 'loss': 'telemetry'}[damage]):
                startup_review.attribute(damaged, True)

    def test_transcripts_require_matching_inputs_and_six_distinct_completed_runs(self):
        expected = dict(source_revision='a', binary_revision='a', executables={'cli': 'b'},
                        driver_sha256='c', driver_helpers={'startup.py': 'd'}, source_diff_sha256='e')
        header = dict(expected, startup_default=True, startup_restarts=2, startup_ui=False,
                      instrumented=False, local_trace=False, remote_sql=False, historical_result_profile=False,
                      resource_snapshots=False, owner_metrics=False, source_rows=0, age_queries=0,
                      repeat=1, cycles=1, warm_reads=1, statement_run_index=0, execution='server_session',
                      probe_scope=None, overrides=dict(resident_pages=None, worker_interval_ms=None))

        def save(path, rows, code=0):
            data = ''.join(json.dumps(row) + '\n' for row in rows).encode()
            (path / 'startup.jsonl').write_bytes(data)
            (path / 'result.json').write_text(json.dumps(dict(exit_code=code, sha256=hashlib.sha256(data).hexdigest())))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for i, mode in enumerate(('info', 'debug', 'debug', 'info', 'info', 'debug'), 1):
                debug = mode == 'debug'
                path = root / f'{i}-{mode}'
                path.mkdir()
                first = dict(header, startup_debug=debug, load_average=[i, 0, 0])
                rows = [first, *(self.sample(index, debug) for index in range(3))]
                save(path, rows)
            result = startup_review.review(root, expected)
            self.assertEqual([len(run['launches']) for run in result['runs']], [3] * 6)
            self.assertNotIn('load_average', json.dumps(result))
            diagnostic = dict(expected, command_helper='digest')
            with self.assertRaisesRegex(ValueError, 'inputs'):
                startup_review.review(root, diagnostic, commands=True)
            retained = copy.deepcopy(rows[2:])
            for row in retained:
                for span in row['attempts'] + row['phases'] + row['work']:
                    span['trace_id'] = 'a' * 32
                row['commands'] = dict(instances=1, clients=[], nodes=[])
            save(path, [dict(first, command_helper='digest'), self.command_sample(), *retained])
            debug_run = startup_review.read_run(path, diagnostic, True, commands=True)
            for launch in debug_run['launches'][1:]:
                self.assertEqual([p['commands'] for p in launch['attempts'][0]['phases'] if 'commands' in p], [{}])
            with self.assertRaisesRegex(ValueError, 'profile'):
                startup_review.read_run(path, expected, True)
            for field in (*expected, 'startup_default', 'startup_debug', 'overrides'):
                save(path, [dict(first, **{field: False}), *rows[1:]])
                with self.subTest(field=field), self.assertRaisesRegex(ValueError, 'inputs'):
                    startup_review.read_run(path, expected, True)
            for bad in (rows[:-1], rows + rows[-1:], [*rows[:3], rows[2]],
                        [*rows[:3], dict(rows[3], verified_rows=0)],
                        [*rows[:3], dict(rows[3], outcome='failed')]):
                save(path, bad)
                with self.assertRaises(ValueError):
                    startup_review.read_run(path, expected, True)
            save(path, rows, 1)
            with self.assertRaisesRegex(ValueError, 'driver'):
                startup_review.read_run(path, expected, True)
            save(path, rows)
            (path / 'startup.jsonl').write_bytes((root / '2-debug' / 'startup.jsonl').read_bytes())
            with self.assertRaisesRegex(ValueError, 'altered'):
                startup_review.read_run(path, expected, True)
            (path / 'result.json').write_bytes((root / '2-debug' / 'result.json').read_bytes())
            with self.assertRaisesRegex(ValueError, 'Repeated'):
                startup_review.review(root, expected)


class StartupTimings(unittest.TestCase):
    def test_failed_launch_is_reported_without_private_exception_text(self):
        fixture = type('Fixture', (), {'no_ui': True})()
        output = io.StringIO()
        with patch('performance.console.startup.start', side_effect=TimeoutError('private')), redirect_stdout(output):
            with self.assertRaises(TimeoutError):
                startup_run(fixture, 2)
        sample, = [json.loads(line) for line in output.getvalue().splitlines()]
        self.assertEqual(sample['outcome'], 'failed')
        self.assertEqual(sample['error_type'], 'TimeoutError')
        self.assertNotIn('private', output.getvalue())
        self.assertNotIn('first_verified_result_ns', sample)

    def entries(self):
        return [dict(duration_ns=30, span_id='p1', parent_span_id='a',
                     event=dict(name='server.startup.phase', operation='node', outcome='ok')),
                dict(duration_ns=40, span_id='p2', parent_span_id='a',
                     event=dict(name='server.startup.phase', operation='sql_readiness', outcome='ok')),
                dict(duration_ns=80, span_id='a',
                     event=dict(name='server.startup.complete', outcome='ok'))]

    def test_phase_times_exclude_total_and_private_fields(self):
        entries = self.entries()
        entries[0]['event']['payload'] = 'private'
        result = export_timings(entries)
        self.assertEqual([p['duration_ns'] for p in result['phases']], [30, 40])
        self.assertEqual(result['attempts'][0]['duration_ns'], 80)
        self.assertEqual(result['attempts'][0]['unattributed_ns'], 10)
        self.assertNotIn('private', json.dumps(result))

    def test_work_is_nested_not_added_to_elapsed_time(self):
        entries = self.entries()
        child = dict(duration_ns=20, span_id='w', parent_span_id='p1',
                     event=dict(name='server.startup.work', operation='native_submit', outcome='ok'))
        entries.insert(0, child)
        result = export_timings(entries)
        self.assertEqual(result['attempts'][0]['unattributed_ns'], 10)
        self.assertEqual(result['work'][0]['duration_ns'], 20)
        child['duration_ns'] = 31
        with self.assertRaisesRegex(ValueError, 'overlapping startup work'):
            export_timings(entries)
        child['parent_span_id'] = 'missing'
        with self.assertRaisesRegex(ValueError, 'no terminal phase'):
            export_timings(entries)

    def test_missing_completion_losses_and_wrong_parent_cannot_pass(self):
        for changed in ('empty', 'terminal', 'loss', 'parent', 'overlap', 'duration', 'failed', 'restarted_after_ready'):
            entries = self.entries()
            if changed == 'empty':
                entries = []
            elif changed == 'terminal':
                entries.pop()
            elif changed == 'loss':
                entries.append(dict(name='telemetry.loss', measurement=dict(dropped=1)))
            elif changed == 'parent':
                entries[0]['parent_span_id'] = 'b'
            elif changed == 'overlap':
                entries[0]['duration_ns'] = 100
            elif changed == 'duration':
                del entries[0]['duration_ns']
            elif changed == 'restarted_after_ready':
                entries.extend(self.entries())
            else:
                entries[-1]['event']['outcome'] = 'failed'
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                export_timings(entries)

    def test_nested_sql_work_has_exclusive_costs_and_operation_counts(self):
        entries = self.entries()
        entries[:0] = [
            dict(duration_ns=12, span_id='submit', parent_span_id='enroll',
                 event=dict(name='server.startup.work', operation='authorization_publish', outcome='ok')),
            dict(duration_ns=20, span_id='enroll', parent_span_id='p1',
                 event=dict(name='server.startup.work', operation='sql_enrollment', outcome='ok')),
        ]
        result = export_timings(entries)
        self.assertEqual(result['work_totals']['sql_enrollment'],
                         dict(count=1, failed=0, duration_ns=20, exclusive_ns=8))
        self.assertEqual(result['work_totals']['authorization_publish']['exclusive_ns'], 12)
        self.assertEqual(result['phases'][0]['exclusive_ns'], 10)
        self.assertEqual(result['attempts'][0]['unattributed_ns'], 10)
        for invalid in ('cycle', 'orphan', 'duplicate', 'overlap'):
            damaged = json.loads(json.dumps(entries))
            if invalid == 'cycle':
                damaged[1]['parent_span_id'] = 'submit'
            elif invalid == 'orphan':
                damaged[1]['parent_span_id'] = 'a'
            elif invalid == 'duplicate':
                damaged[0]['span_id'] = 'p1'
            else:
                damaged[0]['duration_ns'] = 21
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                export_timings(damaged)


class Resources(unittest.TestCase):
    def test_cpu_delta_requires_the_same_live_node(self):
        with tempfile.TemporaryDirectory() as temporary:
            proc = Path(temporary)
            path = proc / '42' / 'stat'
            path.parent.mkdir()
            stat = '42 (node (role)) S ' + '0 ' * 10 + '17 6 ' + '0 ' * 6 + '12345'
            path.write_text(stat)
            sample = resources.cpu_observer(42, proc=proc)
            self.assertEqual(sample(), 23 / resources.os.sysconf('SC_CLK_TCK'))
            path.write_text(stat.replace('12345', '12346'))
            with self.assertRaisesRegex(ProcessLookupError, 'identity changed'):
                sample()
            path.write_text(stat.replace(' S ', ' Z '))
            with self.assertRaisesRegex(ProcessLookupError, 'exited'):
                sample()
            path.unlink()
            with self.assertRaisesRegex(ProcessLookupError, 'exited'):
                sample()

    def test_lost_observer_preserves_statement_failure_or_returned_timing(self):
        setup = ('Statement completed. Matched 0; changed 0.\n', {})
        for failed in (True, False):
            with self.subTest(failed=failed), patch.object(statements, 'Console') as console:
                shell = console.return_value
                shell.process.pid = 12
                shell.last_measurement = {'cause': 'SqlOutcomeUnknown'}
                shell.call.side_effect = [setup] * 4 + [
                    RuntimeError('original failure') if failed else ('private output', {'elapsed_ns': 42})]
                cpu = Mock(side_effect=[1, ProcessLookupError('private detail')])
                probe = Mock()
                probe.trace.side_effect = [{'completed': 0}, FileNotFoundError('private detail')]
                output = io.StringIO()
                with redirect_stdout(output), self.assertRaises(RuntimeError if failed else ProcessLookupError) as error:
                    statements.run(None, 1, {'local': probe}, cpu_observer=cpu)
                rows = [json.loads(line) for line in output.getvalue().splitlines()]
                self.assertNotIn('private', output.getvalue())
                self.assertEqual(rows[-1]['phase'], 'observation_failure')
                self.assertEqual(rows[-1]['case'], 'select_cold')
                if failed:
                    self.assertEqual(str(error.exception), 'original failure')
                    self.assertEqual(rows[-2]['phase'], 'statement_failure')
                    self.assertEqual(rows[-2]['cause'], 'SqlOutcomeUnknown')
                    self.assertEqual(cpu.call_count, 1)
                else:
                    self.assertEqual(rows[-1]['elapsed_ns'], 42)
                    self.assertEqual(rows[-1]['observer'], 'node_cpu')
                shell.close.assert_called_once()

    def test_units_and_unrelated_fields(self):
        self.assertEqual(resources.fields('Name: transit\nThreads:\t3\nPss: 17 kB\n',
                                          dict(Threads=False, Pss=True)),
                         dict(Threads=3, Pss=17408))

    def test_missing_malformed_and_duplicate_fields_fail(self):
        for text in ('', 'Pss: -1 kB', 'Pss: 17 MB', 'Pss: 17',
                     'Pss: 1 kB\nPss: 2 kB'):
            with self.subTest(text=text), self.assertRaises(ValueError):
                resources.fields(text, dict(Pss=True))

    def test_process_identity_with_spaces_and_parentheses(self):
        stat = '42 (transit (worker)) S ' + '0 ' * 18 + '12345 999'
        self.assertEqual(resources.start_ticks(stat), 12345)
        with tempfile.TemporaryDirectory() as temporary:
            proc = Path(temporary)
            root = proc / '42'
            root.mkdir()
            (root / 'stat').write_text(stat)
            (root / 'status').write_text('Threads: 3\nVmRSS: 5 kB\nVmHWM: 7 kB\nVmSize: 11 kB')
            (root / 'smaps_rollup').write_text('Pss: 4 kB')
            result = resources.process(42, 'console', proc=proc)
            self.assertEqual(result['pss_bytes'], 4096)
            self.assertEqual(result['rss_bytes'], 5120)
            self.assertEqual(result['threads'], 3)
            with patch.object(resources, 'start_ticks', side_effect=[12345, 12346]):
                with self.assertRaisesRegex(ValueError, 'identity changed'):
                    resources.process(42, 'console', proc=proc)
            (root / 'smaps_rollup').unlink()
            with self.assertRaises(FileNotFoundError):
                resources.process(42, 'console', proc=proc)

    def test_tree_includes_descendants_once_and_rejects_overflow(self):
        graph = {1: {2, 3}, 2: {4}, 3: {4}, 4: set()}
        self.assertEqual(resources.tree([1, 2], discover=graph.__getitem__), {1, 2, 3, 4})
        with self.assertRaisesRegex(ValueError, 'bound'):
            resources.tree([1], discover=graph.__getitem__, limit=3)

    def test_changing_tree_cannot_report_a_complete_snapshot(self):
        with patch.object(resources, 'tree', side_effect=[{1, 2}, {1, 2, 3}]), \
             patch.object(resources, 'process', return_value={}):
            with self.assertRaisesRegex(ValueError, 'tree changed'):
                resources.snapshot(1, 2)


class LocalTrace(unittest.TestCase):
    def export(self, records):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / 'trace.jsonl'
            path.write_text(''.join(json.dumps(record) + '\n' for record in records))
            output = io.StringIO()
            with redirect_stdout(output):
                local_trace(path)
            return [json.loads(line) for line in output.getvalue().splitlines()]

    def test_only_reviewed_fields_and_cumulative_loss_are_exported(self):
        result = self.export([
            dict(name='telemetry.loss', measurement=dict(dropped=3, suppressed=2)),
            dict(name='telemetry.loss', measurement=dict(dropped=7, suppressed=2)),
            dict(event=dict(name='unrelated', payload='private')),
            dict(duration_ns=42, service_instance_id='private',
                 event=dict(name='transit.local.request', route='/table/v1',
                            operation='read', payload='private')),
        ])
        self.assertEqual(len(result), 2)
        self.assertEqual(result[0]['duration_ns'], 42)
        self.assertNotIn('private', json.dumps(result))
        self.assertEqual(result[-1], dict(phase='local_trace_summary', retained=1,
            omitted=0, losses=dict(dropped=7, suppressed=2, sink_errors=0)))

    def test_overflow_is_visible(self):
        result = self.export([dict(event=dict(name='transit.client.request'))] * 8193)
        self.assertEqual(result[-1]['retained'], 8192)
        self.assertEqual(result[-1]['omitted'], 1)

    def test_malformed_and_oversized_records_fail(self):
        with self.assertRaisesRegex(ValueError, 'bound'):
            self.export([dict(payload='x' * 2048)])


class Representations(unittest.TestCase):
    def test_row_and_column_order_keep_every_cell_and_length(self):
        batch = dict(schema='0102', observation={'metadata': {}},
                     rows=[['01', 'aabb'], ['02', 'cc']])
        result = representation_sample(batch)
        row = bytes.fromhex('010000000102000000aabb010000000201000000cc')
        column = bytes.fromhex('0100000001010000000202000000aabb01000000cc')
        for name, expected in (('rows', row), ('columns', column)):
            actual = result['layouts'][name]
            self.assertEqual(actual['bytes'], len(expected))
            self.assertEqual(actual['sha256'], hashlib.sha256(expected).hexdigest())
            self.assertEqual(set(actual['codecs']), {'lz4', 'zstd'})
        self.assertEqual(result['schema_json_bytes'], 6)

    def test_empty_terminal_has_no_cells(self):
        result = representation_sample(dict(schema='00', observation={}, rows=[]))
        for layout in result['layouts'].values():
            self.assertEqual(layout['bytes'], 0)
            self.assertEqual(layout['sha256'], hashlib.sha256(b'').hexdigest())

    def test_corrupt_roundtrip_cannot_be_reported_as_a_compression_win(self):
        with patch('pyarrow.decompress', return_value=pa.py_buffer(b'corrupt')):
            with self.assertRaisesRegex(AssertionError, 'codec changed'):
                representation_sample(dict(schema='00', observation={}, rows=[['01']]))


class ConsoleLatencyGate(unittest.TestCase):
    def summarize(self, records):
        summary = next(row for row in records if row.get('phase') == 'statement_summary')
        summary['distributions'] = {
            case: distribution([row['timer_ms'] * 1_000_000 for row in records
                                if row.get('phase') == 'statement' and row.get('case') == case])
            for case in gate.STATEMENT_CASES
        }

    def series(self, records, budgets):
        runs = [copy.deepcopy(records) for _ in range(budgets['workload']['statement_runs'])]
        for index, run in enumerate(runs):
            run[0]['statement_run_index'] = index
        return runs

    def sample_transcripts(self, budgets):
        workload = budgets['workload']
        startup_records = [
            dict(source_revision='rev-1', startup_restarts=workload['startup_restarts'],
                 startup_default=workload['startup_default'], startup_debug=False, instrumented=False),
            dict(phase='startup', index=0, profile='fresh', ui=True, outcome='ok', verified_rows=0,
                 ready_ns=int(budgets['startup']['fresh_ready_ms'] * 1_000_000),
                 first_verified_result_ns=int(budgets['startup']['fresh_first_verified_result_ms'] * 1_000_000),
                 verification_ns=500_000_000,
                 losses=dict(dropped=0, suppressed=0, sink_errors=0)),
            dict(phase='startup', index=1, profile='restart', ui=True, outcome='ok', verified_rows=1,
                 ready_ns=int(budgets['startup']['restart_ready_p50_ms'] * 1_000_000),
                 first_verified_result_ns=int(budgets['startup']['restart_first_verified_result_p50_ms'] * 1_000_000),
                 verification_ns=400_000_000,
                 losses=dict(dropped=0, suppressed=0, sink_errors=0)),
            dict(phase='startup', index=2, profile='restart', ui=True, outcome='ok', verified_rows=1,
                 ready_ns=int(budgets['startup']['restart_ready_p50_ms'] * 1_000_000),
                 first_verified_result_ns=int(budgets['startup']['restart_first_verified_result_p50_ms'] * 1_000_000),
                 verification_ns=400_000_000,
                 losses=dict(dropped=0, suppressed=0, sink_errors=0)),
        ]
        statement_records = [
            dict(source_revision='rev-1', binary_revision='rev-1', source_diff_sha256='diff',
                 driver_sha256='driver', driver_helpers={'helper': 'digest'}, executables={'cli': 'binary'},
                 repeat=workload['repeat'], cycles=workload['cycles'],
                 warm_reads=workload['warm_reads'], resource_snapshots=True,
                 instrumented=False, local_trace=False, historical_result_profile=False,
                 overrides=dict(worker_interval_ms=workload['worker_interval_ms'])),
            dict(phase='idle'),
        ]
        class_by_case = {
            case: class_name
            for class_name, cases in gate.STATEMENT_CLASSES.items()
            for case in cases
        }
        for cycle in range(workload['cycles']):
            for case in gate.STATEMENT_CASES:
                repeats = (1 if cycle == 0 else 0) if case in ('select_cold', 'document_select_cold') else (
                    (0 if cycle == 0 else 1) if case in ('select_empty', 'document_select_empty') else (
                        workload['warm_reads'] if case in ('select_empty_warm', 'select_one_warm', 'document_select_empty_warm', 'document_select_warm', 'stream_consume_warm') else 1
                    )
                )
                timer_ms = int(budgets['statement_classes'][class_by_case[case]])
                for index in range(repeats):
                    statement_records.append(dict(phase='statement', cycle=cycle, case=case,
                                                  index=index, timer_ms=timer_ms))
                    statement_records.append(dict(
                        phase='client_resources',
                        cycle=cycle,
                        case=case,
                        index=index,
                        process_count=7,
                        threads=budgets['resources']['threads_max'],
                        pss_bytes=budgets['resources']['pss_bytes_max'],
                    ))
        statement_records.append(dict(phase='statement_summary'))
        statement_records.append(dict(phase='idle_after_statements'))
        self.summarize(statement_records)
        return startup_records, statement_records

    def test_table_baseline_keeps_two_clocks_and_complete_separate_runs(self):
        runs = []
        for index, (cycles, warm) in enumerate(table_baseline.PROFILES):
            header = dict(repeat=1, cycles=cycles, warm_reads=warm, execution='server_session',
                          overrides=dict(worker_interval_ms=None, resident_pages=None),
                          binary_revision='rev', source_revision='rev', driver_sha256='driver',
                          driver_helpers={'h': 'digest'}, executables={'cli': 'binary'},
                          machine='test', system='test', logical_cpus=4, cache_condition='shared',
                          source_diff_sha256='clean', sample_method='persistent', remote_sql=False,
                          local_trace=False, resource_snapshots=False, instrumented=False,
                          historical_result_profile=False)
            timing = dict(console_pid=100 + index, timing='Time: 2 ms (submit 2 ms)', elapsed_ns=3_000_000)
            records = [header, dict(phase='idle')] + [dict(phase='workload_setup', **timing) for _ in range(4)]
            values = {}
            for cycle in range(cycles):
                for case in gate.STATEMENT_CASES:
                    if (case in gate.COLD_READS and cycle) or (case in ('select_empty', 'document_select_empty') and not cycle):
                        continue
                    for _ in range(warm if case.endswith('_warm') else 1):
                        start = (index * 10000 + len(records)) * 4_000_000
                        records.append(dict(phase='statement', cycle=cycle, case=case, **timing, timer_ms=2,
                                            phases={'submit': 2}, started_unix_ns=start, finished_unix_ns=start + 3_000_000))
                        values.setdefault(case, []).append(2_000_000)
            records.append(dict(phase='statement_summary', distributions={k: distribution(v) for k, v in values.items()}))
            records.append(dict(phase='idle_after_statements'))
            runs.append(records)
        reports = table_baseline.compare(runs)['runs']
        self.assertEqual([r['cases']['insert']['console']['samples'] for r in reports], [50, 1, 1, 50])
        self.assertEqual(reports[0]['cases']['select_one_warm']['external']['p50_ms'], 3)
        self.assertEqual(reports[0]['cases']['select_one_warm']['console']['p50_ms'], 2)
        with self.assertRaisesRegex(ValueError, 'overlapping'):
            table_baseline.compare([runs[0], runs[1], runs[1], runs[3]])
        for row, key, value in ((0, 'driver_sha256', 'other'), (0, 'instrumented', True), (8, 'console_pid', 555)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                with patch.dict(runs[1][row], {key: value}):
                    table_baseline.compare(runs)
        del runs[0][7]
        with self.assertRaisesRegex(ValueError, 'Missing or reordered'):
            table_baseline.compare(runs)

    def test_checked_in_budgets_and_threshold_math(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        self.assertEqual(budgets['version'], 1)
        self.assertEqual(budgets['definition'], gate.DEFINITION)
        self.assertEqual(budgets['max_regression_pct'], 20.0)
        self.assertEqual(budgets['fast_read_threshold_ms'], 50.0)
        self.assertEqual(budgets['fast_read_noise_floor_ms'], 15.0)
        self.assertEqual(budgets['workload'], gate.DEFAULT_WORKLOAD)
        self.assertEqual(budgets['workload']['cycles'], 15)
        self.assertEqual(budgets['workload']['statement_runs'], 5)
        self.assertEqual(budgets['calibration_workload']['cycles'], 5)
        self.assertNotIn('statement_runs', budgets['calibration_workload'])
        self.assertEqual(set(budgets['statement_classes']), set(gate.STATEMENT_CLASSES))
        self.assertEqual(set(budgets['statements']), set(gate.STATEMENT_CASES))
        self.assertEqual(gate.limit_ms(30.0, budgets), 51.0)
        self.assertEqual(gate.limit_ms(600.0, budgets), 720.0)

    def test_baseline_passes_and_freezes_cleanly(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        startup_records, statement_records = self.sample_transcripts(budgets)
        evaluation = gate.assess(startup_records, self.series(statement_records, budgets), budgets)
        self.assertEqual(evaluation['status'], 'passed')
        self.assertEqual(evaluation['violations'], [])
        frozen = gate.freeze_budgets([(startup_records, self.series(statement_records, budgets))], workload=budgets['workload'])
        self.assertEqual(frozen['calibrated_revision'], 'rev-1')
        self.assertEqual(frozen['calibration_workload'], budgets['workload'])
        self.assertEqual(gate.assess(startup_records, self.series(statement_records, frozen), frozen)['status'], 'passed')

    def test_fixed_window_retains_spikes_and_detects_sustained_regression(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        startup, statements = self.sample_transcripts(budgets)
        samples = [row for row in statements if row.get('phase') == 'statement'
                   and row.get('case') == 'document_select_after_delete']
        # The failing nightly's five measurements, followed by ten ordinary
        # measurements. This is a synthetic oracle, not a reclassified CI run.
        values = [137, 34, 61, 130, 166] + [43] * 10
        for row, value in zip(samples, values, strict=True):
            row['timer_ms'] = value
        self.summarize(statements)
        result = gate.assess(startup, self.series(statements, budgets), budgets)
        self.assertEqual(result['status'], 'passed')
        self.assertEqual(result['metrics']['statements']['document_select_after_delete'], 43)
        self.assertEqual(statements[-2]['distributions']['document_select_after_delete']['max_ms'], 166)
        # A regression in the majority of the fixed window still fails the
        # original limit; sampling does not permit retries or a best-of result.
        for row in samples[:8]:
            row['timer_ms'] = 130
        self.summarize(statements)
        result = gate.assess(startup, self.series(statements, budgets), budgets)
        self.assertIn(('statements', 'document_select_after_delete'),
                      {(row['category'], row['metric']) for row in result['violations']})

    def test_incomplete_duplicate_and_misreported_windows_fail(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        for invalid in ('short', 'missing', 'duplicate', 'resource', 'summary'):
            startup, statements = self.sample_transcripts(budgets)
            samples = [row for row in statements if row.get('phase') == 'statement'
                       and row.get('case') == 'document_select_after_delete']
            if invalid == 'short':
                statements = [row for row in statements if row.get('cycle', 0) < 5]
            elif invalid == 'missing':
                statements.remove(samples[-1])
            elif invalid == 'duplicate':
                samples[-1]['cycle'] = 0
            elif invalid == 'resource':
                row = next(row for row in statements if row.get('phase') == 'client_resources')
                row['cycle'] = 1
            else:
                statements[-2]['distributions']['document_select_after_delete']['p50_ms'] = 1
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                gate.assess(startup, self.series(statements, budgets), budgets)

    def test_cold_reads_use_every_fresh_run_and_reject_sustained_regressions(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        startup, statements = self.sample_transcripts(budgets)
        runs = self.series(statements, budgets)
        # The nightly's 151-ms Document first read plus four synthetic ordinary
        # first reads. These are independent oracle inputs, not recovered CI data.
        for case in gate.COLD_READS:
            for run, value in zip(runs, (151, 44, 43, 45, 42), strict=True):
                sample = next(row for row in run if row.get('case') == case
                              and row.get('phase') == 'statement')
                sample['timer_ms'] = value
                self.summarize(run)
        result = gate.assess(startup, runs, budgets)
        self.assertEqual(result['status'], 'passed')
        for case in gate.COLD_READS:
            self.assertEqual(result['metrics']['statements'][case], 44)
            self.assertEqual(result['metrics']['cold_reads'][case],
                             distribution([value * 1_000_000 for value in (151, 44, 43, 45, 42)]))
            for run in runs[1:3]:
                sample = next(row for row in run if row.get('case') == case
                              and row.get('phase') == 'statement')
                sample['timer_ms'] = 151
                self.summarize(run)
        result = gate.assess(startup, runs, budgets)
        self.assertEqual({row['metric'] for row in result['violations']}, set(gate.COLD_READS))

    def test_every_run_requires_complete_matching_evidence(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        startup, statements = self.sample_transcripts(budgets)
        for invalid in ('missing', 'extra', 'duplicate', 'order', 'empty', 'window', 'failure',
                        'source_revision', 'binary_revision', 'source_diff_sha256',
                        'driver_sha256', 'driver_helpers', 'executables'):
            runs = self.series(statements, budgets)
            if invalid == 'missing':
                runs.pop()
            elif invalid == 'extra':
                runs.append(copy.deepcopy(runs[0]))
            elif invalid == 'duplicate':
                runs[-1] = copy.deepcopy(runs[0])
            elif invalid == 'order':
                runs.reverse()
            elif invalid == 'empty':
                runs[-1] = []
            elif invalid == 'window':
                runs[-1].pop(2)
            elif invalid == 'failure':
                runs[-1].insert(1, dict(phase='statement_failure'))
            else:
                runs[-1][0][invalid] = 'foreign'
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                gate.assess(startup, runs, budgets)

    def test_one_run_cannot_hide_steady_state_or_resource_regression(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        startup, statements = self.sample_transcripts(budgets)
        runs = self.series(statements, budgets)
        for row in runs[-1]:
            if row.get('phase') == 'statement' and row.get('case') == 'insert':
                row['timer_ms'] = 1000
            if row.get('phase') == 'client_resources' and row.get('cycle') == 14:
                row['pss_bytes'] *= 2
        self.summarize(runs[-1])
        result = gate.assess(startup, runs, budgets)
        self.assertIn('insert', {row['metric'] for row in result['violations']})
        self.assertIn('pss_bytes_max', {row['metric'] for row in result['violations']})
        self.assertIn('cycle_pss_growth_ratio', {row['metric'] for row in result['violations']})

    def test_fixed_invocations_and_failure_cannot_reuse_old_samples(self):
        workload = dict(gate.DEFAULT_WORKLOAD)
        for fail in (False, True):
            with self.subTest(fail=fail), tempfile.TemporaryDirectory() as temporary:
                directory = Path(temporary)
                paths = gate.statement_paths(directory, workload)
                for path in paths:
                    path.write_text('old samples')
                invocations = []

                def invoke(command, *, stdout, **kwargs):
                    invocations.append(command)
                    stdout.write('{}\n')
                    if fail and len(invocations) == 2:
                        raise subprocess.CalledProcessError(1, command)

                with patch.object(gate.subprocess, 'run', side_effect=invoke), \
                     patch.object(gate.subprocess, 'check_output', return_value='rev-1'), \
                     patch.object(gate.os, 'sched_getaffinity', return_value=set()):
                    if fail:
                        with self.assertRaises(subprocess.CalledProcessError):
                            gate.run_workload('cli', 'node', 'host', directory, workload)
                        self.assertEqual(len(invocations), 2)
                        self.assertTrue(all(path.read_text() == '' for path in paths[1:]))
                    else:
                        gate.run_workload('cli', 'node', 'host', directory, workload)
                        self.assertEqual(len(invocations), 6)
                        for index, command in enumerate(invocations[1:]):
                            self.assertEqual(command[command.index('--statement-run-index') + 1], str(index))
                            self.assertEqual(command[command.index('--cycles') + 1], '15')

    def test_regressions_and_incomplete_runs_fail(self):
        budgets = json.loads(gate.BUDGETS.read_text())
        startup_records, statement_records = self.sample_transcripts(budgets)
        startup_records[1]['ready_ns'] = int(gate.limit_ms(budgets['startup']['fresh_ready_ms'], budgets) * 1_000_000) + 10_000_000
        for row in statement_records[1:]:
            if row.get('phase') == 'statement' and row.get('case') == 'select_empty_warm':
                row['timer_ms'] = int(gate.limit_ms(budgets['statements']['select_empty_warm'], budgets)) + 1
            if row.get('phase') == 'statement' and row.get('case') == 'insert':
                row['timer_ms'] = int(gate.limit_ms(budgets['statement_classes']['dml_write'], budgets)) + 50
            if row.get('phase') == 'client_resources' and row.get('cycle') == budgets['workload']['cycles'] - 1:
                row['threads'] = budgets['resources']['threads_max'] * 2
                row['pss_bytes'] = int(budgets['resources']['pss_bytes_max'] * 1.3)
        self.summarize(statement_records)
        evaluation = gate.assess(startup_records, self.series(statement_records, budgets), budgets)
        self.assertEqual(evaluation['status'], 'failed')
        violated = {(row['category'], row['metric']) for row in evaluation['violations']}
        self.assertIn(('startup', 'fresh_ready_ms'), violated)
        self.assertIn(('statements', 'select_empty_warm'), violated)
        self.assertIn(('resources', 'threads_max'), violated)
        self.assertIn(('resources', 'pss_bytes_max'), violated)
        self.assertIn(('resources', 'cycle_pss_growth_ratio'), violated)

        for invalid in ('instrumented', 'loss', 'statement_failure', 'observation_failure', 'missing_idle', 'process_count'):
            s_records, st_records = self.sample_transcripts(budgets)
            if invalid == 'instrumented':
                s_records[0]['instrumented'] = True
            elif invalid == 'loss':
                s_records[1]['losses']['dropped'] = 1
            elif invalid in ('statement_failure', 'observation_failure'):
                st_records.insert(2, dict(phase=invalid, error='timeout'))
            elif invalid == 'missing_idle':
                st_records.pop()
            else:
                st_records[3]['process_count'] = 6
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                gate.assess(s_records, self.series(st_records, budgets), budgets)

    def test_embedded_node_override_requires_fault_fixture_only_when_configured(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            cli = root / 'transit'
            cli.write_text('#!' + gate.sys.executable + '\nimport sys\n'
                           'print("FileNotFound", file=sys.stderr)\nsys.exit(1)\n')
            cli.chmod(0o700)
            fixture = type('Fixture', (), {'root': root, 'cli': str(cli), 'config': {'executables': {'query_host': '/bin/host'}}})()
            override(fixture, 'node', {'resident_pages': None})
            self.assertFalse((root / 'node-proxy.json').exists())
            with self.assertRaisesRegex(ValueError, 'transit-server-fault-fixture'):
                override(fixture, 'node', {'resident_pages': 64})
            cli.write_text('#!' + gate.sys.executable + '\nimport sys\n'
                           'print("ExpectedConfigAndMode", file=sys.stderr)\nsys.exit(1)\n')
            cli.chmod(0o700)
            override(fixture, 'node', {'resident_pages': 64})
            proxy = json.loads((root / 'node-proxy.json').read_text())
            self.assertEqual(proxy, [str(root / 'node-control')])
            self.assertIn('__test_native_node', (root / 'node-control').read_text())
            self.assertEqual(fixture.config['executables'], {'query_host': '/bin/host'})


if __name__ == '__main__':
    unittest.main()
