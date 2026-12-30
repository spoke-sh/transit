"""Owned fault peers for local applications; never used by the production manager."""
from runner.paths import TESTS
import ctypes
import hashlib
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

from harness.processes import children, joined
from harness.services import free_port
from interfaces.http.serving import compact


class ExistingKey:
    def __init__(self, directory, seed_file):
        self.openssl = os.environ.get('TEST_TRANSIT_OPENSSL', 'openssl')
        self.path = directory / (Path(seed_file).stem + '-proof.der')
        self.path.write_bytes(bytes.fromhex('302e020100300506032b657004220420') + bytes.fromhex(Path(seed_file).read_text().strip()))
        self.path.chmod(0o600)
        self.public = list(subprocess.check_output([self.openssl, 'pkey', '-inform', 'DER', '-in', str(self.path), '-pubout', '-outform', 'DER'])[-32:])

    def sign(self, data):
        with tempfile.NamedTemporaryFile(dir=self.path.parent) as message:
            message.write(data)
            message.flush()
            return list(subprocess.check_output([self.openssl, 'pkeyutl', '-sign', '-rawin', '-inkey', str(self.path), '-keyform', 'DER', '-in', message.name]))


def native(key, realm, principal, value, sequence=None):
    if sequence is None:
        body = dict(version=1, definition='c91aa27a48e682603e99e3017f62d3da6f1eaab3197164394cefd581c8a54908', realm=realm, principal=principal, kind=value)
        return dict(query=body, signature=key.sign(hashlib.sha256(b'transit.query.v1\0' + compact(body)).digest()))
    if 'send' in value:
        value['send'].setdefault('role', None)
    body = dict(version=1, definition='c91aa27a48e682603e99e3017f62d3da6f1eaab3197164394cefd581c8a54908', realm=realm, principal=principal, sequence=sequence, command=value)
    return dict(request=body, signature=key.sign(hashlib.sha256(b'transit.request.v1\0' + compact(body)).digest()))


def post(port, path, value, expected=200, headers=None, retry_unavailable=False):
    deadline = time.monotonic() + 15
    query = value.get('query') if isinstance(value, dict) else None
    kind = query.get('kind') if isinstance(query, dict) else None
    observation = path == '/v1/query' and isinstance(kind, dict) and len(kind) == 1 and next(iter(kind)) in ('identity', 'authorization')
    refusals = 0
    while True:
        try:
            result = exchange(port, path, value, headers)
        except (ConnectionError, TimeoutError):
            if not retry_unavailable or time.monotonic() >= deadline:
                raise
            # Opt-in callers retain this exact read or signed request. An owned
            # authority restart can close the connection before an HTTP reply.
            refusals += 1
            time.sleep(.05)
            continue
        retryable = result in ((503, b'{"err":"AuthorityUnavailable"}'), (503, b'{"err":"HttpCapacity"}'))
        # Capacity can follow acceptance on mutation routes. Extend this retry
        # only to native identity/authorization observations, never mutations.
        retryable = retryable or (observation and result == (503, b'{"err":"ControlCapacity"}'))
        if not retry_unavailable or not retryable or time.monotonic() >= deadline:
            break
        # Opt in only for pure reads or a caller-retained identical native
        # request whose exact replay is part of the proof. Never rebuild an ID.
        refusals += 1
        time.sleep(.05)
    if refusals:
        print(json.dumps(dict(profile='native_http_retry', route=path, refusals=refusals)), file=sys.stderr, flush=True)
    status, data = result
    assert status == expected, (status, data)
    return json.loads(data)


def exchange(port, path, value, headers):
    connection = HTTPConnection('127.0.0.1', port, timeout=7)
    try:
        connection.request('POST', path, compact(value), headers or {'Content-Type': 'application/json'})
        response = connection.getresponse()
        data = response.read()
        return response.status, data
    finally:
        connection.close()


def management(key, config, command, operation='probe'):
    request = dict(version=1, installation=config['installation'], realm=config['realm'], principal=config['principal'], operation=operation, command=command)
    return dict(request=request, public_key=key.public, identity=native(key, config['realm'], config['principal'], {'identity': {}}),
        signature=key.sign(hashlib.sha256(b'transit.application.v1\0' + compact(request)).digest()))


def descendants(pid):
    result = children(pid)
    for child in list(result):
        result.update(descendants(child))
    return result


