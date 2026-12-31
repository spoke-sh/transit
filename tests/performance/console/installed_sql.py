"""Complete SQL operations on the embedded local installation, separate from console budgets."""
import argparse
import ctypes
import json
import os
from pathlib import Path
import platform
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

from harness.processes import children, command
from interfaces.cli.table_console import records
from interfaces.installation.server import Fixture
from performance.console import read_work, sql_adapters, sql_cases, sql_work
from performance.console.console_latency import digest
from performance.console.resources import cpu_observer
from performance.console.sql_cases import read, require
from performance.process_metrics import metrics, sample_process
from runner.paths import ROOT


def configure(fixture, grants):
    fixture.config.pop('executables')
    fixture.config['board'] = dict(port=fixture.reserve_port())
    fixture.config['applications'] = dict(port=fixture.reserve_port())
    port = fixture.reserve_port()
    password = secrets.token_hex(20)
    path = fixture.root / 'password'
    path.touch(mode=0o600)
    path.write_text(password)
    account = dict(name='observer', role='local_owner', bootstrap_owner=True,
                   authentication='password', password_file=str(path))
    fixture.config['sql'].update(postgres=dict(port=port), tls=dict(mode='disabled'), accounts=[account])
    credentials = {'postgres': (port, password)}
    if grants:
        secret = secrets.token_hex(20)
        path = fixture.root / 'reader-password'
        path.touch(mode=0o600)
        path.write_text(secret)
        fixture.config['sql']['accounts'].append(dict(name='reader', role='reader', authentication='password',
                                                      password_file=str(path)))
        credentials['reader'] = (port, secret, 'reader')
    fixture.path.write_text(json.dumps(fixture.config))
    fixture.use_private_runtime()
    return credentials


def verify(fixture):
    result, = fixture.console(sql_cases.READ + ';\n')
    require(records(result) == [dict(id='1', value='10')], 'Independent readback failed')


def session(fixture, credentials, args, client, restart, record, emit, work_path=None, verifier=None):
    record.clear()
    record.update(stage='open', client=client, restart=restart)
    connection = (sql_adapters.native(args.client, fixture) if client == 'native'
                  else sql_adapters.postgres(*credentials[client]))
    node, = [pid for pid in children(fixture.process.pid)
             if '__transit_role_v1 node ' in command(pid) and '--maintain' not in command(pid)]
    with connection as (opened, pid, execute):
        require(type(opened) is int and opened >= 0, 'Invalid open timing')
        cases = [('restart', [read(10)])] if restart else sql_cases.schedule(args.profile, args.repeats)
        node_cpu, client_cpu = cpu_observer(node), cpu_observer(pid)
        node_start, client_start = node_cpu(), client_cpu()
        emit('open', client=client, restart=restart, ns=opened)
        if work_path:
            sql_work.observe(fixture, work_path, client, execute, args, record, emit, verifier)
            cases = ()
        for ordinal, (case, statements) in enumerate(cases, 1):
            record.update(stage='execute', case=case, ordinal=ordinal)
            emit('attempt', **record)
            result = execute(statements)
            sql_cases.checked(result, ordinal, statements, client)
            if args.observe_tables:
                emit('verified', client=client, case=case)
            else:
                emit('sample', client=client, case=case, **result)
        record.update(stage='close')
        used = dict(node_cpu_s=node_cpu()-node_start, client_cpu_s=client_cpu()-client_start)
        for name, owner in [('node', node), ('caller', pid)]:
            used[name] = metrics()
            sample_process(owner, used[name])
    emit('close', client=client, restart=restart, **used)


