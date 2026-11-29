"""Installed Board over public catalog callers and shared SQL result readers."""
import ctypes
import base64
import hashlib
import json
import os
import select
from pathlib import Path
import shutil
import subprocess
import struct
import sys
import time
from http.client import IncompleteRead, RemoteDisconnected

from runner.paths import ROOT
from interfaces.installation import board_profiles
from interfaces.installation.server_board import Board
from harness.local_installation import freeze_executables
from interfaces.http.serving import compact
from interfaces.installation.server_application_faults import ExistingKey, native, post, exchange
from query.logical.fuze_types import descriptor


class CatalogConflict(Exception):
    """A conflict requires observing the saved operation, never a new selection."""


class CatalogCapacity(Exception):
    """Request capacity is unavailable for a step of the saved operation."""


UNCERTAIN_TRANSPORT = (ConnectionError, TimeoutError, IncompleteRead, RemoteDisconnected)


def direct_client(fixture, definition, connection, seed):
    """Signed fixture caller; never shared with Board or the browser."""
    # Every account names its seed table.seed. Keep the derived signing file
    # separate so opening another principal cannot replace an existing key.
    key_directory = fixture.root / f'direct-key-{connection["principal"]}'
    key_directory.mkdir(mode=0o700, exist_ok=True)
    key = ExistingKey(key_directory, seed)
    port = fixture.config['ports']['node']
    realm, principal = connection['scope']['realm'], connection['principal']
    host = getattr(fixture, 'node_host', '127.0.0.1')
    identity = post(port, '/v1/query', native(key, realm, principal,
        dict(authorization=dict(role=None, kind=dict(identity={})))), host=host)['body']['authorization']['body']['identity']

    def direct(action, expected=200):
        body = dict(definition=definition, connection=connection, nonce=[91]*16,
                    action=action, delegation=None, closure=None,
                    borrow=None, lease=None, transaction=None, execution=None)
        context = hashlib.sha256(b'transit.table.direct.request.v1\0' + compact(body)).digest()
        claim = dict(definition=definition, realm=realm, principal=principal,
                     credential_epoch=identity['credential_epoch'], role=None,
                     audience=connection['audience'], context=list(context))
        signature = key.sign(hashlib.sha256(b'transit.authorization.subject.v1\0' + compact(claim)).digest())
        status, data = exchange(port, '/table/v1', dict(body, proof=dict(claim=claim, signature=signature)), None, host=host)
        response = json.loads(data)
        if status == 409 and response == {'err': 'Conflict'} and (
                'historical_catalog' in action or 'declaration' in action.get('descriptor', {})):
            raise CatalogConflict()
        if status == 503 and response == {'err': 'ControlCapacity'} and (
                'declaration' in action.get('descriptor', {}) or any(
                    step in action.get('historical_catalog', {}) for step in ('acquire', 'inspect', 'advance', 'release'))):
            raise CatalogCapacity()
        assert status == expected, (status, data)
        return response['result'] if expected == 200 else response

    return direct, identity


def integer_schema(object_id, column_name):
    definition = b'transit.table.schema.v1.2026-11-01.spatial-reference'
    kind = descriptor('int64')
    name = column_name.encode()
    return (b'FTS1' + bytes([len(definition)]) + definition
            + struct.pack('<QQQH', object_id, 1, 2, 1)
            + struct.pack('<QB', 1, len(name)) + name
            + struct.pack('<H', len(kind)) + kind + struct.pack('<BIBH', 0, 0, 0, 0))


def document_pages(request, action):
    after = None
    entries = []
    for _ in range(8):
        page = request('catalog', {action: dict(namespace=1, after=after)})[action]
        assert len(page['entries']) == 8 and int(page['position']['next_lsn']) > 0
        entries.extend(entry for entry in page['entries'] if entry is not None)
        if page['next'] is None:
            return entries
        assert after is None or int(page['next']) > int(after)
        after = page['next']
    raise AssertionError('Document discovery did not reach the end of the fixture')


def document_create(definition, connection, owner, object_id, operation, name, *, profile, partitions, window):
    column = dict(id=1, name='id', type={'int64': {}}, nullable=False, default=None,
                  max_characters=None, encoding='plain', collation='none',
                  semantics=dict(rounding=None, metric=None, timezone=None, spatial=None))
    schema = dict(object=object_id, revision=1, next_column=2, columns=[column], primary_key=[],
                  integrity=dict(next_id=1, checks=[], foreign_keys=[]))
    config = dict(representation='tree', partitioning=dict(count=partitions, key_column=1, hash='sha256_64'), profile=profile,
                  shredding=dict(frequent_path_threshold=8, max_shredded_columns=4, default_collation='utf8_binary'),
                  retention=dict(max_age_ms=None, merge_window_revisions=window))
    limits = dict(change_bytes=65536, operations_per_change=32, path_depth=16, read_steps=4096,
                  read_bytes=262144, unresolved_conflicts=16)
    create = dict(owner=owner, schema=schema, configuration=config, limits=limits)
    named = dict(len=len(name), bytes=list(name.encode())+[0]*(63-len(name)))
    intent = dict(kind='document', namespace=1, name=named, action=dict(create=create))
    binding = dict(definition=definition, identity=dict(scope=connection['scope'],
                   principal=connection['principal'], operation=operation),
                   target=dict(scope=connection['scope'], branch=connection['branch'], object=object_id),
                   action='create', expected_definition=None, expected_data=None,
                   intent=list(hashlib.sha256(b'transit.catalog.document.intent.v1\0' + compact(intent)).digest()),
                   prerequisite=None)
    wire_create = dict(create, schema=dict(base64=base64.b64encode(integer_schema(object_id, 'id')).decode()))
    work = dict(binding=binding, kind='document', namespace=1, name=name, action=dict(create=wire_create))
    return work


