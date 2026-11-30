"""Direct C ABI and native-port callers against the actual disk-backed owner.

The proxy verifies acceptance before corrupting the response. Recovery never
recompiles that write, and both caller loss and node loss precede inspection.
"""
import base64
import copy
import hashlib
import json
import struct
from pathlib import Path

from catalog.tables.catalog_abi import CONTRACT, Native, Port, check_profiles
from query.unified.unified_abi import Failure, Native as QueryNative, Port as QueryPort


def attach_source(call, target, identity, offset):
    """Attach committed JSON after taking a collection pin, then retain the exact original."""
    chunk_bytes = 64 << 10
    body = b' ' * (chunk_bytes if offset else 0) + b'{"field":"calibration"}'
    content = dict(bytes=str(len(body)), sha256=hashlib.sha256(body).hexdigest())
    document = dict(partition=target, document='01' * 16)
    input_value = dict(definition=target['definition'], account='48' * 32, token=bytes([90+offset]).hex()*16,
                       namespace=1, operation=str(int(identity['operation'])-2), target=document,
                       kind='create', expected=None, format='json', part=1, content=content,
                       budget_bytes=str(4 << 20), limits=dict(work_bytes=str(16 << 20), work_pages='4096'),
                       parser_limits=dict(input_bytes=str(len(body)), expanded_bytes=str(len(body)), expansion_ratio=1,
                                          parts=1, nodes='64', depth=8, token_bytes=128, attributes=1,
                                          diagnostics=1, work=str(max(4096, len(body)*2))))
    prepared = call(dict(prepare_source=input_value))['prepared_source']
    descriptor, attachment = prepared['descriptor'], prepared['attachment']
    assert descriptor['source'] == content and descriptor['target'] == document
    assert descriptor['profile']['format'] == 'json' and descriptor['profile']['limits'] == input_value['parser_limits']
    assert attachment['key'] == descriptor['key'] and attachment['operation'] == descriptor['operation']
    key = descriptor['key']

    def source(action):
        return call(dict(source=action))['source']

    assert source(dict(inspect=dict(key=key)))['observation'] is None
    observed = source(dict(reserve=descriptor))['observation']
    assert observed['descriptor'] == descriptor and observed['entry']['ready_bytes'] == '0'
    assert source(dict(attached=attachment))['attachment']['result']['original'] is None
    control = lambda: dict(key=key, expected=observed['entry']['revision'])
    for start in range(0, len(body), chunk_bytes):
        part = body[start:start + chunk_bytes]
        chunk = dict(offset=str(start), content=dict(bytes=str(len(part)), sha256=hashlib.sha256(part).hexdigest()))
        observed = source(dict(upload=dict(control=control(), chunk=chunk,
                                           payload=dict(base64=base64.b64encode(part).decode()))))['observation']
    assert observed['entry']['ready_bytes'] == content['bytes']
    for _ in range(4):
        if observed['entry']['phase'] == 'verified':
            break
        observed = source(dict(verify=dict(control=control(), budget=dict(bytes=chunk_bytes, pages=128))))['observation']
    assert observed['entry']['phase'] == 'verified'
    original = source(dict(attach=attachment))['attachment']
    assert original['descriptor'] == descriptor
    accepted = original['result']['original']
    assert accepted['accepted_revision'] == '1' and accepted['mutation']['operation'] == descriptor['operation']
    assert accepted['mutation']['target'] == document
    return attachment, original


