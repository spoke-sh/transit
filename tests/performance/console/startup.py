"""Fresh/reopened installed startup, nested in the console-latency owner."""
import json
from pathlib import Path
import time

from interfaces.cli.table_console import records


def timings(path, command_path=None):
    """Export only bounded timing labels; reject incomplete diagnostic evidence."""
    if command_path:
        from performance.console import command_timing
    clients = []
    phases, attempts, work = [], [], []
    losses = dict(dropped=0, suppressed=0, sink_errors=0)
    with Path(path).open('rb') as source:
        while line := source.readline(2049):
            if len(line) > 2048:
                raise ValueError('startup log record exceeds telemetry bound')
            record = json.loads(line)
            if record.get('name') == 'telemetry.loss':
                for key in losses:
                    losses[key] = max(losses[key], record.get('measurement', {}).get(key, 0))
            event = record.get('event', {})
            name = event.get('name')
            if (command_path and name == 'transit.client.request' and event.get('route') == '/v1/command'
                    and record.get('parent_span_id')):
                if len(clients) == command_timing.CAPACITY:
                    raise ValueError('Excessive client timings')
                clients.append(dict(work=record['parent_span_id'], trace=record['trace_id'],
                                    client=record['span_id'], duration_ns=record['duration_ns'],
                                    outcome=event['protocol_outcome']))
            if name not in ('server.startup.phase', 'server.startup.complete', 'server.startup.work'):
                continue
            if len(phases) + len(attempts) + len(work) == 2048:
                raise ValueError('startup timing record bound exceeded')
            duration = record.get('duration_ns')
            if type(duration) is not int or duration < 0:
                raise ValueError('missing or invalid startup duration')
            item = dict(duration_ns=duration, outcome=event['outcome'])
            if command_path:
                item['trace_id'] = record['trace_id']
            if name == 'server.startup.complete':
                item['span_id'] = record['span_id']
                attempts.append(item)
            else:
                operation = event['operation']
                if not isinstance(operation, str) or len(operation) > 64 or not operation.replace('_', '').isascii() or not operation.replace('_', '').isalnum():
                    raise ValueError('invalid startup phase')
                item.update(operation=operation, span_id=record['span_id'], parent_span_id=record['parent_span_id'])
                (work if name == 'server.startup.work' else phases).append(item)
    if (any(losses.values()) or not attempts or attempts[-1]['outcome'] != 'ok' or
            sum(a['outcome'] == 'ok' for a in attempts) != 1):
        raise ValueError('incomplete startup timing evidence')
    for attempt in attempts:
        children = [p for p in phases if p['parent_span_id'] == attempt['span_id']]
        if not children or sum(p['duration_ns'] for p in children) > attempt['duration_ns']:
            raise ValueError('missing or overlapping startup phases')
        attempt['unattributed_ns'] = attempt['duration_ns'] - sum(p['duration_ns'] for p in children)
        if attempt['outcome'] == 'ok' and (children[-1]['operation'] != 'sql_readiness' or
                                         any(p['outcome'] != 'ok' for p in children)):
            raise ValueError('startup timing does not reach SQL readiness')
    if any(p['parent_span_id'] not in {a['span_id'] for a in attempts} for p in phases):
        raise ValueError('startup phase has no terminal attempt')
    # Inclusive spans form a tree: SQL preparation can contain journal/native
    # work. Only immediate children may be subtracted from a parent's duration.
    nodes = {row['span_id']: row for row in attempts + phases + work}
    if len(nodes) != len(attempts) + len(phases) + len(work):
        raise ValueError('duplicate startup span identity')
    phase_ids = {p['span_id'] for p in phases}
    work_ids = {w['span_id'] for w in work}
    for row in work:
        parent, seen = row['parent_span_id'], {row['span_id']}
        while parent not in phase_ids:
            if parent not in work_ids:
                raise ValueError('startup work has no terminal phase')
            if parent in seen or len(seen) == 16:
                raise ValueError('cyclic or excessive startup work nesting')
            seen.add(parent)
            parent = nodes[parent]['parent_span_id']
    for row in phases + work:
        children_ns = sum(w['duration_ns'] for w in work if w['parent_span_id'] == row['span_id'])
        if children_ns > row['duration_ns']:
            raise ValueError('overlapping startup work')
        row['exclusive_ns'] = row['duration_ns'] - children_ns
    totals = {}
    for row in work:
        total = totals.setdefault(row['operation'], dict(count=0, failed=0, duration_ns=0, exclusive_ns=0))
        total['count'] += 1
        total['failed'] += row['outcome'] != 'ok'
        total['duration_ns'] += row['duration_ns']
        total['exclusive_ns'] += row['exclusive_ns']
    result = dict(attempts=attempts, phases=phases, work=work, work_totals=totals, losses=losses)
    if command_path:
        result['commands'] = command_timing.collect(command_path, clients, attempts)
    return result


def run(fixture, restarts, *, commands=False):
    if commands:
        from performance.console import command_timing
    retained = None
    for index in range(restarts + 1):
        command_path = command_timing.prepare(fixture.root) if commands else None
        started = time.perf_counter_ns()
        sample = dict(phase='startup', profile='fresh' if index == 0 else 'restart',
                      index=index, ui=not fixture.no_ui, outcome='failed')
        try:
            retained = start(fixture, index, started, retained, sample, command_path)
        except BaseException as error:
            # Failed launches belong in the denominator. Export only the error
            # class; exception messages can contain private fixture diagnostics.
            sample.update(elapsed_ns=time.perf_counter_ns() - started,
                          error_type=type(error).__name__)
            print(json.dumps(sample), flush=True)
            raise
        print(json.dumps(sample), flush=True)


def start(fixture, index, started, retained, sample, command_path):
    fixture.start()
    fixture.ready()
    ready_ns = time.perf_counter_ns() - started
    sample['ready_ns'] = ready_ns
    sample['health_attempts'] = fixture.health_attempts
    sample['board_attempts'] = fixture.board_attempts
    # Keep readiness and first verified result separately observable. The
    # latter includes launch, readiness and the complete checked read.
    verified = time.perf_counter_ns()
    result, = fixture.console('SELECT * FROM items;')
    expected = [] if index == 0 else [(1, 73)]
    actual = records(result)
    assert all(set(row) == {'id', 'value'} for row in actual), actual
    assert [(int(row['id']), int(row['value'])) for row in actual] == expected, result
    verify_ns = time.perf_counter_ns() - verified
    sample.update(verification_ns=verify_ns,
                  first_verified_result_ns=time.perf_counter_ns() - started,
                  verified_rows=len(expected))
    if index == 0:
        result, = fixture.console('INSERT INTO items (id, value) VALUES (1, 73);')
        assert int(result['completion']['counts']['changed']) == 1, result
    identity = {key: fixture.record()[key] for key in
                ('installation', 'root_public', 'provision', 'authorization_steps')}
    if retained is not None:
        assert identity == retained, 'restart replaced retained installation identity'
    fixture.stop()  # Join and flush the bounded diagnostic sink before reading.
    trace = timings(fixture.logs[-1].name, command_path)
    sample.update(outcome='ok', **trace)
    return identity
