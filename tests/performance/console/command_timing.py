"""Private provisioning diagnostics. Never infer a durable result from a timing."""
from collections import Counter
import json
import os
import re
import struct

from performance.console.gate import require

SUBMISSIONS = {'native_submit', 'authorization_begin', 'authorization_advance',
               'authorization_publish', 'authorization_abandon'}
STAGES = ('lock', 'refresh', 'authenticate', 'lookup', 'prepare', 'append')
HEADER = struct.Struct('=4I')
CAPACITY = 256
SLOT_BYTES = 4096


def number(value):
    return type(value) is int and 0 <= value < 2**64


def identifier(value, width):
    return (isinstance(value, str) and len(value) == width and
            re.fullmatch('[0-9a-f]+', value) and int(value, 16) != 0)


def account(node, client, total):
    """Only subtract intervals measured in the same process, with one clock."""
    require(client['outcome'] in ('receipt', 'rejected', 'uncertain') and
            node['outcome'] in ('receipt', 'rejected', 'uncertain') and
            (client['outcome'] == 'uncertain' or client['outcome'] == node['outcome']),
            'Inconsistent command outcome')
    require(number(client['duration_ns']), 'Invalid client duration')
    total['client_ns'] += client['duration_ns']
    total['client_' + client['outcome']] += 1
    total['node_' + node['outcome']] += 1
    for key in ('duration_ns', 'lane_ns', 'validate_ns', 'reply_ns'):
        require(number(node[key]), 'Invalid handler duration')
        total[key] += node[key]
    remainder = node['duration_ns'] - node['lane_ns'] - node['validate_ns'] - node['reply_ns']
    attempts = node['attempts']
    require(isinstance(attempts, list) and len(attempts) <= 8, 'Invalid attempt inventory')
    for index, attempt in enumerate(attempts):
        outcome = attempt['result']
        require(number(attempt['index']) and attempt['index'] == index and
                outcome in ('commit', 'duplicate', 'conflict', 'failure') and
                (index == len(attempts) - 1 or outcome == 'conflict'), 'Invalid attempt order')
        durations = attempt['stages']
        require(isinstance(durations, list) and len(durations) == len(STAGES) and
                number(attempt['duration_ns']), 'Invalid engine duration')
        remainder -= attempt['duration_ns']
        residual = attempt['duration_ns']
        count = 0
        for i, (key, value) in enumerate(zip(STAGES, durations)):
            if value is None:
                continue
            require(i == count and number(value), 'Missing or invalid engine stage')
            count += 1
            total[key + '_ns'] += value
            total[key + '_calls'] += 1
            residual -= value
        require(residual >= 0 and count and (outcome != 'commit' or count == 6) and
                (outcome != 'duplicate' or count == 4), 'Inconsistent engine stages')
        total['engine_other_ns'] += residual
        total['engine_' + outcome] += 1
    require(remainder >= 0, 'Overlapping command intervals')
    total['handler_other_ns'] += remainder
    receipt = bool(attempts and attempts[-1]['result'] in ('commit', 'duplicate'))
    require(receipt == (node['outcome'] == 'receipt') or
            (receipt and node['outcome'] == 'uncertain'), 'Missing or inconsistent receipt')


def attribute(sample, reports):
    """Attach only aggregate costs to the exact attempt and phase in startup_review."""
    detail = sample['commands']
    nodes, clients = detail['nodes'], detail['clients']
    require(number(detail['instances']) and 0 < detail['instances'] <= CAPACITY and
            isinstance(nodes, list) and isinstance(clients, list) and
            len(nodes) == len(clients) <= CAPACITY, 'Incomplete command capture')
    pending = {}
    for node in nodes:
        key = node['trace'], node['client']
        require(identifier(key[0], 32) and identifier(key[1], 16) and key not in pending and
                number(node['instance']) and 1 <= node['instance'] <= detail['instances'],
                'Invalid or ambiguous node request')
        pending[key] = node

    phases, traces, instances = {}, set(), {}
    for attempt, report in zip(sample['attempts'], reports, strict=True):
        trace = attempt['trace_id']
        require(identifier(trace, 32) and trace not in traces, 'Ambiguous startup trace')
        traces.add(trace)
        rows = [p for p in sample['phases'] if p['parent_span_id'] == attempt['span_id']]
        for row, phase in zip(rows, report['phases'], strict=True):
            require(row['trace_id'] == trace, 'Wrong startup phase trace')
            if row['operation'] == 'provisioning':
                phase['commands'] = {}
                phases[row['span_id']] = phase

    parents = {p['span_id']: p for p in sample['phases'] + sample['work']}
    work = {w['span_id']: w for w in sample['work']}
    expected = {}
    for row in work.values():
        require(row['trace_id'] == parents[row['parent_span_id']]['trace_id'], 'Wrong work trace')
        if row['operation'] not in SUBMISSIONS:
            continue
        parent = row['parent_span_id']
        # startup_review has already bounded and validated the forest.
        while parent in work:
            parent = work[parent]['parent_span_id']
        if parent in phases:
            expected[row['span_id']] = (phases[parent], row)

    for client in clients:
        key = client['trace'], client['client']
        require(key in pending and client['work'] in expected, 'Missing or repeated command link')
        phase, row = expected.pop(client['work'])
        node = pending.pop(key)
        require(instances.setdefault(client['trace'], node['instance']) == node['instance'],
                'Mixed node instances within provisioning')
        require(row['trace_id'] == client['trace'] and
                (row['outcome'] == 'ok') == (client['outcome'] == 'receipt') and
                number(client['duration_ns']) and client['duration_ns'] <= row['duration_ns'],
                'Wrong command trace or outcome')
        total = phase['commands'].setdefault(row['operation'], Counter())
        total['calls'] += 1
        total['submission_other_ns'] += row['duration_ns'] - client['duration_ns']
        account(node, client, total)
    require(not expected and not pending, 'Unmatched provisioning submission')


def prepare(root):
    """One fixed shared buffer per launch, including any replacement nodes."""
    path = root / 'command-timing.bin'
    with path.open('wb') as sink:
        # Allocate backing before timing so a full volume fails setup, not a node store.
        os.posix_fallocate(sink.fileno(), 0, HEADER.size + SLOT_BYTES * CAPACITY)
    return path


def collect(path, clients, attempts):
    """Read only after all processes have joined. Other phases never contribute."""
    traces = {a['trace_id'] for a in attempts}
    require(len(traces) == len(attempts) and all(identifier(t, 32) for t in traces), 'Invalid startup trace')
    nodes = []
    with path.open('rb') as stream:
        require(os.fstat(stream.fileno()).st_size == HEADER.size + SLOT_BYTES * CAPACITY,
                'Invalid command timing buffer')
        used, instances, lost, reserved = HEADER.unpack(stream.read(HEADER.size))
        require(0 < instances <= CAPACITY and used <= CAPACITY and not lost and not reserved,
                'Missing or lost node timings')
        for _ in range(used):
            slot = stream.read(SLOT_BYTES).rstrip(b'\0')
            require(slot.endswith(b'\n'), 'Incomplete command timing slot')
            row = json.loads(slot)
            if row['trace'] in traces:
                nodes.append(row)
    return dict(instances=instances, nodes=nodes, clients=clients)
