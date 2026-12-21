"""Installed Table reset across native SQL, console, PostgreSQL and MySQL."""
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import os
import subprocess

import mysql.connector
import psycopg

from interfaces.sql_sessions.native import Client
from interfaces.sql_sessions.reset_decisions import Resets
from interfaces.sql_sessions.transactions import command, rows
from interfaces.sql_wire.faults import PostgreSQL, frame
from runner.capture import identity, provenance
from storage.tables.token_contention import events, wait_event
from storage.tables.token_decisions import reconcile, records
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


def check_cut(client, name, cut, previous, current):
    query = f'SELECT id FROM {name}'
    assert sorted(rows(client, query)[0]) == current
    assert sorted(rows(client, query + " AS OF SNAPSHOT '" + cut['selector'] + "'")[0]) == previous


def staged(probe, token, client, sql, compete):
    arrived, release = probe.pause(token)
    with ThreadPoolExecutor(max_workers=1) as pool:
        submit = pool.submit(client.call, dict(execute=dict(sql=sql, token=token)), allow_error=True)
        try:
            assert arrived.wait(25), 'no combined reset after staging'
            binding = probe.bindings[bytes(token)]['intent']['table']['binding']
            compete(binding)
        finally:
            release.set()
        return submit.result(timeout=45)


def stale_reset(root, client, catalog, probe, name, number, initial, insert):
    command(client, f'CREATE TABLE {name} (id INT64 PRIMARY KEY)')
    if initial:
        command(client, f'INSERT INTO {name} VALUES (1), (2)')
    cut = catalog('history-retain', number, name)
    sql = f'TRUNCATE TABLE {name}'
    token = probe.watch('data_changed')

    def compete(binding):
        # One gateway serializes foreground SQL per Table. A second signed
        # client publishes through the same authority with its own operation ID.
        winner = catalog('race-dml', number + 1, f'INSERT INTO {name} VALUES (3)' if insert else sql)
        assert winner['binding']['target'] == binding['target']
        basis = binding['expected_data']
        if not insert:
            assert winner['binding']['expected_data'] == basis
        count = 1 if insert else len(initial)
        position = dict(basis, next_lsn=basis['next_lsn'] + 1)
        assert winner['outcome'] == dict(position=position, matched=count, affected=count,
                                         live_rows=len(initial) + 1 if insert else 0)

    try:
        result = staged(probe, token, client, sql, compete)
        op = result['operation']
        assert client.execute(sql, token)['operation'] == op
        assert client.call(dict(status=dict(token=token)))['operation'] == op
        probe.check(token, op, events(root))
        observed = catalog('inspect', name)
        basis = probe.bindings[bytes(token)]['intent']['table']['binding']['expected_data']
        assert observed['changed_lsn'] == basis['next_lsn'] + 1
        assert observed['position'] == dict(basis, next_lsn=basis['next_lsn'] + 2)
        check_cut(client, name, cut, initial, initial + [[3]] if insert else [])
    finally:
        catalog('history-release', number)


def denied(result):
    assert set(result) == {'err'} and result['err']['code'] == 'AccessDenied', result
    assert result['err']['sqlstate'] == list(b'42501'), result


def revoke_reset(root, client, catalog, probe, name, number, buffered):
    # The gateway inherits DELETE from the creator's default grants. It must
    # not own this Table, or revoking that grant would leave owner access.
    catalog('owner-ddl', number, f'CREATE TABLE {name} (id INT64 PRIMARY KEY)')
    previous, _ = command(client, f'INSERT INTO {name} VALUES (1), (2)')
    cut = catalog('history-retain', number + 1, name)
    before = catalog('inspect', name)
    sql = f'TRUNCATE TABLE {name}'
    token = probe.watch(2 if buffered else 'denied', buffered=buffered)

    def grant(allowed):
        result = catalog('table-delete', before['object'], 'allow' if allowed else 'deny')
        assert result == dict(object=before['object'], delete=allowed)

    def revoke(binding):
        assert binding['target']['object'] == before['object']
        assert binding['expected_data'] == before['position']
        grant(False)

    try:
        try:
            if buffered:
                mark = len(events(root))
                (root / 'revoke-reset').touch()
                with ThreadPoolExecutor(max_workers=1) as pool:
                    submit = pool.submit(client.call, dict(execute=dict(sql=sql, token=token)), allow_error=True)
                    try:
                        wait_event(root, mark, 'buffered')
                        binding = probe.bindings[bytes(token)]['intent']['table']['binding']
                        revoke(binding)
                    finally:
                        (root / 'release').touch()
                    result = submit.result(timeout=45)
                trace = events(root)[mark:]
                assert trace.count(['buffered']) == 1 and not (root / 'release').exists()
                assert ['materialized-reset', str(binding['identity']['operation'])] in trace
            else:
                result = staged(probe, token, client, sql, revoke)
            denied(result)
            after = catalog('inspect', name)
            if buffered:
                # Only this account's reset can follow the previous insert.
                identity = dict(previous['identity'], id=previous['identity']['id'] + 1)
                for status in (dict(token=token), dict(operation=identity)):
                    denied(client.call(dict(status=status), allow_error=True))
                assert bytes(token) not in probe.receipts
                assert after['count'] == 0 and after['changed_lsn'] == before['position']['next_lsn'] + 1
            else:
                assert after == before
            assert sorted(rows(client, f'SELECT id FROM {name}')[0]) == ([] if buffered else [[1], [2]])
        finally:
            grant(True)
        if buffered:
            op = client.call(dict(status=dict(token=token)))['operation']
            assert client.call(dict(status=dict(operation=identity)))['operation'] == op
            assert client.execute(sql, token)['operation'] == op
        else:
            client.call(dict(status=dict(token=token)), error='MissingGatewayOperation')
            op = None
        probe.check(token, op, events(root))
        check_cut(client, name, cut, [[1], [2]], [] if buffered else [[1], [2]])
    finally:
        catalog('history-release', number + 1)