def qualify_documents(fixture, definition, connection, seed, request):
    direct, identity = direct_client(fixture, definition, connection, seed)
    object_id = (1 << 64) - 104
    name = 'field_notes'
    operation = (1 << 64) - 390
    work = document_create(definition, connection, identity['login_role'], object_id, operation, name,
                           profile='versioned', partitions=2, window=None)
    binding = work['binding']
    original = direct(dict(document_tree_admit=work))['document_tree_admitted']
    assert original['phase'] == 'admitted' and original['binding'] == binding
    pending, = document_pages(request, 'document_operations')
    assert pending['identity']['operation'] == str(operation) and pending['object']['object'] == str(object_id)
    assert (pending['name'], pending['phase'], pending['initialized'], pending['partitions']) == (name, 'admitted', 0, 2)
    assert document_pages(request, 'document_collections') == []
    for _ in range(8):
        progress = direct(dict(document_tree_operation=dict(binding=binding, command='execute', steps=1)))
        observed = progress['document_tree_operation']['operation']
        assert observed['binding'] == binding
        if observed['phase'] == 'complete':
            break
    else:
        raise AssertionError('Document initialization did not complete')
    entry, = document_pages(request, 'document_collections')
    assert (entry['name'], entry['profile'], entry['partitions']) == (name, 'versioned', 2)
    assert entry['interpretation']['object']['object'] == str(object_id) and entry['interpretation']['revision'] == '1'
    assert entry['interpretation']['digest'] == bytes(observed['resulting']['stored']['declaration']['interpretation']['digest']).hex()
    assert document_pages(request, 'document_operations') == []

    target = dict(partition=dict(definition=definition, interpretation=observed['resulting']['stored']['declaration']['interpretation'], partition=0),
                  document=[0x31] * 16)
    selected = dict(interpretation=entry['interpretation'], partition=0, document=bytes(target['document']).hex())
    def inspect():
        response = request('catalog', dict(document_head=selected))
        subprocess.run(['node', str(ROOT / 'tests/interfaces/board/board_document_client.mjs')],
                       input=json.dumps(response), text=True, check=True, timeout=20)
        result = response['document_head']['observed']
        assert result['target'] == selected and int(result['policy_revision']) > 0
        return result['head']

    assert inspect() is None
    private_value = b'private fixture text'
    body = (b'DORDER01' + bytes.fromhex(definition) + bytes(target['document']) + struct.pack('<QQHII', 1, 0, 0, 1, 0)
            + struct.pack('<IBII', 0, 4, 0, len(private_value)) + private_value + b'\x00')
    change = dict(target=target, operation=dict(binding['identity'], operation=operation + 1),
                  lineage=dict(profile='versioned', merge_epoch=1, base_revision=0, parent_revision=None, replica=None, raw_span=None),
                  operations=1, payload=dict(bytes=len(body), sha256=list(hashlib.sha256(body).digest())))
    def apply(work, payload=None):
        return direct(dict(document_data=dict(apply=dict(work=work, payload=payload, cancel_rows=False))))['document_data']['receipt']
    receipt = apply(dict(mutation=change), dict(base64=base64.b64encode(body).decode()))['mutation']
    live = inspect()['live']
    assert live['cut']['accepted_revision'] == '1' and live['unresolved_conflicts'] == 0
    assert live['cut']['accepted']['next_lsn'] == str(receipt['accepted']['next_lsn'])
    assert private_value.decode() not in json.dumps(live)
    deletion = dict(operation=dict(binding['identity'], operation=operation + 2),
                    expected=direct(dict(document_data=dict(head=target)))['document_data']['head']['live']['cut'])
    removed = apply(dict(deletion=deletion))['deletion']
    tombstone = inspect()['deleted']
    assert tombstone['previous'] == live['cut'] and tombstone['deleted_revision'] == str(removed['deleted_revision'])
    return selected


