"""Drive scoped callbacks through both installed bindings and recover with an independent owner."""
import argparse
import base64
import json
from pathlib import Path
import subprocess

from catalog.tables.catalog_abi import Native, Port
from query.unified.unified_abi import Failure
from storage.tables.direct_table_service import run


def binary(value):
    return dict(base64=base64.b64encode(value).decode())


def refusal(call, action, status):
    try:
        call(action)
    except Failure as error:
        assert error.status == status, (error.status, error.detail)
    else:
        raise AssertionError('Foreign or expired behavior scope was accepted')


def malformed_input(library, host, caller, profile, url, restart):
    """A malformed authenticated Queue row never reaches a host callback."""
    root = profile.parent
    seed = root / 'caller.seed'
    seed.touch(mode=0o600)
    seed.write_text('1d' * 32)
    def phase(name):
        subprocess.run([caller, url, f'station-transaction-{name}-malformed', profile], check=True, timeout=180)
    phase('setup')
    base = f'{profile}.station-malformed'
    binding = json.loads(Path(base + '.binding').read_bytes())
    connection = binding['actor']['connection']
    records = []
    for index in range(2):
        client = Native(library, url, connection, seed_byte=29) if index == 0 else Port(host, root, url, connection)
        try:
            assert client.behavior({'bind': binding}) == {'done': {}}
            for _ in range(16):
                response = client.behavior({'open': 'block_input'})
                if response != {'result': 'recovering'}:
                    break
            assert response == {'result': 'blocked'}, response
            state = client.behavior({'inspect': {}})['state']
            assert state['blocked'] and state['completed'] == '0'
        finally:
            client.close()
        phase('blockedinput')
        records.append(json.loads(Path(base + '.blocked').read_bytes()))
        restart()
    phase('recover')
    phase('verify')
    return dict(blocked_observations=len(records), input_unchanged=records[0] == records[1],
                state_unchanged=records[0]['completed'] == records[1]['completed'] == 0,
                consumed_inputs=records[-1]['completed'])


