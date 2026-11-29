"""Pure Station codecs need no authority endpoint, handle or signing credential."""
from runner.paths import ROOT
import base64
import json
from pathlib import Path
import subprocess
import struct
import sys
import tempfile


def host_messages(host, config, requests):
    definition = json.loads((ROOT / 'packages/zig/transit-station-bindings/abi-v1.json').read_text())['definition']
    hello = {'hello': {'definition': definition}}
    result = subprocess.run([host, config], input=''.join(json.dumps(value) + '\n' for value in [hello, *requests]),
                            text=True, capture_output=True, timeout=30, check=True)
    identity, *responses = [json.loads(line) for line in result.stdout.splitlines()]
    assert identity == {'status': 0, 'value': {'definition': definition, 'host_version': 1, 'station_version': 1, 'transit_version': 1}}
    return responses


def connector_diagnostics(host, config, native):
    """Independent wire constructors cover every status, terminal and rejection."""
    grpc_names = ('ok cancelled unknown invalid_argument deadline_exceeded not_found '
                  'already_exists permission_denied resource_exhausted failed_precondition '
                  'aborted out_of_range unimplemented internal unavailable data_loss unauthenticated').split()
    cases = []
    for protocol, magic, width, statuses in [('http', b'HTR1', 'H', range(200, 600)),
                                              ('grpc', b'GRR1', 'I', range(17))]:
        def wire(phase, status=0, attempt=20):
            return struct.pack('<4sB4Q' + width + '32s', magic, phase, 7, 2**64-1,
                               19, attempt, status, bytes([1 if phase == 1 else 0]) * 32).hex()
        for status in statuses:
            suffix = {2: 'response', 3: 'redirect', 4: 'client_error', 5: 'server_error'}[status // 100] if protocol == 'http' else grpc_names[status]
            cases.append((protocol, wire(1, status), 'outcome', protocol + '.' + suffix + '_observed', 'completed', status))
        cases += [(protocol, wire(2), 'outcome', protocol + '.remote_outcome_unknown', 'closed_unknown', None),
                  (protocol, wire(3, attempt=0), 'outcome', protocol + '.not_dispatched', 'not_dispatched', None)]
        for reason, suffix in [(1, 'request_denied'), (2, 'invalid_request'), (3, 'exchange_busy')]:
            cases.append((protocol, (magic[:2] + b'F1' + bytes([reason]) + bytes(227)).hex(), 'rejected', protocol + '.' + suffix, 'input_rejected', None))
    replies = host_messages(host, config, [{protocol + '_codec': {'outcome': wire}} for protocol, wire, *_ in cases])
    for case, reply in zip(cases, replies, strict=True):
        protocol, wire, variant, code, outcome, status = case
        assert reply['status'] == 0, (case, reply)
        value = reply['value'][variant]
        detail = value['diagnostic']
        assert (detail['code'], detail['outcome'], detail['evidence']) == (code, outcome, 'domain_status'), (case, detail)
        assert detail['cause'] is None and detail['location'] is None
        assert [a['kind'] for a in detail['actions'] if a] == ['inspect_scope' if code.endswith('request_denied') else 'inspect_status']
        facts = {fact['field']: fact for fact in detail['facts'] if fact}
        if variant == 'outcome':
            assert detail['identity'] == {'domain': 'exchange', 'id': str(2**64-1), 'realm': None, 'resource': '7', 'sequence': None}
            assert value['status'] == status
            if status is not None:
                assert facts['protocol_status']['value'] == {'unsigned': str(status)}
                assert facts['completion']['value'] == {'boolean': True}
            else:
                assert value['reference'] is None and facts['completion']['availability'] == 'unrecorded'
        else:
            assert detail['identity'] is None and facts['field_path']['availability'] == 'unrecorded'
        if native:
            data = json.dumps({'outcome': wire}).encode()
            assert native.call('station_' + protocol + '_codec', data, len(data)) == reply['value']
    print(f'Connector diagnostics: {len(cases)} independent native/port status, terminal and rejection mappings passed.')


def admission_diagnostics(host, config, native):
    """Independent layout, scalar, truncation and disclosure witnesses."""
    import hashlib
    from harness.abi_support import TransitError
    layout = '<4sBBQ32sBB32sBB64sBQBB32sBQBB32s'
    assert struct.calcsize(layout) == 232
    def scalar(kind, value=0, truncated=0):
        if kind in (4, 5):
            return kind, 0, len(value), truncated, value
        return kind, value, 0, 0, b''
    commitment = hashlib.sha256(b'original input').digest()
    def wire(magic, check, expected, actual, field=b'request.method', cause=b'OriginalCause', truncated=0):
        return struct.pack(layout, magic, 1, check, 17, commitment,
                           len(field), truncated, field, len(cause), 0, cause,
                           *expected, *actual)
    cases = []
    for protocol, magic in [('http', b'HTF1'), ('grpc', b'GRF1')]:
        for check in range(1, 11):
            for kind in range(6):
                value = (2**64-1 if kind == 3 else b'POST' if kind == 4 else bytes(range(32)) if kind == 5 else 0)
                cases.append((protocol, wire(magic, check, scalar(kind, value), scalar(kind, value)), kind, value, False))
        cases.append((protocol, wire(magic, 7, scalar(1), scalar(4, 'λ'.encode()*16, 1), field=b'"\n' * 8, truncated=1), 4, 'λ'.encode()*16, True))
    def invoke(items):
        return host_messages(host, config, [{protocol + '_codec': {'outcome': data.hex()}} for protocol, data in items])
    for case, reply in zip(cases, invoke([(p, w) for p, w, *_ in cases]), strict=True):
        protocol, data, kind, value, truncated = case
        assert reply['status'] == 0, (case, reply)
        detail = reply['value']['rejected']['diagnostic']
        facts = {f['field']: f for f in detail['facts'] if f}
        assert detail['cause'] == 'OriginalCause' and detail['outcome'] == 'input_rejected'
        assert detail['identity'] is None
        assert facts['native_input']['value'] == {'unsigned': '17'}
        assert facts['proposal']['value'] == {'digest': list(commitment)}
        expected_availability = ['unrecorded', 'withheld', 'inapplicable', 'provided', 'provided', 'provided'][kind]
        supplied = facts['supplied_value']
        assert supplied['availability'] == ('truncated' if truncated else expected_availability), (case, supplied)
        if kind < 3:
            assert supplied['value'] is None
        elif kind == 3:
            assert supplied['value'] == {'unsigned': str(value)}
        elif kind == 4:
            assert supplied['value'] == {'text': value.decode()}
        else:
            assert supplied['value'] == {'digest': list(value)}
        if truncated:
            assert facts['expected_value']['availability'] == 'withheld'
            assert facts['field_path']['availability'] == 'truncated'
            assert '\x1b' not in detail['message'] and '\n' not in detail['message']
        if native:
            encoded = json.dumps({'outcome': data.hex()}).encode()
            assert native.call('station_' + protocol + '_codec', encoded, len(encoded)) == reply['value']
    malformed = []
    for protocol, magic in [('http', b'HTF1'), ('grpc', b'GRF1')]:
        valid = wire(magic, 2, scalar(3, 7), scalar(4, b'POST'))
        malformed += [(protocol, valid[:size]) for size in range(len(valid))]
        for offset, value in [(4, 0), (5, 11), (46, 33), (47, 2), (79, 1), (80, 65), (81, 2), (145, 1),
                              (146, 6), (155, 1), (157, 1), (189, 6), (190, 1), (199, 2), (231, 1), (200, 255)]:
            data = bytearray(valid); data[offset] = value
            malformed.append((protocol, bytes(data)))
        data = bytearray(valid); data[6:14] = bytes(8)
        malformed.append((protocol, bytes(data))) # Missing input cannot retain commitment.
    for (protocol, data), reply in zip(malformed, invoke(malformed), strict=True):
        assert reply['status'] == 1 and isinstance(reply['value'].get('err'), str), (protocol, data.hex(), reply)
        if native:
            encoded = json.dumps({'outcome': data.hex()}).encode()
            try:
                native.call('station_' + protocol + '_codec', encoded, len(encoded))
            except TransitError as error:
                assert error.status == 1
            else:
                raise AssertionError('native accepted malformed admission witness')
    print(f'Connector admission: {len(cases)} detailed and {len(malformed)} malformed native/port witnesses passed.')


def document_codecs(host, config, native):
    from harness.abi_support import TransitError

    def binary(value):
        return {'base64': base64.b64encode(value).decode('ascii')}

    definition = json.loads((ROOT / 'packages/zig/transit-station-bindings/abi-v1.json').read_text())['definition']
    document, replica = '31' * 16, 'af' * 16
    envelope = dict(definition=definition, document=document, merge_epoch='1', base_revision='0', byte_limit=1024)
    root = dict(replica='00' * 16, sequence='0', ordinal=0)
    prefix = bytes.fromhex(definition + document)
    values = [('price', {'signed': '-23'}, 2, struct.pack('<q', -23)),
              ('stamp', {'unsigned': str(2**64-1)}, 3, bytes([255])*8),
              ('float', {'float': -0.0}, 4, struct.pack('<d', -0.0)),
              ('text', {'string': '🙂'}, 5, '🙂'.encode()),
              ('bytes', {'binary': binary(bytes([0, 255]))}, 6, bytes([0, 255]))]
    edits = [dict(object=root, field=name, sequence=None, observed=[], value=value) for name, value, _, _ in values]
    causal = dict(envelope, change=dict(causal=dict(replica=replica, sequence='1', edits=edits)))
    causal_wire = bytearray(b'DCHANGE1' + prefix + struct.pack('<Q', 1) + bytes.fromhex(replica)
                            + struct.pack('<QQH', 1, 0, len(edits)))
    for name, _, tag, content in values:
        causal_wire.extend(bytes(26) + struct.pack('<I', len(name)) + name.encode()
                           + struct.pack('<HBI', 0, tag, len(content)) + content)
    content = 'a猫'.encode()
    node = dict(depth=0, kind='string', name='', value=binary(content), span=None)
    ordered = dict(envelope, change=dict(ordered=dict(path=[], parts=[], nodes=[node])))
    ordered_wire = (b'DORDER01' + prefix + struct.pack('<QQHII', 1, 0, 0, 1, 0)
                    + struct.pack('<IBII', 0, 4, 0, len(content)) + content + bytes(1))
    lineage = dict(profile='versioned', merge_epoch='1', base_revision='0',
                   parent_revision=None, replica=None, raw_span=None)
    causal_lineage = dict(lineage, profile='causal_crdt', replica=dict(id=replica, epoch='1', sequence='1', preceding_sequence='0'))
    prepared = dict(definition=definition, document=document, lineage=causal_lineage, operations=len(edits), payload=binary(causal_wire))
    ordered_proposal = dict(prepared, lineage=lineage, operations=1, payload=binary(ordered_wire))

    def decode(proposal, limit=1024):
        return dict(decode=dict(proposal=proposal, byte_limit=limit))

    valid = [(dict(prepare=causal), dict(prepared=prepared)), (decode(prepared), dict(change=causal)),
             (dict(prepare=ordered), dict(prepared=ordered_proposal)), (decode(ordered_proposal), dict(change=ordered))]
    corrupt_float = bytearray(causal_wire)
    float_offset = causal_wire.index(b'float') + len(b'float') + struct.calcsize('<HBI')
    struct.pack_into('<d', corrupt_float, float_offset, float('inf'))
    invalid = [dict(prepare=dict(causal, definition='0'*64)), dict(prepare=dict(causal, base_revision='-1')),
               decode(dict(prepared, operations=1)), decode(dict(prepared, document='42'*16)),
               decode(dict(prepared, lineage=dict(causal_lineage, merge_epoch='2'))),
               decode(dict(prepared, payload=binary(causal_wire[:-1]))), decode(prepared, 10),
               decode(dict(prepared, payload=binary(corrupt_float))),
               decode(dict(ordered_proposal, payload=binary(b'SDC1' + ordered_wire[4:]))),
               decode(dict(ordered_proposal, payload=binary(ordered_wire + bytes(1))))]
    actions = [action for action, _ in valid] + invalid
    replies = host_messages(host, config, [dict(document_codec=action) for action in actions])
    for (_, expected), reply in zip(valid, replies[:len(valid)], strict=True):
        assert reply == {'status': 0, 'value': expected}, (reply, expected)
    assert all(reply['status'] != 0 for reply in replies[len(valid):]), replies[len(valid):]
    if native:
        for action, reply in zip(actions, replies, strict=True):
            data = json.dumps(action).encode()
            try:
                actual = dict(status=0, value=native.call('station_document_codec', data, len(data)))
            except TransitError as err:
                actual = dict(status=err.status, value=err.detail)
            assert actual == reply, (actual, reply)
    print('Direct Document codecs: causal and ordered canonical bytes, bounded decode and malformed native/port parity passed.')


def run(host, library=None):
    with tempfile.TemporaryDirectory(prefix='station-local-codecs-') as temporary:
        config = Path(temporary) / 'host.json'
        config.write_text(json.dumps({'local_codec': True}))
        frame = {'frame': {'kind': 1, 'correlation': '0', 'payload': b'TSC\x01\x02'.hex()}}
        # A missing or foreign definition cannot unlock a later command on this port.
        for prefix in ([], [{'hello': {}}], [{'hello': {'definition': '0' * 64}}], [{'hello': {'definition': '0'}}]):
            result = subprocess.run([host, config], input=''.join(json.dumps(v) + '\n' for v in [*prefix, frame]),
                                    text=True, capture_output=True, timeout=15, check=True)
            replies = [json.loads(line) for line in result.stdout.splitlines()]
            assert len(replies) == len(prefix) + 1 and all(r['status'] != 0 for r in replies)
            assert replies[-1] == {'status': 10, 'value': None}
        requests = [frame, {'prepare': {'kind': 6, 'seed_file': '/missing-never-read.key', 'document': '{}'}},
                    {'call': '{}'}, {'behavior': {'inspect': {}}}]
        responses = host_messages(host, config, requests)
        assert responses[0] == {'status': 0, 'value': (b'STN1\x01' + bytes(8) + b'TSC\x01\x02').hex()}
        assert all(response == {'status': 13, 'value': None} for response in responses[1:])
        fixture = json.loads((ROOT / 'packages/zig/transit-station-http/src/admission-fixtures.json').read_text())
        release = json.loads((ROOT / 'packages/zig/transit-station-http/src/release-fixtures.json').read_text())
        followup = json.loads((ROOT / 'packages/zig/transit-station-http/src/followup-fixtures.json').read_text())
        request = {key: value for key, value in fixture['request'].items() if key != 'body_bytes'}
        actions = [
            {'prepare': {'resource': 8, 'namespace': str(2**64-1), 'request': request,
                'body': fixture['body'], 'endpoint_revision': '7', 'reconcile_before_ms': 9000, 'max_attempts': 2}},
            {'outcome': fixture['outcome']}, {'outcome': fixture['rejection']},
            {'release': {'resource': 7, 'exchange': str(2**64-1)}},
            {'released': release['reply']},
            {'outcome': release['reply']},
            {'followup': {'resource': 7, 'parent': str(2**64-1), 'reason': 'retry', 'reference': fixture['reference']}},
            {'followup': {'resource': 7, 'parent': '0', 'reason': 'retry', 'reference': fixture['reference']}},
            {'followup': {'resource': 7, 'parent': str(2**64), 'reason': 'retry', 'reference': fixture['reference']}},
            {'followup': {'resource': 7, 'parent': '1', 'reason': 'retry', 'reference': fixture['reference'][:-2]}},
            {'outcome': fixture['outcome'][:-2]},
            {'released': release['reply'][:-2]},
            {'released': release['request']},
            {'release': {'resource': 7, 'exchange': '0'}},
            {'prepare': {'resource': 8, 'namespace': str(2**64), 'request': request,
                'body': '', 'endpoint_revision': '7', 'reconcile_before_ms': 9000}},
        ]
        responses = host_messages(host, config, [{'http_codec': action} for action in actions])
        prepared = responses[0]['value']['prepared']
        assert responses[0]['status'] == 0 and prepared['reference'] == fixture['reference']
        assert bytes.fromhex(prepared['metadata']).decode() == fixture['metadata']
        assert responses[1]['status'] == 0
        assert responses[1]['value']['outcome']['exchange'] == str(2**64-1)
        assert responses[1]['value']['outcome']['status'] == 200
        assert responses[2]['status'] == 0 and responses[2]['value']['rejected']['reason'] == 'denied'
        assert responses[3] == {'status': 0, 'value': {'release': release['request']}}
        assert responses[4] == {'status': 0, 'value': {'released': {'resource': 7, 'exchange': str(2**64-1)}}}
        assert responses[5] == responses[4]
        assert responses[6] == {'status': 0, 'value': {'followup': followup['request']}}
        assert all(r['status'] == 1 for r in responses[7:])
        if library:
            # The generated ABI declares the exact same implementation as the port.
            from harness.abi_support import _Library, TransitError
            directory = Path(temporary) / 'lib'
            directory.mkdir()
            (directory / 'libtransit_station.so').symlink_to(Path(library).resolve())
            native = _Library(directory, 'station')
            for action, expected in zip(actions, responses, strict=True):
                data = json.dumps(action).encode()
                try:
                    actual = {'status': 0, 'value': native.call('station_http_codec', data, len(data))}
                except TransitError as error:
                    actual = {'status': error.status, 'value': error.detail}
                assert actual == expected, (actual, expected)
        # RPC uses independent binary fixtures through the same public native
        # and isolated port boundary, with no authority endpoint or credential.
        base = ROOT / 'packages/zig/transit-station-grpc/src/fixtures'
        request_fixture = json.loads((base / 'request.json').read_text())
        service = json.loads((base / 'service.json').read_text())
        provenance = json.loads(request_fixture['metadata'])
        entries = []
        for item in provenance['metadata']:
            value = item['value']
            if 'literal_hex' in value:
                value = {'literal': value['literal_hex']}
            else:
                value = {'secret': {**value['secret'], 'version': str(value['secret']['version'])}}
            entries.append({'name': item['name'], 'value': value})
        request = {'method': {'path': provenance['method'], 'shape': provenance['shape'],
            'descriptor_digest': provenance['descriptor_digest']}, 'metadata': entries}
        reference = bytearray.fromhex(request_fixture['reference_hex'])
        # Deadlines are safe JSON counters at the foreign boundary. Other full
        # width identities use decimal strings. The wire fixture stays u64.
        reference[100:108] = (9000).to_bytes(8, 'little')
        actions = [
            {'prepare': {'resource': 2**53-1, 'namespace': str(2**64-1), 'request': request,
                'messages': request_fixture['messages_hex'], 'endpoint_revision': str(2**64-1),
                'reconcile_before_ms': 9000, 'max_attempts': 2**32-1}},
            {'outcome': service['outcome_ok_hex']},
            {'outcome': service['outcome_unknown_hex']},
            {'outcome': service['rejection_hex']},
            {'release': {'resource': 7, 'exchange': str(2**64-1)}},
            {'released': service['released_hex']},
            {'followup': {'resource': 7, 'parent': str(2**64-1), 'reference': request_fixture['reference_hex']}},
            {'followup': {'resource': 7, 'parent': '0', 'reference': request_fixture['reference_hex']}},
            {'outcome': service['outcome_ok_hex'][:-2]},
            {'released': service['release_hex']},
            {'prepare': {'resource': 8, 'namespace': '01', 'request': request,
                'messages': [], 'endpoint_revision': '7', 'reconcile_before_ms': 9000}},
            {'descriptor': {'bytes': '0affffffffff0f', 'method': provenance['method']}},
        ]
        responses = host_messages(host, config, [{'grpc_codec': action} for action in actions])
        prepared = responses[0]['value']['prepared']
        assert prepared['reference'] == reference.hex(), (prepared['reference'], reference.hex())
        assert bytes.fromhex(prepared['metadata']).decode() == request_fixture['metadata']
        assert prepared['batch'] == request_fixture['batch_hex']
        assert responses[1]['value']['outcome']['status'] == 0
        assert responses[1]['value']['outcome']['reference'] is not None
        assert responses[2]['value']['outcome']['status'] is None
        assert responses[2]['value']['outcome']['reference'] is None
        assert responses[2]['value']['outcome']['exchange'] == str(2**64-1)
        assert responses[3]['status'] == 0 and responses[3]['value']['rejected']['reason'] == 'denied'
        assert responses[4] == {'status': 0, 'value': {'release': service['release_hex']}}
        assert responses[5] == {'status': 0, 'value': {'released': {'resource': 7, 'exchange': str(2**64-1)}}}
        assert responses[6] == {'status': 0, 'value': {'followup': service['followup_hex']}}
        assert all(r['status'] == 1 for r in responses[7:]), responses[7:]
        if library:
            for action, expected in zip(actions, responses, strict=True):
                data = json.dumps(action).encode()
                try:
                    actual = {'status': 0, 'value': native.call('station_grpc_codec', data, len(data))}
                except TransitError as error:
                    actual = {'status': error.status, 'value': error.detail}
                assert actual == expected, (actual, expected)
        connector_diagnostics(host, config, native if library else None)
        admission_diagnostics(host, config, native if library else None)
        document_codecs(host, config, native if library else None)
        seed = Path(temporary) / 'test.key'
        seed.write_text('00' * 32)
        activation = {'realm': 72, 'principal': 1, 'pid': 1, 'generation': 1, 'association': 'data'}
        for profile in ({'local_codec': True},
                        {'url': 'http://127.0.0.1:1'}):
            config.write_text(json.dumps(profile))
            with subprocess.Popen([host, config], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL) as child:
                child.stdin.write(b'{"shutdown":{}}\n'); child.stdin.flush()
                assert child.wait(timeout=5) == 0
                assert json.loads(child.stdout.readline()) == {'status': 0, 'value': {'closed': True}}
                assert child.stdout.read() == b''
        for invalid in ({}, {'url': 'http://127.0.0.1:1', 'growing_server': activation}, {'url': 'http://127.0.0.1:1', 'seed_file': str(seed), 'server': activation},
                        {'local_codec': True, 'url': 'http://127.0.0.1:1'},
                        {'local_codec': True, 'seed_file': '/missing-never-read.key'}):
            config.write_text(json.dumps(invalid))
            rejected = subprocess.run([host, config], input='', text=True, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, timeout=10)
            assert rejected.returncode != 0 and rejected.stdout == ''
    print('Station local codecs: shared framing and HTTP/RPC/Document fixtures, full-width IDs, malformed rejection, no authority/credentials, native/port parity and shutdown passed.')


if __name__ == '__main__': run(*sys.argv[1:])
