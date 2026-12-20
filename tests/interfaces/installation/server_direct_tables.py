"""Installed native SQL uses the direct Table owner and retains bootstrap identity."""
import ctypes
from concurrent.futures import ThreadPoolExecutor
import hashlib
from http.client import HTTPException
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
from unittest import TestCase

from harness.processes import children, command
from interfaces.installation.server import Fixture
from harness.sql_placement import call as placement
from interfaces.cli.table_console import atom, records
from interfaces.installation.server_application_faults import ExistingKey, native, post
from interfaces.http.serving import compact
from interfaces.installation.server_direct_expiry import stream_expiry
from interfaces.installation.server_direct_history import retained_history
from interfaces.installation.server_direct_projection import RetainedCut, check_original, segment_row
from interfaces.sql_sessions.local import Client


class LifecycleFixture(Fixture):
    def console(self, text, expected=0):
        # This correctness schedule configures 120-second server commands.
        # Use the same discovery budget in the real CLI; its default 30 seconds
        # can expire before the admission reply, correctly leaving uncertainty.
        # Accepted work has the CLI's separate 270-second settlement budget.
        # Let it report that result instead of killing it after 180 seconds.
        return super().console(text, expected, request_timeout_ms=120000, timeout=300)

    def direct(self, action, expected=200):
        port, request = signed_direct(self, self.record(), action)
        # A storage poll can race a brief owner refusal during cleanup.
        # Retry only this exact observation, never writes or pin changes.
        response = post(port, '/table/v1', request, expected=expected,
                        retry_unavailable=expected == 200 and set(action) == {'storage'})
        return response['result'] if expected == 200 else response

    def submit(self, label, sql):
        saved = self.root / f'{label}-token.json'
        with saved.open('x') as output:
            json.dump(list(os.urandom(16)), output)
        token = json.loads(saved.read_text())

        def settle(action):
            client = Client(self.console_config(), self.record()['definition']).open()
            try:
                operation = client.terminal(client.call(action)['operation'])
            except (ConnectionError, TimeoutError, HTTPException):
                client.http.close()
                raise
            client.close()
            return operation

        try:
            operation = settle(dict(execute=dict(sql=sql, token=token)))
        except (ConnectionError, TimeoutError, HTTPException):
            # Do not submit again, even if the admission response was lost.
            operation = settle(dict(status=dict(token=token)))
        assert operation['token'] == token
        return saved, operation

    def reopen(self, *, flush=False, compact=False, archive=False, work_frames=1):
        maintenance = self.config.setdefault('storage', {}).setdefault('maintenance', {})
        maintenance.update(flush=dict(enabled=flush), compact=compact,
                           archive=dict(enabled=archive, work_frames=work_frames))
        self.path.write_text(json.dumps(self.config))
        self.start()
        self.ready(timeout=300)


def caller_identity(fixture, record, key):
    return post(fixture.config['ports']['gateway'], '/v1/query', native(key, record['realm'], 10,
        dict(authorization=dict(role=None, kind=dict(identity={})))), retry_unavailable=True)['body']['authorization']['body']['identity']


def signed_direct(fixture, record, action):
    key = ExistingKey(fixture.root, fixture.installation / 'caller.seed')
    port = fixture.config['ports']['gateway']
    connection = record['default_table']['connection']
    identity = caller_identity(fixture, record, key)
    body = dict(definition=record['definition'], connection=connection, nonce=[71]*16,
                action=action, delegation=None, closure=None, borrow=None, lease=None, transaction=None, execution=None)
    context = hashlib.sha256(b'transit.table.direct.request.v1\0' + compact(body)).digest()
    claim = dict(definition=record['definition'], realm=record['realm'], principal=10,
                 credential_epoch=identity['credential_epoch'], role=None,
                 audience=connection['audience'], context=list(context))
    signature = key.sign(hashlib.sha256(b'transit.authorization.subject.v1\0' + compact(claim)).digest())
    return port, dict(body, proof=dict(claim=claim, signature=signature))


