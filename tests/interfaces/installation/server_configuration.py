"""Installed console configuration lifecycle on the server proof's disposable data."""
import json
import hashlib
import os
import socket
import subprocess
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, contextmanager
from interfaces.cli.table_console import results, records


def yaml_config(value, indent=0):
    lines = []
    for key, item in value.items():
        if isinstance(item, dict):
            lines.append(' ' * indent + key + ':\n' + yaml_config(item, indent + 2))
        else:
            lines.append(' ' * indent + key + ': ' + json.dumps(item) + '\n')
    return ''.join(lines)


def checkpoint_reads(fixture, signed, pending):
    """Run a separate gateway on a copy. Keep real signed checks and control their positions."""
    from interfaces.installation.server_application_faults import exchange, post
    from interfaces.sql_sessions.faults import Faults
    from runner.paths import ROOT
    directory = fixture.root / 'configuration-reads'
    directory.mkdir()
    checkpoint = directory / 'configuration.json'
    gateway = directory / 'gateway.json'
    config = json.loads((fixture.installation / 'gateway.json').read_text())
    headers = {'Content-Type': 'application/json', 'Host': f"127.0.0.1:{config['port']}"}
    port = fixture.reserve_port()
    config['port'] = port
    config['configuration']['path'] = str(checkpoint)
    checkpoint.write_bytes((fixture.installation / 'configuration.json').read_bytes())
    route = '/configuration/v1'

    @contextmanager
    def owner():
        with subprocess.Popen([fixture.cli, '__transit_gateway_v1', str(gateway)],
                              stdout=subprocess.DEVNULL) as child:
            try:
                deadline = time.monotonic() + 10
                while True:
                    assert child.poll() is None and time.monotonic() < deadline
                    try:
                        with socket.create_connection(('127.0.0.1', port), timeout=1):
                            break
                    except ConnectionRefusedError:
                        time.sleep(.02)
                yield child
            finally:
                child.kill()
                child.wait(timeout=10)

    def request(cursor=None):
        return signed(dict(settings=dict(name=None, cursor=cursor, origins=False)), 1)

    def read(cursor=None):
        return post(port, route, request(cursor), headers=headers)['result']['settings']

    def state():
        return json.loads(checkpoint.read_text())

    def fenced(child):
        before = checks
        try:
            status, _ = exchange(port, route, request(), headers)
            assert status >= 400, status
        except ConnectionError:
            pass  # Host admission also needs the failed configuration owner.
        assert child.poll() is None and checks == before

    # Keep the old inode live so two atomic replacements cannot look like
    # an unchanged checkpoint through inode reuse.
    def cold_read():
        with checkpoint.open('rb') as old:
            read()
            assert not os.path.samestat(os.fstat(old.fileno()), checkpoint.stat())

    with closing(Faults(config['upstream'])) as proxy:
        config['upstream'] = proxy.url
        gateway.write_text(json.dumps(config))
        floor = state()['position']
        checks = 0

        def guard():
            nonlocal checks
            checks += 1
            return floor

        proxy.guard_position = guard
        with owner():
            cold_read()
            registry = json.loads((ROOT / 'contracts/configuration-settings-v1.json').read_text())['settings']
            checks = 0
            with checkpoint.open('rb') as warm:
                for _ in range(2):
                    names, cursor = [], None
                    for _ in range(128):
                        page = read(cursor)
                        names.extend(row['name'] for row in page['rows'])
                        cursor = page['next']
                        if cursor is None:
                            break
                    assert cursor is None and names == [row['name'] for row in registry]
                assert checks == 4 * ((len(registry) + 7) // 8), checks
                assert os.path.samestat(os.fstat(warm.fileno()), checkpoint.stat())

            # Both advances must already be durable at the next boundary.
            def advance():
                nonlocal floor
                assert state()['position'] == floor
                floor += 1
                return guard()

            before = checks
            proxy.guard_position = advance
            read()
            assert checks == before + 2 and state()['position'] == floor
            for phase in (1, 2):
                before = checks
                def rollback():
                    position = guard()
                    return position - 1 if checks == before + phase else position
                proxy.guard_position = rollback
                post(port, route, request(), 400, headers)
                assert checks == before + phase and state()['position'] == floor

            def revoke():
                proxy.arm_settings('authorize', 'AccessDenied', after=True)
                proxy.guard_position = guard
                return guard()

            proxy.guard_position = revoke
            before = checks
            post(port, route, request(), 403, headers)
            assert checks == before + 2
            assert [item['failed'] for item in proxy.disarm_settings()] == [True]

        # Model a visible replacement without completing directory sync.
        replacement = checkpoint.with_suffix('.replacement')
        replacement.write_bytes(checkpoint.read_bytes())
        replacement.replace(checkpoint)
        with owner() as child:
            cold_read()
            assert state()['position'] == floor

            def fail_save():
                checkpoint.rename(replacement)
                checkpoint.mkdir()
                proxy.guard_position = guard
                return guard()

            floor += 1
            proxy.guard_position = fail_save
            post(port, route, request(), 400, headers)
            checkpoint.rmdir()
            replacement.rename(checkpoint)
            fenced(child)

        # Fail a pending reload's ordinal write. Recovery must repair both
        # indexes before disclosing the next page.
        history = directory / 'configuration-history'
        history.mkdir()
        outcome = pending['outcome']
        ordinal = history / f"ordinal-{outcome['ordinal']}.json"
        ordinal.mkdir()
        checkpoint.write_text(json.dumps(dict(state(), pending=pending)))
        with owner() as child:
            post(port, route, request(), 400, headers)
            ordinal.rmdir()
            fenced(child)
        with owner():
            assert read()['generation'] == outcome['generation']
            assert state()['pending'] is None and state()['position'] == floor
            assert json.loads(ordinal.read_text()) == outcome
            operation = history / ('operation-' + bytes(outcome['operation']).hex() + '.json')
            assert json.loads(operation.read_text()) == pending
    print('Configuration reads: both guards, stable and advancing floors, denial, same-boot replacement, failed writes and history repair passed.', flush=True)


def run(fixture):
    original = json.loads(json.dumps(fixture.config))
    def write():
        temporary = fixture.path.with_suffix('.new')
        temporary.write_text(yaml_config(fixture.config))
        temporary.replace(fixture.path)
    explicit = False
    restarted = False
    connection_path = fixture.root / 'configuration-console.yaml'
    connection = fixture.console_config()
    record = fixture.record()
    binding = dict(realm=record['realm'], installation=record['installation'], object=dict(kind='domain', id=record['authorization_steps'][9]))
    connection_path.write_text(json.dumps(connection))
    def sql(statement, ok=True):
        result = subprocess.run([fixture.cli, 'console', '--format', 'json', '-c', statement] + (['--config', str(connection_path)] if explicit else []), cwd=fixture.root,
                                env={'PATH': '/unavailable'}, text=True, capture_output=True, timeout=30)
        assert (result.returncode == 0) == ok, (statement, result)
        output = []
        completion = None
        for value in results(map(json.loads, result.stdout.splitlines())):
            if 'schema' in value:
                output.extend(records(value))
            elif 'completion' in value and 'outcome' in value['completion']:
                assert completion is None, value
                completion = value['completion']
                assert completion['outcome'] in (('applied', 'unchanged') if ok else ('rejected',)), completion
        if statement == 'SELECT transit_reload_conf()':
            assert completion is not None and completion['kind'] == 'reload', (completion, result.stderr)
            assert completion['operation'] is not None and completion['counts'] is None, completion
            row = sql("SELECT * FROM transit_config_reloads() ORDER BY ordinal DESC LIMIT 1")[0]
            assert completion['pending_restart'] == (row['phase'] == 'pending_restart'), (completion, row)
            output.append(dict(outcome=row))
        return output
    def setting(name):
        return sql(f"SELECT name, value, configured_value, pending_restart, source_line FROM transit_settings() WHERE name = '{name}'")[0]
    # Exercise storage settings through the same retained configuration owner,
    # including unit normalization and the distinction between accepted changes
    # and the settings actually supplied to the running node.
    storage_expected = {
        'limits.bytes': ('8589934592', '4294967296'),
        'limits.control_bytes': ('67108864', '33554432'),
        'limits.candidate_bytes': ('8388608', '4194304'),
        'requests.request_bytes': ('134217728', '67108864'),
        'requests.data_bytes': ('268435456', '134217728'),
        'requests.control_bytes': ('67108864', '33554432'),
        'admission.data_bytes': ('536870912', '268435456'),
        'admission.control_bytes': ('134217728', '67108864'),
        'maintenance.collection_every_records': ('1024', '2048'),
        'maintenance.compact': ('true', 'false'),
        'maintenance.compaction_rows': ('32', '16'),
        'maintenance.resident_bytes': ('134217728', '67108864'),
        'maintenance.archive.enabled': ('true', 'false'),
        'maintenance.archive.work_frames': ('4', '2'),
        'maintenance.flush.enabled': ('true', 'false'),
        'maintenance.flush.rows': ('256', '128'),
        'maintenance.flush.work_rows': ('32', '16'),
        'maintenance.flush.bytes': ('262144', '131072'),
        'maintenance.flush.age_ms': ('5000', '6000'),
    }
    def storage_rows():
        return {row['name'].removeprefix('storage.'): row for row in
                sql("SELECT name, value, configured_value, pending_restart, source_line FROM transit_settings() WHERE owner = 'node'")
                if row['name'].startswith('storage.')}
    def storage_values(rows, active, configured):
        tier_names = {'object_storage', *('object_storage.' + name for name in (
            'endpoint', 'region', 'bucket', 'prefix', 'credentials_file', 'ca_file',
            'request_timeout_ms', 'staging_bytes', 'pending_objects', 'cache_bytes', 'allow_loopback_http'))}
        assert rows.keys() == storage_expected.keys() | tier_names, rows.keys()
        # A disabled tier exposes no active/configured child values, including
        # the credential reference; defaults are separate from active values.
        for name in tier_names:
            row = rows[name]
            assert row['value'] is None and row['configured_value'] is None and not row['pending_restart'], row
        for name, expected in storage_expected.items():
            row = rows[name]
            assert (row['value'], row['configured_value'], row['pending_restart']) == (
                expected[active], expected[configured], active != configured), row
    def node_storage():
        return json.loads((fixture.installation / 'node.json').read_text())['storage']
    try:
        assert sql('SHOW realm')[0]['value'] == str(original['realm'])
        assert sql('SHOW startup.require_existing')[0]['value'] == 'false'
        assert sql('SHOW DATABASES')[0]['database'] == 'transit'
        assert sql('SHOW SCHEMAS')[0]['schema'] == 'public'
        assert len(sql('SHOW ALL')) > 20
        storage_values(storage_rows(), 0, 0)
        original_storage = node_storage()
        from interfaces.installation.server_application_faults import ExistingKey, native, post
        from interfaces.http.serving import subject_proof, compact
        key = ExistingKey(fixture.root, fixture.installation / 'caller.seed')
        port = fixture.config['ports']['gateway']
        realm = record['realm']
        identity = post(port, '/v1/query', native(key, realm, 10, dict(authorization=dict(role=None, kind=dict(identity={})))) )['body']['authorization']['body']['identity']
        def signed(action, privilege, operation=None):
            request = dict(definition=record['definition'],binding=binding,operation=operation or list(os.urandom(16)),action=action)
            proof = subject_proof(key,10,binding['object']['id'],hashlib.sha256(b'transit.configuration.request.v1\0'+compact(request)).digest(),credential_epoch=identity['credential_epoch'],realm=realm)
            guard = dict(subject=dict(signed=proof),requirements=[dict(object=binding['object'],privileges=privilege,access='all')]+[None]*15,selectable=None)
            return dict(configuration=request,authority=native(key,realm,10,dict(authorization=dict(role=None,kind=dict(check=guard)))))
        observed = post(port,'/configuration/v1',signed(dict(settings=dict(name='version',cursor=None,origins=False)),1))
        generation = observed['result']['settings']['generation']
        request = signed(dict(reload=dict(expected_generation=generation)),4)
        accepted = post(port,'/configuration/v1',request)
        fixture.path.write_text('unknown: changed-after-acceptance\n')
        assert post(port,'/configuration/v1',request)['result']==accepted['result'], 'Exact retry re-read the file'
        write()
        changed = json.loads(json.dumps(request))
        changed['configuration']['action']['reload']['expected_generation'] += 1
        post(port,'/configuration/v1',changed,expected=403)
        conflict = signed(dict(reload=dict(expected_generation=generation+1)),4,request['configuration']['operation'])
        post(port,'/configuration/v1',conflict,expected=409)
        # Model a crash after checkpoint publication but before either history
        # index is complete, using this proof's private installation only.
        checkpoint = fixture.installation / 'configuration.json'
        state = json.loads(checkpoint.read_text())
        outcome = accepted['result']['reload']
        state['pending'] = dict(request=request['configuration'],principal=10,role=None,outcome=outcome)
        checkpoint_reads(fixture, signed, state['pending'])
        temporary = checkpoint.with_suffix('.recovery-test')
        temporary.write_text(json.dumps(state)); temporary.replace(checkpoint)
        history_dir = fixture.installation / 'configuration-history'
        (history_dir / ('operation-'+bytes(outcome['operation']).hex()+'.json')).unlink()
        (history_dir / ('ordinal-'+str(outcome['ordinal'])+'.json')).unlink()
        assert post(port,'/configuration/v1',request)['result']==accepted['result']
        assert json.loads(checkpoint.read_text())['pending'] is None
        operation_id = bytes(outcome['operation']).hex()
        assert sql(f"SELECT phase FROM transit_config_reloads() WHERE operation='{operation_id}'")[0]['phase']==outcome['phase']
        first_page = post(port,'/configuration/v1',signed(dict(settings=dict(name=None,cursor=None,origins=False)),1))
        assert len(first_page['result']['settings']['rows'])==8 and first_page['result']['settings']['next'] is not None
        assert all(row['source_name'] is None for row in first_page['result']['settings']['rows'])

        assert sql("SELECT name FROM transit_settings() WHERE owner = 'gateway' ORDER BY name LIMIT 1")[0]['name'] == 'gateway_allowed_hosts'
        fixture.config['gateway_allowed_hosts'] = ['configuration-proof.example:18080']
        fixture.config['query'] = dict(statement_timeout='5s', statement_timeout_ceiling='10s')
        write()
        competing = [signed(dict(reload=dict(expected_generation=generation)),4) for _ in range(2)]
        with ThreadPoolExecutor(2) as pool:
            outcomes = list(pool.map(lambda body: post(port,'/configuration/v1',body)['result']['reload'], competing))
        assert sorted(item['phase'] for item in outcomes)==['applied','rejected'],outcomes
        assert next(item for item in outcomes if item['phase']=='rejected')['error_code']=='ConfigurationGenerationConflict'
        post(port,'/configuration/v1',signed(dict(settings=dict(name=None,cursor=first_page['result']['settings']['next'],origins=False)),1),expected=409)
        assert setting('query.statement_timeout')['value'] == '5000'
        assert setting('query.statement_timeout')['source_line'] is not None
        with fixture.http.open(urllib.request.Request(fixture.url + '/health', headers={'Host': 'configuration-proof.example:18080'})) as response:
            assert response.status == 200
        settings = subprocess.run([fixture.cli, 'console', '--format', 'json'], input="SET query.statement_timeout = '2s';\nSHOW query.statement_timeout;\nRESET ALL;\nSHOW query.statement_timeout;\n", cwd=fixture.root, env={'PATH': '/unavailable'}, text=True, capture_output=True, timeout=30)
        assert settings.returncode == 0, settings
        assert [row['value'] for value in results(map(json.loads, settings.stdout.splitlines())) if 'schema' in value for row in records(value) if 'value' in row] == ['2000', '5000'], settings
        sql("SET query.statement_timeout = '11s'", ok=False)
        fixture.config['ports']['gateway'] = fixture.reserve_port()
        fixture.config['startup'] = {'require_existing': True}
        fixture.config['storage'] = dict(
            limits=dict(bytes='4GiB', control_bytes='32MiB', candidate_bytes='4MiB'),
            requests=dict(request_bytes='64MiB', data_bytes='128MiB', control_bytes='32MiB'),
            admission=dict(data_bytes='256MiB', control_bytes='64MiB'),
            maintenance=dict(collection_every_records=2048, compact=False,
                             compaction_rows=16, resident_bytes='64MiB',
                             archive=dict(enabled=False, work_frames=2),
                             flush=dict(enabled=False, rows=128, work_rows=16,
                                        bytes='128KiB', age_ms='6s')))
        write()
        pending = sql('SELECT transit_reload_conf()')[0]
        assert pending['outcome']['phase'] == 'pending_restart', pending
        row = setting('ports.gateway')
        assert row['value'] == str(original['ports']['gateway']) and row['configured_value'] == str(fixture.config['ports']['gateway']) and row['pending_restart'], row
        startup = setting('startup.require_existing')
        assert startup['value'] == 'false' and startup['configured_value'] == 'true' and startup['pending_restart'], startup
        storage_pending = storage_rows()
        storage_values(storage_pending, 0, 1)
        assert all(row['source_line'] is None for row in storage_pending.values())
        assert node_storage() == original_storage, 'Reload applied restart-only storage settings'
        # Discovery validates the local file before connecting. Use the saved
        # public connection while asking the running owner to reject that file.
        explicit = True
        fixture.config['storage']['maintenance']['archive']['work_frames'] = 9
        write()
        assert sql('SELECT transit_reload_conf()', ok=False)[0]['outcome']['phase'] == 'rejected'
        assert storage_rows() == storage_pending, 'Rejected storage settings replaced the accepted configuration'
        assert node_storage() == original_storage
        fixture.config['storage']['maintenance']['archive']['work_frames'] = 2
        fixture.path.write_text('private_unknown_setting: private-must-not-leak\n')
        rejected = sql('SELECT transit_reload_conf()', ok=False)[0]
        assert rejected['outcome']['phase'] == 'rejected', rejected
        assert 'private' not in json.dumps(rejected)
        assert sql('SHOW query.statement_timeout')[0]['value'] == '5000'
        explicit = False
        fixture.config['admission_ceiling'] = 129
        write()
        assert sql('SELECT transit_reload_conf()', ok=False)[0]['outcome']['error_code'] == 'InitializationSettingChanged'
        history = sql('SELECT phase FROM transit_config_reloads() ORDER BY ordinal DESC LIMIT 2')
        assert [row['phase'] for row in history if 'phase' in row] == ['rejected', 'rejected'], history
        sql('SELECT transit_reload_conf() FROM items', ok=False)
        sql('SELECT * FROM transit_config_check()', ok=False)
        fixture.config['admission_ceiling'] = original.get('admission_ceiling',65536)
        foreign = fixture.root/'foreign-executable'
        foreign.write_text('#!/bin/false\n'); foreign.chmod(0o700)
        fixture.config['executables']['query_host'] = str(foreign)
        write()
        assert sql('SELECT transit_reload_conf()',ok=False)[0]['outcome']['error_code']=='ConfigurationArtifactMismatch'
        fixture.config['executables']['query_host'] = original['executables']['query_host']
        write()
        fixture.stop()
        fixture.url = f"http://127.0.0.1:{fixture.config['ports']['gateway']}"
        restarted = True
        fixture.start(); fixture.ready()
        row = setting('ports.gateway')
        assert row['value']==str(fixture.config['ports']['gateway']) and not row['pending_restart'],row
        startup = setting('startup.require_existing')
        assert startup['value'] == 'true' and not startup['pending_restart'], startup
        storage_active = storage_rows()
        storage_values(storage_active, 1, 1)
        for name, row in storage_active.items():
            assert (row['source_line'] is not None) == (name in storage_expected), row
        installed_storage = node_storage()
        for name, (_, expected) in storage_expected.items():
            value = installed_storage
            for part in name.split('.'):
                value = value[part]
            assert json.dumps(value) == expected, (name, value, expected)
        assert fixture.record()['installation']==record['installation']
        assert sql('SELECT phase FROM transit_config_reloads() ORDER BY ordinal DESC LIMIT 1')[0]['phase']=='rejected'
        fixture.stop()
        retained = checkpoint.read_bytes()
        installation_before = (fixture.installation / 'installation.json').read_bytes()
        history_before = {path.name: path.read_bytes() for path in history_dir.iterdir()}
        checkpoint.unlink()
        try:
            fixture.refusal('cannot read the retained configuration checkpoint')
            assert not checkpoint.exists(), 'Restart recreated missing accepted settings'
            assert (fixture.installation / 'installation.json').read_bytes() == installation_before
            assert {path.name: path.read_bytes() for path in history_dir.iterdir()} == history_before
        finally:
            checkpoint.write_bytes(retained)
        incomplete_record = json.loads(installation_before)
        del incomplete_record['complete']
        (fixture.installation / 'installation.json').write_text(json.dumps(incomplete_record))
        try:
            fixture.refusal('cannot read the retained installation record')
            assert checkpoint.read_bytes() == retained
        finally:
            (fixture.installation / 'installation.json').write_bytes(installation_before)
        fixture.start(); fixture.ready()
        assert sql('SELECT phase FROM transit_config_reloads() ORDER BY ordinal DESC LIMIT 1')[0]['phase']=='rejected'
    finally:
        fixture.config = original
        explicit = False
        write()
        if restarted:
            fixture.stop()
            fixture.url = f"http://127.0.0.1:{fixture.config['ports']['gateway']}"
            fixture.start(); fixture.ready()
        sql('SELECT transit_reload_conf()')
    print('Configuration: SQL inspection, YAML coordinates, live Host policy, session limits, storage units/bounds and restart-only activation, invalid/immutable rejection, concurrent reloads, exact retries, history-index recovery and missing-checkpoint refusal passed.', flush=True)