def retained_metrics(fixture, definition, connection, seed, operation=900030, name='metrics', native_snapshot=None):
    """Provision through the signed owner, outside Board's read-only boundary."""
    direct, identity = direct_client(fixture, definition, connection, seed)
    principal = connection['principal']
    def call(action):
        return direct(dict(historical_catalog=action))['historical_catalog']

    owner = dict(scope=connection['scope'], principal=principal, operation=operation)
    encoded_name = name.encode()
    selected_names = [dict(len=len(encoded_name), bytes=list(encoded_name)+[0]*(63-len(encoded_name)))]
    if operation == 900030:
        # Real signed declarations populate two metadata pages. Board only
        # receives the public read projection, never this provisioning identity.
        content = direct(dict(descriptor=dict(stage_input=dict(namespace=1,
            bytes=dict(base64=base64.b64encode(bytes.fromhex('123d')).decode())))))['descriptor']['input']
        for index in range(5):
            object_id = 900100 + index
            name = f'decoder_{index}'.encode()
            named = dict(len=len(name), bytes=list(name)+[0]*(63-len(name)))
            schema = integer_schema(object_id, 'amount')
            intent = dict(kind='foreign', namespace=1, name=named, action=dict(create=dict(owner=identity['login_role'],
                payload=dict(schema=dict(base64=base64.b64encode(schema).decode()), sources=[],
                    body=dict(foreign=dict(record_bytes=2, fields=[dict(column=1, offset=0, bytes=2, encoding='comp_3')],
                        malformed='reject', input=dict(content=content, availability='retained', provenance='file:///never-refetched')))))))
            binding = dict(definition=definition, identity=dict(owner, operation=object_id),
                target=dict(scope=connection['scope'], branch=connection['branch'], object=object_id),
                action='create', expected_definition=None, expected_data=None,
                intent=list(hashlib.sha256(b'transit.catalog.interpretation.intent.v1\0'+compact(intent)).digest()), prerequisite=None)
            saved = dict(binding=binding, intent=intent)
            (fixture.root / f'definition-intent-{object_id}.json').write_text(json.dumps(saved))
            conflicts, injected, capacity = 0, 0, 0
            for attempt in range(32):
                # Exercise bounded registration progress under the installed
                # request deadline, retaining the same saved declaration.
                try:
                    result = direct(dict(descriptor=dict(declaration=dict(request=saved, command='accept', steps=1))))['descriptor']['observation']
                    if index == 0 and not injected:
                        # Hide one completed step: recovery must use the saved
                        # declaration even if publication already succeeded.
                        injected = 1
                        raise CatalogConflict()
                except UNCERTAIN_TRANSPORT:
                    # Acceptance may already be durable. The next bounded
                    # attempt addresses this exact binding and intent.
                    continue
                except CatalogConflict:
                    # Resume this saved declaration after a publication CAS
                    # conflict, within the original 32-step progress bound.
                    conflicts += 1
                    continue
                except CatalogCapacity:
                    # Resume only this saved declaration after admission is
                    # available, within the same bounded progress schedule.
                    capacity += 1
                    if attempt < 31:
                        time.sleep(.15)
                    continue
                if 'operation' in result:
                    assert result['operation']['binding'] == binding, 'Declaration recovery changed the saved binding'
                    assert result['operation']['phase'] == 'applied', result
                    if conflicts or capacity:
                        print(json.dumps(dict(profile='board_definition_original_recovery', operation=object_id,
                            conflict_observations=conflicts-injected, injected_conflicts=injected,
                            capacity_observations=capacity)), flush=True)
                    break
                assert result == {'registration_pending': {}}, result
            else:
                raise AssertionError('Metadata declaration did not settle')
            selected_names.append(named)
    # Declarations advance the namespace revision. Select only after provisioning
    # finishes so the directory retains one exact namespace interpretation.
    selection = dict(owner=owner, branch=connection['branch'], directory=None)
    for named in selected_names:
        selection = call(dict(select=dict(selection=selection, namespace=1, name=named)))['selection']
    token = dict(definition=definition, connection=connection, account=[91]*32, token=list(operation.to_bytes(16, 'little')))
    intent = dict(connection=connection, namespace=1, operation=owner['operation'],
                  selection=selection['directory'], common=None)
    # Save the exact acquisition before dispatch; every subsequent call addresses
    # this identity. The test never reacquires a moving head after uncertainty.
    (fixture.root / f'history-intent-{operation}.json').write_text(json.dumps(dict(key=token, intent=intent)))
    acquisition = dict(acquire=dict(key=token, intent=intent,
        budget=dict(limits=dict(operations=1000000, bytes=4294967296, pending=1024), bytes=4608)))

    def settle(initial, terminal, pending):
        action, status, uncertain, conflicts, injected = initial, None, 0, 0, 0
        capacity = 0
        progress = []
        progress_file = fixture.root / f'history-progress-{operation}-{terminal}.json'
        for attempt in range(32):
            step = dict(attempt=attempt + 1, action=next(iter(action)))
            progress.append(step)
            started = time.monotonic()
            try:
                status = call(action)['status']
                step['state'] = None if status is None else status['state']
                if operation == 900030 and terminal == 'published' and 'advance' in action and not injected:
                    # Deterministic lost-progress schedule: hide one successful
                    # step and require an inspection of its original identity.
                    # This is injected evidence, not an observed storage refusal.
                    injected = 1
                    step['injected_conflict'] = True
                    raise CatalogConflict()
            except UNCERTAIN_TRANSPORT as error:
                # Inspect the saved operation after an incomplete reply. Never
                # select a new frontier or assign a replacement acquisition.
                step['error'] = type(error).__name__
                uncertain += 1
                action = dict(inspect=token)
                if attempt < 31:
                    time.sleep(.15)
                continue
            except CatalogConflict:
                # A physical storage epoch can change between bounded steps.
                # Inspect the original accepted identity after a conflict. The
                # same 32-step bound still applies; a persistent conflict fails.
                step['error'] = 'CatalogConflict'
                conflicts += 1
                action = dict(inspect=token)
                continue
            except CatalogCapacity:
                # Another request can hold a lane or its memory. Let it
                # finish, then inspect this exact identity before progressing.
                # Capacity consumes the existing bound; no new selection or
                # acquisition budget is permitted, even before acceptance.
                step['error'] = 'CatalogCapacity'
                capacity += 1
                action = dict(inspect=token)
                if attempt < 31:
                    time.sleep(.15)
                continue
            except AssertionError:
                if status is not None:
                    state = status['state']
                    print(json.dumps(dict(profile='board_history_acquisition_failed', operation=operation,
                        phase=state['phase'], inflight=state['inflight'], after=state['after'],
                        descriptor_after=state['descriptor_after'])), flush=True)
                raise
            finally:
                step['seconds'] = time.monotonic() - started
                progress_file.write_text(json.dumps(progress, indent=2) + '\n')
            if status is None:
                action = initial
                continue
            # A conflicting token may belong to a different intent. Its result
            # cannot satisfy this fixture even if it has already published.
            binding = status['receipt']['binding']
            assert binding['key'] == token, 'Historical recovery changed the saved token'
            assert binding['intent'] == dict(history=intent), 'Historical recovery changed the saved intent'
            assert binding['budget'] == acquisition['acquire']['budget'], 'Historical recovery changed the saved budget'
            phase = status['state']['phase']
            if phase == terminal:
                if uncertain or conflicts or capacity:
                    print(json.dumps(dict(profile='board_history_original_recovery', operation=operation,
                        phase=phase, uncertain_replies=uncertain,
                        conflict_observations=conflicts-injected, injected_conflicts=injected,
                        capacity_observations=capacity)), flush=True)
                return status
            assert phase in pending, status
            action = initial if terminal == 'released' and phase == 'published' else dict(advance=token)
        raise AssertionError(f'Retained source did not reach {terminal} within its bounded schedule; progress: {progress_file}')

    status = settle(acquisition, 'published', ('acquiring', 'verifying'))
    snapshot = status['state']['snapshot']
    if native_snapshot is not None:
        native_snapshot.update(snapshot)
    content, sources = snapshot['catalog_root'], snapshot['sources_root']
    position = snapshot['consistency']['single_partition']
    scope = owner['scope']
    selector = (b'THSNAP01' + bytes.fromhex(definition)
        + struct.pack('<6Q', scope['realm'], scope['resource'], scope['catalog'], principal, owner['operation'], connection['branch'])
        + struct.pack('<Q', content['bytes']) + bytes(content['sha256'])
        + struct.pack('<Q', sources['bytes']) + bytes(sources['sha256'])
        + struct.pack('<QBQQ', 1, 1, position['partition'], position['next_lsn']) + bytes(104)).hex()

    def release():
        settle(dict(release=token), 'released', ('published', 'releasing'))
    return selector, release