def installation(args, clients, emit, record):
    fixture = Fixture(args.server, parent=args.parent)
    success = False
    try:
        credentials = configure(fixture, args.grant_tables)
        work_path = sql_work.prepare(fixture) if args.observe_tables else None
        record.update(stage='startup')
        fixture.start()
        fixture.ready()
        record.update(stage='seed')
        definition = fixture.record()['definition']
        emit('start', definition=definition, clients=clients)
        seeded, = fixture.console('INSERT INTO items (id, value) VALUES (1, 10);\n')
        completion = seeded['completion']
        require(completion['outcome'] == 'applied' and completion['counts'] ==
                dict(changed='1', matched='1'), 'Wrong initial counts')
        if work_path:
            sql_work.seed(fixture, args.observe_tables)
        if args.grant_tables:
            sql_work.grant(fixture, args.grant_tables)
        verify(fixture)
        verifier = read_work.Verifier({}) if work_path else None
        for client in clients:
            session(fixture, credentials, args, client, False, record, emit, work_path, verifier)
        record.clear()
        record.update(stage='confirm')
        verify(fixture)
        record.update(stage='restart')
        fixture.stop()
        fixture.start()
        fixture.ready()
        require(definition == fixture.record()['definition'], 'Definition changed across restart')
        verify(fixture)
        for client in clients:
            session(fixture, credentials, args, client, True, record, emit)
        record.clear()
        record.update(stage='stop')
        fixture.stop()
        success = True
    except Exception:
        status = fixture.installation / 'sql/status.json'
        if status.exists():
            try:
                service = json.loads(status.read_text())['service']
                emit('status', state=service['state'], error_type=service.get('error_type'),
                     supervisor_exit=fixture.process.poll() if fixture.process else None)
            except (OSError, ValueError, KeyError):
                emit('status', state='unknown')
        print(f'Failed installation retained at {fixture.root}', file=sys.stderr)
        raise
    finally:
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)


def run(args, stream):
    from psycopg import pq
    record = {}
    samples = []
    definitions = []

    def emit(event, **fields):
        if event == 'start':
            definitions.append(fields['definition'])
            require(definitions[0] == definitions[-1], 'Mixed installation definitions')
        if event == 'sample':
            samples.append(dict(round=index, **fields))
        if event in ('work', 'verified'):
            samples.append((index, fields['client'], fields['case'], fields.get('step')))
        print(json.dumps(dict(event=event, round=index, monotonic_ns=time.monotonic_ns(), **fields)),
              file=stream, flush=True)

    index = 0
    try:
        emit('manifest', observe_tables=args.observe_tables, grant_tables=args.grant_tables,
             profile=args.profile, repeats=args.repeats, rounds=args.rounds,
             machine=platform.machine(), system=platform.release(), python=platform.python_version(),
             storage_parent=str(args.parent), libpq=pq.version(), server_sha256=digest(args.server),
             client_sha256=digest(args.client), revision=subprocess.check_output(
                 ['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
             tracked_changes=bool(subprocess.check_output(['git', 'status', '--porcelain'], cwd=ROOT)),
             server_version=subprocess.check_output([args.server, '--version'], text=True, stderr=subprocess.STDOUT).strip(),
             sources={path.name: digest(path) for path in
                      (Path(__file__), Path(sql_cases.__file__), Path(sql_adapters.__file__), Path(sql_work.__file__),
                       Path(__file__).with_name('sql_client.zig'))})
        for index in range(args.rounds):
            for group in sql_work.groups(args.profile, index, args.grant_tables):
                record.clear()
                installation(args, group, emit, record)
        record.clear()
        record.update(stage='summary')
        if args.observe_tables:
            sql_work.complete(samples, args.repeats, args.rounds, args.grant_tables)
            emit('observed', windows=sum(step is not None for _, _, _, step in samples))
            return
        summary = sql_cases.summarize(samples, args.profile, args.repeats, args.rounds)
        emit('complete', summary=summary)
    except Exception as error:
        emit('failed', reason=type(error).__name__, **record)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('server', type=Path)
    parser.add_argument('client', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--parent', default=Path('/var/tmp'), type=Path)
    parser.add_argument('--profile', choices=['warm', 'mixed'], default='mixed')
    parser.add_argument('--repeats', type=int, default=1, choices=range(1, 101), metavar='1..100')
    parser.add_argument('--rounds', type=int, default=2, choices=range(1, 11), metavar='1..10')
    parser.add_argument('--observe-tables', type=int, choices=range(1, 17), metavar='1..16')
    parser.add_argument('--grant-tables', type=int, choices=range(1, 17), metavar='1..16')
    args = parser.parse_args()
    if args.observe_tables and (args.profile != 'mixed' or args.repeats > 4):
        parser.error('--observe-tables requires mixed with at most four repeats')
    if args.grant_tables and args.grant_tables > (args.observe_tables or 0):
        parser.error('--grant-tables requires at least as many --observe-tables')
    require(ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0, 'Child subreaper unavailable')
    os.umask(0o077)
    args.server, args.client, args.parent = (x.resolve(strict=True) for x in (args.server, args.client, args.parent))
    with args.output.open('x') as stream:
        # Freeze the client and server together, even across restarts and rounds.
        with tempfile.TemporaryDirectory(dir=args.parent) as root:
            for role in ('server', 'client'):
                setattr(args, role, Path(shutil.copy2(getattr(args, role), Path(root) / role)))
            run(args, stream)


if __name__ == '__main__':
    main()
