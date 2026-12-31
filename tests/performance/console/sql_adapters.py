"""Persistent installed SQL clients. No console subprocess on either timed path."""
from contextlib import contextmanager
import json
import os
import select
import subprocess
from time import perf_counter_ns as now

from performance.console.sql_cases import require


def receive(process):
    # The child emits a single bounded line and then waits for the next request.
    if not select.select([process.stdout], [], [], 180)[0]:
        raise TimeoutError('Native driver stalled')
    line = process.stdout.readline(16384)
    if not line.endswith(b'\n'):
        raise RuntimeError('Incomplete native driver response')
    return json.loads(line)


@contextmanager
def native(binary, fixture):
    endpoint = fixture.console_config()['endpoint']
    with subprocess.Popen([binary, endpoint], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
        try:
            opened = receive(process)

            def execute(statements):
                process.stdin.write(json.dumps(statements, separators=(',', ':')).encode() + b'\n')
                process.stdin.flush()
                return receive(process)

            yield opened, process.pid, execute
            process.stdin.close()
            require(process.wait(timeout=10) == 0 and process.stdout.read() == b'', 'Native close failed')
        finally:
            if process.poll() is None:
                process.kill()


def check_pg(pq, result, statement, position):
    kind = statement['kind']
    if result.status not in (pq.ExecStatus.COMMAND_OK, pq.ExecStatus.TUPLES_OK):
        code = result.error_field(pq.DiagnosticField.SQLSTATE)
        raise RuntimeError(f'PostgreSQL statement {position} ({kind}) failed, SQLSTATE {code!r}')
    if kind == 'select':
        row = statement['row']
        require(result.status == pq.ExecStatus.TUPLES_OK and result.nfields == 2 and
                result.ntuples == int(row is not None), 'Wrong row count or width')
        require([result.fname(i) for i in range(2)] == [b'id', b'value'] and
                all(result.ftype(i) == 20 for i in range(2)), 'Expected two int8 columns')
        if row is not None:
            require(all(result.get_value(0, i) == str(value).encode() for i, value in enumerate(row)),
                    'Unexpected PostgreSQL row')
    else:
        require(result.status == pq.ExecStatus.COMMAND_OK and
                result.command_status.split()[0] == kind.upper().encode(), 'Wrong PostgreSQL command')
        if kind in ('insert', 'update', 'delete'):
            require(result.command_tuples == 1, 'Expected one affected row')


@contextmanager
def postgres(port, password, user='observer'):
    from psycopg import pq
    require(user in ('observer', 'reader'), 'Unknown fixture account')
    options = (f'hostaddr=127.0.0.1 port={port} user={user} dbname=transit '
               f'password={password} sslmode=disable connect_timeout=5').encode()
    created = now()
    connection = pq.PGconn.connect(options)
    try:
        require(connection.status == pq.ConnStatus.OK, 'PostgreSQL open failed')
        opened = now() - created
        ordinal = 0
        active = False

        def execute(statements):
            nonlocal ordinal, active
            ordinal += 1
            steps = []
            started = now()
            for index, stmt in enumerate(statements, 1):
                before = now()
                result = connection.exec_(stmt['text'].encode())
                response = now()
                try:
                    check_pg(pq, result, stmt, index)
                    if stmt['kind'] in ('begin', 'commit', 'rollback'):
                        active = stmt['kind'] == 'begin'
                    expected = pq.TransactionStatus.INTRANS if active else pq.TransactionStatus.IDLE
                    require(connection.transaction_status == expected, 'Unexpected PostgreSQL transaction state')
                finally:
                    result.clear()
                steps.append(dict(ns=now()-before, response_ns=response-before, cleanup_pending=False))
            return dict(ns=now()-started, ordinal=ordinal, steps=steps)

        yield opened, os.getpid(), execute
    finally:
        connection.finish()
