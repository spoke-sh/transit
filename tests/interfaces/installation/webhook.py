"""Finite application binding: authenticated webhook, Table intent, real HTTP effect.

The fixture is the application adapter, not another Transit ingress or sink
authority. SQL owns input deduplication and atomic Dataflow output publication;
the existing finite Station caller/connector own effect identity and outcomes.
"""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import hmac
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import secrets
import subprocess
import sys
import threading
import time

from runner.paths import ROOT
sys.path.insert(0, str(ROOT / 'launchers'))
from authorization import Changes
from common import write
from native_client import Client as NativeClient, public_key
from performance.load.installed import read


@contextmanager
def listener(handler):
    server = HTTPServer(('127.0.0.1', 0), handler)
    thread = threading.Thread(target=server.serve_forever)
    thread.start()
    try:
        yield server.server_port
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)
        assert not thread.is_alive()


def token(domain, identity):
    return list(hashlib.sha256(domain + str(identity).encode()).digest()[:16])


class Exchange:
    """Install the two declared actors on this application's existing catalog."""
    def __init__(self, fixture, binaries, event, body, port):
        self.binaries = binaries
        self.root = fixture.root / f'exchange-{event}'
        self.root.mkdir(mode=0o700)
        realm = fixture.config['realm']
        self.url = f"http://127.0.0.1:{fixture.config['ports']['node']}"
        client = NativeClient(binaries['client_host'], self.url)
        root_seed = fixture.installation / 'root.seed'
        def query(kind):
            return client.query(root_seed, dict(realm=realm, principal=0, kind=kind))
        def command(name, body):
            path = self.root / (name + '.signed')
            if path.exists():
                record = json.loads(path.read_bytes())
                assert record['body'] == body
            else:
                sequence = query(dict(capabilities={}))['principal_sequence'] + 1
                record = dict(body=body, frozen=client.prepare(root_seed, dict(
                    realm=realm, principal=0, sequence=sequence, command=body)))
                write(path, record)
            return client.call(record['frozen'])['position']
        changes = Changes(self.root, command, query)
        catalog = json.loads((fixture.installation / 'node.json').read_bytes())['table']['catalog']
        authority = catalog['authority']
        self.definition = changes.definition
        self.seeds, workers, roles = {}, {}, {}
        def grant(label, kind, identity, owner, privileges):
            changes.apply(label, dict(grant=dict(object=dict(kind=kind, id=identity),
                grantee=roles[owner], privileges=privileges)))
        for index, role in enumerate(('installer', 'requester', 'connector')):
            seed = self.root / (role + '.key')
            write(seed, secrets.token_hex(32))
            self.seeds[role] = str(seed)
            principal = 2048 + 3 * event + index
            roles[role] = changes.apply(role + '-login', dict(create_role=dict(
                name=f'webhook/{event}/{role}'.encode().hex(), login=True)))
            pid = None if role == 'installer' else command(role + '-spawn', dict(spawn=dict(code=1)))
            changes.apply(role + '-credential', dict(bind_credential=dict(principal=principal,
                role=roles[role], public_key=public_key(seed), pid=pid)))
            grant(role + '-connect', 'domain', authority['database'], role, 1)
            grant(role + '-schema', 'domain', authority['initial_schema_authority'], role, 3 if pid is None else 1)
            if pid is None:
                installer = principal
                continue
            changes.apply(role + '-installation', dict(membership=dict(member=roles['installer'],
                role=roles[role], admin=False, inherit=True, set=True)))
            grant(role + '-native', 'process', pid, role, 8 | 16 | (32 | 64 if role == 'connector' else 0))
            command(role + '-own', dict(own=dict(pid=pid, expected_generation=0, worker=principal)))
            workers[role] = dict(pid=pid, principal=principal, role=roles[role], generation=1)
        source = self.root / 'body'
        write(source, body.decode('utf-8'))
        route = dict(endpoint=dict(host='localhost', address='127.0.0.1', port=port, tls=False, timeout_ms=30000),
            revision=1, scope=dict(method='POST', target='/effect', headers=['idempotency-key']))
        plan = dict(definition=self.definition, url=self.url, seed_file=self.seeds['installer'],
            connection=dict(scope=catalog['scope'], branch=catalog['branch'], audience=catalog['audience'], principal=installer, role=None),
            namespace=authority['initial_schema'], first_object=1_000_000 + event * 32,
            first_operation=2_000_000 + event * 32, **workers, route=route, body_file=str(source),
            request=dict(method='POST', target=[dict(literal='/effect')], body_bytes=len(body),
                headers=[dict(name='Idempotency-Key', value=[dict(literal=f'scenario-event-{event}')])]),
            deadline_ms=int(time.time() * 1000) + 240000)
        self.declared = self.invoke('install', plan, '--install')
        resources = self.declared['resources']
        for role, peer in (('requester', 'connector'), ('connector', 'requester')):
            group = resources[role]
            for item, mask in (('state', 7), ('table', 15), ('inbox', 31), ('journal', 5), ('outbox', 31)):
                grant(role + '-' + item, 'domain', group[item]['authorization'], role, mask)
            grant(role + '-reply', 'domain', resources[peer]['inbox']['authorization'], role, 5)
        grant('connector-members', 'domain', resources['members']['authorization'], 'connector', 7)
        for role in workers:
            assert self.action(role, dict(initialize=self.declared[role])) == dict(initialized=True)
        self.schedule = dict(definition=self.definition, url=self.url, seed_file=self.seeds['connector'],
            actor=self.declared['connector']['actor'], capture=self.declared['proposal']['capture'], route=route)

    def invoke(self, name, config, *args):
        path = self.root / (name + '.json')
        write(path, config)
        result = subprocess.run([self.binaries['http_caller'], *args, path], capture_output=True, text=True, timeout=180)
        assert result.returncode == 0, (name, result.stderr[-1800:])
        return json.loads(result.stdout)

    def action(self, role, action):
        return self.invoke(role + '-' + next(iter(action)), dict(url=self.url, seed_file=self.seeds[role],
            connection=self.declared[role]['actor']['connection'], action=action))

    def call(self, role, step):
        return self.action(role, dict(call=dict(binding=self.declared[role], route=self.declared['route'],
            proposal=self.declared['proposal'], step=step)))

    def publish(self):
        issued = self.call('requester', 'request')
        assert self.call('connector', 'accept') == issued
        return self.action('connector', dict(publish=dict(binding=self.declared['connector'],
            proposal=self.declared['proposal'], from_call=self.declared['route'])))

    def select(self):
        self.selected = self.invoke('selection', self.schedule, '--select-outbox')
        self.worker = self.root / 'selected-worker.json'
        write(self.worker, self.selected['worker'])

    def execute(self):
        result = subprocess.run([self.binaries['http_worker'], '--transactional', self.worker],
                                capture_output=True, text=True, timeout=120)
        assert result.returncode == 0, result.stderr[-1800:]

    def complete(self):
        sent = self.action('connector', dict(receive=dict(binding=self.declared['connector'],
            capture=self.declared['proposal']['capture'])))
        receipt = self.call('requester', 'finish')
        assert sent == receipt and receipt['effect'] and receipt['attempt']
        return receipt

    def finish(self):
        assert self.invoke('finish-outbox', dict(self.schedule, activation=self.selected['activation']),
                           '--finish-outbox') == dict(finished=True)

    def replay(self, receipt):
        return self.action('connector', dict(replay=dict(capture=self.declared['proposal']['capture'],
            chain=bytes(receipt['coverage']['chain']).hex())))


