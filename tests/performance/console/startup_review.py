"""Offline accounting for paired default-installation startup diagnostics."""
import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import re
import subprocess

from performance.console import command_timing
from performance.console.gate import require
from runner.paths import ROOT


# The installed supervisor can retry from storage and skip the initial node restart.
CYCLE = ('storage', 'node', 'journal_recovery', 'application_recovery', 'provisioning',
         'board_provisioning', 'workers', 'table_readiness', 'configuration_checkpoint',
         'gateway', 'sql_setup', 'board', 'sql_readiness')
WORK = {
    'artifact_validation', 'journal_checkpoint', 'native_query', 'native_capabilities',
    'native_submit', 'authorization_query', 'authorization_begin', 'authorization_advance',
    'authorization_publish', 'authorization_abandon', 'worker_spawn', 'worker_registration',
    'sql_administrator', 'sql_account_prepare', 'sql_account_provision', 'sql_account_discovery',
    'sql_catalog_access', 'sql_enrollment', 'sql_initialization', 'sql_activation',
    'sql_host_start', 'sql_trust',
}
HELPERS = (
    'performance/console/statements.py', 'performance/console/resources.py',
    'performance/console/startup.py', 'harness/local_installation.py',
    'interfaces/installation/server.py', 'performance/mutations/mutation_latency.py',
    'harness/http_probe.py', 'harness/processes.py', 'harness/sql_placement.py',
)
ORDER = ('info', 'debug', 'debug', 'info', 'info', 'debug')


def natural(value):
    return type(value) is int and 0 <= value < 2**64


def check_attempt(attempt, phases, retry, terminal):
    prefix = ('retry_delay',) if retry else ('configuration', 'installation', 'storage')
    expected = prefix + CYCLE
    at = expected.index('provisioning') + 1
    bootstrap = expected[:at] + ('node_restart',) + expected[at:]
    names = tuple(p['operation'] for p in phases)
    # A failed attempt finishes in its last phase. A successful one must reach SQL readiness.
    require(names and any(names == (path if terminal else path[:len(names)]) for path in (expected, bootstrap)),
            'Incomplete or unknown default startup phases')
    require(attempt['outcome'] == ('ok' if terminal else 'failed') and
            phases[-1]['outcome'] == attempt['outcome'] and all(p['outcome'] == 'ok' for p in phases[:-1]),
            'Incomplete startup attempt')
    other = attempt['duration_ns'] - sum(row['duration_ns'] for row in phases)
    require(natural(attempt['unattributed_ns']) and other == attempt['unattributed_ns'],
            'Inconsistent attempt time')


def account(row, exclusive, totals):
    total = totals.setdefault(row['operation'], dict(count=0, failed=0, duration_ns=0, exclusive_ns=0))
    total['count'] += 1
    total['failed'] += row['outcome'] != 'ok'
    total['duration_ns'] += row['duration_ns']
    total['exclusive_ns'] += exclusive


def attribute(sample, debug, *, commands=False):
    """Rebuild the forest from inclusive times. Retain phase instances, even for equal labels."""
    attempts, phases, work = sample['attempts'], sample['phases'], sample['work']
    require(all(isinstance(rows, list) for rows in (attempts, phases, work)) and
            1 <= len(attempts) <= 4 and len(attempts) + len(phases) + len(work) <= 2048,
            'Invalid startup span inventory')
    require(debug == bool(work), 'Work does not match logging profile')
    require(sample['losses'] == dict(dropped=0, suppressed=0, sink_errors=0) and
            all(natural(n) for n in sample['losses'].values()), 'Lost startup telemetry')

    seen = set()
    by_attempt, children = defaultdict(list), defaultdict(list)
    for rows, groups in ((attempts, None), (phases, by_attempt), (work, children)):
        for row in rows:
            key = row['span_id']
            require(isinstance(key, str) and re.fullmatch('[0-9a-f]{16}', key) and key not in seen,
                    'Invalid or duplicate span')
            seen.add(key)
            require(natural(row['duration_ns']), 'Invalid duration')
            if rows is work:
                require(row['operation'] in WORK, 'Unknown startup label')
                require(row['outcome'] in ('ok', 'failed', 'timeout', 'canceled', 'conflict', 'rejected'),
                        'Invalid outcome')
            if groups is not None:
                groups[row['parent_span_id']].append(row)

    totals = {}

    def visit(parent, depth, local):
        require(depth <= 16, 'Excessive startup work depth')
        nested = children.pop(parent['span_id'], ())
        remainder = parent['duration_ns'] - sum(child['duration_ns'] for child in nested)
        require(natural(parent['exclusive_ns']) and parent['exclusive_ns'] == remainder,
                'Inconsistent exclusive time')
        for child in nested:
            exclusive = visit(child, depth + 1, local)
            account(child, exclusive, local)
            account(child, exclusive, totals)
        return remainder

    result = []
    for index, attempt in enumerate(attempts):
        rows = by_attempt.pop(attempt['span_id'], [])
        check_attempt(attempt, rows, retry=index > 0, terminal=index == len(attempts) - 1)
        report = dict(outcome=attempt['outcome'], duration_ns=attempt['duration_ns'],
                      unattributed_ns=attempt['unattributed_ns'], phases=[])
        for phase in rows:
            local = {}
            remainder = visit(phase, 0, local)
            require(remainder + sum(op['exclusive_ns'] for op in local.values()) == phase['duration_ns'],
                    'Incomplete phase accounting')
            report['phases'].append(dict(operation=phase['operation'], outcome=phase['outcome'],
                                         duration_ns=phase['duration_ns'], remainder_ns=remainder if debug else None,
                                         work=local if debug else None))
        result.append(report)
    require(not by_attempt and not children, 'Orphaned or cyclic startup spans')
    require(totals == sample['work_totals'] and
            all(natural(n) for row in sample['work_totals'].values() for n in row.values()),
            'Work totals disagree')
    if debug and sample['index'] == 0:
        require(any(p['work'] for a in result for p in a['phases'] if p['operation'] == 'provisioning'),
                'No fresh provisioning work')
    require(('commands' in sample) == (commands and debug), 'Wrong command timing profile')
    if commands and debug:
        command_timing.attribute(sample, result)
    return result