def run(root, port, postgres, mysql_options, restart, catalog, faults, binary, binaries, stop_owners):
    first = Client(root, port).open()
    command(first, 'CREATE TABLE reset_rows (id INT64 PRIMARY KEY, CONSTRAINT positive CHECK (id > 0))')
    command(first, 'INSERT INTO reset_rows VALUES (1), (2)')
    before = catalog('history-retain', 900101, 'reset_rows')
    probe = faults.decision_probe = Resets(first.account)
    token = probe.watch(2)
    faults.drop_commit = ('truncate', tuple(token))
    original, _ = command(first, RESET, token=token)
    assert faults.commit_reply_losses == [('truncate', tuple(token))]
    assert original['command'] == 'truncate' and original['matched'] == original['changed'] == 2, original
    assert faults.split_table_writes == 0
    assert first.call(dict(status=dict(token=token)))['operation'] == original
    probe.check(token, original, events(root))
    after = catalog('history-retain', 900102, 'reset_rows')
    empty_token = probe.watch(0)
    empty, _ = command(first, 'TRUNCATE TABLE "reset_rows"', token=empty_token)
    assert first.call(dict(status=dict(token=empty_token)))['operation'] == empty
    probe.check(empty_token, empty, events(root))
    assert empty['command'] == 'truncate' and empty['matched'] == empty['changed'] == 0
    command(first, 'INSERT INTO reset_rows VALUES (3)')
    first.close()
    restart()
    client = Client(root, port).open()
    def sample():
        mark = len(events(root))
        assert client.call(dict(status=dict(token=token)))['operation'] == original
        return probe.usage(token, events(root)[mark:])[-1]

    usage = sample()
    assert client.call(dict(status=dict(operation=original['identity'])))['operation'] == original
    assert client.execute(RESET, token)['operation'] == original
    assert client.call(dict(cancel=dict(operation=original['identity'])))['operation'] == original
    client.call(dict(execute=dict(sql='DELETE FROM reset_rows', token=token)), error='SqlTokenConflict')
    assert sample() == usage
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
    with probe.adapter(sample, 1, 0), psycopg.connect(**postgres) as pg:
        for n in (1, 0):
            cursor = pg.execute(RESET, prepare=True)
            assert cursor.pgresult.command_status == f'TRUNCATE TABLE {n}'.encode()
            assert cursor.description is None
    insert = 'INSERT INTO reset_rows VALUES (4), (5)'
    command(client, insert)
    with probe.adapter(sample, 2, 0), mysql.connector.connect(**mysql_options) as my:
        with my.cursor(prepared=True) as cursor:
            for n in (2, 0):
                cursor.execute(RESET)
                assert cursor.rowcount == n and not cursor.with_rows
    command(client, insert)
    with probe.adapter(sample, 2, 0):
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
        with probe.adapter(sample, 1):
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
    stale_reset(root, client, catalog, probe, 'race_insert', 900200, [[1], [2]], True)
    stale_reset(root, client, catalog, probe, 'race_reset', 900210, [[1], [2]], False)
    stale_reset(root, client, catalog, probe, 'race_empty', 900220, [], False)
    revoke_reset(root, client, catalog, probe, 'deny_reset', 900230, False)
    revoke_reset(root, client, catalog, probe, 'deny_disclosure', 900240, True)
    client.close()
    stop_owners()
    assert faults.split_table_writes == 0
    disk = records(root, binaries['node'], first.definition, rollback=True)
    reconcile(events(root), disk)
    probe.verify(disk)
    print(json.dumps(dict(profile='installed_table_truncate', source=provenance(ROOT), lost_replies=1,
                          binaries={role: identity(Path(path)) for role, path in binaries.items()},
                          definition=first.definition, charged_decisions=len(probe.receipts),
                          stale_resets=3, denied_publication=True, denied_disclosure=True,
                          original_counts=[2, 2], retained_rows=[2, 0], recovered_rows=[[3]],
                          postgres=True, mysql=True, console=True, stale_handle_rejected=True)), flush=True)