def gateway_lookup(fixture, record):
    port, request = signed_direct(fixture, record, dict(lookup=dict(namespace=1, name='items')))
    missing_delegation = dict(request)
    del missing_delegation['delegation']
    post(port, '/table/v1', missing_delegation, expected=400)
    result = post(port, '/table/v1', request)
    assert result['result']['lookup']['interpretation']['interpretation']['object']['object'] == 1
    # Ordinary Table reads cannot consume the reserved control lane via a hint.
    post(port, '/table/v1', request, expected=400, headers={'Content-Type': 'application/json', 'x-transit-control': 'table'})


def storage(fixture, record):
    target = record['default_table']['binding']['target']
    port, request = signed_direct(fixture, record, dict(storage=dict(object=target, pending_limit=1024)))
    return post(port, '/table/v1', request)['result']['storage']


def lazy_schema(fixture, record):
    before = storage(fixture, record)
    assert before['pending']['complete'] and before['pending']['rows'] == 1, before
    segments = set((fixture.installation / 'data/native').rglob('*.tseg'))
    assert segments, 'The UPDATE must supply an old physical segment beside the WAL row'
    fixture.console('ALTER TABLE items ADD COLUMN score BIGINT DEFAULT 7;\n'
                    'ALTER TABLE items ALTER COLUMN score SET DEFAULT 9;\n'
                    'ALTER TABLE items RENAME COLUMN score TO metric;\n')
    assert sorted(records(fixture.console('SELECT id, metric FROM items;\n')[-1]), key=lambda row: int(row['id'])) == [
        dict(id='1', metric='7'), dict(id='2', metric='7')]
    assert atom(fixture.console('SELECT COUNT(*) FROM items WHERE metric = 7;\n')[-1], 'unsigned') == '2'
    assert atom(fixture.console('SELECT COUNT(*) FROM items WHERE metric = 9;\n')[-1], 'unsigned') == '0'
    fixture.console('ALTER TABLE items DROP COLUMN metric;\n'
                    'ALTER TABLE items ADD COLUMN metric BIGINT DEFAULT 42;\n')
    assert sorted(records(fixture.console('SELECT id, value, metric FROM items;\n')[-1]), key=lambda row: int(row['id'])) == [
        dict(id='1', value='11', metric='42'), dict(id='2', value='20', metric='42')]
    after = storage(fixture, record)
    assert after['pending'] == before['pending'] and after['live_rows'] == before['live_rows'], (before, after)
    assert set((fixture.installation / 'data/native').rglob('*.tseg')) == segments, 'Compatible ALTER rewrote segments'
    print('Installed SQL lazy schema: mixed WAL/segment values, frozen ADD default, rename/drop/name reuse and unchanged physical coverage passed.', flush=True)


def enable_default_flushing(fixture, record, before):
    # The earlier SIGKILL/restart recovered these current WAL rows while
    # automatic flushing was disabled. Remove only the explicit override;
    # runtime defaults must now relocate them without a caller flush command.
    assert before['pending']['complete'] and before['pending']['rows'] == 1, before
    segments = set((fixture.installation / 'data/native').rglob('*.tseg'))
    fixture.stop(kill=True)
    del fixture.config['storage']
    fixture.path.write_text(json.dumps(fixture.config))
    fixture.start()
    fixture.ready(timeout=300)
    node = json.loads((fixture.installation / 'node.json').read_text())
    assert node['storage']['maintenance']['flush']['enabled'] is True, node['storage']
    assert node['maintenance']['operation_timeout_ms'] == 2000
    started = time.monotonic()
    deadline = started + 60
    while True:
        current = storage(fixture, record)
        assert current['changed_lsn'] == before['changed_lsn'] and current['live_rows'] == 2, current
        if current['pending']['complete'] and current['pending']['rows'] == 0:
            break
        assert time.monotonic() < deadline, current
        time.sleep(.1)
    assert current['interpretation'] == before['interpretation']
    assert current['pending']['bytes'] == 0 and current['pending']['oldest_lsn'] is None
    created = set((fixture.installation / 'data/native').rglob('*.tseg')) - segments
    assert created, 'No segment was created by default maintenance'
    for path in created:
        data = path.read_bytes()
        assert data[:8] == b'TSEG\x01\0\0\0' and data[-4:] == b'TSEG', path.name
        assert hashlib.sha256(data).hexdigest() in path.name, path.name
    print(f'Installed SQL default flush reached zero pending rows {time.monotonic() - started:.3f}s after readiness.', flush=True)
    return current, created