def qualify(library, host, board, caller, profile, url, restart, *, browser=False, documents=False):
    root = profile.parent
    seed = root / 'caller.seed'
    seed.touch(mode=0o600)
    seed.write_text('1d' * 32)
    cases = ('decision', 'exception') if documents else ('small', 'large', 'dispatch', 'decision', 'exception', 'stop', 'poison')
    for case in cases:
        def phase(name):
            subprocess.run([caller, url, 'station-transaction-' + name + '-' + case, str(profile)], check=True, timeout=180)
        phase('setup')
        binding = json.loads(Path(f'{profile}.station-{case}.binding').read_text())
        actor = binding['actor']
        conn = actor['connection']
        client = Native(library, url, conn, seed_byte=29) if case in ('small', 'exception', 'poison') else Port(host, root, url, conn)
        try:
            call = client.behavior
            assert call(dict(bind=binding)) == {'done': {}}
            assert call({'inspect': {}})['state']['completed'] == '0'
            event = call(dict(open='stop' if case == 'stop' else 'block_input'))['ready']
            scope = event['scope']
            assert event['claim_turn'] == scope['turn']
            stale = dict(scope, generation=str(int(scope['generation']) + 1))
            refusal(call, dict(finish=stale), 5)
            other_handle = bytes(octet ^ 1 for octet in bytes.fromhex(scope['handle'])).hex()
            refusal(call, dict(fail=dict(scope, handle=other_handle)), 5)
            refusal(call, {'inspect': {}}, 9)
            def apply(work):
                return call(dict(apply=dict(scope=scope, work=work)))
            body = bytes([255]) * 1024 if case == 'large' else bytes((i*31+7)%256 for i in range(128))
            assert event['kind'] == 'cast' and event['correlation'] == '0' and event['input'] == binary(body)
            assert apply(dict(get=binary(b'value'))) == dict(value=None)
            keys = (b'value', b'two', b'three', b'four', b'five', b'six') if case == 'large' else (b'value',)
            for key in keys:
                assert apply(dict(put=dict(key=binary(key), value=binary(body)))) == {'done': {}}
            if case == 'dispatch':
                client.crash()
            else:
                key = dict(field=dict(name='id', type={'int64': {}}, nullable=False, optional=False, max_characters=None), cell=dict(value=dict(atom=dict(signed='42'))))
                assert apply(dict(read_table=[key])) == dict(row=None)
                sql = 'INSERT INTO ' + actor['table_name'] + ' (id) VALUES ($1)'
                assert apply(dict(table=dict(sql=sql, parameters=[dict(type={'int64': {}}, atom=dict(signed='42'))]))) == {'done': {}}
                row = apply(dict(read_table=[key]))['row']
                assert len(row) == 1 and row[0]['cell'] == key['cell'] and row[0]['field'] == key['field']
                assert apply(dict(journal=binary(b'handled'))) == {'done': {}}
                assert apply(dict(emit=binary(body))) == {'done': {}}
                if case in ('decision', 'exception'):
                    for octet in ('0d', '0e'):
                        document = octet * 16
                        assert apply(dict(document_head=document)) == {'document_head': None}
                        root_dot = dict(replica='00' * 16, sequence='0', ordinal=0)
                        change = dict(definition=actor['definition'], document=document, merge_epoch='1', base_revision='0',
                                      byte_limit=65536, change=dict(causal=dict(replica='2a' * 16, sequence='1',
                                          edits=[dict(object=root_dot, field='status', observed=[], value=dict(string='handled'))])))
                        assert apply(dict(document_change=change)) == {'done': {}}
                        cut = apply(dict(document_head=document))['document_head']['live']['cut']
                        assert cut['accepted_revision'] == '1' and cut['target']['document'] == document
                        if octet == '0e':
                            assert apply(dict(document_delete=cut)) == {'done': {}}
                            assert apply(dict(document_head=document))['document_head']['deleted']['deleted_revision'] == '2'
                if case == 'poison':
                    try:
                        apply(dict(get=binary(bytes(1025))))
                    except Failure as error:
                        assert error.detail == {'err': 'TablePayloadTooLarge', 'protocol_error': None}, error.detail
                    else:
                        raise AssertionError('An oversized KV read did not poison the callback')
                if case == 'stop':
                    try:
                        call(dict(fail=scope))
                    except Failure as error:
                        assert error.detail['err'] == 'HandlerStopped', error.detail
                    else:
                        raise AssertionError('An explicit stop reported completion')
                    assert call({'inspect': {}})['state']['completed'] == '0'
                else:
                    result = call({'fail' if case == 'exception' else 'finish': scope})['result']
                    for _ in range(16):
                        if result != 'recovering': break
                        result = call(dict(open='block_input'))['result']
                    blocked = case in ('exception', 'poison')
                    assert result == ('blocked' if blocked else 'committed'), (case, result)
                    head = call({'inspect': {}})['state']
                    assert head['completed'] == ('0' if blocked else '1') and head['blocked'] == blocked
                refusal(call, dict(finish=scope), 13)
                if case == 'large':
                    release = dict(release_input=event['claim_turn'])
                    closed = call(release)['released']
                    assert closed['release']['claim']['claim']['target'] == actor['inbox']
                    assert call(release)['released'] == closed
        finally:
            client.close()
        restart()
        phase('recover')
        if case == 'large':
            phase('admit')
            restart()
        phase('verify')
        restart()
        phase('verify')
        if board is not None and case == 'small':
            from interfaces.board.station_actor import exercise
            phase('viewer')
            exercise(board, root, url, actor, lambda: phase('ungrant'), browser=browser)
    print('Installed Station C ABI and port passed ' + ', '.join(cases) + ' with independent disk recovery.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('node', 'caller', 'library', 'host'):
        parser.add_argument(name, type=Path)
    parser.add_argument('board', type=Path, nargs='?')
    parser.add_argument('--browser', action='store_true')
    parser.add_argument('--documents', action='store_true', help='run committed and aborted mixed Document turns')
    args = parser.parse_args()
    if args.browser and args.board is None:
        parser.error('--browser requires the Board executable')
    node, caller, library, host = (str(p.resolve(strict=True)) for p in (args.node, args.caller, args.library, args.host))
    board = str(args.board.resolve(strict=True)) if args.board is not None else None
    run(node, caller, 'station-transaction', station_case=lambda *fixture: qualify(library, host, board, *fixture, browser=args.browser, documents=args.documents))
