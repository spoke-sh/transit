"""Separate, single-session diagnostic windows for the installed SQL experiment."""
import json
import secrets
import time

from harness.sql_placement import Probe
from interfaces.cli.table_console import records
from performance.console import read_work, sql_cases
from performance.console.console_latency import override
from performance.console.sql_cases import require

SCOPES = ('foreground', 'background', 'unassigned')
ACTIONS = ('token_lookup', 'bind', 'inspect', 'operation', 'advance', 'settle', 'outcome',
           'inspect_transaction', 'lookup', 'scan', 'other')


def prepare(fixture):
    path = fixture.root / 'sql-work'
    path.mkdir(mode=0o700)
    override(fixture, 'node', {}, work_path=path, sql_work=True)
    return path


def seed(fixture, count):
    for index in range(1, count):
        result, = fixture.console(f'CREATE TABLE extra{index} (id INT64, value INT64);\n')
        require(result['completion']['outcome'] == 'applied', 'Failed to extend catalog')
    tables, = fixture.console('.schema\n')
    expected = {'items'} | {f'extra{i}' for i in range(1, count)}
    require({row['table'] for row in records(tables)} == expected, 'Wrong visible Tables')


def check(verifier, ticket, window, placement, native, idle, *, inner):
    require(window.keys() == {'work', 'calls'}, 'Unexpected diagnostic fields')
    work, calls = window['work'], window['calls']
    identity, operations, foreground = verifier.inspect_window(ticket, work)
    require(not work['lost'] and work['children'] == work['joined'] and
            work['requests'] == work['finished'], 'Unjoined or lost work')
    require(calls.keys() == set(SCOPES), 'Missing dispatch scope')
    for scope in calls.values():
        read_work.numbers(scope, ACTIONS)
    total = sum(sum(scope.values()) for scope in calls.values())
    # Activation precedes its status snapshot. Deactivation also precedes
    # its snapshot. Bound unrelated work racing either transition with a
    # second pair of status calls, wholly inside the active window.
    require(inner['local:table'] <= total <= placement['local:table'],
            f"Table dispatch count {total} outside [{inner['local:table']}, {placement['local:table']}]")
    if native and not idle:
        require(work['requests'] and work['execute'] == 1, 'Missing native execute')
        require(0 < sum(calls['foreground'].values()) <= sum(operations.values()) <= sum(placement.values()),
                'Inconsistent foreground dispatches')
    else:
        require(not (work['requests'] or sum(calls['foreground'].values()) or sum(operations.values()) or
                     any(foreground.values())), 'Unexpected native foreground attribution')
    verifier.tickets.add(ticket)
    verifier.identity = identity


def observe(fixture, path, client, execute, repeats, record, emit):
    """The bracket is deliberately outside client timers. Never return a latency sample."""
    placement = Probe(fixture)
    verifier = read_work.Verifier({})
    marker, result = path / 'request', path / 'result'
    ordinal = 0
    cases = [('idle', [None]), *sql_cases.schedule('mixed', repeats)]
    for case, commands in cases:
        for index, statement in enumerate(commands, 1):
            record.update(stage='observe', case=case, step=index)
            emit('attempt', **record)
            ticket = secrets.token_hex(16)
            outer = placement.snapshot()
            with marker.open('x') as request:
                request.write(ticket)
            before = placement.snapshot()
            pending = None
            try:
                if statement is None:
                    time.sleep(.05)
                else:
                    ordinal += 1
                    sample = execute([statement])
                    sql_cases.checked(sample, ordinal, [statement], client)
                    pending = sample['steps'][0]['cleanup_pending']
                inner = placement.delta(before)
            finally:
                marker.unlink()
            delta = placement.delta(outer)
            with result.open('rb') as response:
                data = response.read(16385)
            require(len(data) <= 16384, 'Work record overflow')
            window = json.loads(data)
            check(verifier, ticket, window, delta, client == 'native', statement is None, inner=inner)
            result.unlink()
            window['work'].pop('ticket')
            emit('work', client=client, case=case, step=index, cleanup_pending=pending,
                 inner=inner, placement=delta, **window)


def complete(rows, repeats, rounds):
    def expected():
        for index in range(rounds):
            for client in sql_cases.order(index):
                yield index, client, 'idle', 1
                for case, statements in sql_cases.schedule('mixed', repeats):
                    for step in range(1, len(statements) + 1):
                        yield index, client, case, step
                yield index, client, 'restart', None
    require(rows == list(expected()), 'Incomplete or out-of-order observation')