def run(cli, node, host, board, gateway=None, browser=False, *, embedded=False, profiles=True):
    assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
    fixture = Board(cli, node, host, board)
    if embedded:
        # The copied release executable owns every runtime role and frontend
        # asset. No sibling executable, source asset or developer PATH is used.
        fixture.config['executables'] = {}
    else:
        fixture.config['executables']['sql_gateway'] = str(Path(gateway).resolve())
        freeze_executables(fixture)
    # Loopback-only trust is a disposable test profile. Browser clients still
    # receive no upstream credentials; native subjects have explicit SELECT only.
    fixture.config['sql'].update(native=dict(local=True, http=dict(port=fixture.reserve_port(), tls=False)),
        accounts=[dict(name=name, role=name, authentication='trust') for name in ('board_catalog', 'board_sql')])
    config_file = fixture.root / 'workbench.json'
    config_file.write_text('{}')
    fixture.config['board']['workbench_file'] = str(config_file)
    fixture.path.write_text(json.dumps(fixture.config))
    success = False
    print(f'Installed Board workbench proof: {fixture.root}', flush=True)
    try:
        fixture.start()
        fixture.ready()
        unconfigured = json.loads(fixture.request('/api/v1/deployment'))
        assert not unconfigured['features']['catalog'] and not unconfigured['features']['sql']
        # The managed local account can write; Board must still enforce its
        # read-only admission. Explicit profiles below must never inherit it.
        sql = fixture.console_config()
        sql['request_timeout_ms'] = 2000
        account_dir = fixture.installation / 'sql/accounts' / sql['account']
        account = json.loads((account_dir / 'account.json').read_text())
        node_config = json.loads((fixture.installation / 'node.json').read_text())
        catalog = node_config['table']['catalog']
        connection = dict(scope=dict(catalog['scope'], catalog=str(catalog['scope']['catalog'])),
                          branch=str(catalog['branch']), audience=catalog['audience'],
                          principal=account['principals']['table'], role=None)
        fixture.console('CREATE TABLE metrics (id BIGINT PRIMARY KEY, label UTF8);\n')
        for start in range(0, 145, 16):
            values = ','.join(f"({i},'row {i}')" for i in range(start, min(145, start + 16)))
            fixture.console(f'INSERT INTO metrics VALUES {values};\n')
        fixture.console('CREATE TABLE empty_metrics (id BIGINT);\n')
        for index in range(8):
            fixture.console(f'CREATE TABLE zz_catalog_{index} (id BIGINT);\n')
        limited_connections = board_profiles.configure(fixture)
        if profiles:
            board_profiles.qualify(fixture, config_file, limited_connections, browser)
        else:
            print('Focused workbench schedule: independent connection-profile matrix not executed.', flush=True)
        fixture.stop()
        del fixture.config['board']['workbench_file']
        # Automatic local access needs no external SQL listener or account.
        fixture.config['sql']['native']['http'] = None
        fixture.config['sql']['accounts'] = []
        fixture.path.write_text(json.dumps(fixture.config))
        config_file.unlink()
        # Disabling local SQL must not create a replacement data identity.
        fixture.config['sql']['native']['local'] = False
        fixture.path.write_text(json.dumps(fixture.config))
        fixture.start()
        fixture.ready()
        disabled = json.loads(fixture.request('/api/v1/deployment'))
        assert not disabled['features']['catalog'] and not disabled['features']['sql']
        assert fixture.atlas()['identity']['permissions'] == 16
        assert json.loads((fixture.installation / 'board.json').read_text())['workbench'] is None
        fixture.stop()
        fixture.config['sql']['native']['local'] = True
        fixture.path.write_text(json.dumps(fixture.config))
        fixture.start()
        fixture.ready()
        bootstrap = json.loads((fixture.installation / 'board.json').read_text())
        assert bootstrap['workbench_file'] is None
        assert bootstrap['workbench']['catalog']['connection'] == connection
        assert bootstrap['workbench']['sql']['authentication'] == 'peer'
        assert bootstrap['workbench']['sql']['endpoint'] == sql['endpoint']
        assert bootstrap['workbench']['catalog']['connection']['principal'] != bootstrap['principal']
        configured = json.loads(fixture.request('/api/v1/deployment'))
        assert configured['features']['catalog'] and configured['features']['sql']
        definition = fixture.record()['definition']
        def request(route, action, expected=200):
            return json.loads(fixture.request('/api/v1/' + route,
                {'Origin': fixture.board_url, 'Content-Type': 'application/json'},
                method='POST', body=json.dumps(dict(definition=definition, action=action)).encode(), expected=expected))
        def run_sql(number, statement, expected=200, binding=None):
            return request('sql-read', dict(run=dict(id=f'{number:032x}', sql=statement, expected_definition=binding)), expected)
        def close(number):
            assert request('sql-read', dict(close=f'{number:032x}')) == {'closed': {}}
        tables = request('catalog', dict(tables=dict(namespace=1, cursor=None)))['catalog']['tables']
        entries = [item for item in tables['entries'] if item]
        assert len(entries) == 8 and tables['next'] is not None
        cursor = tables['next']
        pages = 1
        while cursor is not None:
            assert pages < 4, 'Catalog continuation did not terminate'
            rest = request('catalog', dict(tables=dict(namespace=1, cursor=cursor)))['catalog']['tables']
            assert rest['next'] != cursor
            entries.extend(item for item in rest['entries'] if item)
            cursor = rest['next']
            pages += 1
        assert len(entries) == 11, [item['name'] for item in entries]
        assert {item['name'] for item in entries} == {'items', 'metrics', 'empty_metrics', *[f'zz_catalog_{i}' for i in range(8)]}
        entry = next(item for item in entries if item['name'] == 'metrics')
        table = request('catalog', dict(table=dict(namespace=1, name='metrics', expected=entry['interpretation'])))['table']
        assert table['metadata']['row_count'] == '145'
        storage = request('catalog', dict(storage=table['metadata']['binding']))['storage']
        assert storage['observed']['live_rows'] == '145'
        assert storage['binding'] == table['metadata']['binding']
        stale_binding = json.loads(json.dumps(table['metadata']['binding']))
        stale_binding['name'] = 'absent_table'
        request('catalog', dict(storage=stale_binding), 409)
        foreign_binding = json.loads(json.dumps(table['metadata']['binding']))
        foreign_binding['connection']['principal'] += 1
        request('catalog', dict(storage=foreign_binding), 409)
        invalid_binding = json.loads(json.dumps(table['metadata']['binding']))
        invalid_binding['connection']['branch'] = '999'
        request('catalog', dict(storage=invalid_binding), 400)
        native_connection = dict(scope=catalog['scope'], branch=catalog['branch'], audience=catalog['audience'],
                                 principal=account['principals']['table'], role=None)
        inspected_document = qualify_documents(fixture, definition, native_connection, account_dir / 'table.seed', request)
        selector, _ = retained_metrics(fixture, definition, native_connection, account_dir / 'table.seed')
        def history(action, expected=200):
            return request('catalog', dict(history=action), expected)
        namespace = history(dict(namespace=dict(selector=selector, name='public')))['history']['namespace']
        assert namespace['id'] == 1
        metadata_page = request('catalog', dict(definitions=dict(list=dict(namespace=1, selector=selector, cursor=None))))['definitions']['page']
        assert len([item for item in metadata_page['entries'] if item]) == 4 and metadata_page['next'] is not None
        metadata_tail = request('catalog', dict(definitions=dict(list=dict(namespace=1, selector=selector, cursor=metadata_page['next']))))['definitions']['page']
        assert len([item for item in metadata_tail['entries'] if item]) == 1 and metadata_tail['next'] is None
        decoder = request('catalog', dict(definitions=dict(historical=dict(selector=selector, namespace=1, name='decoder_0'))))['definitions']['historical']
        assert decoder['definition']['body']['foreign']['fields'][0]['encoding'] == 'comp_3'
        assert decoder['definition']['schema']['columns'][0]['id'] == '1'
        retained = history(dict(list=dict(selector=selector, namespace=1, after=None)))['history']['listing']
        assert retained['snapshot']['selector'] == selector and retained['next'] is None
        assert [item['name'] for item in retained['entries']] == ['metrics']
        historical_object = retained['entries'][0]['declaration']['interpretation']['object']['object']
        source = history(dict(source=dict(selector=selector, object=historical_object)))['history']['source']
        assert source['rows'] == '145'
        definitions = history(dict(definitions=dict(selector=selector, object=historical_object, after=None)))['history']['coverage']
        assert definitions['total_rows'] == '145' and definitions['definitions']['rows'] == '145'
        coverage_request = dict(selector=selector, object=historical_object, after=None)
        locations = history(dict(locations=coverage_request))['history']['coverage']
        assert len(locations['locations']) == 8 and locations['next'] is not None
        next_locations = history(dict(locations=dict(coverage_request, after=locations['next'])))['history']['coverage']
        assert len(next_locations['locations']) == 8 and next_locations['next'] != locations['next']
        assert {json.dumps(item['identity'], sort_keys=True) for item in locations['locations']}.isdisjoint(
            json.dumps(item['identity'], sort_keys=True) for item in next_locations['locations'])
        # The Board request contract cannot carry retention controls or row scans.
        for forbidden in ('select', 'acquire', 'advance', 'abandon', 'release', 'scan'):
            history({forbidden: {}}, 400)
        first = run_sql(1, table['preview_sql'], binding=table['expected_definition'])['result']['view']
        assert len(first['rows']) == 100 and first['start'] == '0' and first['delivered'] == '100'
        assert first['complete_rows'] is None and first['stopped'] == 'row_limit'
        prefix = [int(row[0]['value']['atom']['signed']) for row in first['rows']]
        assert len(set(prefix)) == 100
        assert request('sql-read', dict(observe=f'{1:032x}'))['result']['view'] == first
        advanced = request('sql-read', dict(next=dict(id=f'{1:032x}', after='100')))['result']['view']
        assert len(advanced['rows']) == 45 and advanced['complete_rows'] == '145' and advanced['stopped'] == 'complete'
        assert advanced['result'] == first['result'] and advanced['observation'] == first['observation']
        suffix = [int(row[0]['value']['atom']['signed']) for row in advanced['rows']]
        assert sorted(prefix + suffix) == list(range(145))
        assert request('sql-read', dict(next=dict(id=f'{1:032x}', after='100')))['result']['view'] == advanced
        run_sql(1, table['preview_sql'], 409, '{}')
        close(1)
        empty = run_sql(2, 'SELECT * FROM empty_metrics')['result']['view']
        assert empty['rows'] == [] and empty['complete_rows'] == '0' and empty['stopped'] == 'complete'
        assert request('sql-read', dict(observe=f'{2:032x}'))['result']['view'] == empty
        close(2)
        for index, statement in enumerate(('SHOW TABLES', 'DESCRIBE metrics', 'EXPLAIN SELECT * FROM metrics'), 3):
            result = run_sql(index, statement)['result']['view']
            assert result['rows'] and result['observation_kind'] == 'metadata'
            close(index)
        for index, statement in enumerate(('INSERT INTO metrics VALUES (999, NULL)', 'DROP TABLE metrics', 'SET sql.idle_ms = 1', 'SELECT transit_reload_conf()'), 6):
            response = run_sql(index, statement, 400)
            assert response['err'] in ('ReadOnlyStatementRequired', 'UnsupportedQuery'), response
            if statement == 'SET sql.idle_ms = 1':
                # Native rejection evidence must survive the failed reader's
                # cleanup instead of collapsing to a generic unsupported query.
                assert response['diagnostic']['cause'] == 'SettingNotSessionMutable', response
            count = fixture.console('SELECT COUNT(*) FROM metrics;\n')[0]
            assert count['rows'][0][0]['value']['atom']['unsigned'] == '145', count
        assert run_sql(15, table['preview_sql'], 409, '{}')['err'] == 'QueryConflict'
        # Four readers are bounded independently of total dataset cardinality.
        for index in range(10, 14):
            run_sql(index, 'SELECT * FROM empty_metrics')
        assert run_sql(14, 'SHOW TABLES', 429)['err'] == 'ReadWorkspaceCapacity'
        for index in range(10, 14):
            close(index)
        request('sql-read', dict(observe=f'{1:032x}'), 410)
        # Session relations consume the complete shared reader, including rows
        # outside Board's first display window. Expected values are independent.
        workbook = f'{500:032x}'
        cells = [dict(id=f'{index:032x}', name=name, sql=statement) for index, name, statement in (
            (501, 'source', 'SELECT id, label FROM metrics'),
            (502, 'filtered', 'SELECT id FROM "workbook.source" WHERE id >= 100'),
            (503, 'counted', 'SELECT COUNT(*) AS n FROM "workbook.filtered"'),
            (504, 'independent', 'SELECT COUNT(*) AS n FROM metrics'))]
        validation = request('workbook', dict(validate=dict(cells=cells)))['validation']
        assert validation['issue'] is None
        assert validation['bindings'][2]['input'] == cells[1]['id']
        assert request('workbook', dict(open=workbook))['status']['remaining'] == 32
        evaluation = dict(id=workbook, sequence=1, cells=cells,
                          targets=[cells[2]['id'], cells[3]['id']], affected=False, force=False)
        first_graph = request('workbook', dict(evaluate=evaluation))['status']
        assert first_graph['failure'] is None, first_graph
        assert first_graph['remaining'] == 28 and len(first_graph['results']) == 4
        original = {value['cell']: value for value in first_graph['results']}
        assert request('workbook', dict(evaluate=evaluation))['status'] == first_graph
        assert request('workbook', dict(status=dict(id=workbook, sequence=1)))['status'] == first_graph
        def graph_view(binding, offset=0):
            return request('workbook', dict(observe=dict(id=workbook, cell=binding['cell'], result=binding['result'], offset=offset)))['result']['view']
        source_window = graph_view(original[cells[0]['id']])
        assert len(source_window['rows']) == 100 and source_window['complete_rows'] == '145'
        assert len(graph_view(original[cells[0]['id']], 100)['rows']) == 45
        assert graph_view(original[cells[2]['id']])['rows'][0][0]['value']['atom']['unsigned'] == '45'
        assert graph_view(original[cells[3]['id']])['rows'][0][0]['value']['atom']['unsigned'] == '145'
        cells[1]['sql'] = 'SELECT id FROM "workbook.source" WHERE id >= 120'
        changed = request('workbook', dict(evaluate=dict(id=workbook, sequence=2, cells=list(reversed(cells)), targets=[cells[1]['id']], affected=True, force=False)))['status']
        assert changed['failure'] is None and changed['remaining'] == 26, changed
        current = {value['cell']: value for value in changed['results']}
        assert current[cells[0]['id']]['result'] == original[cells[0]['id']]['result']
        assert current[cells[3]['id']]['result'] == original[cells[3]['id']]['result']
        assert graph_view(current[cells[2]['id']])['rows'][0][0]['value']['atom']['unsigned'] == '25'
        cells[1]['sql'] = 'SELECT id FROM "workbook.source" WHERE id >= 1000'
        empty_graph = request('workbook', dict(evaluate=dict(id=workbook, sequence=3, cells=cells, targets=[cells[1]['id']], affected=True, force=False)))['status']
        assert empty_graph['failure'] is None and empty_graph['remaining'] == 24
        empty_bindings = {value['cell']: value for value in empty_graph['results']}
        assert graph_view(empty_bindings[cells[1]['id']])['rows'] == []
        assert graph_view(empty_bindings[cells[2]['id']])['rows'][0][0]['value']['atom']['unsigned'] == '0'
        cells[0]['sql'] = 'SELECT * FROM "workbook.filtered"'
        cycle = request('workbook', dict(validate=dict(cells=cells)))['validation']['issue']
        assert cycle['code'] == 'WorkbookCycle' and cycle['path'][0] == cycle['path'][-1]
        request('workbook', dict(evaluate=dict(id=workbook, sequence=4, cells=cells, targets=[cells[0]['id']], affected=True, force=False)), 400)
        assert request('workbook', dict(status=dict(id=workbook, sequence=3)))['status']['remaining'] == 24
        cells[0]['name'] = 'renamed'
        assert request('workbook', dict(validate=dict(cells=cells)))['validation']['issue']['code'] == 'MissingCellInput'
        cells[0].update(name='source', sql='SELECT id, label FROM metrics')
        # A forced local aggregate consumes one evaluation; cached ancestors do not.
        # Exhaust the public budget without rerunning any source query.
        for sequence in range(4, 28):
            exhausted = request('workbook', dict(evaluate=dict(id=workbook, sequence=sequence, cells=cells, targets=[cells[2]['id']], affected=False, force=True)))['status']
            assert exhausted['failure'] is None and exhausted['remaining'] == 27 - sequence, exhausted
        refused = dict(id=workbook, sequence=28, cells=cells, targets=[cells[2]['id']], affected=False, force=True)
        limited = request('workbook', dict(evaluate=refused))['status']
        assert limited['remaining'] == 0
        assert limited['failure'] == dict(cell=cells[2]['id'], code='WorkbookBudgetExhausted')
        assert limited['results'] == exhausted['results']
        assert request('workbook', dict(evaluate=refused))['status'] == limited
        assert request('workbook', dict(status=dict(id=workbook, sequence=28)))['status'] == limited
        request('workbook', dict(close=workbook))
        request('workbook', dict(status=dict(id=workbook, sequence=28)), 410)
        if browser:
            screenshots = ROOT / '.cache/board-workbench'
            screenshots.mkdir(parents=True, exist_ok=True)
            env = dict(os.environ, BOARD_TEST_URL=fixture.board_url,
                BOARD_SCREENSHOT=str(screenshots / 'workbench.png'), BOARD_HISTORY_SELECTOR=selector)
            subprocess.run(['vp', 'exec', '--filter', '@transit/board-web', 'playwright', 'test',
                'workbench.spec.ts'], cwd=ROOT, env=env, check=True)
        # A second retained source deliberately combines a sealed generation
        # and a WAL tail. Setup uses the signed public owner, never Board.
        fixture.stop()
        fixture.config['storage'] = dict(maintenance=dict(flush=dict(enabled=False)))
        fixture.path.write_text(json.dumps(fixture.config))
        fixture.start()
        fixture.ready()
        fixture.console('CREATE TABLE placement_probe (id BIGINT PRIMARY KEY, label UTF8);\n')
        fixture.console("INSERT INTO placement_probe VALUES " + ','.join(f"({i},'before')" for i in range(10)) + ';\n')
        direct, _ = direct_client(fixture, definition, native_connection, account_dir / 'table.seed')
        metadata = direct(dict(lookup=dict(namespace=1, name='placement_probe')))['lookup']
        target = dict(object=metadata['interpretation']['interpretation']['object'], through=metadata['position'])
        (fixture.root / 'placement-flush-target.json').write_text(json.dumps(target))
        uncertain_flush, injected_flush = 0, False
        for attempt in range(32):
            # Repeating this exact physical target is the owning flush contract.
            try:
                flushed = direct(dict(flush=target))['flush']
                if not injected_flush:
                    injected_flush = True
                    raise RemoteDisconnected('Injected lost flush reply')
            except UNCERTAIN_TRANSPORT:
                uncertain_flush += 1
                if attempt < 31:
                    time.sleep(.15)
                continue
            if flushed['complete']:
                break
        else:
            raise AssertionError('Placement flush did not complete its bounded target')
        print(json.dumps(dict(profile='board_flush_original_recovery',
            uncertain_replies=uncertain_flush - 1, injected_replies=1)), flush=True)
        fixture.console('ALTER TABLE placement_probe ADD COLUMN score BIGINT DEFAULT 7;\n')
        fixture.console("INSERT INTO placement_probe (id,label) VALUES " + ','.join(f"({i},'after')" for i in range(10,20)) + ';\n')
        native_snapshot = {}
        placement_selector, release_placement = retained_metrics(fixture, definition, native_connection,
            account_dir / 'table.seed', operation=900032, name='placement_probe', native_snapshot=native_snapshot)
        placement_object = str(target['object']['object'])
        placement_input = dict(selector=placement_selector, object=placement_object, after=None)
        # The retained selector confers no rights. Board uses a separately
        # enrolled SELECT-only subject; the second native reader can see
        # metadata through UPDATE but cannot read rows or their placement.
        # There is no separate metadata-only Table grant in the current model.
        for name in ('placement_probe', 'empty_metrics'):
            board_profiles.policy(fixture, f'GRANT SELECT ON TABLE public.{name} TO board_catalog;', f'{name}-reader-select')
            board_profiles.policy(fixture, f'GRANT UPDATE ON TABLE public.{name} TO board_sql;', f'{name}-metadata-update')
        metadata_dir = fixture.installation / 'sql/accounts/board_sql'
        metadata_account = json.loads((metadata_dir / 'account.json').read_text())
        metadata_connection = dict(native_connection, principal=metadata_account['principals']['table'])
        assert len({native_connection['principal'], metadata_connection['principal'],
                    limited_connections['catalog']['connection']['principal']}) == 3
        metadata_reader, _ = direct_client(fixture, definition, metadata_connection, metadata_dir / 'table.seed')
        native_input = dict(snapshot=native_snapshot, object=int(placement_object), after=None)
        native_definitions = metadata_reader(dict(historical_catalog=dict(definitions=native_input)))['historical_catalog']['definitions']['evidence']
        assert native_definitions['next'] is not None
        assert metadata_reader(dict(historical_catalog=dict(locations=native_input)), 403)['err'] == 'AccessDenied'
        fixture.stop()
        config_file.write_text(json.dumps(dict(catalog=limited_connections['catalog'])))
        fixture.config['board']['workbench_file'] = str(config_file)
        fixture.path.write_text(json.dumps(fixture.config))
        fixture.start()
        fixture.ready()
        features = json.loads(fixture.request('/api/v1/deployment'))['features']
        assert features['catalog'] and not features['sql']
        def placement_coverage(kind, after=None):
            return history({kind: dict(placement_input, after=after)})['history']['coverage']
        first_definition = placement_coverage('definitions')
        assert first_definition['next'] is not None
        second_definition = placement_coverage('definitions', first_definition['next'])
        assert second_definition['next'] is None
        definitions_by_revision = {v['definitions']['schema_revision']: v['definitions'] for v in (first_definition, second_definition)}
        assert len(definitions_by_revision) == 2
        assert any('initial' in column['source'] for generation in definitions_by_revision.values() for column in generation['columns'])
        locations, next_page = [], None
        for _ in range(4):
            coverage = placement_coverage('locations', next_page)
            if next_page is None:
                first_locations_next = coverage['next']
            assert len(coverage['locations']) <= 8
            locations.extend(coverage['locations'])
            next_page = coverage['next']
            if next_page is None:
                break
        assert next_page is None and len(locations) == 20
        assert {next(iter(row['location'])) for row in locations} == {'wal', 'segment'}
        assert len({json.dumps(row['identity'], sort_keys=True) for row in locations}) == 20
        # An independent signed public caller checks the Board projection's
        # stable identities, exact placement and sizes without using its adapter.
        native_after, at = None, 0
        for _ in range(4):
            raw = direct(dict(historical_catalog=dict(locations=dict(
                snapshot=native_snapshot, object=int(placement_object), after=native_after))))['historical_catalog']['locations']['evidence']
            for row in raw['entries'][:raw['count']]:
                expected = locations[at]
                assert expected['identity'] == dict(origin=str(row['identity']['origin']),
                    operation=str(row['identity']['operation']), ordinal=row['identity']['ordinal'])
                assert expected['schema_revision'] == str(row['schema_revision'])
                if 'wal' in row['location']:
                    wal = row['location']['wal']
                    assert expected['location']['wal'] == dict(lsn=str(wal['lsn']), offset=wal['offset'],
                        bytes=wal['bytes'], row_digest=bytes(wal['row_digest']).hex())
                else:
                    segment = row['location']['segment']
                    assert expected['location']['segment'] == dict(id=str(segment['id']), row=segment['row'],
                        content=dict(bytes=str(segment['content']['bytes']), sha256=bytes(segment['content']['sha256']).hex()))
                at += 1
            native_after = raw['next']
            if native_after is None:
                break
        assert at == 20 and native_after is None
        empty_snapshot = {}
        empty_selector, release_empty = retained_metrics(fixture, definition, native_connection,
            account_dir / 'table.seed', operation=900033, name='empty_metrics', native_snapshot=empty_snapshot)
        empty_entries = history(dict(list=dict(selector=empty_selector, namespace=1, after=None)))['history']['listing']['entries']
        empty_input = dict(selector=empty_selector,
            object=empty_entries[0]['declaration']['interpretation']['object']['object'], after=None)
        for kind in ('definitions', 'locations'):
            empty_page = history({kind: empty_input})['history']['coverage']
            assert empty_page['total_rows'] == '0' and empty_page['definitions'] is None
            assert empty_page['locations'] == [] and empty_page['next'] is None
        native_empty = dict(snapshot=empty_snapshot, object=int(empty_input['object']), after=None)
        empty_metadata = metadata_reader(dict(historical_catalog=dict(definitions=native_empty)))['historical_catalog']['definitions']['evidence']
        assert empty_metadata['total_rows'] == 0 and empty_metadata['next'] is None
        assert metadata_reader(dict(historical_catalog=dict(locations=native_empty)), 403)['err'] == 'AccessDenied'
        # Recheck authorization for repeated, continued and empty disclosures.
        # Restore only the same SELECT grant, then read the original selectors.
        for name in ('placement_probe', 'empty_metrics'):
            board_profiles.policy(fixture, f'REVOKE UPDATE ON TABLE public.{name} FROM board_sql;', f'{name}-metadata-revoke')
            board_profiles.policy(fixture, f'REVOKE SELECT ON TABLE public.{name} FROM board_catalog;', f'{name}-reader-revoke')
        for value in (native_input, dict(native_input, after=native_definitions['next']), native_empty):
            assert metadata_reader(dict(historical_catalog=dict(definitions=value)), 403)['err'] == 'AccessDenied'
        for kind, value in (('definitions', placement_input),
                            ('definitions', dict(placement_input, after=first_definition['next'])),
                            ('locations', placement_input),
                            ('locations', dict(placement_input, after=first_locations_next)),
                            ('definitions', empty_input), ('locations', empty_input)):
            assert history({kind: value}, 403)['err'] == 'Forbidden'
        for name in ('placement_probe', 'empty_metrics'):
            board_profiles.policy(fixture, f'GRANT SELECT ON TABLE public.{name} TO board_catalog;', f'{name}-reader-restore')
        assert placement_coverage('definitions') == first_definition
        evidence = dict(selector=placement_selector, object=placement_object,
            definitions=[first_definition, second_definition], locations=locations, empty_selector=empty_selector)
        # Rename after retaining the source. Historical discovery keeps its name
        # and stable identity rather than falling back to the current namespace.
        fixture.console('ALTER TABLE placement_probe RENAME TO placement_renamed;\n')
        fixture.stop()
        fixture.start()
        fixture.ready()
        assert placement_coverage('definitions') == first_definition
        assert placement_coverage('definitions', first_definition['next']) == second_definition
        assert history(dict(source=dict(selector=placement_selector, object=placement_object)))['history']['source']['binding']['name'] == 'placement_probe'
        # A stale continuation cannot be spliced into another kind of coverage.
        assert history(dict(locations=dict(placement_input, after=first_definition['next'])), 400)['err'] == 'InvalidQuery'
        if browser:
            evidence_file = fixture.root / 'placement-evidence.json'
            evidence_file.write_text(json.dumps(evidence))
            subprocess.run(['vp', 'exec', '--filter', '@transit/board-web', 'playwright', 'test', 'storage.spec.ts'],
                cwd=ROOT, env=dict(os.environ, BOARD_TEST_URL=fixture.board_url,
                    BOARD_PLACEMENT_EVIDENCE=str(evidence_file), BOARD_SCREENSHOT=str(screenshots / 'storage.png')), check=True)
        release_placement()
        release_empty()
        for kind in ('definitions', 'locations'):
            assert history({kind: placement_input}, 409)['err'] == 'QueryExpired'
            assert history({kind: empty_input}, 409)['err'] == 'QueryExpired'
        print('Retained placement: two physical generations, ADD origin, 20 WAL/segment locations, independent SELECT and non-SELECT readers, revoked continuations/empty coverage, rename, disk reopen and release passed.', flush=True)
        fixture.stop()
        del fixture.config['board']['workbench_file']
        fixture.path.write_text(json.dumps(fixture.config))
        config_file.unlink()
        fixture.start()
        fixture.ready()
        released_selector, release_history = retained_metrics(fixture, definition, native_connection,
                                                              account_dir / 'table.seed', operation=900031)
        release_history()
        assert history(dict(source=dict(selector=released_selector, object=historical_object)), 409)['err'] == 'QueryExpired'
        # A completed buffered result is not a continuing grant. Revoke its SQL
        # principal through the current public owner, then require no disclosure.
        run_sql(20, 'SELECT * FROM empty_metrics')
        denied_book = f'{600:032x}'
        denied_cells = [dict(id=f'{601:032x}', name='empty', sql='SELECT * FROM empty_metrics'),
                        dict(id=f'{602:032x}', name='count', sql='SELECT COUNT(*) AS n FROM "workbook.empty"')]
        request('workbook', dict(open=denied_book))
        denied_status = request('workbook', dict(evaluate=dict(id=denied_book, sequence=1, cells=denied_cells, targets=[denied_cells[1]['id']], affected=False, force=False)))['status']
        assert denied_status['failure'] is None
        denied_result = next(value for value in denied_status['results'] if value['cell'] == denied_cells[1]['id'])
        fixture.revoke({'revoke': account['principals']['table']})
        assert request('sql-read', dict(observe=f'{20:032x}'), 403)['err'] == 'Forbidden'
        assert request('workbook', dict(observe=dict(id=denied_book, cell=denied_result['cell'], result=denied_result['result'], offset=2)), 403)['err'] == 'Forbidden'
        assert request('workbook', dict(status=dict(id=denied_book, sequence=1)))['status']['results'] == []
        request('workbook', dict(close=denied_book))
        request('catalog', dict(tables=dict(namespace=1, cursor=None)), 403)
        request('catalog', dict(storage=table['metadata']['binding']), 403)
        request('catalog', dict(document_head=inspected_document), 403)
        for action in ('document_collections', 'document_operations'):
            request('catalog', {action: dict(namespace=1, after=None)}, 403)
        history(dict(source=dict(selector=selector, object=historical_object)), 403)
        history(dict(locations=coverage_request), 403)
        close(20)
        fixture.stop()
        receipts = fixture.record()['board_receipts']
        retained_account = json.loads((account_dir / 'account.json').read_text())
        retained_key = hashlib.sha256((account_dir / 'table.seed').read_bytes()).digest()
        fixture.start()
        # Only core/inspection readiness is expected: the local data principal
        # is deliberately revoked, so SQL acceptance must not be awaited.
        deadline = time.monotonic() + 120
        while not select.select([fixture.process.stdout], [], [], .1)[0]:
            assert fixture.process.poll() is None and time.monotonic() < deadline
        assert json.loads(fixture.process.stdout.readline())['ui'] == 'ready'
        assert fixture.atlas()['identity']['permissions'] == 16
        restored = json.loads(fixture.request('/api/v1/deployment'))
        assert restored['features']['catalog'] and restored['features']['sql']
        request('catalog', dict(tables=dict(namespace=1, cursor=None)), 403)
        restored_account = json.loads((account_dir / 'account.json').read_text())
        # Restart may advance the SQL recovery fence; it must not change the
        # original authority, provisioning receipts or credentials.
        assert restored_account.pop('generation') >= retained_account.pop('generation')
        assert restored_account == retained_account
        assert hashlib.sha256((account_dir / 'table.seed').read_bytes()).digest() == retained_key
        assert fixture.record()['board_receipts'] == receipts
        fixture.stop()
        success = True
        print('Board workbench: exact 145-row traversal, dependent relation closure/full-input counts, original evaluation identity, derived revocation, empty/metadata results, definition guards, read-only admission, capacity, retained definitions/placement automatic local access, disabled local SQL and revocation across restart passed.', flush=True)
    finally:
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)
        else:
            print(f'Workbench evidence retained: {fixture.root}', file=sys.stderr)


def installed(prefix, browser=False):
    binary = Path(prefix).resolve() / 'bin/transit'
    run(binary, binary, binary, binary, browser=browser, embedded=True)


if __name__ == '__main__':
    if sys.argv[1] == '--installed':
        installed(sys.argv[2], browser='--browser' in sys.argv[3:])
    else:
        run(*sys.argv[1:6], browser='--browser' in sys.argv[6:], profiles='--workbench-only' not in sys.argv[6:])