def declare_document(client, definition, connection, schema, family, offset, profile):
    def call(action):
        return client.call(dict(documents=action))['documents']
    name = f'documents_{profile}_{family}'
    schema = {**schema, 'object': str((1 << 64) - 100 - offset), 'primary_key': []}
    operation = str((1 << 64) - 2000 - offset)
    configuration = dict(representation="tree", partitioning=dict(count=1, key_column=schema['columns'][0]['id'], hash='sha256_64'),
                         profile=profile, shredding=dict(frequent_path_threshold=8, max_shredded_columns=4,
                                                             default_collation='utf8_binary'),
                         retention=dict(max_age_ms=None, merge_window_revisions=None))
    limits = dict(change_bytes=65536, operations_per_change=32, path_depth=16, read_steps=4096,
                  read_bytes=262144, unresolved_conflicts=16)
    create = dict(owner=connection['role'], schema=schema, configuration=configuration, limits=limits)
    saved = call(dict(prepare=dict(definition=definition, namespace=1, name=name, operation=operation,
                                   action=dict(create=create))))['prepared']
    assert saved['binding']['identity']['operation'] == operation
    assert call(dict(lookup=dict(namespace=1, name=name)))['lookup'] is None
    assert call(dict(preview=saved))['preview']['reason'] == 'none'
    entry = call(dict(admit=saved))['operation']
    for _ in range(4):
        if entry['phase'] == 'complete':
            break
        entry = call(dict(operation=dict(original=saved, command='execute', steps=32)))['operation']
    assert entry['phase'] == 'complete' and entry['initialized'] == 1, entry
    metadata = call(dict(lookup=dict(namespace=1, name=name)))['lookup']
    assert metadata['schema'] == schema and metadata['declaration'] == entry['resulting']
    target = dict(definition=definition, interpretation=metadata['declaration']['stored']['declaration']['interpretation'], partition=0)
    assert call(dict(data=dict(head=dict(partition=target, document='01' * 16))))['data']['head'] is None
    identity = dict(scope=connection['scope'], principal=connection['principal'], operation=str(int(operation) - 100))
    return call, saved, target, identity


def open_document_pin(client, definition, connection, schema, family, offset):
    call, saved, target, identity = declare_document(client, definition, connection, schema, family, offset, 'versioned')
    work = dict(collection_read=dict(target=target, operation=identity, max_steps=128, max_bytes=65536, page_heads=4, page_bytes=8192))
    receipt = call(dict(data=dict(apply=dict(cancel_rows=False, work=work, payload=None))))['data']['receipt']['collection_read']
    assert receipt['request'] == work['collection_read']
    cursor = call(dict(data=dict(collection_cursor=receipt)))['data']['collection_cursor']
    return saved, receipt, cursor, attach_source(call, target, identity, offset)


