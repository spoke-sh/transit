"""Exercise the original Exchange through independently signed native and port callers."""
import base64
import json


def public_capture(library, host, file, url, *, complete=False):
    from catalog.tables.catalog_abi import Native, Port
    from query.unified.unified_abi import Failure

    binding = json.loads(file('binding').read_text())
    proposal = json.loads(file('proposal').read_text())
    capture = proposal['capture']
    connection = binding['actor']['connection']
    http = 'http' in proposal['request']
    def binary(data):
        return {'base64': base64.b64encode(data).decode()}
    seed = file('seed').parent / 'caller.seed'
    seed.touch(mode=0o600)
    seed.write_text(bytes([29] * 32).hex())
    native = Native(library, url, connection, seed_byte=29)
    try:
        port = Port(host, seed.parent, url, connection)
        try:
            command = lambda action: native.invoke(native.api.station_capture_call, action)
            def refused(action):
                try:
                    command(action)
                except Failure:
                    return
                raise AssertionError('foreign Exchange proposal was accepted')
            if not complete:
                assert command({'create': capture}) == {'done': {}}
                assert port.exchange({'capture': {'create': capture}}) == {'done': {}}
                refused({'prepare': dict(proposal, ordinal=0, trust_digest='00'*32)})
                protocol, request = next(iter(proposal['request'].items()))
                metadata = base64.b64decode(request['metadata']['base64'], validate=True)
                altered = dict(request, metadata=binary(b' ' + metadata))
                refused({'prepare': dict(proposal, ordinal=0, request={protocol: altered})})
                route = request['route']
                altered = dict(request, route=dict(route, endpoint=dict(route['endpoint'], ca_file=str(file('pem')))))
                refused({'prepare': dict(proposal, ordinal=0, request={protocol: altered})})
                if http:
                    grant, = route['credentials']
                    for edit in (dict(version='2'), dict(header='X-Other')):
                        changed = dict(request, route=dict(route, credentials=[dict(grant, **edit)]))
                        refused({'prepare': dict(proposal, ordinal=0, request={protocol: changed})})
                for ordinal in range(capture['limits']['segments']):
                    action = {'prepare': dict(proposal, ordinal=ordinal)}
                    part = command(action)['prepared']
                    assert port.exchange({'capture': action}) == {'prepared': part}
                    assert part['ordinal'] == ordinal and len(part['declaration']) == 64
                    if part['last']:
                        break
                else:
                    raise AssertionError('Exchange request never reached its final member')
            host_call = port.behavior if complete else native.behavior
            assert host_call({'bind': binding}) == {'done': {}}
            ready = host_call({'open': 'block_input'})['ready']
            scope = ready['scope']
            def work(value): return host_call({'apply': {'scope': scope, 'work': value}})
            if complete:
                outcome = work({'complete_caller': capture})['outcome']
                assert outcome['disposition'] == 'observed' and int(outcome['effect']) > 0 and int(outcome['attempt']) > 0
                assert outcome['coverage']['members'] > 0 and outcome['terminal'] is not None
                if http:
                    assert work({'put': {'key': binary(b'http-result'), 'value': binary(b'observed')}}) == {'done': {}}
            else:
                if http:
                    for key in (b'one', b'two', b'three', b'four', b'five'):
                        assert work({'put': {'key': binary(key), 'value': binary(bytes([255]) * 1024)}}) == {'done': {}}
                assert work({'freeze_request': capture}) == {'done': {}}
                assert work({'journal': {'base64': base64.b64encode(b'capture request').decode()}}) == {'done': {}}
            result = host_call({'finish': scope})['result']
            for _ in range(16):
                if result != 'recovering':
                    break
                result = host_call({'open': 'block_input'})['result']
            assert result == 'committed'
            if not complete:
                # A replacement starts at ordinal zero with the exact original
                # envelope. The previous turn has already frozen these members.
                for ordinal in range(capture['limits']['segments']):
                    part = command({'prepare': dict(proposal, ordinal=ordinal)})['prepared']
                    assert part['ordinal'] == ordinal
                    if part['last']:
                        break
                else:
                    raise AssertionError('Frozen request lost its last member')
        finally:
            port.close()
    finally:
        native.close()


def installed_replay(library, host, file, url, expected, status, protocol, phase):
    from catalog.tables.catalog_abi import Native, Port
    from query.unified.unified_abi import Failure
    from runtime.station.transactional import CapacityProxy

    reference = json.loads(file('replay').read_text())
    conn = reference.pop('connection')
    request = dict(open=dict(reference, policy='captured'))
    seed = file('seed').parent / 'caller.seed'
    seed.touch(mode=0o600)
    seed.write_text(bytes([47] * 32).hex())
    assert int(conn['principal']) != int(reference['capture']['writer'])
    for native in (True, False):
        armed = None
        revoked = []
        def interrupt(envelope, response):
            nonlocal armed
            action = envelope['action']
            if not isinstance(action, dict) or not armed:
                return False
            if (armed == 'member' and 'published_page' in action.get('stream', {}) or
                    armed == 'terminal' and 'check' in action):
                assert 'result' in response
                phase('revokemembers')
                revoked.append(armed)
                armed = None
            return False

        with CapacityProxy(url, hold_direct=interrupt) as proxy:
            client = (Native(library, url, conn, seed_byte=47, service_url=proxy.url) if native
                      else Port(host, seed.parent, url, conn, service_url=proxy.url))
            call = (lambda value: client.invoke(client.api.station_replay_call, value)) if native else (lambda value: client.exchange(dict(replay=value)))
            def refused(action, expected_status=None):
                try:
                    call(action)
                except Failure as error:
                    if expected_status is not None:
                        assert error.status == expected_status, (error.status, error.detail)
                    return
                raise AssertionError('invalid capture replay accepted')
            try:
                refused(dict(open=dict(request['open'], chain='00'*32)))
                opened = call(request)['opened']
                scope = opened['scope']
                refused(request, 9)
                refused(dict(next=str(int(scope)+1)))
                body = bytearray()
                message_count = 0
                for ordinal in range(opened['coverage']['members']):
                    if ordinal == 1:
                        armed = 'member'
                        refused(dict(next=scope), 4)
                        assert revoked == ['member']
                        phase('restoremembers')
                    member = call(dict(next=scope))['member']
                    assert member['ordinal'] == ordinal
                    kind = member['kind'][protocol]
                    raw = base64.b64decode(member['bytes']['base64'], validate=True)
                    if kind == 'response_body':
                        body.extend(raw)
                    if kind == 'response_message':
                        message_count += 1
                armed = 'terminal'
                refused(dict(next=scope), 4)
                assert revoked == ['member', 'terminal']
                phase('restoremembers')
                complete = call(dict(next=scope))['complete']
                assert complete['coverage'] == opened['coverage']
                assert complete['terminal'][protocol]['status'] == status
                assert body == b''.join(expected)
                if protocol == 'grpc':
                    assert message_count == len(expected)
                else:
                    assert int(complete['terminal']['http']['response_bytes']) == len(body)
                refused(dict(next=scope))
                assert call(dict(close=scope)) == {'closed': {}}
                replacement = call(request)['opened']
                assert replacement['scope'] != scope
                refused(dict(next=scope))
                call(dict(close=replacement['scope']))
            finally:
                client.close()
