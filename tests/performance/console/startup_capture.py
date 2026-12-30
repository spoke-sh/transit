"""Collect the default startup comparison with the measured checkout's own driver."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

from performance.console.console_latency import digest
from performance.console.gate import require
from performance.console.startup_review import ORDER
from runner.physical_disk import admission


def check_inputs(source, binary, revision, sha256):
    require(subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=source, text=True).strip() == revision and
            not subprocess.check_output(['git', 'status', '--porcelain'], cwd=source),
            'Expected clean pinned source')
    require(digest(binary) == sha256, 'Unexpected CLI digest')


def collect(directory, source, binary, revision, sha256, *, commands=False):
    require(len(os.sched_getaffinity(0)) == 4, 'Run the comparison on four CPUs')
    require(not directory.is_relative_to(source), 'Store captures outside the measured checkout')
    check_inputs(source, binary, revision, sha256)
    directory.mkdir(mode=0o700)
    command = [sys.executable, '-B', 'tests/runner/launch.py', 'tests/performance/console/console_latency.py',
               str(binary), str(binary), str(binary), '--binary-revision', revision,
               '--startup-default', '--startup-restarts', '2']
    # The pinned launcher reserves the disk for gate.py but not standalone startup runs.
    with admission('exclusive'):
        for i, mode in enumerate(ORDER, 1):
            run = directory / f'{i}-{mode}'
            run.mkdir(mode=0o700)
            transcript = run / 'startup.jsonl'
            print(f'Collecting {run.name}', file=sys.stderr, flush=True)
            args = command + (['--startup-debug'] if mode == 'debug' else [])
            if commands and mode == 'debug':
                args.append('--startup-commands')
            with transcript.open('xb') as out, (run / 'stderr').open('xb') as err:
                result = subprocess.run(args, cwd=source, stdout=out, stderr=err)
            record = dict(exit_code=result.returncode, sha256=digest(transcript))
            (run / 'result.json').write_text(json.dumps(record) + '\n')
            require(result.returncode == 0, f'{run.name} exited {result.returncode}, retained private capture')
    check_inputs(source, binary, revision, sha256)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--binary', type=Path, required=True)
    parser.add_argument('--revision', required=True)
    parser.add_argument('--cli-sha256', required=True)
    parser.add_argument('--commands', action='store_true', help='use the diagnostic server for command timings')
    args = parser.parse_args()
    try:
        collect(args.directory.resolve(), args.source.resolve(), args.binary.resolve(),
                args.revision, args.cli_sha256, commands=args.commands)
    except ValueError as error:
        parser.error(str(error))
