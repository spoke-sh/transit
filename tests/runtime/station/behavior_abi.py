"""Drive scoped callbacks through both installed bindings and recover with an independent owner."""
import base64
import json
from pathlib import Path
import subprocess
import sys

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


def qualify(library, host, board, caller, profile, url, restart, *, browser=False):
    root = profile.parent
    seed = root / 'caller.seed'
    seed.touch(mode=0o600)
    seed.write_text('1d' * 32)
    for case in ('small', 'large', 'dispatch'):
        def phase(name):
            subprocess.run([caller, url, 'station-transaction-' + name + '-' + case, str(profile)], check=True, timeout=180)
        phase('setup')
        binding = json.loads(Path(f'{profile}.station-{case}.binding').read_text())
        actor = binding['actor']
        conn = actor['connection']
        client = Native(library, url, conn, seed_byte=29) if case == 'small' else Port(host, root, url, conn)
        try:
            call = client.behavior
            assert call(dict(bind=binding)) == {'done': {}}
            assert call({'inspect': {}})['state']['completed'] == '0'
            event = call(dict(open='block_input'))['ready']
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
                result = call(dict(finish=scope))['result']
                refusal(call, dict(finish=scope), 13)
                for _ in range(16):
                    if result != 'recovering': break
                    result = call(dict(open='block_input'))['result']
                assert result == 'committed' and call({'inspect': {}})['state']['completed'] == '1'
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
        if case == 'small':
            from interfaces.board.station_actor import exercise
            phase('viewer')
            exercise(board, root, url, actor, lambda: phase('ungrant'), browser=browser)
    print('Installed Station C ABI and port: scoped KV/Table writes, original input and output, fenced scope, host loss and node replacement passed.')


if __name__ == '__main__':
    node, caller, library, host, board = map(lambda path: str(Path(path).resolve()), sys.argv[1:6])
    run(node, caller, 'station-transaction', station_case=lambda *args: qualify(library, host, board, *args, browser="--browser" in sys.argv[6:]))