def insert_and_retain(fixture, record):
    completion = fixture.console('INSERT INTO items (id, value) VALUES (1, 10), (2, 20);\n')[-1]['completion']
    assert completion['outcome'] == 'applied' and completion['counts'] == dict(matched='2', changed='2')
    insert_id = completion['operation']
    progress = fixture.sql_progress(insert_id)
    insert = progress['operation']['receipt']['binding']['intent']['table']['binding']
    terminal = progress['terminal']
    pending = storage(fixture, record)
    assert pending['pending']['complete'] and pending['pending']['rows'] == 2, pending
    assert not list((fixture.installation / 'data/native').rglob('*.tseg'))

    assert terminal['state'] == 'applied' and terminal['matched'] == terminal['changed'] == 2
    assert terminal['operation'] == insert['identity']['operation']
    assert terminal['principal'] == insert['identity']['principal']
    assert terminal['object'] == insert['target']['object']
    assert pending['position']['partition'] == terminal['partition']
    assert pending['position']['next_lsn'] >= pending['changed_lsn'] == terminal['next_lsn']
    assert insert['target'] == record['default_table']['binding']['target']
    assert insert['expected_definition'] == pending['interpretation']['interpretation']
    original = RetainedCut(fixture.direct, record, pending, 900001, insert['identity'], [(1, 10), (2, 20)])
    return insert_id, progress, original, check_original(original)


def check_relocation(fixture, record, original, wal, foreign):
    root = fixture.installation / 'data/native'
    direct = original.direct
    old = (1, original.observed['interpretation'])
    values = [(1, 11, 42), (2, 20, 42)]
    before = storage(fixture, record)
    # UPDATE changed only the first row. Both physical rows still use schema 1.
    mixed = RetainedCut(direct, record, before, 900002, original.insert, values)
    updated, pending = mixed.inspect([old, old])
    assert pending == wal[1]
    segment_row(root, record['definition'], updated, original.columns, (1, 11))
    mixed.release()

    current, created = enable_default_flushing(fixture, record, before)
    # Five column changes advance the schema to 6. Keep the schema revision
    # separate from the exact catalog declaration captured before relocation.
    physical = [old, (6, before['interpretation'])]
    latest = RetainedCut(direct, record, current, 900003, original.insert, values)

    def inspect():
        assert check_original(original) == wal
        entries = latest.inspect(physical)
        assert entries[0] == updated
        first = segment_row(root, record['definition'], entries[0], original.columns, (1, 11))
        moved = segment_row(root, record['definition'], entries[1], latest.columns, (2, 20, 42))
        assert first not in created and moved in created
        assert sorted(records(fixture.console('SELECT id, value, metric FROM items;\n')[-1]),
                      key=lambda row: int(row['id'])) == [
            dict(id='1', value='11', metric='42'), dict(id='2', value='20', metric='42')]
        return entries

    entries = inspect()
    # A genuine segment written for the other Table, with a matching
    # digest and length, must still fail the object check.
    assert foreign.resolve().is_relative_to(root.resolve()) and foreign.stat().st_size <= 16 * 1024 * 1024
    data = foreign.read_bytes()
    content = dict(bytes=len(data), sha256=list(hashlib.sha256(data).digest()))
    segment = dict(updated['location']['segment'], content=content)
    forged = dict(updated, location=dict(segment=segment))
    with TestCase().assertRaisesRegex(AssertionError, 'Wrong segment object'):
        segment_row(root, record['definition'], forged, original.columns, (1, 11))
    with TestCase().assertRaisesRegex(AssertionError, 'Incomplete retained traversal'):
        latest.check_locations(entries[:1], physical)

    fixture.stop(kill=True)
    fixture.start()
    fixture.ready(timeout=300)
    assert inspect() == entries
    original.release()
    fixture.set_default_table_privileges(1, grant=False)  # SELECT only. Metadata stays visible.
    latest.definitions(physical)
    denied = direct(dict(projection_locations=dict(snapshot=latest.snapshot, after=None)), expected=403)
    assert denied['err'] == 'AccessDenied'
    fixture.set_default_table_privileges(1, grant=True)
    assert latest.inspect(physical) == entries
    latest.release()
    print('Installed SQL retained both pins across SIGKILL, verified WAL and segment identities, '
          'typed rows, exact coverage and current SELECT revocation.', flush=True)


