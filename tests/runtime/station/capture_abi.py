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
        finally:
            port.close()
    finally:
        native.close()