def publish_evidence(path, value):
    """Publish a complete peer observation before readers see its marker name."""
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, prefix='.peer-evidence-', delete=False) as staged:
        temporary = Path(staged.name)
        json.dump(value, staged)
    try:
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def node(real, directory, args):
    """Explicit test node executable: real disk authority behind an owned peer.

    The manager owns this process group; the authority also arms parent death.
    No private Transit installation checkpoint is edited by the fault injector.
    """
    directory = Path(directory)
    source = json.loads(Path(args[0]).read_text())
    external = source['port']
    source['port'] = free_port()
    backend = directory / 'backend-node.json'
    backend.write_text(json.dumps(source))
    expected_parent = os.getpid()

    def death():
        if ctypes.CDLL(None).prctl(1, signal.SIGKILL, 0, 0, 0) != 0 or os.getppid() != expected_parent:
            os._exit(1)

    with (directory / 'backend-node.stderr').open('ab') as diagnostics:
        process = subprocess.Popen([*real, str(backend), *args[1:]], preexec_fn=death, stderr=diagnostics)
    stop = threading.Event()
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    mutex = threading.Lock()
    bootstrap_retries = 0

    class Peer(BaseHTTPRequestHandler):
        def log_message(self, *_): pass
        def do_GET(self): self.forward()
        def do_POST(self): self.forward()
        def forward(self):
            nonlocal bootstrap_retries
            body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
            if self.path == '/v1/command' and body and (directory / 'block-delivery').exists():
                request = json.loads(body)['request']
                if request['principal'] == 22 and 'deliver' in request['command']:
                    publish_evidence(directory / 'blocked-delivery.json', request)
                    self.send_response(503)
                    data = b'{"err":"AuthorityUnavailable"}'
                    self.send_header('Content-Length', str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
            if self.path == '/v1/query' and body:
                query = json.loads(body)['query']
                if query['principal'] == 22 and (directory / 'block-courier-reads').exists():
                    publish_evidence(directory / 'blocked-courier-read.json', query)
                    self.send_response(503)
                    data = b'{"err":"AuthorityUnavailable"}'
                    self.send_header('Content-Length', str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
                if query['principal'] == 0 and 'capabilities' in query['kind']:
                    capacity = directory / 'capacity-probes'
                    with mutex:
                        remaining = int(capacity.read_text()) if capacity.exists() else 0
                        if remaining:
                            capacity.write_text(str(remaining-1))
                    if remaining:
                        self.send_response(503)
                        data = b'{"err":"HttpCapacity"}'
                        self.send_header('Content-Length', str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                        return
                    unavailable = directory / 'unavailable-probe'
                    if unavailable.exists():
                        unavailable.unlink()
                        (directory / 'unavailable-probe-observed').touch()
                        self.send_response(503)
                        data = b'{"err":"AuthorityUnavailable"}'
                        self.send_header('Content-Length', str(len(data)))
                        self.end_headers()
                        self.wfile.write(data)
                        return
                    if (directory / 'unavailable-probe-observed').exists():
                        (directory / 'probe-recovered').touch()
            upstream = HTTPConnection('127.0.0.1', source['port'], timeout=4)
            try:
                # Preserve the native client's bounded admission classes.
                # Dropping the wait hint lets long polls occupy all ordinary
                # request slots and manufactures persistent read starvation.
                # These hints classify scheduling; native authorization still
                # validates every request at the real authority.
                headers = {'Content-Type': 'application/json'}
                for name in ('x-transit-control', 'x-transit-wait', 'traceparent'):
                    if (value := self.headers.get(name)) is not None:
                        headers[name] = value
                upstream.request(self.command, self.path, body, headers)
                response = upstream.getresponse()
                data = response.read()
                if self.path == '/v1/query' and body:
                    query = json.loads(body)['query']
                    if query['principal'] == 0 and 'capabilities' in query['kind'] and response.status != 200:
                        publish_evidence(directory / 'probe-rejection.json', dict(status=response.status, body=data.decode()))
                    if query['principal'] == 0 and 'capabilities' in query['kind'] and response.status == 200 and (directory / 'capacity-probes').exists() and (directory / 'capacity-probes').read_text() == '0':
                        (directory / 'capacity-recovered').touch()
                if self.path == '/v1/command' and response.status == 200:
                    envelope = json.loads(body)
                    with mutex:
                        # Saved before dropping: native receipt remains real and
                        # every replay is checked for byte/receipt equality.
                        for saved in directory.glob('dropped-*.json'):
                            frozen = json.loads(saved.read_text())
                            if body.hex() == frozen['body']:
                                assert data.hex() == frozen['receipt']
                                malformed = directory / ('malformed-' + saved.stem[8:])
                                if frozen.get('malformed_once') and not malformed.exists():
                                    malformed.touch()
                                    self.send_response(503)
                                    data = b'not-json'
                                    self.send_header('Content-Length', str(len(data)))
                                    self.end_headers()
                                    self.wfile.write(data)
                                    return
                                replay = dict(peer=os.getpid(), node=process.pid)
                                if saved.stem == 'dropped-bootstrap-spawn':
                                    bootstrap_retries += 1
                                    replay['count'] = bootstrap_retries
                                publish_evidence(directory / ('retried-' + saved.stem[8:]), replay)
                        if envelope['request']['principal'] >= 2**52 and ('turn' in envelope['request']['command'] or 'turn_with_versions' in envelope['request']['command']):
                            frozen_worker = directory / 'accepted-worker.json'
                            if not frozen_worker.exists():
                                publish_evidence(frozen_worker, envelope)
                        armed = directory / 'drop-next'
                        if armed.exists():
                            selection = json.loads(armed.read_text())
                            selected = selection['label']
                            matches = selection['command'] in envelope['request']['command'] and (selection.get('principal') is None or selection['principal'] == envelope['request']['principal']) and (selection.get('resource') is None or selection['resource'] == envelope['request']['command'][selection['command']].get('resource'))
                            if matches and 'binding_role' in selection:
                                authorization = envelope['request']['command']['authorization']
                                binding = authorization.get('begin', {}).get('action', {}).get('bind_credential', {})
                                if binding.get('role') == selection['binding_role']:
                                    selection['change'] = json.loads(data)['position']
                                    publish_evidence(armed, selection)
                                matches = selection.get('change') is not None and authorization.get('publish') == selection['change']
                            if matches:
                                frozen = dict(body=body.hex(), receipt=data.hex(), peer=os.getpid(), node=process.pid, malformed_once=selection.get('malformed_once', False))
                                publish_evidence(directory / ('dropped-' + selected + '.json'), frozen)
                                armed.unlink()
                                # Hold the reply so the test can kill management
                                # after the native commit but before its receipt.
                                release = directory / ('release-' + selected)
                                deadline = time.monotonic() + 8
                                while not release.exists() and not stop.is_set() and time.monotonic() < deadline:
                                    time.sleep(.02)
                                self.close_connection = True
                                return
                self.send_response(response.status)
                self.send_header('Content-Length', str(len(data)))
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(data)
            except (OSError, ConnectionError):
                self.close_connection = True
            except BaseException as error:
                (directory / 'peer-failure').write_text(repr(error))
                self.close_connection = True
            finally:
                upstream.close()

    server = ThreadingHTTPServer(('127.0.0.1', external), Peer)
    server.timeout = .1
    try:
        while not stop.is_set() and process.poll() is None:
            server.handle_request()
    finally:
        server.server_close()
        if process.poll() is None:
            process.terminate()
        try:
            process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)


def install_peer(fixture):
    real = [fixture.cli, '__transit_role_v1', 'node', '__test_native_node']
    wrapper = fixture.root / 'fault-node'
    wrapper.write_text('#!' + sys.executable + '\nimport sys\nsys.path.insert(0, ' + repr(str(TESTS)) + ')\nfrom interfaces.installation.server_application_faults import node\nnode(' + repr(real) + ', ' + repr(str(fixture.root)) + ', sys.argv[1:])\n')
    wrapper.chmod(0o700)
    (fixture.root / 'node-proxy.json').write_text(json.dumps([str(wrapper)]))
    fixture.path.write_text(json.dumps(fixture.config))


def wait_file(path, timeout=20):
    deadline = time.monotonic() + timeout
    while not path.exists():
        assert time.monotonic() < deadline, path
        time.sleep(.02)


def arm(fixture, command, label=None, principal=None):
    publish_evidence(fixture.root / 'drop-next', dict(command=command, label=label or command, principal=principal))


def recovered_operation(fixture, label, name):
    """Receipt-first recovery may resolve the exact request without resending it."""
    frozen = json.loads((fixture.root / f'dropped-{label}.json').read_text())
    saved = json.loads((fixture.root / f'{name}.json').read_text())
    assert saved['signed'] == json.loads(bytes.fromhex(frozen['body']))
    assert saved['receipt'] == json.loads(bytes.fromhex(frozen['receipt']))['position']


def server_delivery(fixture):
    """Only the server's courier advances outputs, including after replacement."""
    root = ExistingKey(fixture.root, fixture.installation / 'root.seed')
    realm, port = fixture.config['realm'], fixture.config['ports']['node']

    def query(kind, retry_unavailable=False):
        return post(port, '/v1/query', native(root, realm, 0, kind), retry_unavailable=retry_unavailable)

    def command(value):
        sequence = query({'capabilities': {}})['principal_sequence'] + 1
        signed = native(root, realm, 0, value, sequence)
        return post(port, '/v1/command', signed, retry_unavailable=True)['position']

    def process(pid):
        return query({'process': pid})['body']['process']

    def turn(pid, outputs=()):
        state = process(pid)
        return command({'turn': dict(pid=pid, generation=state['process']['generation'],
            input=state['input']['position'], expected_revision=state['process']['revision'],
            permit=None, views=[None]*4, current_views=[None]*4, write_view=None,
            mutations=[None]*4, blocks=[None]*16,
            outputs=[*outputs, *([None]*(4-len(outputs)))], effect=None, failed=False, authorization=None)})

    def delivered(count):
        deadline = time.monotonic() + 30
        while True:
            state = query({'process': destination}, retry_unavailable=True)['body']['process']
            if state['process']['admitted'] == count:
                return state
            assert state['process']['admitted'] < count, 'Duplicate destination admission'
            assert fixture.process.poll() is None and time.monotonic() < deadline, state
            time.sleep(.05)

    source, destination = [command({'spawn': dict(allow_collection=False, code=1,
        work_before_ms=None, settle_before_ms=None)}) for _ in range(2)]
    for pid in (source, destination):
        command({'own': dict(pid=pid, expected_generation=0, worker=0)})
    command({'send': dict(pid=source, value=b'publish'.hex())})
    # The first delivery commits before its acknowledgement disappears. The
    # live server-owned courier must retry exactly, then advance the next output.
    arm(fixture, 'deliver', 'server-delivery', 22)
    committed = turn(source, [dict(pid=destination, value=value.hex()) for value in (b'first', b'second')])
    wait_file(fixture.root / 'dropped-server-delivery.json')
    (fixture.root / 'release-server-delivery').touch()
    wait_file(fixture.root / 'retried-server-delivery')
    state = delivered(2)
    frozen = json.loads((fixture.root / 'dropped-server-delivery.json').read_text())
    output = json.loads(bytes.fromhex(frozen['body']))['request']['command']['deliver']
    assert state['input']['value'] == b'first'.hex(), state
    assert state['input']['origin']['process'] == dict(pid=source, turn=committed, output=output), state
    turn(destination)
    state = process(destination)
    assert state['input']['value'] == b'second'.hex(), state
    assert state['input']['origin']['process'] == dict(pid=source, turn=committed, output=output+1), state
    turn(destination)

    # Refuse dispatch before acceptance, kill the actual owned courier, and let
    # the server recover the same installation. The fixture never calls deliver.
    (fixture.root / 'block-delivery').touch()
    command({'send': dict(pid=source, value=b'restart'.hex())})
    original = turn(source, [dict(pid=destination, value=b'retained'.hex())])
    wait_file(fixture.root / 'blocked-delivery.json')
    blocked = json.loads((fixture.root / 'blocked-delivery.json').read_text())
    assert blocked['principal'] == 22
    assert process(destination)['process']['admitted'] == 2
    fixture.kill_role('/courier.json')
    (fixture.root / 'block-delivery').unlink()
    fixture.ready()
    state = delivered(3)
    assert state['input']['value'] == b'retained'.hex(), state
    assert state['input']['origin']['process'] == dict(pid=source, turn=original, output=blocked['command']['deliver']), state
    assert process(source)['process']['consumed'] == 2
    turn(destination)
    # Manager loss after settlement cannot create another admission or reset
    # the source's progress. Retained actor identities remain unchanged.
    fixture.stop(kill=True)
    fixture.start()
    fixture.ready()
    state = process(destination)
    assert state['process']['admitted'] == state['process']['consumed'] == 3 and state['input'] is None, state
    assert process(source)['process']['consumed'] == 2
    print('Server delivery: exact lost-reply retry, route order, original provenance, pending-role recovery and retained manager restart passed', flush=True)


def run(cli, node_binary, host, worker, operator):
    from interfaces.installation.server_applications import Applications, provision_authority
    import concurrent.futures
    import shutil
    assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
    fixture = Applications(cli, node_binary, host)
    fixture.config['executables'] = {}
    for name in ('transit-query-host', 'transit-sql-gateway', 'transit-board'):
        (fixture.root / name).unlink(missing_ok=True)
    install_peer(fixture)
    started = time.monotonic()
    success = False
    operator, worker = str(Path(operator).resolve()), str(Path(worker).resolve())
    print(f'Application fault proof: {fixture.root}', flush=True)
    owned = set()

    def stop(kill=False):
        owned.update(descendants(fixture.process.pid))
        fixture.stop(kill=kill)
        joined(owned)
        owned.clear()

    def domain(caller, mode, operation=None, *args, fail=False):
        argv = [operator, str(fixture.root / (caller + '.json')), mode]
        if operation:
            argv.append(str(fixture.root / (operation + '.json')))
        command = [*argv, *map(str, args)]
        deadline = time.monotonic() + 40
        while True:
            result = subprocess.run(command, capture_output=True, text=True, timeout=max(1, deadline-time.monotonic()))
            if fail or result.returncode == 0 or result.stderr.strip() not in (
                    'error: AuthorityUnavailable', 'error: AuthorityTimeout', 'error: HttpConnectionClosing', 'error: ConnectionRefused',
                    'error: ReadFailed', 'error: WriteFailed', 'error: ConnectionResetByPeer') or time.monotonic() >= deadline:
                break
            # As in server_applications, retry through the same public recovery
            # file. Never prepare a new operation to hide an uncertain result.
            time.sleep(.05)
        if fail:
            assert result.returncode != 0, result
            return result
        assert result.returncode == 0, result
        return json.loads(result.stdout)

    try:
        fixture.start()
        fixture.ready()
        activations = set((fixture.installation / 'activations').iterdir())
        (fixture.root / 'unavailable-probe').touch()
        wait_file(fixture.root / 'unavailable-probe-observed')
        wait_file(fixture.root / 'probe-recovered')
        assert fixture.process.poll() is None
        assert set((fixture.installation / 'activations').iterdir()) == activations, 'One unavailable read replaced live owners'
        (fixture.root / 'capacity-probes').write_text('3')
        wait_file(fixture.root / 'capacity-recovered')
        assert fixture.process.poll() is None
        assert set((fixture.installation / 'activations').iterdir()) == activations, 'Admission pressure replaced live owners'
        declaration = json.loads(subprocess.check_output([operator, 'manifest', worker], text=True))
        manifest = fixture.root / 'application.json'
        manifest.write_text(json.dumps(declaration))
        arm(fixture, 'spawn')
        fixture.app('install', '--file', manifest, '--operation', 'install')
        wait_file(fixture.root / 'dropped-spawn.json')
        stop(kill=True)
        arm(fixture, 'rotate_worker')
        fixture.start()
        fixture.ready()
        wait_file(fixture.root / 'dropped-rotate_worker.json')
        stop(kill=True)
        fixture.start()
        fixture.ready()
        ready = fixture.active()
        for label in ('spawn', 'rotate_worker'):
            wait_file(fixture.root / ('retried-' + label))
        fixture.app('retry', '--operation', 'install')
        principal = ready['roles'][0]['principal']
        for caller in ('writer', 'inspector', 'operator'):
            fixture.app('connect', '--application', 'work-items', '--caller', caller, '--output', fixture.root / (caller + '.json'))
        management_config = {key: json.loads(value) for key, value in (line.split(': ', 1) for line in fixture.management.read_text().splitlines())}
        installer = ExistingKey(fixture.root, management_config['seed_file'])
        port = fixture.config['applications']['port']
        writer = json.loads((fixture.root / 'writer.json').read_text())
        writer_key = ExistingKey(fixture.root, writer['seed_file'])
        foreign = dict(management_config, principal=writer['principal'])
        denied = management(writer_key, foreign, {'connect': {'application': 'work-items', 'caller': 'operator'}})
        assert post(port, '/applications/v1', denied, 403)['err'] == 'AccessDenied'
        assert post(port, '/applications/v1', {}, 400)['err'] == 'InvalidRequest'
        good = management(installer, management_config, {'status': {'application': 'work-items', 'after': 0}})
        changed = json.loads(json.dumps(good))
        changed['request']['installation'][0] ^= 1
        post(port, '/applications/v1', changed, 403)
        changed = dict(good, unknown=True)
        post(port, '/applications/v1', changed, 400)
        post(port, '/applications/v1', good, 403, {'Host': f'127.0.0.1:{port}', 'Origin': 'http://localhost'})
        post(port, '/applications/v1', {'padding': 'x' * 65536}, 413)
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            tasks = [pool.submit(post, port, '/applications/v1', denied, 403, retry_unavailable=True) for _ in range(20)]
            attempt = time.monotonic()
            connection = HTTPConnection('127.0.0.1', port, timeout=5)
            connection.request('GET', '/health')
            assert connection.getresponse().status == 200
            connection.close()
            latency = time.monotonic() - attempt
            assert latency < 5
            for task in tasks:
                task.result()
        profile = provision_authority(fixture, operator, {name: fixture.root / (name + '.json') for name in ('operator', 'writer', 'inspector')})
        domain('operator', 'initialize-catalog', 'catalog-initialize', profile)
        domain('operator', 'authorize', 'authorize')
        domain('operator', 'prepare-table', 'prepare-initial', 1)
        for i in range(5):
            domain('writer', 'put', f'put-{i}', i, i % 2)
        domain('operator', 'prepare-table', 'prepare-target', 2)
        domain('operator', 'begin', 'begin')
        arm(fixture, 'send', 'copy-send', json.loads((fixture.root / 'operator.json').read_text())['principal'])
        domain('operator', 'step', 'copy-1', fail=True)
        (fixture.root / 'release-copy-send').touch()
        fixture.kill_role('/applications/work-items/data.bootstrap.json')
        fresh = fixture.active(previous=ready['roles'][0]['generation'])
        domain('operator', 'step', 'copy-1')
        recovered_operation(fixture, 'copy-send', 'copy-1')
        frozen = json.loads((fixture.root / 'accepted-worker.json').read_text())
        post(fixture.config['ports']['node'], '/v1/command', frozen, 403)
        # Lose a committed worker turn reply. Its live host must retry exact
        # bytes; this is separate from reconstructing work after owner loss.
        arm(fixture, 'turn', 'worker-copy', principal)
        domain('operator', 'step', 'copy-2')
        (fixture.root / 'release-worker-copy').touch()
        wait_file(fixture.root / 'retried-worker-copy')
        for ordinal in range(3, 20):
            state = domain('operator', 'inspect')
            if state['cursor']['phase'] == 'ready':
                break
            domain('operator', 'step', f'copy-{ordinal}')
        else:
            raise AssertionError('Migration did not reach verified activation')
        arm(fixture, 'send', 'activation-send', json.loads((fixture.root / 'operator.json').read_text())['principal'])
        domain('operator', 'step', 'activate', fail=True)
        (fixture.root / 'release-activation-send').touch()
        domain('operator', 'step', 'activate')
        recovered_operation(fixture, 'activation-send', 'activate')
        assert domain('inspector', 'inspect')['head']['epoch'] == '2'
        server_delivery(fixture)
        # Root credentials are used only by this adversarial fixture to revoke
        # current native rights. The application workflow above never reads them.
        root = ExistingKey(fixture.root, fixture.installation / 'root.seed')
        def revoke(command):
            current = post(fixture.config['ports']['node'], '/v1/query', native(root, 73, 0, {'capabilities': {}}))
            return post(fixture.config['ports']['node'], '/v1/command', native(root, 73, 0, command, current['principal_sequence'] + 1))
        inspector = json.loads((fixture.root / 'inspector.json').read_text())
        revoke({'grant_resource': {'resource': ready['resources'][0]['id'], 'subject': inspector['principal'], 'permissions': 0}})
        assert 'AccessDenied' in domain('inspector', 'inspect', fail=True).stderr
        # Revoking a worker's coarse grant cannot be repaired by replacement.
        revoke({'revoke': principal})
        deadline = time.monotonic() + 45
        while not any(role['state'] == 'failed' for role in fixture.status()['roles']):
            assert time.monotonic() < deadline
            time.sleep(.1)
        assert 'AccessDenied' in fixture.status()['roles'][0]['error_name'] or fixture.status()['roles'][0]['error_name'] in ('Conflict', 'Rejected', 'InvalidRegistration')
        revoke({'revoke': management_config['principal']})
        post(port, '/applications/v1', good, 403)
        assert not (fixture.root / 'peer-failure').exists(), (fixture.root / 'peer-failure').read_text() if (fixture.root / 'peer-failure').exists() else ''
        stop()
        print(json.dumps({'application_faults': 'passed', 'lost_replies': ['spawn', 'rotate_worker', 'copy-send', 'worker-copy', 'activation-send'],
            'control_seconds': round(latency, 3), 'elapsed_seconds': round(time.monotonic() - started, 3)}), flush=True)
        success = True
    finally:
        if fixture.process is not None:
            stop()
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)
        else:
            print(f'Failed application fault evidence retained: {fixture.root}', file=sys.stderr)


def external_delivery(cli):
    from contextlib import nullcontext
    import shutil
    from harness.local_installation import ExternalInstallation
    from storage.providers.cold_storage import ColdStore
    for backend in ('local', 's3'):
        with ColdStore() if backend == 's3' else nullcontext() as provider:
            object_storage = provider.native_config() if provider else None
            fixture = ExternalInstallation(cli, object_storage=object_storage)
            install_peer(fixture)
            success = False
            print(f'External {backend} server proof: {fixture.root}', flush=True)
            try:
                fixture.start()
                fixture.ready()
                server_delivery(fixture)
                delivery_competition(fixture)
                # A live courier is insufficient readiness evidence. Refuse
                # signed courier observations while root observations work,
                # then require withdrawal and bounded owned-role recovery.
                from harness.processes import command as process_command
                old_node = next(pid for pid in children(fixture.process.pid) if 'fault-node' in process_command(pid))
                blocked = fixture.root / 'block-courier-reads'
                blocked.touch()
                deadline = time.monotonic() + 20
                while not (fixture.root / 'blocked-courier-read.json').exists():
                    assert time.monotonic() < deadline
                    time.sleep(.02)
                while True:
                    connection = HTTPConnection('127.0.0.1', fixture.config['ports']['node'], timeout=3)
                    try:
                        connection.request('GET', '/health')
                        response = connection.getresponse()
                        response.read()
                        if response.status == 503:
                            break
                        assert response.status == 200
                    finally:
                        connection.close()
                    assert time.monotonic() < deadline
                    time.sleep(.02)
                while old_node in children(fixture.process.pid):
                    assert fixture.process.poll() is None and time.monotonic() < deadline
                    time.sleep(.02)
                blocked.unlink()
                fixture.ready()
                root = ExistingKey(fixture.root, fixture.installation / 'root.seed')
                port, realm = fixture.config['ports']['node'], fixture.config['realm']
                receipt = fixture.record()['provision'][10]
                current = post(port, '/v1/query', native(root, realm, 0, {'capabilities': {}}))
                post(port, '/v1/command', native(root, realm, 0, {'revoke': 22}, current['principal_sequence'] + 1))
                assert fixture.process.wait(timeout=45) != 0, 'Revoked delivery retained readiness'
                fixture.stop()
                fixture.start()
                assert fixture.process.wait(timeout=45) != 0, 'Restart restored revoked delivery rights'
                assert fixture.record()['provision'][10] == receipt, 'Completed courier grant was reissued'
                assert 'AccessDenied' in Path(fixture.logs[-1].name).read_text()
                if provider:
                    # A matching operator key is not a replacement for the
                    # retained installation journal. A fresh directory must
                    # neither adopt accepted history nor restore revoked rights.
                    fixture.stop()
                    foreign = ExternalInstallation(cli, object_storage=object_storage)
                    foreign.config['realm'] = realm
                    foreign.config['external']['root_seed_file'] = str(fixture.installation / 'root.seed')
                    foreign.path.write_text(json.dumps(foreign.config))
                    refused = False
                    try:
                        foreign.start()
                        assert foreign.process.wait(timeout=45) != 0, 'Fresh installation adopted retained remote namespace'
                        record = foreign.record()
                        assert not record['genesis_observed'] and record['position'] == 0
                        assert record['provision'][10] is None
                        assert 'TierNamespaceInUse' in Path(foreign.logs[-1].name).read_text()
                        refused = True
                    finally:
                        foreign.cleanup()
                        if refused:
                            shutil.rmtree(foreign.root)
                        else:
                            print(f'Failed retained-history refusal evidence: {foreign.root}', file=sys.stderr)
                    fixture.start()
                    assert fixture.process.wait(timeout=45) != 0, 'Fresh-directory attempt restored revoked delivery rights'
                    assert 'AccessDenied' in Path(fixture.logs[-1].name).read_text()
                    assert fixture.record()['provision'][10] == receipt
                assert not (fixture.root / 'peer-failure').exists()
                success = True
            finally:
                fixture.cleanup()
                if success:
                    shutil.rmtree(fixture.root)
                else:
                    print(f'Failed external delivery evidence retained: {fixture.root}', file=sys.stderr)


def delivery_competition(fixture):
    """A competing authorized courier cannot strand the server's next output."""
    root = ExistingKey(fixture.root, fixture.installation / 'root.seed')
    realm, port = fixture.config['realm'], fixture.config['ports']['node']
    def query(kind):
        return post(port, '/v1/query', native(root, realm, 0, kind))['body']
    def command(value):
        sequence = post(port, '/v1/query', native(root, realm, 0, {'capabilities': {}}))['principal_sequence'] + 1
        return post(port, '/v1/command', native(root, realm, 0, value, sequence))['position']
    source, destination = [command({'spawn': dict(allow_collection=False, code=1, work_before_ms=None, settle_before_ms=None)}) for _ in range(2)]
    command({'own': dict(pid=source, expected_generation=0, worker=0)})
    command({'send': dict(pid=source, value=b'competing'.hex())})
    incoming = query({'process': source})['process']
    blocked = fixture.root / 'blocked-delivery.json'
    blocked.unlink(missing_ok=True)
    (fixture.root / 'block-delivery').touch()
    turn = command({'turn': dict(pid=source, generation=incoming['process']['generation'],
        input=incoming['input']['position'], expected_revision=incoming['process']['revision'],
        permit=None, views=[None]*4, current_views=[None]*4, write_view=None,
        mutations=[None]*4, blocks=[None]*16,
        outputs=[dict(pid=destination, value=b'competing'.hex()), dict(pid=destination, value=b'continued'.hex()), None, None],
        effect=None, failed=False, authorization=None)})
    wait_file(blocked)
    frozen = json.loads(blocked.read_text())
    output = frozen['command']['deliver']
    # This dispatch represents the competing principal, not automatic delivery
    # evidence. Only the server can dispatch the following output in this test.
    command({'deliver': output})
    (fixture.root / 'block-delivery').unlink()
    deadline = time.monotonic() + 20
    while query({'process': destination})['process']['process']['admitted'] != 2:
        assert fixture.process.poll() is None and time.monotonic() < deadline
        time.sleep(.05)
    entries = query({'outputs': dict(after=None, position=None)})['outputs']['entries']
    selected = [entry for entry in entries if entry and entry['turn'] == turn]
    assert [entry['id'] for entry in selected] == [output, output + 1], selected
    assert all(entry['phase'] == 'delivered' for entry in selected)


def external_replacement(cli):
    """An explicit artifact pin never resets native or publication identity."""
    import shutil
    from harness.local_installation import ExternalInstallation
    from harness.processes import command as process_command
    fixture = ExternalInstallation(cli)
    success = False
    try:
        fixture.start()
        fixture.ready()
        root = ExistingKey(fixture.root, fixture.installation / 'root.seed')
        port, realm = fixture.config['ports']['node'], fixture.config['realm']
        current = post(port, '/v1/query', native(root, realm, 0, {'capabilities': {}}))
        pid = post(port, '/v1/command', native(root, realm, 0, {'spawn': dict(allow_collection=False, code=1, work_before_ms=None, settle_before_ms=None)}, current['principal_sequence'] + 1))['position']
        original = fixture.record()
        publication = (fixture.installation / '.transit-published').read_bytes()
        fixture.stop()
        binary = Path(fixture.cli)
        original_binary = binary.read_bytes()
        before = hashlib.sha256(original_binary).hexdigest()
        # A different executable artifact with the same ELF code exercises the
        # deployment pin, without claiming arbitrary new code is compatible.
        binary.chmod(0o700)
        binary.write_bytes(original_binary + b'\ntransit replacement proof\n')
        after = hashlib.sha256(binary.read_bytes()).hexdigest()
        for intent in (None, {'from': before, 'to': '00' * 32}, {'from': '00' * 32, 'to': after}):
            fixture.config['startup'] = {} if intent is None else {'replace_runtime': intent}
            fixture.path.write_text(json.dumps(fixture.config))
            fixture.start()
            assert fixture.process.wait(timeout=15) != 0
            fixture.stop()
            assert fixture.record() == original
        fixture.config['startup'] = {'require_existing': True, 'replace_runtime': {'from': before, 'to': after}}
        fixture.path.write_text(json.dumps(fixture.config))
        fixture.start()
        fixture.ready()
        observed = post(port, '/v1/query', native(root, realm, 0, {'process': pid}))
        assert observed['body']['process']['process']['pid'] == pid
        retained = fixture.record()
        assert retained['identity'] == original['identity'] and retained['installation'] == original['installation']
        assert bytes(retained['runtime']['identity']['cli']).hex() == after
        assert (fixture.installation / '.transit-published').read_bytes() == publication
        fixture.stop()
        fixture.start()
        fixture.ready()
        assert fixture.record()['runtime'] == retained['runtime']
        # A replaced pathname during owned-role recovery is not a new approved
        # artifact. Keep the accepted pin even if the replacement is valid ELF.
        unexpected = fixture.root / 'unexpected-transit'
        unexpected.write_bytes(original_binary + b'\ntransit unapproved replacement\n')
        unexpected.chmod(0o700)
        os.replace(unexpected, binary)
        fixture.kill_role('/courier.json')
        assert fixture.process.wait(timeout=45) != 0, 'Owned recovery adopted an unapproved runtime'
        assert fixture.record()['runtime'] == retained['runtime'], 'Owned recovery changed the accepted runtime pin'
        assert 'InstallationIdentityMismatch' in Path(fixture.logs[-1].name).read_text()
        fixture.stop()
        binary.write_bytes(original_binary)
        fixture.config['startup'] = {}
        fixture.path.write_text(json.dumps(fixture.config))
        fixture.start()
        assert fixture.process.wait(timeout=15) != 0, 'Old artifact silently replaced the accepted runtime'
        assert fixture.record()['runtime'] == retained['runtime']
        success = True
    finally:
        fixture.cleanup()
        if success:
            shutil.rmtree(fixture.root)
        else:
            print(f'Failed runtime replacement evidence retained: {fixture.root}', file=sys.stderr)


if __name__ == '__main__':
    run(*sys.argv[1:])
    external_delivery(sys.argv[1])
    external_replacement(sys.argv[1])
