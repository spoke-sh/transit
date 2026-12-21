"""Installed Table reset across native SQL, console, PostgreSQL and MySQL."""
import json
import os
import subprocess

import mysql.connector
import psycopg

from interfaces.sql_sessions.native import Client
from interfaces.sql_sessions.transactions import command, rows
from interfaces.sql_wire.faults import PostgreSQL, frame
from runner.capture import provenance
from runner.paths import ROOT


RESET = 'TRUNCATE TABLE reset_rows'


def console_reset(root, port, binary):
    home = root / 'reset-console'
    home.mkdir()
    password = home / 'password'
    password.write_text('proof-password')
    password.chmod(0o600)
    config = home / 'connection.yaml'
    config.write_text(f'''version: 1
endpoint: https://localhost:{port}
account: proof
database: data
authentication: scram
ca_file: {root / "certificate.pem"}
password_file: {password}
format: table
''')
    script = home / 'truncate.sql'
    script.write_text(f'{RESET};\n{RESET};\n')
    result = subprocess.run([binary, 'console', '--config', str(config), '--no-rc', '-f', str(script)],
                            cwd=home, env={'PATH': '/unavailable', 'HOME': str(home), 'LANG': 'C'},
                            capture_output=True, text=True, timeout=180, check=True)
    assert result.stdout.count('Matched 2; changed 2.') == 1, result.stdout
    assert result.stdout.count('Matched 0; changed 0.') == 1, result.stdout


def run(root, port, postgres, mysql_options, restart, catalog, faults, binary):
    first = Client(root, port).open()
    command(first, 'CREATE TABLE reset_rows (id INT64 PRIMARY KEY, CONSTRAINT positive CHECK (id > 0))')
    command(first, 'INSERT INTO reset_rows VALUES (1), (2)')
    before = catalog('history-retain', 900101, 'reset_rows')
    token = list(os.urandom(16))
    faults.drop_commit = ('truncate', tuple(token))
    original, _ = command(first, RESET, token=token)
    assert faults.commit_reply_losses == [('truncate', tuple(token))]
    assert original['command'] == 'truncate' and original['matched'] == original['changed'] == 2, original
    assert faults.split_table_writes == 0
    after = catalog('history-retain', 900102, 'reset_rows')
    empty, _ = command(first, 'TRUNCATE TABLE "reset_rows"')
    assert empty['command'] == 'truncate' and empty['matched'] == empty['changed'] == 0
    command(first, 'INSERT INTO reset_rows VALUES (3)')
    first.close()
    restart()
    client = Client(root, port).open()
    assert client.call(dict(status=dict(token=token)))['operation'] == original
    assert client.call(dict(status=dict(operation=original['identity'])))['operation'] == original
    assert client.execute(RESET, token)['operation'] == original
    assert client.call(dict(cancel=dict(operation=original['identity'])))['operation'] == original
    client.call(dict(execute=dict(sql='DELETE FROM reset_rows', token=token)), error='SqlTokenConflict')
    query = 'SELECT id FROM reset_rows'
    assert rows(client, query)[0] == [[3]]
    for cut, expected in ((before, [[1], [2]]), (after, [])):
        assert sorted(rows(client, query + " AS OF SNAPSHOT '" + cut['selector'] + "'")[0]) == expected
    for operation in (900101, 900102):
        catalog('history-release', operation)
    command(client, 'BEGIN')
    client.call(dict(execute=dict(sql=RESET, token=list(os.urandom(16)))), error='UnsupportedTransactionStatement')
    command(client, 'ROLLBACK')
    client.call(dict(execute=dict(sql='INSERT INTO reset_rows VALUES (-1)', token=list(os.urandom(16)))),
                error='CheckConstraintViolation')
    with psycopg.connect(**postgres) as pg:
        for n in (1, 0):
            cursor = pg.execute(RESET, prepare=True)
            assert cursor.pgresult.command_status == f'TRUNCATE TABLE {n}'.encode()
            assert cursor.description is None
    insert = 'INSERT INTO reset_rows VALUES (4), (5)'
    command(client, insert)
    with mysql.connector.connect(**mysql_options) as my:
        with my.cursor(prepared=True) as cursor:
            for n in (2, 0):
                cursor.execute(RESET)
                assert cursor.rowcount == n and not cursor.with_rows
    command(client, insert)
    console_reset(root, port, binary)
    assert rows(client, query)[0] == []

    # A prepared handle freezes the object. Its first execution must see
    # inserts made after prepare, but never a new object using the old name.
    command(client, 'CREATE TABLE truncate (id INT64 PRIMARY KEY)')
    handle = client.call(dict(prepare=dict(sql='TRUNCATE TABLE public.truncate')))['described']
    assert handle['parameters'] == []
    client.call(dict(execute=dict(statement=handle['statement'])), error='SqlAdmissionTokenRequired')
    client.call(dict(execute=dict(statement=handle['statement'], token=list(os.urandom(16)))),
                error='SqlTokenRequiresText')
    client.call(dict(release=handle['statement']))
    pg = PostgreSQL(postgres)
    try:
        pg.sock.sendall(frame(b'P', b'reset\0TRUNCATE TABLE public.truncate\0\0\0') + frame(b'S'))
        assert (b'1', b'') in pg.until(b'Z')
        execute = frame(b'B', b'\0reset\0' + bytes(6)) + frame(b'E', bytes(5)) + frame(b'S')
        command(client, 'INSERT INTO truncate VALUES (7)')
        pg.sock.sendall(execute)
        assert (b'C', b'TRUNCATE TABLE 1\0') in pg.until(b'Z')
        command(client, 'DROP TABLE truncate')
        command(client, 'CREATE TABLE truncate (id INT64 PRIMARY KEY)')
        command(client, 'INSERT INTO truncate VALUES (8)')
        pg.sock.sendall(execute)
        replies = pg.until(b'Z')
        assert any(tag == b'E' and b'C42501\0' in payload for tag, payload in replies), replies
        assert not any(tag == b'C' for tag, _ in replies)
        assert rows(client, 'SELECT id FROM truncate')[0] == [[8]]
    finally:
        pg.close()
    client.close()
    print(json.dumps(dict(profile='installed_table_truncate', source=provenance(ROOT), lost_replies=1,
                          original_counts=[2, 2], retained_rows=[2, 0], recovered_rows=[[3]],
                          postgres=True, mysql=True, console=True, stale_handle_rejected=True)), flush=True)