def run(journey, binaries):
    fixture = journey.fixture
    for sql in (
        'CREATE TABLE webhook_events (id BIGINT PRIMARY KEY, value BIGINT)',
        'CREATE TABLE webhook_intents (id BIGINT PRIMARY KEY, value BIGINT)',
        'CREATE TABLE webhook_outcomes (id BIGINT PRIMARY KEY, value BIGINT, phase UTF8, effect BIGINT, attempt BIGINT)',
    ):
        journey.command('setup', sql, (0, 0))
    for sql in (
        'CREATE DATAFLOW webhook_projection INTO webhook_intents AS SELECT id, value FROM webhook_events',
        'AUTHORIZE DATAFLOW webhook_projection',
        'ACTIVATE DATAFLOW webhook_projection',
    ):
        journey.command('setup', sql)
    revision = journey.settle('webhook_projection', 1, 'webhook_intents', [], 'webhook_initial')
    secret = secrets.token_bytes(32)
    errors = []

    class Webhook(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def reply(self, status, value):
            payload = json.dumps(value).encode()
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def do_POST(self):
            try:
                length = int(self.headers.get('Content-Length', '0'))
                if self.path != '/webhook' or not 0 < length <= 1024:
                    return self.reply(400, dict(error='invalid_request'))
                body = self.rfile.read(length)
                signature = hmac.digest(secret, body, 'sha256').hex()
                if not hmac.compare_digest(signature, self.headers.get('X-Signature', '')):
                    return self.reply(403, dict(error='denied'))
                value = json.loads(body)
                if (set(value) != {'id', 'value'} or any(type(v) is not int for v in value.values())
                        or not 0 < value['id'] < 1000 or not -1000000 < value['value'] < 1000000):
                    return self.reply(400, dict(error='invalid_payload'))
                sql = f"INSERT INTO webhook_events VALUES ({value['id']}, {value['value']})"
                original_token = token(b'scenario.webhook.input\0', value['id'])
                saved = fixture.root / f"webhook-{value['id']}-{hashlib.sha256(body).hexdigest()}.json"
                saved.write_text(json.dumps(dict(sql=sql, token=original_token)))
                saved.chmod(0o600)
                try:
                    with journey.client() as ingress:
                        operation = ingress.execute(sql, original_token)['operation']
                        operation = ingress.terminal(operation)
                except AssertionError as error:
                    detail = error.args[0] if error.args else None
                    if isinstance(detail, dict) and detail.get('err', {}).get('code') == 'SqlTokenConflict':
                        return self.reply(409, dict(error='event_conflict'))
                    raise
                self.reply(202, dict(operation=operation['identity']))
            except Exception as error:
                errors.append(error)
                self.reply(503, dict(error='unresolved'))

    expected = []
    completed = []
    exchanges = []
    admitted = {}
    received_at = {}
    with listener(Webhook) as inbound:
        def submit(event, value, signature=True):
            body = json.dumps(dict(id=event, value=value)).encode()
            peer = HTTPConnection('127.0.0.1', inbound, timeout=100)
            try:
                peer.request('POST', '/webhook', body, headers={
                    'Content-Type': 'application/json',
                    'X-Signature': hmac.digest(secret, body, 'sha256').hex() if signature else 'invalid'})
                response = peer.getresponse()
                return response.status, json.loads(response.read())
            finally:
                peer.close()

        assert submit(7, 70, False)[0] == 403
        journey.rows('webhook_denied', 'SELECT * FROM webhook_events;', [])
        for event, lost_response in ((7, False), (8, True)):
            if event not in admitted:
                with journey.sample('webhook_accept') as sample:
                    received_at[event] = time.perf_counter_ns()
                    admitted[event] = submit(event, event * 10)
                    assert admitted[event][0] == 202 and not errors, errors
                    sample.update(verified=True, event=event)
            status, receipt = admitted[event]
            with journey.sample('webhook_duplicate') as sample:
                duplicate = submit(event, event * 10)
                assert duplicate == (status, receipt), (duplicate, errors)
                assert submit(event, event * 10 + 1)[0] == 409
                sample.update(verified=True, event=event)
            expected.append((event, event * 10))
            revision = journey.settle('webhook_projection', revision + 1, 'webhook_intents', expected, 'webhook_derived', [])
            # Read the committed intent through the public SQL result owner.
            with journey.client() as peer:
                intent = read(peer, f'SELECT id, value FROM webhook_intents WHERE id = {event}', 1)
            assert len(intent) == 1
            values = [int.from_bytes(bytes.fromhex(cell)[1:], 'little', signed=True) for cell in intent[0]]
            assert values == [event, event * 10]
            body = json.dumps(dict(id=values[0], value=values[1]), separators=(',', ':')).encode()
            accepted, release = threading.Event(), threading.Event()
            received, peer_errors = [], []
            response_body = b'{"accepted":true}'

            class Destination(BaseHTTPRequestHandler):
                protocol_version = 'HTTP/1.1'

                def log_message(self, *_):
                    pass

                def do_POST(self):
                    try:
                        actual = self.rfile.read(int(self.headers['Content-Length']))
                        assert self.path == '/effect' and actual == body
                        assert self.headers['Idempotency-Key'] == f'scenario-event-{event}'
                        received.append(actual)
                        accepted.set()
                        assert release.wait(20), 'foreground console did not finish while HTTP was blocked'
                        if lost_response:
                            self.close_connection = True
                            return
                        self.send_response(200)
                        self.send_header('Content-Length', str(len(response_body)))
                        self.send_header('Connection', 'close')
                        self.end_headers()
                        self.wfile.write(response_body)
                    except Exception as error:
                        peer_errors.append(error)
                        accepted.set()

            with listener(Destination) as destination:
                exchange = Exchange(fixture, binaries, event, body, destination)
                with journey.sample('effect_prepare') as sample:
                    original = exchange.publish()
                    assert original['phase'] == 'called'
                    assert exchange.publish() == original
                    exchange.select()
                    sample['verified'] = True
                with journey.sample('effect_unknown' if lost_response else 'effect_observed') as sample:
                    with ThreadPoolExecutor(max_workers=1) as workers:
                        dispatched = workers.submit(exchange.execute)
                        try:
                            assert accepted.wait(30), 'connector did not reach the destination'
                            assert not peer_errors, peer_errors
                            if not lost_response:
                                # The application has one active dispatch
                                # slot. Another accepted input remains in
                                # the database while the destination stalls.
                                with journey.sample('webhook_accept') as incoming:
                                    received_at[8] = time.perf_counter_ns()
                                    admitted[8] = submit(8, 80)
                                    assert admitted[8][0] == 202 and not errors, errors
                                    incoming.update(verified=True, event=8)
                            journey.rows('console_during_http', 'SELECT * FROM items;', [])
                        finally:
                            release.set()
                        execution = dispatched.result(timeout=120)
                    outcome = exchange.complete()
                    exchange.finish()
                    assert outcome['disposition'] == ('closed_unknown' if lost_response else 'observed'), (outcome, execution)
                    if not lost_response:
                        assert outcome['terminal']['code'] == 200
                    assert len(received) == 1 and not peer_errors, peer_errors
                    sample.update(verified=True, event=event, outcome_phase=outcome['disposition'], sends=len(received))
                # This projection is application state; the connector's
                # durable outcome remains authoritative across this write.
                phase = outcome['disposition']
                status = 0 if lost_response else outcome['terminal']['code']
                sql = (f"INSERT INTO webhook_outcomes VALUES ({event}, {status}, '{phase}', "
                       f"{outcome['effect']}, {outcome['attempt']})")
                outcome_token = token(b'scenario.webhook.outcome\0', event)
                with journey.client() as peer:
                    operation = peer.terminal(peer.execute(sql, outcome_token)['operation'])
                completed.append((event, status))
                journey.rows('recorded_outcomes', 'SELECT id, value FROM webhook_outcomes;', completed)
                journey.elapsed('webhook_to_unknown_outcome' if lost_response else 'webhook_to_observed_outcome',
                                received_at[event], event=event)
                # Publication recovery and SQL outcome retry reuse their
                # original identities; neither dispatches a second request.
                assert exchange.publish() == original
                with journey.client() as peer:
                    duplicate = peer.terminal(peer.execute(sql, outcome_token)['operation'])
                assert duplicate['identity'] == operation['identity']
                if not lost_response:
                    replay = exchange.replay(outcome)
                    assert replay['sha256'] == hashlib.sha256(response_body).hexdigest()
                assert len(received) == 1
                exchanges.append((exchange, outcome, lost_response, response_body, original))
    assert not errors, errors
    journey.command('setup', 'REFRESH DATAFLOW webhook_projection;')
    journey.settle('webhook_projection', revision + 1, 'webhook_intents', expected, 'webhook_refreshed')
    for exchange, _, _, _, original in exchanges:
        assert exchange.publish() == original
    journey.command('setup', 'RETIRE DATAFLOW webhook_projection;')
    def retained(restarted):
        # Both listeners are closed. Replay after actual node replacement must
        # use retained capture/outcome evidence, never a new network attempt.
        for exchange, original, unknown, payload, _ in exchanges:
            with restarted.sample('effect_replay_after_restart') as sample:
                exchange.execute()
                assert exchange.complete() == original
                if not unknown:
                    replay = exchange.replay(original)
                    assert replay['body_bytes'] == len(payload)
                    assert replay['sha256'] == hashlib.sha256(payload).hexdigest()
                sample['verified'] = True
        restarted.rows('outcomes_after_restart', 'SELECT id, value FROM webhook_outcomes;', completed)
    return retained