def inputs(revision, cli_sha256, *, commands=False):
    """Use the measured commit, independent of the checkout running the review."""
    require(re.fullmatch('[0-9a-f]{40}', revision) and re.fullmatch('[0-9a-f]{64}', cli_sha256),
            'Expected full commit and executable SHA-256')

    def source_digest(path):
        data = subprocess.check_output(['git', 'show', f'{revision}:tests/{path}'], cwd=ROOT)
        return hashlib.sha256(data).hexdigest()

    expected = dict(source_revision=revision, binary_revision=revision,
                source_diff_sha256=hashlib.sha256(b'').hexdigest(), executables={'cli': cli_sha256},
                driver_sha256=source_digest('performance/console/console_latency.py'),
                driver_helpers={name: source_digest(name) for name in HELPERS})
    if commands:
        expected['command_helper'] = source_digest('performance/console/command_timing.py')
    return expected


def unique_fields(fields):
    row = dict(fields)
    require(len(row) == len(fields), 'Duplicate JSON field')
    return row


def read_run(directory, expected, debug, *, commands=False):
    with (directory / 'result.json').open('rb') as f:
        result = json.loads(f.read(1024), object_pairs_hook=unique_fields)
        require(not f.read(1) and natural(result['exit_code']) and result['exit_code'] == 0,
                'Incomplete driver run')
    sha = hashlib.sha256()
    launches = []
    with (directory / 'startup.jsonl').open('rb') as f:
        def record():
            data = f.readline(1024 * 1024 + 1)
            require(0 < len(data) <= 1024 * 1024, 'Missing or excessive startup record')
            sha.update(data)
            return json.loads(data, object_pairs_hook=unique_fields)

        header = record()
        profile = dict(expected, startup_restarts=2, startup_default=True, startup_debug=debug,
                       startup_ui=False, instrumented=False, local_trace=False, remote_sql=False,
                       historical_result_profile=False, resource_snapshots=False, owner_metrics=False,
                       source_rows=0, age_queries=0, repeat=1, cycles=1, warm_reads=1, statement_run_index=0,
                       execution='server_session', probe_scope=None,
                       overrides=dict(resident_pages=None, worker_interval_ms=None))
        if not (commands and debug):
            profile.pop('command_helper', None)
            require('command_helper' not in header, 'Unexpected diagnostic profile')
        require(all(k in header and type(header[k]) is type(v) and header[k] == v for k, v in profile.items()),
                'Startup inputs or profile differ')
        for index in range(3):
            row = record()
            require(row['phase'] == 'startup' and row['outcome'] == 'ok' and row['ui'] is True and
                    natural(row['index']) and row['index'] == index and
                    row['profile'] == ('fresh' if index == 0 else 'restart') and
                    natural(row['verified_rows']) and row['verified_rows'] == int(index != 0),
                    'Unverified or out-of-order startup')
            times = {k: row[k] for k in ('ready_ns', 'verification_ns', 'first_verified_result_ns')}
            require(all(natural(v) and v for v in times.values()) and
                    times['first_verified_result_ns'] >= times['ready_ns'] + times['verification_ns'],
                    'Inconsistent launch timings')
            launches.append(dict(index=index, profile=row['profile'], **times, attempts=attribute(row, debug, commands=commands)))
        require(not f.read(1) and sha.hexdigest() == result['sha256'], 'Unexpected or altered transcript')
    return dict(sha256=sha.hexdigest(), debug=debug, launches=launches)


def review(root, expected, *, commands=False):
    runs = []
    for i, mode in enumerate(ORDER, 1):
        try:
            runs.append(read_run(root / f'{i}-{mode}', expected, mode == 'debug', commands=commands))
        except (KeyError, TypeError, AttributeError, RecursionError, OSError):
            raise ValueError(f'{i}-{mode}: missing or malformed capture') from None
        except ValueError as error:
            raise ValueError(f'{i}-{mode}: {error}') from None
    require(len({run['sha256'] for run in runs}) == len(ORDER), 'Repeated startup transcript')
    return dict(inputs=expected, runs=runs)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--revision', required=True)
    parser.add_argument('--cli-sha256', required=True)
    parser.add_argument('--commands', action='store_true', help='require diagnostic command stages in debug runs')
    args = parser.parse_args()
    try:
        report = review(args.directory, inputs(args.revision, args.cli_sha256, commands=args.commands),
                        commands=args.commands)
    except ValueError as error:
        parser.error(str(error))
    print(json.dumps(report, sort_keys=True))