def run(cli, node, host, board, gateway):
    assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
    os.environ['TEST_TRANSIT_BOARD_BINARY'] = str(Path(board).resolve())
    os.environ['TEST_TRANSIT_SQL_GATEWAY_BINARY'] = str(Path(gateway).resolve())
    fixture = LifecycleFixture(cli, node, host)
    fixture.config['sql'].update(command_ms=120000, request_timeout_ms=30000)
    fixture.config['storage'] = dict(maintenance=dict(flush=dict(enabled=False)))
    fixture.path.write_text(json.dumps(fixture.config))
    success = False
    print(f'Direct installed SQL proof: {fixture.root}', flush=True)

    def schemas():
        return {row['schema'] for row in records(fixture.console('SHOW SCHEMAS;\n')[-1])}

    try:
        fixture.start()
        fixture.ready(timeout=300)
        before = fixture.record()
        hosted = placement(fixture)
        assert hosted['state'] == 'running' and hosted['local_requests']['table'] > 0
        assert hosted.keys() == {'definition', 'fingerprint', 'state', 'failure', 'refusal', 'local_requests'}
        diagnostic = placement(fixture, dict(performance={}))
        assert diagnostic == dict(definition=before['definition'], running=True, performance=None)
        assert not any('/sql/gateway.json' in command(pid) for pid in children(fixture.process.pid))
        saved = json.loads((fixture.installation / 'sql/gateway.json').read_text())
        repeated = dict(start=dict(expected=None, configuration=saved))
        placement(fixture, repeated, lose_reply=True)
        assert placement(fixture, repeated)['fingerprint'] == hosted['fingerprint']
        changed = saved | {'native_url': 'http://127.0.0.1:1'}
        rejected = placement(fixture, dict(start=dict(expected=None, configuration=changed)))
        assert rejected['state'] == 'running' and rejected['refusal'] == 'SqlDeploymentChanged'
        assert placement(fixture)['state'] == 'running'
        try:
            placement(fixture, definition="0" * 64)
            raise AssertionError('Foreign definition accepted')
        except EOFError:
            pass
        print('Installed co-host: typed dispatch, exact start retry after lost reply, stale replacement and foreign definition rejection passed.', flush=True)
        configuration = json.loads((fixture.installation / 'node.json').read_text())
        assert configuration['table']['catalog']['scope']['resource'] == before['provision'][5]
        assert configuration['table']['registrar']['principal'] == 26
        assert before['table_registrar_receipt'] and before['default_table_complete']
        assert before['default_table']['binding']['target']['object'] == 1
        gateway_lookup(fixture, before)
        for text, cursor, expected, profile in (
            ('SELECT va FROM items', 9, '"value"', 'direct_table_v1'),
            ('.mode table\nSELECT 1; SELECT va FROM items', 31, '"value"', 'direct_table_v1'),
            ('SET query.statement_t', 21, 'query.statement_timeout', 'configuration_v1'),
        ):
            result = fixture.sql_session(dict(assist=dict(text=text, cursor=cursor)))['assistance']
            assert result['profile'] == profile and result['status'] == 'ready', (text, result)
            assert expected in [item['text'] for item in result['items']], (text, result)
            assert result['coverage'] in ('complete', 'limited') and len(result['items']) <= 8
        assert atom(fixture.console('SELECT COUNT(*) FROM items;\n')[-1], 'unsigned') == '0'
        # The old query worker is unrelated to direct Table mutation acceptance.
        source = next(pid for pid in children(fixture.process.pid) if '"unified_source":' in command(pid))
        os.kill(source, signal.SIGSTOP)
        try:
            insert_id, insert_progress, original, wal = insert_and_retain(fixture, before)
            assert sorted(records(fixture.console('SELECT id, value FROM items;\n')[-1]), key=lambda row: int(row['id'])) == [
                dict(id='1', value='10'), dict(id='2', value='20')]
            values = fixture.console('UPDATE items SET value = 11 WHERE id = 1;\n'
                                     'SELECT COUNT(*) FROM items;\n')
            assert atom(values[-1], 'unsigned') == '2', values
            lazy_schema(fixture, before)
            root = fixture.installation / 'data/native'
            segments = set(root.rglob('*.tseg'))
            try:
                for statement in (
                        'CREATE TABLE IF NOT EXISTS items (ignored TEXT)',
                        'DROP TABLE IF EXISTS absent_name',
                        'CREATE TABLE other (id BIGINT PRIMARY KEY, value BIGINT)',
                        'INSERT INTO other (id, value) VALUES (1, 10)',
                        'UPDATE other SET value = 11 WHERE id = 1',
                        'ALTER TABLE other ADD COLUMN label TEXT',
                        'ALTER TABLE other RENAME TO renamed',
                        'DROP TABLE renamed'):
                    print('Direct installed SQL statement:', statement, flush=True)
                    fixture.console(statement + ';\n')
                foreign, = set(root.rglob('*.tseg')) - segments
                peer = Client(fixture.console_config(), before['definition']).open()

                def peer_console(statement, expected=0):
                    # The prepared statement belongs to a separate session.
                    # Renew its existing lease while the CLI waits on its own
                    # operation; an idle session may expire after 30 seconds.
                    with ThreadPoolExecutor(max_workers=1) as pool:
                        result = pool.submit(fixture.console, statement, expected)
                        while True:
                            try:
                                return result.result(timeout=5)
                            except TimeoutError:
                                peer.call('touch')

                try:
                    existing_schemas = schemas()
                    prepared = peer.call(dict(prepare=dict(sql='CREATE SCHEMA application_data')))['described']
                    assert prepared['mutation'] and prepared['schema'] is None and prepared['parameters'] == []
                    assert schemas() == existing_schemas
                    created_schema = peer.execute('CREATE SCHEMA application_data', list(os.urandom(16)))['operation']
                    peer.terminal(created_schema)
                    assert schemas() == existing_schemas | {'application_data'}
                    stale_drop = peer.call(dict(prepare=dict(sql='DROP SCHEMA application_data')))['described']
                    peer_console('ALTER SCHEMA application_data RENAME TO application_archive;\n')
                    peer.call(dict(describe=stale_drop['statement']), error='CatalogDefinitionChanged')
                    assert schemas() == existing_schemas | {'application_archive'}
                    peer_console('DROP SCHEMA application_archive;\nCREATE SCHEMA application_archive;\n')
                    assert schemas() == existing_schemas | {'application_archive'}
                    blocked = peer_console('DROP SCHEMA public;\n', expected=1)
                    completion = json.loads(blocked.stdout)['completion']
                    assert completion['kind'] == 'drop_schema' and completion['outcome'] == 'rejected', completion
                    assert completion['counts'] == dict(matched='0', changed='0'), completion
                    diagnostic = completion['diagnostic']
                    assert diagnostic['code'] == 'schema.drop_restricted' and diagnostic['evidence'] == 'domain_status', diagnostic
                    assert 'dependency' in diagnostic['message'], diagnostic
                    progress = fixture.sql_progress(completion['operation'])
                    accepted = progress['operation']['receipt']['binding']['intent']['namespace_change']['binding']
                    assert int(diagnostic['identity']['id']) == accepted['operation'], completion
                    assert progress['terminal']['operation'] == accepted['operation'], progress
                finally:
                    peer.close()
            except subprocess.TimeoutExpired as error:
                print('Timed-out DDL batch stdout:', error.stdout, file=sys.stderr)
                print('Timed-out DDL batch stderr:', error.stderr, file=sys.stderr)
                raise
        finally:
            failure = sys.exception()
            try:
                os.kill(source, signal.SIGCONT)
            except ProcessLookupError:
                # Preserve the SQL failure if a supervisor restart already
                # joined the stopped worker. Unexpected loss still fails.
                if failure is None:
                    raise
        fixture.stop(kill=True)
        fixture.start()
        fixture.ready(timeout=300)
        after = fixture.record()
        for name in ('default_table', 'table_registrar_receipt', 'provision', 'authorization_steps'):
            assert before[name] == after[name], name
        assert 'application_archive' in schemas()
        original_schema = fixture.sql_session(dict(status=dict(operation=created_schema['identity'])))['operation']
        assert original_schema['outcome'] == 'applied' and original_schema['matched'] == original_schema['changed'] == 0
        assert atom(fixture.console('SELECT COUNT(*) FROM items;\n')[-1], 'unsigned') == '2'
        assert atom(fixture.console('SELECT COUNT(*) FROM items WHERE metric = 42;\n')[-1], 'unsigned') == '2'
        assert check_original(original) == wal
        recovered = fixture.sql_progress(insert_id)
        assert recovered['operation']['receipt'] == insert_progress['operation']['receipt']
        assert recovered['terminal'] == insert_progress['terminal']
        check_relocation(fixture, after, original, wal, foreign)
        fixture.console('DELETE FROM items WHERE id = 2;\nDROP TABLE items;\n')
        fixture.stop()
        fixture.start()
        fixture.ready(timeout=300)
        fixture.console('SELECT COUNT(*) FROM items;\n', expected=1)
        fixture.console('CREATE TABLE items (id BIGINT PRIMARY KEY);\nINSERT INTO items (id) VALUES (7);\n')
        assert atom(fixture.console('SELECT COUNT(*) FROM items;\n')[-1], 'unsigned') == '1'
        fixture.stop()
        success = True
        print('Direct installed SQL: default Table, CRUD/DDL and namespace lifecycle while query worker is stopped, inert preparation, stale schema rejection, RESTRICT, conditional outcomes, abrupt restart, no bootstrap recreation and name reuse passed.', flush=True)
    finally:
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)
        else:
            print(f'Failed direct installed SQL evidence retained at {fixture.root}', flush=True)

    installed_case(cli, node, host, retained_history)
    installed_case(cli, node, host, stream_expiry)


def installed_case(cli, node, host, case, *, collection_every_records=None):
    fixture = LifecycleFixture(cli, node, host)
    fixture.config['sql'].update(command_ms=120000, request_timeout_ms=30000)
    success = False
    if collection_every_records is not None:
        fixture.config['storage'] = dict(maintenance=dict(collection_every_records=collection_every_records))
    print(f'{case.__name__} installation: {fixture.root}', flush=True)
    try:
        fixture.reopen()
        case(fixture)
        fixture.stop()
        success = True
    finally:
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)
        else:
            print(f'Failed {case.__name__} evidence retained at {fixture.root}', flush=True)


if __name__ == '__main__':
    run(*sys.argv[1:])
