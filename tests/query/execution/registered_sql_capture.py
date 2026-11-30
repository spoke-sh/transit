"""Native SQL token recovery through the registered Query Queue and result service."""
import json
import os
from pathlib import Path
import signal
import struct
import subprocess
import time
from types import SimpleNamespace

from interfaces.installation.server_sql_lifetimes import Local
from query.logical.fuze_types import descriptor


def verify_capture(cli, endpoint, profile, registration, result_port, worker):
    root = profile.parent
    sql = root / 'sql'
    sql.mkdir(mode=0o700)
    for name in ('activation', 'spill'):
        (sql / name).mkdir(mode=0o700)
    original = json.loads(Path(f'{profile}.query-queue').read_bytes())['value']
    identity = json.loads(Path(f'{profile}.sql-identity').read_bytes())
    connection = original['admission']['binding']['connection']
    definition = original['slot']['definition']
    account = list(bytes([0x51]) * 32)
    credential = sql / 'credential.json'
    credential.write_text(json.dumps(dict(version=1, definition=definition, account=account, revision=1,
                                          **identity, enabled=True, verifier=None)))
    key = sql / 'table.seed'
    key.touch(mode=0o600)
    key.write_text('3b' * 32)
    binding = dict(resource=connection['scope']['resource'], catalog=connection['scope']['catalog'],
                   owner=connection['audience'], role=connection['role'], namespace=1)
    route = dict(queue=registration, url=f'http://127.0.0.1:{result_port}',
                 limits=dict(requests=200, rows=100, result_bytes=65536))
    config = dict(version=1, definition=definition, native_url=endpoint, request_timeout_ms=30000,
                  certificate_file='', certificate_key_file='', activation_directory=str(sql / 'activation'),
                  spill_directory=str(sql / 'spill'), native=dict(instance=list(os.urandom(16))),
                  accounts=[dict(name='proof', authentication='peer', peer_uid=os.getuid(),
                                 verifier_file=str(credential), keys=dict(table=str(key)),
                                 execution=dict(realm=connection['scope']['realm'], table_principal=identity['principal'],
                                                account=account, bindings=[binding], operation_quota=10000,
                                                byte_quota=16*1024*1024),
                                 databases=[dict(name='transit', binding=binding, retained_queries=route)])])
    config_file = sql / 'gateway.json'
    gateway = None
    client = None

    def start(generation):
        nonlocal gateway
        path = sql / f'native-{generation}.sock'
        config['accounts'][0]['generation'] = generation
        config['native']['socket'] = str(path)
        config_file.write_text(json.dumps(config))
        gateway = subprocess.Popen([cli, '__transit_role_v1', 'sql_gateway', str(config_file)])
        until = time.monotonic() + 60
        while not path.exists():
            assert gateway.poll() is None and time.monotonic() < until, ('gateway startup', generation, gateway.poll())
            time.sleep(.05)
        return Local(SimpleNamespace(installation=root, console_config=lambda: dict(endpoint=f'unix:{path}', account='proof'))).open()

    def status(token):
        deadline = time.monotonic() + 60
        while True:
            result = client.call(dict(status=dict(token=token)), unavailable=True)
            if result is not None:
                return result['operation']
            assert time.monotonic() < deadline, 'Original SQL token status stayed unavailable'
            time.sleep(.05)

    def stop():
        if gateway is not None:
            if gateway.poll() is None:
                gateway.kill()
            gateway.wait(timeout=15)

    worker.send_signal(signal.SIGSTOP)
    try:
        client = start(1)
        statement = 'SELECT id FROM samples WHERE id = $1'
        token = list(os.urandom(16))
        kind = descriptor('int64')
        def parameter(i):
            return (b'FVL1' + struct.pack('<H', len(kind)) + kind + bytes([1, 3]) + struct.pack('<q', i)).hex()
        request = dict(sql=statement, parameters=[parameter(1)], token=token, captured=True)
        accepted = client.call(dict(execute=request))['operation']
        assert accepted['identity']['kind'] == 'captured' and accepted['phase'] != 'terminal', accepted
        client.call(dict(execute=dict(request, parameters=[parameter(0)])), error='SqlTokenConflict')
        doc_request = dict(request, sql='SELECT value FROM captured_notes WHERE id = $1',
                           parameters=[parameter(2)], token=list(os.urandom(16)))
        doc_job = client.call(dict(execute=doc_request))['operation']
        assert doc_job['phase'] != 'terminal' and doc_job['identity'] != accepted['identity']
        client.http.close()
        stop()
        client = start(2)
        worker.send_signal(signal.SIGCONT)
        recovered = status(token)
        assert recovered['identity'] == accepted['identity'] and recovered['owner_operation'] == accepted['owner_operation']
        completed = client.terminal(recovered, outcomes=('applied',))
        assert client.call(dict(execute=request))['operation'] == completed
        batch = client.call(dict(result=completed['identity']))['batch']
        assert batch['complete'] and batch['completion']['rows'] == 1, batch
        assert batch['rows'] == [[(bytes([3]) + struct.pack('<q', 1)).hex()]], batch['rows']
        assert batch['observation']['data']['source']['kind'] == 'table', batch['observation']
        assert client.call(dict(fetch=dict(cursor=batch['cursor'], batch=0)))['batch'] == batch
        client.call(dict(close_result=batch['cursor']))
        doc_completed = client.terminal(status(doc_request['token']),
                                        outcomes=('applied',))
        assert doc_completed['identity'] == doc_job['identity']
        assert client.call(dict(execute=doc_request))['operation'] == doc_completed
        batch = client.call(dict(result=doc_completed['identity']))['batch']
        assert batch['complete'] and batch['completion']['rows'] == 1
        assert batch['rows'] == [[(bytes([3]) + struct.pack('<q', 73)).hex()]], batch['rows']
        receipt = batch['observation']['data']['document']
        assert receipt['request']['target'] == receipt['cut']['target']
        assert receipt['accepted']['next_lsn'] == receipt['cut']['observed']['next_lsn'] + 1
        assert client.call(dict(fetch=dict(cursor=batch['cursor'], batch=0)))['batch'] == batch
        client.call(dict(close_result=batch['cursor']))

        for sql_text in ('CREATE TABLE captured_keys (id BIGINT PRIMARY KEY)',
                         'INSERT INTO captured_keys VALUES (1)'):
            write = client.call(dict(execute=dict(sql=sql_text, parameters=[], token=list(os.urandom(16)))))
            client.terminal(write['operation'])
        pair_request = dict(request, sql=('SELECT s.id AS id FROM samples AS s '
                                          'INNER JOIN captured_keys AS k ON s.id = k.id '
                                          'WHERE k.id = $1 ORDER BY id ASC'),
                            token=list(os.urandom(16)))
        worker.send_signal(signal.SIGSTOP)
        pair_job = client.call(dict(execute=pair_request))['operation']
        assert pair_job['identity']['kind'] == 'captured'
        client.http.close()
        stop()
        client = start(3)
        worker.send_signal(signal.SIGCONT)
        pair_completed = client.terminal(status(pair_request['token']), outcomes=('applied',))
        assert pair_completed['identity'] == pair_job['identity']
        assert client.call(dict(execute=pair_request))['operation'] == pair_completed
        client.call(dict(execute=dict(pair_request, parameters=[parameter(0)])), error='SqlTokenConflict')
        batch = client.call(dict(result=pair_completed['identity']))['batch']
        assert batch['complete'] and batch['rows'] == [[(bytes([3]) + struct.pack('<q', 1)).hex()]], batch
        cuts = batch['observation']['data']['independent_table_snapshots']
        assert len(cuts) == 2 and cuts[0]['domain'] != cuts[1]['domain'], cuts
        assert all('table_partition' in cut['domain'] and cut['revision'] > 0 for cut in cuts), cuts
        assert cuts[0]['commitment'] != cuts[1]['commitment'], cuts
        assert client.call(dict(fetch=dict(cursor=batch['cursor'], batch=0)))['batch'] == batch
        client.call(dict(close_result=batch['cursor']))

        worker.send_signal(signal.SIGSTOP)
        missed = dict(pair_request, token=list(os.urandom(16)))
        missed_job = client.call(dict(execute=missed))['operation']
        mutation = client.execute('INSERT INTO captured_keys VALUES (2)', list(os.urandom(16)))
        client.terminal(mutation['operation'])
        worker.send_signal(signal.SIGCONT)
        refused = client.terminal(status(missed['token']), outcomes=('rejected',))
        assert refused['identity'] == missed_job['identity']
        assert client.call(dict(execute=missed))['operation'] == refused

        # Both admissions observe the same Document frontier. Only the first
        # acquisition at the partition can retain it. Losing the race must
        # settle the other original and let the Queue advance.
        worker.send_signal(signal.SIGSTOP)
        competing = [dict(doc_request, token=list(os.urandom(16))) for _ in range(2)]
        originals = [client.call(dict(execute=r))['operation'] for r in competing]
        assert originals[0]['identity'] != originals[1]['identity']
        worker.send_signal(signal.SIGCONT)
        terminal = [client.terminal(op, outcomes=('applied', 'rejected')) for op in originals]
        assert sorted(op['outcome'] for op in terminal) == ['applied', 'rejected'], terminal
        for repeat, result in zip(competing, terminal):
            assert client.call(dict(execute=repeat))['operation'] == result
        client.close()
    finally:
        if worker.poll() is None:
            worker.send_signal(signal.SIGCONT)
        if client is not None:
            client.http.close()
        stop()
    print('Native SQL recovered the original account token and bound SELECT across gateway replacement, '
          'then returned the Table, joined Table and Document rows with their original observations.', flush=True)
