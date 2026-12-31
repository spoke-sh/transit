"""Independent one-row oracle and timing validation for installed SQL."""
from collections import defaultdict
from math import ceil

READ = 'SELECT id, value FROM items WHERE id = 1'
CLIENTS = ('native', 'postgres')


def read(value):
    return dict(text=READ, kind='select', row=[1, value] if value is not None else None)


def command(text, **fields):
    return dict(text=text, kind=text.split()[0].lower(), **fields)


def schedule(profile, repeats):
    """Each case is a whole client call or transaction. Finish every sweep at (1,10)."""
    for _ in range(3):
        yield 'warmup', [read(10)]
    for index in range(repeats):
        yield 'point', [read(10)]
        if profile == 'warm':
            continue
        counts = (0, 1, 10)
        offset = index % len(counts)
        for size in counts[offset:] + counts[:offset]:
            yield f'read_{size}', [command('BEGIN READ ONLY'), *[read(10) for _ in range(size)], command('COMMIT')]
        update = 'UPDATE items SET value = 11 WHERE id = 1'
        yield 'rollback', [command('BEGIN'), command(update, provisional=True), read(11), command('ROLLBACK')]
        yield 'restored', [read(10)]
        yield 'update', [command(update)]
        yield 'after_update', [read(11)]
        yield 'delete', [command('DELETE FROM items WHERE id = 1')]
        yield 'absent', [read(None)]
        yield 'insert', [command('INSERT INTO items (id, value) VALUES (1, 10)')]
        yield 'after_insert', [read(10)]


def order(round_index):
    return CLIENTS if round_index % 2 == 0 else CLIENTS[::-1]


def groups(profile, index):
    clients = order(index)
    return [clients] if profile == 'warm' else [[client] for client in clients]


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def checked(sample, ordinal, statements, client):
    require(type(sample['ordinal']) is int and sample['ordinal'] == ordinal, 'Out of order')
    steps = sample['steps']
    require(len(steps) == len(statements), 'Incomplete command count')
    for step, statement in zip(steps, statements, strict=True):
        total, response = step['ns'], step['response_ns']
        require(type(total) is int and type(response) is int and 0 <= response <= total, 'Invalid step timing')
        pending = step['cleanup_pending']
        require(type(pending) is bool and (not pending or
                (client == 'native' and statement['kind'] in ('commit', 'rollback'))), 'Invalid cleanup evidence')
    require(type(sample['ns']) is int and sample['ns'] >= sum(step['ns'] for step in steps), 'Invalid interval')


def summarize(records, profile, repeats, rounds):
    """Validate the entire inventory before emitting even one percentile."""
    records = iter(records)
    samples = defaultdict(list)
    for index in range(rounds):
        for clients in groups(profile, index):
            for restart in (False, True):
                for client in clients:
                    cases = [('restart', [read(10)])] if restart else schedule(profile, repeats)
                    for ordinal, (case, statements) in enumerate(cases, 1):
                        row = next(records, None)
                        require(row is not None and (row['round'], row['client'], row['case']) ==
                                (index, client, case), 'Missing or mismatched case')
                        checked(row, ordinal, statements, client)
                        if case in ('warmup', 'restart'):
                            continue
                        pending = any(t['cleanup_pending'] for t in row['steps'])
                        samples[client, case, pending].append(row['ns'])
    require(next(records, None) is None, 'Extra case')
    result = []
    for (client, case, pending), values in sorted(samples.items()):
        values.sort()
        result.append(dict(client=client, case=case, cleanup_pending=pending, n=len(values),
                           p50_ns=values[ceil(len(values)*.5)-1], p95_ns=values[ceil(len(values)*.95)-1],
                           max_ns=values[-1]))
    return result