def project_causal_document(client, query, definition, connection, schema, family, offset):
    call, _, partition, owner = declare_document(client, definition, connection, schema, family, offset + 60, 'causal_crdt')
    doc_id = bytes.fromhex('31' * 16)
    replica = (2**120 + 25).to_bytes(16, 'big')
    target = dict(partition=partition, document=doc_id.hex())
    fields = [(b'price', 2, struct.pack('<q', -23)), (b'note', 0, b''),
              (b'currency', 5, b'CAD'), (b'currency', 5, b'EUR'), (b'notes', 8, b''), (b'text', 9, b'')]

    def dot(ordinal):
        return replica + struct.pack('>QH', 1, ordinal)

    def insert(parent, value_kind, value):
        return (dot(parent) + struct.pack('<IB', 0, 0) + bytes(26) + struct.pack('<IHBI', 0, 0, value_kind, len(value)) + value)

    # The root list holds a text object and an explicit null. A separate text
    # spans a physical chunk boundary in the middle of a Unicode scalar.
    text = 'a' * 239 + '猫'
    inserts = [insert(4, 9, b''), insert(6, 5, 'été'.encode()), insert(4, 0, b''), insert(5, 5, text.encode())]
    operations = len(fields) + len(inserts)
    # Construct the canonical DCHANGE1 body independently of the native decoder.
    body = bytearray(b'DCHANGE1' + bytes.fromhex(definition) + doc_id + struct.pack('<Q', 1)
                     + replica + struct.pack('<QQH', 1, 0, operations))
    for name, tag, value in fields:
        body.extend(bytes(26) + struct.pack('<I', len(name)) + name + struct.pack('<HBI', 0, tag, len(value)) + value)
    data = lambda action: call(dict(data=action))['data']
    sync_request = dict(target=target, replica=replica.hex())
    empty = data(dict(resynchronize=sync_request))['resynchronize']
    assert empty['head'] is None and empty['predecessor'] is None
    body.extend(b''.join(inserts))
    mutation = dict(target=target, operation=owner, operations=operations,
                    lineage=dict(profile='causal_crdt', merge_epoch='1', base_revision='0', parent_revision=None,
                                 replica=dict(id=replica.hex(), epoch='1', sequence='1', preceding_sequence='0'), raw_span=None),
                    payload=dict(bytes=str(len(body)), sha256=hashlib.sha256(body).hexdigest()))
    accepted = data(dict(apply=dict(cancel_rows=False, work=dict(mutation=mutation),
                                    payload=dict(base64=base64.b64encode(body).decode()))))['receipt']['mutation']
    assert accepted['accepted_revision'] == '1'
    read = dict(target=target, operation={**owner, 'operation': str(int(owner['operation'])-1)},
                from_revision='1', through_revision='1', expected=None, max_steps=4096, max_bytes=262144, collection=None)
    receipt = data(dict(apply=dict(cancel_rows=False, work=dict(read=read), payload=None)))['receipt']['read']
    observed = data(dict(resynchronize=sync_request))['resynchronize']
    assert observed['replica'] == replica.hex() and observed['head']['live']['cut'] == receipt['cut']
    assert observed['predecessor']['replica'] == mutation['lineage']['replica']
    found = data(dict(accepted_change=receipt))['accepted_change']['mutation']
    assert found['receipt'] == accepted and base64.b64decode(found['payload']['base64'], validate=True) == body
    alternatives = [dict(counter='1', replica=str(int.from_bytes(replica, 'big')), ordinal=i,
                         value={'value': {'atom': {'utf8': value.decode()}}}) for i, (_, _, value) in enumerate(fields) if 2 <= i < 4]
    cases = [(['price'], 'int64', {'value': {'atom': {'signed': '-23'}}}),
             (['note'], 'utf8', {'null': {}}), (['absent'], 'utf8', {'missing': {}}),
             (['price', 'unit'], 'utf8', {'type_error': 'int64'}),
             (['price'], 'utf8', {'type_error': 'int64'}), (['currency'], 'utf8', {'conflict': alternatives}),
             (['text'], 'utf8', {'value': {'atom': {'utf8': text}}}),
             (['notes'], {'list': {'type': {'utf8': {}}, 'nullable': True}},
              {'value': {'list': [{'null': {}}, {'value': {'atom': {'utf8': 'été'}}}]}})]
    for path, kind, expected in cases:
        field = dict(name='projected', type=kind if isinstance(kind, dict) else {kind: {}}, nullable=True, optional=True, max_characters=None)
        action = dict(project_document=dict(route=0, receipt=receipt, selector=dict(causal_path=path), field=field))
        try:
            observed = query(action)['document']
        except Failure as failure:
            raise AssertionError(f'Document projection failed for {path!r}') from failure
        assert observed['field'] == field and observed['cut'] == receipt['cut']
        assert observed['cell'] == expected and observed['steps'] > 0 and int(observed['requests']) >= 3, observed
    cursor = data(dict(cursor=receipt))['cursor']
    release = dict(target=target, operation={**owner, 'operation': str(int(owner['operation'])-2)}, read=cursor['read'])
    assert data(dict(apply=dict(cancel_rows=False, work=dict(read_release=release), payload=None)))['receipt']['read_release']['release'] == release
    assert query(action, 'Conflict')['protocol_error'] == 'QueryExpired'


