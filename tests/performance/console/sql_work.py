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
FIELDS = ('wire', 'examined', 'selected', 'acquired', 'members', 'retained', 'advances', 'allowance',
          'prepared', 'released', 'decided', 'drained')
STAGES = ('claim', 'lookup', 'bind', 'reread', 'adopt', 'selection', 'admission', 'acquire',
          'pin', 'sources', 'history', 'publish', 'freeze', 'prepare', 'decision', 'cleanup',
          'workspace', 'other')
COST = ('spans', 'elapsed_ns', 'syncs', 'sync_ns', 'wal')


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


def transaction(row, foreground):
    read_work.numbers({key: value for key, value in row.items() if key != 'stages'}, FIELDS)
    stages = row['stages']
    require(stages.keys() == set(STAGES), 'Missing transaction stage')
    for key, item in stages.items():
        read_work.numbers(item, COST)
        require(item['syncs'] or not item['sync_ns'], 'Unattributed sync interval')
        if key != 'other':
            require(item['sync_ns'] <= item['elapsed_ns'], 'Sync outside stage')
            require(item['spans'] or not any(item.values()), 'Unfinished stage')
    require(sum(s['syncs'] for s in stages.values()) == foreground['file_sync'] + foreground['dir_sync']
            and sum(s['wal'] for s in stages.values()) == foreground['logical'], 'Stage totals disagree')
    require(row['allowance'] == 8 * row['advances'] and
            row['prepared'] + row['released'] <= row['allowance'] and
            row['drained'] <= row['decided'] <= row['advances'], 'Invalid settlement progress')
    require(row['retained'] <= row['acquired'] and row['selected'] <= row['examined'],
            'Invalid participant counts')


def check(verifier, ticket, window, placement, native, idle, *, inner):
    require(window.keys() == {'work', 'calls', 'transaction'}, 'Unexpected diagnostic fields')
    work, calls = window['work'], window['calls']
    identity, operations, foreground = verifier.inspect_window(ticket, work)
    transaction(window['transaction'], foreground)
    require(window['transaction']['wire'] == int(not native and not idle), 'Wrong wire request count')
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
    if not idle:
        require(work['execute'] == int(native) and bool(work['requests']) == native, 'Wrong native request count')
        require(0 < sum(calls['foreground'].values()) <= sum(operations.values()) <= sum(placement.values()),
                'Inconsistent foreground dispatches')
    else:
        require(not (work['requests'] or sum(calls['foreground'].values()) or sum(operations.values()) or
                     any(foreground.values()) or any(window['transaction'][k] for k in FIELDS)),
                'Unexpected idle foreground attribution')
    verifier.tickets.add(ticket)
    verifier.identity = identity


def grant(fixture, count):
    from interfaces.installation.server_sql import apply, enroll, policy, wait_status
    enroll(fixture, 'reader')
    # Enrollment can restart the embedded service. Wait for all accounts
    # before compiling grants or opening the first measured session.
    wait_status(fixture, lambda s: s['service']['state'] == 'accepting'
                and all(a['initialized'] for a in s['accounts']))
    # The authorization compiler has its own discovery grant. Keep the
    # reader's Table privileges independent of that administrative identity.
    apply(fixture, fixture.installation / 'sql/catalog-access.json', 'catalog-discovery', 'prepare-set')
    for i in range(count):
        name = f'extra{i}' if i else 'items'
        policy(fixture, f'GRANT SELECT ON TABLE public.{name} TO reader;', f'select-{name}')


def groups(profile, index, grants):
    if grants:
        return [('reader', 'postgres') if index % 2 else ('postgres', 'reader')]
    return sql_cases.groups(profile, index)


def schedule(repeats, grants):
    yield 'idle', [None]
    for case, commands in sql_cases.schedule('mixed', repeats):
        if not grants or case in ('point', 'read_0', 'read_1'):
            yield case, commands


def observe(fixture, path, client, execute, args, record, emit, verifier):
    """The bracket is deliberately outside client timers. Never return a latency sample."""
    placement = Probe(fixture)
    marker, result = path / 'request', path / 'result'
    ordinal = 0
    for case, commands in schedule(args.repeats, args.grant_tables):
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
            if statement and statement['kind'] == 'begin':
                participants = args.grant_tables if client == 'reader' else args.observe_tables
                acquired(window['transaction'], args.observe_tables, participants)
            if pending:
                require(not window['transaction']['drained'], 'Pending cleanup counted as complete')


def acquired(tx, catalog, participants):
    # Selection can repeat before admission under contention. Check both
    # complete passes and actual pin membership, preserving the work totals.
    scans = tx['stages']['selection']['spans']
    require(scans > 0 and tx['examined'] == catalog * scans and tx['selected'] == participants * scans
            and tx['acquired'] == participants and tx['members'] == (1 << participants) - 1,
            f"Wrong catalog selection: expected {catalog}/{participants}, "
            f"got {tx['examined']}/{tx['selected']}/{tx['acquired']} over {scans} scans")


def complete(rows, repeats, rounds, grants=None):
    def expected():
        for index in range(rounds):
            for group in groups('mixed', index, grants):
                for client in group:
                    for case, statements in schedule(repeats, grants):
                        for step in range(1, len(statements) + 1):
                            yield index, client, case, step
                for client in group:
                    yield index, client, 'restart', None
    require(rows == list(expected()), 'Incomplete or out-of-order observation')
