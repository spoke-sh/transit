"""Signed operator calls and the shared two-editor recovery schedule."""
from contextlib import contextmanager
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading

from interfaces.installation.server_application_faults import ExistingKey, native, post


class Policy:
    """Public root authorization changes for this isolated installation."""
    def __init__(self, fixture):
        self.fixture = fixture
        self.key = ExistingKey(fixture.root, fixture.installation / 'root.seed')

    def query(self, kind):
        fixture = self.fixture
        return post(fixture.config['ports']['node'], '/v1/query',
                    native(self.key, fixture.config['realm'], 0, kind), retry_unavailable=True, host=getattr(fixture, 'node_host', '127.0.0.1'))

    def inspect(self, kind):
        return self.query(dict(authorization=dict(role=None, kind=kind)))['body']['authorization']

    def submit(self, body):
        fixture = self.fixture
        seq = self.query(dict(capabilities={}))['principal_sequence'] + 1
        signed = native(self.key, fixture.config['realm'], 0, body, seq)
        return post(fixture.config['ports']['node'], '/v1/command', signed, retry_unavailable=True, host=getattr(fixture, 'node_host', '127.0.0.1'))['position']

    def command(self, action):
        return self.submit(dict(authorization=action))

    def change(self, action):
        return self.change_receipt(action)['created_id']

    def change_receipt(self, action):
        original = self.command(dict(begin=dict(expected_revision=self.inspect(dict(identity={}))['revision'],
                                                role=None, action=action)))
        for _ in range(128):
            observed = self.inspect(dict(change=original))['body']['change']
            if observed['status'] == 'ready':
                self.command(dict(publish=original))
                published = self.inspect(dict(change=original))['body']['change']
                assert published['status'] == 'published'
                return published
            assert observed['status'] == 'preparing', observed
            self.command(dict(advance=original))
        raise AssertionError('Authorization change did not finish')

    def grant(self, obj, role, rights):
        self.change(dict(grant=dict(object=obj, grantee=role, privileges=rights, grant_options=0)))

    def revoke(self, obj, role, rights):
        self.change(dict(revoke_privileges=dict(object=obj, grantee=role, privileges=rights,
                                               grant_option_only=False, behavior='restrict')))