def recover_document_pin(client, query, original):
    saved, receipt, cursor, (attachment, accepted) = original
    def call(action):
        return client.call(dict(documents=action))['documents']
    observation = call(dict(operation=dict(original=saved, command='inspect', steps=1)))['operation']
    assert observation['phase'] == 'complete' and observation['binding'] == saved['binding']
    source = lambda action: call(dict(source=action))['source']
    assert source(dict(attached=attachment))['attachment'] == accepted
    assert source(dict(attach=attachment))['attachment'] == accepted
    data = lambda action: call(dict(data=action))['data']
    head = data(dict(head=accepted['descriptor']['target']))['head']
    assert head['live']['cut']['accepted_revision'] == accepted['result']['original']['accepted_revision']
    assert head['live']['cut']['state'] == accepted['result']['original']['state']
    assert data(dict(original=dict(collection_read=receipt['request'])))['receipt']['collection_read'] == receipt
    page = data(dict(collection_page=dict(receipt=receipt, cursor=cursor)))['collection_page']
    assert page['count'] == 0 and page['cursor']['coverage']['complete'] and not any(page['heads'])
    owner = receipt['request']['operation']
    release = dict(target=receipt['request']['target'], operation={**owner, 'operation': str(int(owner['operation']) - 1)}, read=cursor['read'])
    moved = data(dict(apply=dict(cancel_rows=False, work=dict(collection_release=release), payload=None)))['receipt']['collection_release']
    assert moved['release'] == release
    assert data(dict(original=dict(collection_release=release)))['receipt']['collection_release'] == moved


    # Acquire an independently owned value from the collection taken *after*
    # attachment. Releasing that collection must preserve the exact value pin.
    def operation(delta):
        return {**owner, 'operation': str(int(owner['operation']) - delta)}

    def apply(tag, request):
        return data(dict(apply=dict(cancel_rows=False, work={tag: request}, payload=None)))['receipt'][tag]

    parent_request = {**receipt['request'], 'operation': operation(3)}
    parent = apply('collection_read', parent_request)
    start = data(dict(collection_cursor=parent))['collection_cursor']
    members = data(dict(collection_page=dict(receipt=parent, cursor=start)))['collection_page']
    assert members['count'] == 1 and members['cursor']['coverage']['complete']
    basis = members['heads'][0]['live']['cut']
    assert basis == head['live']['cut']
    child_request = dict(target=basis['target'], operation=operation(4), from_revision=basis['accepted_revision'],
                         through_revision=basis['accepted_revision'], expected=basis['accepted'], max_steps=4096, max_bytes=262144,
                         collection=start['read'])
    child = apply('read', child_request)
    assert child['request'] == child_request and child['cut'] == basis
    release_parent = dict(target=parent_request['target'], operation=operation(5), read=start['read'])
    assert apply('collection_release', release_parent)['release'] == release_parent
    assert data(dict(original=dict(read=child_request)))['receipt']['read'] == child
    nav = data(dict(ordered_node=dict(receipt=child, ordinal='0')))['ordered_node']
    assert nav['revision'] == basis['accepted_revision'] and nav['node']['ordinal'] == '0'
    assert nav['node']['parent'] is None and nav['node']['first_child'] == '1'
    field = dict(name='field', type={'utf8': {}}, nullable=False, optional=False, max_characters=None)
    value = query(dict(project_document=dict(route=0, receipt=child, selector=dict(ordered_node='1'), field=field)))['document']
    assert value['cut'] == basis and value['field'] == field
    assert value['cell'] == {'value': {'atom': {'utf8': 'calibration'}}}, value
    child_cursor = data(dict(cursor=child))['cursor']
    release_child = dict(target=basis['target'], operation=operation(6), read=child_cursor['read'])
    assert apply('read_release', release_child)['release'] == release_child


