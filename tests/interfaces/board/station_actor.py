"""Read Station actor bindings through an independently credentialed Board."""
import json
from contextlib import closing, contextmanager
from http.client import HTTPConnection
import os
import subprocess
from runner.paths import ROOT
import urllib.request
from harness.services import free_port, wait_ready


@contextmanager
def viewer(board, root, url, actor):
    port = free_port()
    origin = f'http://127.0.0.1:{port}'
    seed = root / 'actor-viewer.seed'
    seed.touch(mode=0o600)
    seed.write_text('30' * 32)
    connection = dict(actor['connection'], principal=7423)
    # Board's SQL/catalog connection uses the native realm/resource subject and
    # decimal strings only for the lossless data identifiers.
    connection = dict(scope=dict(connection['scope'], realm=int(connection['scope']['realm']),
                                 resource=int(connection['scope']['resource'])), branch=connection['branch'],
                      principal=7423, audience=int(connection['audience']), role=None)
    inspector = root / 'board-inspector.seed'
    inspector.touch(mode=0o600)
    inspector.write_text('0c' * 32)
    config = dict(upstream=url, realm=42, principal=104, seed_file=str(inspector), public_origin=origin,
                  port=port, request_timeout_ms=5000, upstream_timeout_ms=1500,
                  workbench=dict(catalog=dict(seed_file=str(seed), connection=connection)))
    path = root / 'board-actor.json'
    path.write_text(json.dumps(config))
    def read(route, body, expected=200):
        with closing(HTTPConnection('127.0.0.1', port, timeout=10)) as client:
            client.request('POST', route, json.dumps(body),
                           {'Origin': origin, 'Content-Type': 'application/json'})
            response = client.getresponse()
            value = json.loads(response.read())
        assert response.status == expected, (response.status, value)
        return value

    with (root / 'actor-board.log').open('w') as log:
        child = subprocess.Popen([board, str(path)], stdout=log, stderr=log)
        try:
            wait_ready(urllib.request.build_opener(urllib.request.ProxyHandler({})), child, origin + '/health')
            yield origin, read
        finally:
            if child.poll() is None: child.terminate()
            child.wait(timeout=15)


def exercise(board, root, url, actor, revoke, *, browser=False):
    request = dict(definition=actor['definition'], pid=str(actor['pid']),
                   control=dict(named=dict(namespace=1, name='actor_control_small')), expected=None)

    with viewer(board, root, url, actor) as (origin, fetch):
        def read(body, expected=200):
            return fetch('/api/v1/station/actor', body, expected)
        observed = read(request)
        assert observed['pid'] == request['pid'] and observed['control'] == actor['control']
        assert observed['progress']['completed'] == '1' and observed['activation']['generation'] == '2'
        for name in ('inbox', 'journal', 'outbox'):
            cut = observed[name] if name == 'journal' else observed[name]['cut']
            assert cut['target'] == actor[name] and int(cut['next']) >= 1
        selected = read(dict(request, inbox_offset='0', outbox_offset='0', journal_group='31'))
        inbox = selected['inbox']
        assert inbox['terminal'] == '1' and inbox['active'] == '0'
        assert inbox['item']['offset'] == '0' and inbox['item']['state'] == 'acked'
        assert int(inbox['item']['attempts']) >= 1 and inbox['item']['expires_ms'] is None
        assert selected['outbox']['item']['offset'] == '0' and selected['journal_group'] is None
        read(dict(request, journal_group='0'), 400)
        assert read(dict(request, expected=observed['actor']))['actor'] == observed['actor']
        read(dict(request, expected='00' * 32), 409)
        if browser:
            subprocess.run(['vp', 'exec', '--filter', '@transit/board-web', 'playwright', 'test', 'station-actor.spec.ts'],
                           cwd=ROOT, env=dict(os.environ, BOARD_TEST_URL=origin, BOARD_ACTOR_PID=request['pid'],
                                              BOARD_ACTOR_DIGEST=observed['actor']), check=True, timeout=150)
        revoke()
        read(request, 403)
    print('Board actor: independent read grants, three declared logs, recovered activation, exact digest and revoked access passed.')
