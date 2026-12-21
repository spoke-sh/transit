"""Compare unchanged-build persistent-console repeats without pooling unlike reads."""
import argparse
from collections import defaultdict
import json
from pathlib import Path

from performance.console import gate, statements
from performance.console.console_latency import digest
from performance.console.gate import require
from performance.mutations.mutation_latency import distribution


# Reverse the second pair. Keep the cycle and warm-only profiles independent.
PROFILES = ((50, 1), (1, 50), (1, 50), (50, 1))
TABLE_CASES = tuple(case for group in ('warm_read', 'refresh_read', 'dml_write')
                    for case in gate.STATEMENT_CLASSES[group])


def summarize(records, cycles, warm_reads):
    header = records[0]
    require((header['repeat'], header['cycles'], header['warm_reads']) == (1, cycles, warm_reads),
            'Wrong statement profile')
    require(header['execution'] == 'server_session' and not any(header[key] for key in (
        'instrumented', 'local_trace', 'remote_sql', 'resource_snapshots', 'historical_result_profile')),
        'Expected uninstrumented installed console')
    require(header['overrides'] == dict(worker_interval_ms=None, resident_pages=None), 'Unexpected overrides')
    require([r['phase'] for r in records[1:] if r['phase'] != 'statement'] ==
            ['idle', *(['workload_setup'] * 4), 'statement_summary', 'idle_after_statements'], 'Incomplete statement run')
    setup, rows = records[2:6], records[6:-2]
    require(all(r['phase'] == 'workload_setup' for r in setup), 'Missing workload setup')
    require(all(r['phase'] == 'statement' for r in rows), 'Misplaced statement records')
    require(len({r['console_pid'] for r in records[2:-2]}) == 1, 'Console process changed')
    counts = gate.expected_statement_samples(header)
    expected = []
    for cycle in range(cycles):
        for case, count in counts.items():
            if case in gate.COLD_READS:
                repeats = int(cycle == 0)
            elif case in ('select_empty', 'document_select_empty'):
                repeats = int(cycle != 0)
            else:
                repeats = count // cycles
            expected.extend([(cycle, case)] * repeats)
    require([(r['cycle'], r['case']) for r in rows] == expected, 'Missing or reordered statement')
    elapsed, timers = defaultdict(list), defaultdict(list)
    end = 0
    for row in rows:
        case = row['case']
        require(end <= row['started_unix_ns'] <= row['finished_unix_ns'] and row['elapsed_ns'] > 0,
                'Overlapping or invalid sample')
        end = row['finished_unix_ns']
        total, phases = statements.phases(row['timing'])
        require((total, phases) == (row['timer_ms'], row['phases']), 'Inconsistent console timer')
        timers[case].append(total * 1_000_000)
        elapsed[case].append(row['elapsed_ns'])
    # The driver emits its summary only after all row, count and typed checks.
    summary = {case: distribution(values) for case, values in timers.items()}
    require(records[-2]['distributions'] == summary, 'Summary disagrees with samples')
    # Connection startup belongs to the first CREATE in this persistent session.
    return dict(first_setup_external_ms=setup[0]['elapsed_ns'] / 1e6,
                first_setup_console_ms=statements.phases(setup[0]['timing'])[0],
                start=rows[0]['started_unix_ns'], end=end, cycles=cycles, warm_reads=warm_reads,
                cases={case: dict(external=distribution(elapsed[case]), console=summary[case])
                       for case in TABLE_CASES if case in timers})


def compare(runs):
    identity = None
    reports = []
    for records, profile in zip(runs, PROFILES, strict=True):
        header = records[0]
        current = {key: header[key] for key in (
            'source_revision', 'source_diff_sha256', 'binary_revision', 'driver_sha256', 'driver_helpers',
            'executables', 'system', 'machine', 'logical_cpus', 'cache_condition', 'sample_method')}
        require(current['binary_revision'] == current['source_revision'] and current['binary_revision'],
                'Missing or mismatched binary source')
        require(identity is None or current == identity, 'Mixed builds or measurement conditions')
        identity = current
        report = summarize(records, *profile)
        require(not reports or reports[-1]['end'] < report['start'], 'Reused or overlapping run')
        reports.append(report)
    return dict(identity=identity, runs=reports)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('runs', type=Path, nargs=4, help='JSONL in cycle, warm, warm, cycle order')
    paths = parser.parse_args().runs
    result = compare(gate.read_jsonl(path) for path in paths)
    result['transcript_sha256'] = [digest(path) for path in paths]
    print(json.dumps(result, indent=2))