@contextmanager
def lost_acceptance(port, operation, *, listen='127.0.0.1', destination='127.0.0.1'):
    """Forward one original apply, then disconnect after the real receipt."""
    receipts = []
    class Relay(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass
        def do_POST(self):
            body = self.rfile.read(int(self.headers['Content-Length']))
            conn = HTTPConnection(destination, port, timeout=15)
            try:
                conn.request('POST', self.path, body=body, headers={'Content-Type': 'application/json'})
                response = conn.getresponse()
                data = response.read()
                mutation = json.loads(body).get('action', {}).get('document_data', {}).get('apply', {}).get('work', {}).get('mutation')
                if mutation and mutation['operation']['operation'] == operation and response.status == 200:
                    receipt = json.loads(data)['result']['document_data']['receipt']['mutation']
                    assert receipt['mutation'] == mutation
                    receipts.append(receipt)
                    self.close_connection = True
                    return
                self.send_response(response.status)
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            finally:
                conn.close()
    with ThreadingHTTPServer((listen, 0), Relay) as proxy:
        worker = threading.Thread(target=proxy.serve_forever, kwargs={'poll_interval': .05})
        worker.start()
        try:
            yield f'http://{listen}:{proxy.server_port}', receipts
        finally:
            proxy.shutdown()
            worker.join(timeout=5)
            assert not worker.is_alive()


def create_login(policy, name, principal, public_key):
    role = policy.change(dict(create_role=dict(name=name.encode().hex(), login=True, create_role=False)))
    policy.change(dict(bind_credential=dict(principal=principal, role=role, public_key=public_key, pid=None)))
    return role


def editor_result(result, command, pages, error):
    if error:
        assert result.returncode != 0 and 'error:' in result.stderr, (command, result.stdout, result.stderr)
        return None
    assert result.returncode == 0, (command, result.stderr)
    values = [json.loads(line) for line in result.stdout.splitlines()]
    if pages:
        return values
    value, = values
    return value


def dot(replica, sequence, ordinal):
    return dict(replica=[replica] * 16, sequence=sequence, ordinal=ordinal)


def title(value, observed=()):
    return dict(field='title', observed=list(observed), value=dict(kind='string', bytes=value))


def insert(body, value, after=None, offset=0):
    return dict(object=body, sequence=dict(insert=dict(span=after or dot(0, 0, 0), offset=offset)),
                value=dict(kind='string', bytes=value))


def edit(epoch, base, sequence, *edits):
    return dict(prepare=dict(epoch=epoch, base_revision=base, sequence=sequence, edits=edits))


def schedule(invoke, restart, revoke, restore, lose_reply):
    def submit(role, op, change):
        assert invoke(role, op, change)['prepared'] == op
        return invoke(role, op, 'publish')['receipt']['mutation']
    def data(value):
        return bytes(value['data'][:value['len']])
    body = dot(1, 1, 1)
    first = dot(1, 1, 2)
    seed = submit('left', 101, edit(1, 0, 1, title('Notes'), dict(field='body', value=dict(kind='text')),
                                    insert(body, 'A')))
    assert seed['accepted_revision'] == 1
    # Both proposals freeze the same observed title and text before either editor publishes.
    left = edit(1, 1, 2, title('Left', [dot(1, 1, 0)]), insert(body, 'a', first, 1))
    right = edit(1, 1, 1, title('Right', [dot(1, 1, 0)]), insert(body, '🙂', first, 1))
    assert invoke('left', 102, left)['prepared'] == 102
    assert submit('right', 201, right)['accepted_revision'] == 2
    with lose_reply(102) as (endpoint, delivered):
        invoke('left', 102, 'publish', service=endpoint, error=True)
        assert len(delivered) == 1
    restart()
    revoke()
    invoke('left', 102, 'observe', error=True)
    restore()
    receipt = invoke('left', 102, 'observe')['receipt']['mutation']
    assert receipt == delivered[0] and receipt['accepted_revision'] == 3 and receipt['unresolved_conflicts'] == 1
    assert invoke('left', 102, 'publish')['receipt']['mutation'] == receipt
    pin = invoke('right', 202, dict(pin=3))['receipt']['read']
    pages = invoke('right', 202, dict(field=dict(pin=202, path=['title'])), pages=True)
    assert all(p['status'] == 'conflict' and p['alternatives'] == 2 for p in pages)
    assert {data(p['data']).decode() for p in pages} == {'Left', 'Right'} and pages[-1]['cursor']['complete']
    text = invoke('right', 202, dict(text=dict(pin=202, path=['body'])), pages=True)
    assert b''.join(data(p['part']['text']) for p in text if 'text' in p['part']).decode() == 'Aa🙂'
    assert text[-1]['cursor']['complete']
    accepted = invoke('right', 202, dict(accepted_change=202))['accepted_change']['mutation']
    assert accepted['receipt'] == receipt and accepted['receipt']['accepted'] == pin['cut']['accepted']
    changed = submit('left', 103, edit(1, 3, 3, title('Resolved', [dot(1, 2, 0), dot(2, 1, 0)])))
    assert changed['accepted_revision'] == 4 and changed['unresolved_conflicts'] == 0
    # Save a disconnected edit in the old epoch before explicitly closing its merge window.
    assert invoke('right', 203, edit(1, 4, 2, title('late')))['prepared'] == 203
    head = invoke('left', 103, 'head')['head']['live']['cut']
    checkpoint = invoke('left', 104, dict(checkpoint=head))['receipt']['checkpoint']['cut']
    assert checkpoint['merge_epoch'] == 2 and checkpoint['retained_from'] == 4
    invoke('right', 203, 'publish', error=True)
    sync = invoke('right', 203, 'resynchronize')['resynchronize']
    assert sync['head']['live']['cut'] == checkpoint and sync['predecessor'] is None
    assert invoke('right', 202, dict(accepted_change=202))['accepted_change']['mutation'] == accepted
    assert invoke('right', 204, dict(release=202))['receipt']['read_release']['release']['read']['owner'] == pin['request']['operation']
    invoke('right', 202, dict(accepted_change=202), error=True)
    removed = invoke('left', 105, dict(delete=checkpoint))['receipt']['deletion']
    assert removed['deleted_revision'] == 5
    assert invoke('right', 203, 'head')['head']['deleted']['deleted_revision'] == 5
    assert invoke('left', 102, 'observe')['receipt']['mutation'] == receipt
    print('Two editors recovered the original accepted edit, concurrent title and Unicode text, checkpoint and deletion.', flush=True)