def exercise(library, host, root, authority, service, profile, restart, policy):
    library, host = str(Path(library).resolve()), str(Path(host).resolve())
    definition = CONTRACT['definition']
    connection = dict(scope=dict(profile['catalog']['scope'], catalog=str(profile['catalog']['scope']['catalog'])),
                      branch='1', audience=profile['catalog']['audience'], principal=941002, role=profile['role'])
    (root / 'caller.seed').write_text('7b' * 32)
    (root / 'caller.seed').chmod(0o600)
    check_profiles(host, root, authority, connection)
    for family, offset in (('native', 0), ('port', 10)):
        def open_client():
            if family == 'native':
                return Native(library, authority, connection, seed_byte=123, service_url=service)
            return Port(host, root, authority, connection, service_url=service)

        query_config = dict(definition=definition, catalogs=[connection], service_url=service,
            spill_directory=str(root), options=dict(consistency='independent_table_snapshots',
                resident_bytes='16777216', spill_bytes='16777216', result_bytes='8388608',
                output_rows='1000', work_steps='100000', source_pins=2, requests='100000', spill_work='100000'))
        def open_query_client():
            if family == 'native':
                return QueryNative(library, authority, relational=query_config, seed_byte=123)
            return QueryPort(host, root, authority, relational=query_config)
        query = open_query_client()
        def query_call(action, expected_error=None):
            try:
                value = query.call(dict(relational=action))['relational']
            except Failure as failure:
                if expected_error is None:
                    raise
                assert failure.detail['err'] == expected_error, failure
                assert failure.detail['diagnostic']['outcome'] in ('not_applicable', 'not_submitted'), failure
                return failure.detail
            assert expected_error is None, (expected_error, value)
            return value

        client = open_client()
        name = 'abi_' + family
        object_id = str((1 << 64) - 2 - offset)
        def compile_sql(sql, operation, create_object=None):
            return client.call(dict(compile=dict(namespace=1, operation=str(operation),
                create_object=create_object, sql=sql, dialect='transit', ingestion='point')))['compiled']

        def stage(compiled):
            # The serialized immutable work survives replacement independently
            # of the local session digest returned by load.
            saved = root / f'{family}-{compiled["summary"]["id"]["digest"]}.json'
            saved.write_text(json.dumps(compiled['saved']))
            loaded = client.call(dict(load=json.loads(saved.read_text())))['loaded']
            assert loaded == compiled['summary']
            return client.call(dict(stage=loaded['id']))['staged']

        def operate(reference, command):
            return client.call(dict(operation=dict(reference=reference, command=command, steps=32)))['observation']

        def uncertain(action, operation):
            try:
                client.call(action)
            except Failure as failure:
                assert failure.status == CONTRACT['statuses']['uncertain'], failure
                assert failure.detail['diagnostic']['outcome'] == 'unknown', failure
                assert failure.detail['diagnostic']['identity']['id'] == str(operation), failure
            else:
                raise AssertionError('Accepted corrupted retention reply was reported as success')

        def complete(compiled):
            reference = stage(compiled)
            admitted = client.call(dict(admit=reference))['observation']
            assert 'admitted' in admitted['ddl'], admitted
            state = operate(reference, 'execute')['ddl']
            assert 'committed' in state, state
            return reference, state['committed']

        try:
            caps = client.call(dict(catalog=dict(capabilities={})))['catalog']['capabilities']
            assert caps['definition'] == definition and caps['resident_intents'] == 1
            assert caps['max_action_bytes'] == CONTRACT['limits']['catalog_action_bytes']
            assert caps['max_intent_bytes'] == CONTRACT['limits']['catalog_intent_bytes']
            create = compile_sql(f'CREATE TABLE {name} (id BIGINT PRIMARY KEY, payload BINARY)', offset + 1, object_id)
            _, created = complete(create)
            assert created['binding']['target']['object'] == object_id
            metadata = client.call(dict(lookup=dict(namespace=1, name=name)))['metadata']
            assert metadata['row_count'] == '0'
            document_pin = root / f'{family}-document-pin.json'
            project_causal_document(client, query_call, definition, connection, metadata['schema'], family, offset)
            document_pin.write_text(json.dumps(open_document_pin(client, definition, connection, metadata['schema'], family, offset)))
            columns = {column['name']: column['id'] for column in metadata['schema']['columns']}
            def assignment(column, atom):
                return dict(column=columns[column], value=dict(cell=dict(value=dict(atom=atom))))
            rows = [[assignment('id', dict(signed=str(i))),
                     assignment('payload', dict(binary=(bytes([i]) * 32768).hex()))]
                    for i in range(9)]
            action = dict(prepare=dict(definition=definition, namespace=1, operation=str(offset + 2), name=name,
                          action=dict(mutate=dict(basis=metadata['binding'], ingestion='bulk',
                                      mutation=dict(action=dict(insert=rows), predicate=None)))))
            assert len(json.dumps(action)) > CONTRACT['limits']['handler_action_bytes']
            compiled = client.call(action)['compiled']
            preview = client.call(dict(preview=compiled['summary']['id']))['preview']['rows']
            assert preview['current']['row_count'] == '0'
            assert client.call(dict(lookup=dict(namespace=1, name=name)))['metadata']['row_count'] == '0'
            reference = stage(compiled)
            recovery_path = root / f'{family}-recovery.json'
            recovery_path.write_text(json.dumps(reference))
            original = recovery_path.read_bytes()
            assert 'admitted' in client.call(dict(admit=reference))['observation']['rows']
            try:
                operate(reference, 'execute')
            except Failure as failure:
                assert failure.status == CONTRACT['statuses']['uncertain'], failure
                diagnostic = failure.detail['diagnostic']
                assert diagnostic['outcome'] == 'unknown' and diagnostic['evidence'] == 'saved_intent', diagnostic
                assert diagnostic['identity']['id'] == str(offset + 2), diagnostic
            else:
                raise AssertionError('Accepted corrupted reply was reported as success')
            if family == 'port':
                client.crash()
            else:
                client.close()
            restart()
            client = open_client()
            reference = json.loads(recovery_path.read_bytes())
            recovered = operate(reference, 'inspect')['rows']['committed']
            assert recovered['outcome']['matched'] == '9' and recovered['outcome']['affected'] == '9'
            assert recovered['outcome']['live_rows'] == '9'
            assert operate(reference, 'execute')['rows']['committed'] == recovered
            owner = dict(definition=definition, connection=connection,
                         object=reference['table']['binding']['target'], operation=str(90000 + offset))
            acquisition = dict(owner=owner, expected=recovered['outcome']['position'])
            pin_path = root / f'{family}-pin-acquisition.json'
            pin_path.write_text(json.dumps(acquisition))
            uncertain(dict(retention=dict(acquire=acquisition)), 90000 + offset)
            if family == 'port':
                client.crash()
            else:
                client.close()
            restart()
            client = open_client()
            recover_document_pin(client, query_call, json.loads(document_pin.read_bytes()))
            acquisition = json.loads(pin_path.read_bytes())
            retained = client.call(dict(retention=dict(status=acquisition['owner'])))['retention']['status']
            assert not retained['released'] and retained['snapshot'] is not None
            snapshot = retained['snapshot']
            pin_metadata = client.call(dict(retention=dict(metadata=snapshot)))['retention']['metadata']
            assert pin_metadata['accepted'] == acquisition['expected']
            assert pin_metadata['row_count'] == '9'
            assert pin_metadata['schema']['object'] == object_id
            statement = dict(namespace=1, sql=f'SELECT id FROM {name}', routes=[0])
            explanation = query_call(dict(explain=statement))['explained']
            binding = explanation['sources'][0]['binding']
            assert explanation['sources'][0]['position']['partition'] == acquisition['expected']['partition']
            assert int(explanation['sources'][0]['position']['next_lsn']) >= int(acquisition['expected']['next_lsn'])
            retained_description = copy.deepcopy(explanation)
            retained_description['sources'][0]['position'] = acquisition['expected']
            assert binding['interpretation'] == pin_metadata['interpretation']
            saved_open = dict(id=f'{offset + 1:032x}', statement=statement, bindings=[binding], snapshots=[snapshot])
            (root / f'{family}-relational-open.json').write_text(json.dumps(saved_open))
            opened = query_call(dict(open=saved_open))['opened']
            assert query_call(dict(open=saved_open))['opened'] == opened
            assert opened['description'] == retained_description
            assert opened['cuts'][0]['position'] == acquisition['expected']
            first = query_call(dict(page=dict(reference=opened['reference'], ordinal='0')))['page']
            assert first['row']['cells'][0] == dict(value=dict(atom=dict(signed='0')))
            assert not first['complete_coverage']
            assert query_call(dict(page=dict(reference=opened['reference'], ordinal='0')))['page'] == first
            policy(False)
            try:
                denied = query_call(dict(page=dict(reference=opened['reference'], ordinal='0')), 'AccessDenied')
                assert denied['diagnostic']['category'] == 'access'
                query_call(dict(open=saved_open), 'AccessDenied')
            finally:
                policy(True)
            assert query_call(dict(page=dict(reference=opened['reference'], ordinal='0')))['page'] == first
            # Caller loss expires only the row cursor, never the saved pin.
            query.close()
            query = open_query_client()
            query_call(dict(page=dict(reference=opened['reference'], ordinal='0')), 'InvalidQueryCursor')
            # Loading malformed or foreign saved work must neither replace the
            # valid active work nor submit any operation.
            client.call(dict(load=compiled['saved']))
            for field in ('definition', 'namespace'):
                malformed = copy.deepcopy(compiled['saved'])
                del malformed['table'][field]
                try:
                    client.call(dict(load=malformed))
                except Failure as failure:
                    assert failure.status == CONTRACT['statuses']['invalid_argument'], failure
                    assert failure.detail['diagnostic']['outcome'] == 'not_submitted'
                else:
                    raise AssertionError('Missing saved compatibility or scope was accepted')
            foreign = copy.deepcopy(compiled['saved'])
            foreign['table']['definition'] = '0' * 64
            try:
                client.call(dict(load=foreign))
            except Failure as failure:
                assert failure.status in (1, 10), failure
                assert failure.detail['diagnostic']['outcome'] == 'not_submitted'
            else:
                raise AssertionError('Foreign saved work was accepted')
            client.call(dict(forget=compiled['summary']['id']))
            for ordinal, expected in enumerate(('9', '0')):
                reset = stage(compile_sql(f'TRUNCATE TABLE {name}', offset + 5 + ordinal))
                assert 'admitted' in client.call(dict(admit=reset))['observation']['rows']
                result = operate(reset, 'execute')['rows']['committed']
                assert result['binding']['action'] == 'truncate'
                assert result['outcome']['matched'] == result['outcome']['affected'] == expected, result
                assert operate(reset, 'inspect')['rows']['committed'] == result
            complete(compile_sql(f'DROP TABLE {name}', offset + 3))
            assert client.call(dict(lookup=dict(namespace=1, name=name)))['metadata'] is None
            complete(compile_sql(f'CREATE TABLE {name} (id BIGINT PRIMARY KEY)', offset + 4, str(int(object_id) - 1)))
            assert operate(reference, 'inspect')['rows']['committed'] == recovered
            assert client.call(dict(retention=dict(metadata=snapshot)))['retention']['metadata'] == pin_metadata
            # A fresh explicit open uses the exact original pin and definition,
            # after both caller replacement and DROP/reuse of its old name.
            saved_open = json.loads((root / f'{family}-relational-open.json').read_text())
            opened = query_call(dict(open=saved_open))['opened']
            assert opened['description'] == retained_description
            for ordinal in range(10):
                page = query_call(dict(page=dict(reference=opened['reference'], ordinal=str(ordinal))))['page']
                assert query_call(dict(page=dict(reference=opened['reference'], ordinal=str(ordinal))))['page'] == page
                assert page['complete_coverage'] == (ordinal == 9)
                if ordinal < 9:
                    assert page['row']['cells'][0] == dict(value=dict(atom=dict(signed=str(ordinal))))
                else:
                    assert page['row'] is None
            policy(False)
            try:
                query_call(dict(page=dict(reference=opened['reference'], ordinal='9')), 'AccessDenied')
            finally:
                policy(True)
            assert query_call(dict(page=dict(reference=opened['reference'], ordinal='9')))['page']['complete_coverage']
            query_call(dict(page=dict(reference=opened['reference'], ordinal='10')), 'InvalidQueryCursor')
            query_call(dict(close=opened['reference']))
            query_call(dict(close=opened['reference']))
            # Local closure does not release durable retention.
            assert not client.call(dict(retention=dict(status=acquisition['owner'])))['retention']['status']['released']
            changed = copy.deepcopy(saved_open)
            changed['id'] = f'{offset + 2:032x}'
            changed['bindings'][0]['interpretation']['interpretation']['digest'] = 'ab' * 32
            query_call(dict(open=changed), 'InvalidQueryRequest')
            changed['bindings'][0]['interpretation']['content']['sha256'] = 'ab' * 32
            query_call(dict(open=changed), 'RelationalSourceChanged')
            uncertain(dict(retention=dict(release=snapshot)), 90000 + offset)
            released = client.call(dict(retention=dict(status=acquisition['owner'])))['retention']['status']
            assert released['released'] and released['retired']
            assert client.call(dict(retention=dict(release=snapshot)))['retention']['released'] == snapshot
            assert recovery_path.read_bytes() == original
        finally:
            query.close()
            client.close()
