"""Inspect direct Document heads through an installed Board and revoke the reader."""
import ctypes
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

from runner.paths import ROOT
from interfaces.installation.board_workbench import qualify_documents
from interfaces.installation.server_board import Board


def run(binary, browser=False):
    assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
    fixture = Board(binary, binary, binary, binary)
    fixture.config['executables'] = {}
    fixture.path.write_text(json.dumps(fixture.config))
    success = False
    try:
        fixture.start()
        fixture.ready()
        bootstrap = json.loads((fixture.installation / 'board.json').read_text())['workbench']['catalog']
        account = fixture.installation / 'sql/accounts' / fixture.console_config()['account']
        connection = dict(bootstrap['connection'])
        connection['scope'] = dict(connection['scope'], catalog=int(connection['scope']['catalog']))
        connection['branch'] = int(connection['branch'])
        definition = fixture.record()['definition']

        def request(route, action, expected=200):
            return json.loads(fixture.request('/api/v1/' + route,
                {'Origin': fixture.board_url, 'Content-Type': 'application/json'},
                method='POST', body=json.dumps(dict(definition=definition, action=action)).encode(), expected=expected))

        selected = qualify_documents(fixture, definition, connection, account / 'table.seed', request)
        command = {'revoke': connection['principal']}
        if browser:
            # Only this marker directory is shared with Playwright. The fixture
            # holds the administrator's key and changes the real signed grant.
            marker = fixture.root / 'inspection-displayed'
            with subprocess.Popen(['vp', 'exec', '--filter', '@transit/board-web', 'playwright', 'test',
                                   'document.spec.ts'], cwd=ROOT, env=dict(os.environ,
                                   BOARD_TEST_URL=fixture.board_url, BOARD_DOCUMENT_DISPLAYED=str(marker))) as child:
                try:
                    deadline = time.monotonic() + 100
                    while not marker.exists():
                        assert child.poll() is None and time.monotonic() < deadline, 'Document view did not appear'
                        time.sleep(.05)
                    fixture.revoke(command)
                    assert child.wait(timeout=90) == 0
                finally:
                    if child.poll() is None:
                        child.terminate()
        else:
            fixture.revoke(command)
        denied = request('catalog', dict(document_head=selected), 403)
        assert denied['err'] == 'Forbidden' and 'document_head' not in denied
        success = True
        print('Installed Document heads: live, deleted, absent and current grant revocation passed.', flush=True)
    finally:
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)
        else:
            print(f'Document Board evidence retained at {fixture.root}', file=sys.stderr)


if __name__ == '__main__':
    run(Path(sys.argv[1]).resolve(), browser='--browser' in sys.argv[2:])
