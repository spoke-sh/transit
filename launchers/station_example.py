"""Trusted development provisioning for the bounded three-process Station example."""
import json
import re
import secrets
import subprocess

from common import Installation, ROOT, DEFINITION, lock, run, write, wait_for
from authorization import Changes, declared_station, grant_station_resources


class LedgerObservationUnavailable(RuntimeError):
    """No signed result was returned for this read."""


def ledger_command(binary, flag, path):
    result = subprocess.run([binary, flag, path],
                            capture_output=True, text=True, timeout=180)
    if result.returncode:
        # Debug builds append stack frames after Zig's terminal error line.
        terminal = next((line for line in result.stderr.splitlines() if line.startswith('error: ')), None)
        if flag in ('--inspect', '--query-result') and terminal == 'error: LedgerObservationUnavailable':
            raise LedgerObservationUnavailable(f'Ledger {flag}: {terminal}')
        raise RuntimeError(f'Ledger {flag} failed: {result.stderr.strip()}')
    return json.loads(result.stdout)


class StationInstallation(Installation):
    example = "station"
    workloads = ("ledger", "requester", "coordinator")
    principals = {"ledger": 1, "requester": 6, "coordinator": 7}
    artifact_roles = {"node": "transit",
                      "board": "transit-board", **dict.fromkeys(workloads, "example-station-ledger"),
                      "controller": "transit-runtime-controller"}
    service_names = ("node", "board", *workloads)
    local_topology = ROOT / "examples/station-ledger/process-compose.yaml"
    compose_topology = ROOT / "examples/station-ledger/docker-compose.yaml"

    def configs(self):
        super().configs()
        node = json.loads((self.path / 'transit.json').read_text())
        node['external'].update(delivery='actor_outboxes', request_timeout_ms=30_000)
        placed = self.profile in ('compose', 'reference')
        (self.path / 'table').mkdir(exist_ok=True, mode=0o700)
        (self.path / 'station-services').mkdir(exist_ok=True, mode=0o700)
        if (self.path / 'station-services/services.json').exists():
            node['station'] = dict(file='/config/station.json' if self.profile == 'reference' else '/station/services.json' if placed else str(self.path / 'station-services/services.json'))
        catalog = self.path / 'station-direct.json'
        if catalog.exists():
            registrar_seed = '/secrets/registrar' if self.profile == 'reference' else '/table/seed.key' if placed else str(self.path / 'table/seed.key')
            table = dict(catalog=json.loads(catalog.read_text()), registrar=dict(principal=1000, seed_file=registrar_seed))
            write(self.path / 'table/config.json', table)
            board_path = self.path / 'board/config.json'
            board = json.loads(board_path.read_text())
            viewer = self.data_connection('viewer')
            viewer['scope']['catalog'] = str(viewer['scope']['catalog'])
            viewer['branch'] = str(viewer['branch'])
            seed = '/secrets/catalog' if self.profile == 'reference' else '/board/catalog.key' if placed else str(self.path / 'board/catalog.key')
            board['workbench'] = dict(catalog=dict(connection=viewer, seed_file=seed))
            write(board_path, board)
            node['external']['table_file'] = '/config/table.json' if self.profile == 'reference' else '/table/config.json' if placed else str(self.path / 'table/config.json')
        write(self.path / 'transit.json', node)

    def records(self):
        return json.loads((self.path / "station.json").read_text())

    def provision(self):
        self.attach_server()
        pids = {role: self.command('spawn-' + role, {'spawn': {}}) for role in self.workloads}
        # The catalog has its own native lifetime resource. Actor Tables, KVs
        # and Queues are declared below once the direct endpoint is online.
        resource = self.command('catalog-lifetime', {'create_resource': {'writer': pids['ledger']}})
        records = {name: dict(pid=pid, principal=self.principals[name]) for name, pid in pids.items()}
        write(self.path / 'station.json', records)
        write(self.path / 'pid.json', pids['ledger'])
        changes = Changes(self.path / 'authorization', self.command, self.native_query)
        identities = {role: (self.principals[role], self.key(role + '/initial.key')) for role in self.workloads}
        identities.update(viewer=(1004, self.key('board/catalog.key')),
                          query=(1003, self.key('station-services/station-query.seed')),
                          installer=(1001, self.key('table/installer.key')),
                          operator=(1002, self.key('operator/ledger.key')),
                          registrar=(1000, self.key('table/seed.key')),
                          observer=(10, self.key('station-services/station-observer.seed')),
                          lifecycle=(11, self.key('station-services/station-lifecycle.seed')))
        declared = declared_station(changes, self.load()['realm'], pids, resource, self.principals, identities)
        write(self.path / 'station-authority.json', declared)
        write(self.path / 'station-direct.json', declared['catalog'])
        self.command('grant-board', {'grant': dict(subject=2, public_key=self.key('board/seed.key'), permissions=16)})
        self.configs()

    def data_connection(self, name):
        authority = json.loads((self.path / 'station-authority.json').read_text())
        catalog = authority['catalog']
        principal = {'installer': 1001, 'operator': 1002, 'observer': 10, 'lifecycle': 11, 'query': 1003, 'viewer': 1004}[name]
        return dict(scope=catalog['scope'], branch=catalog['branch'], audience=catalog['audience'],
                    principal=principal, role=authority['roles'][name])

    def ledger_command(self, flag, path):
        return ledger_command(self.artifacts.binary('example-station-ledger'), flag, path)

    def deploy_resources(self):
        authority = json.loads((self.path / 'station-authority.json').read_text())
        cfg = self.path / 'table/deployment.json'
        original = dict(definition=DEFINITION, connection=self.data_connection('installer'),
                        seed_file=str(self.path / 'table/installer.key'), url=self.url, namespace=1,
                        first_operation=1000, first_object=1000, workers=authority['workers'],
                        placement='provider_activation' if self.profile == 'reference' else 'fixed',
                        operator=1002, operator_role=authority['roles']['operator'], observer=10,
                        query_worker=dict(principal=1003, role=authority['roles']['query']))
        if cfg.exists() and json.loads(cfg.read_text()) != original:
            raise RuntimeError('Ledger declaration identity changed')
        write(cfg, original)
        result = self.ledger_command('--declare-resources', cfg)
        path = self.path / 'table/declared.json'
        if path.exists() and json.loads(path.read_text()) != result:
            raise RuntimeError('Ledger declaration no longer matches its original resources')
        write(path, result)
        changes = Changes(self.path / 'authorization', self.command, self.native_query)
        grant_station_resources(changes, result, authority['roles'])
        for role, operation, payload in [('coordinator', 2000, 'init'), ('ledger', 2001, '7'), ('ledger', 2002, '5')]:
            self.enqueue('seed-' + str(operation), role, payload, operation)
        self.service_manifest(result)
        self.configs()
        write(self.path / 'station-provisioned.json', dict(definition=DEFINITION))

    def service_manifest(self, result):
        records = self.records()
        resources = result['resources']
        services = []
        child = dict(pid=records['ledger']['pid'], control=resources['ledger']['control']['definition'],
                     worker_principal=records['ledger']['principal'])
        for name, mode in [('observer', 'observe'), ('lifecycle', 'lifecycle')]:
            role = 'station-' + name
            connection = dict(self.data_connection(name), role=None)
            watch = dict(connection=connection, supervisor_pid=records['coordinator']['pid'],
                         supervisor_state=resources['coordinator']['state']['definition'], child=child)
            if name == 'observer':
                watch['supervisor_inbox'] = resources['coordinator']['inbox']['target']
            watches = [watch]
            if name == 'observer':
                watches.append(dict(connection=connection, timers=result['timers']['target']))
            seed = '/secrets/' + role if self.profile == 'reference' else '/station/' + role + '.seed' if self.profile == 'compose' else str(self.path / 'station-services' / (role + '.seed'))
            services.append(dict(name=role, principal=connection['principal'], mode=mode, transactional=watches, seed_file=seed))
        query_seed = '/secrets/station-query' if self.profile == 'reference' else '/station/station-query.seed' if self.profile == 'compose' else str(self.path / 'station-services/station-query.seed')
        services.append(dict(name='station-query', principal=1003, mode='query_queue', seed_file=query_seed,
                             query_queue=result['query']['registration'], query_result_port=self.load()['base_port'],
                             query_result_container=self.profile == 'compose'))
        write(self.path / 'station-services/services.json', dict(version=1, definition=DEFINITION, realm=self.load()['realm'], services=services))

    def worker_config(self, role):
        result = json.loads((self.path / 'table/declared.json').read_text())
        return dict(declaration=result['declarations'][role])

    def process(self, role):
        return self.native_query({"process": self.records()[role]["pid"]})["body"]["process"]["process"]

    def activate(self, name=None):
        for role in self.workloads if name is None else (name,):
            if role not in self.workloads: raise ValueError("Unknown Station workload")
            with lock(self.path / "activation.lock"):
                process = self.process(role)
                if process["lifecycle"] != "running" or process["failure"] or process["binding"]:
                    raise RuntimeError(f"{role} is retired, blocked or provider-bound; no automatic replacement")
                record = self.records()[role]
                pending_path = self.path / role / 'activation.json'
                if pending_path.exists():
                    pending = json.loads(pending_path.read_text())
                else:
                    seed = self.path / role / 'seed.key'
                    if not seed.exists(): seed = self.path / role / 'initial.key'
                    identity = self.native_query(
                        {'authorization': {'role': None, 'kind': {'identity': {}}}},
                        principal=record['principal'], seed=seed)['body']['authorization']['body']['identity']
                    token = secrets.token_hex(12)
                    write(self.path / role / 'next.key', secrets.token_hex(32))
                    pending = dict(token=token, generation=process['generation'], action={'rotate_credential': dict(
                        principal=record['principal'], expected_epoch=identity['credential_epoch'], public_key=self.key(role + '/next.key'))})
                    write(pending_path, pending)
                changes = Changes(self.path / 'authorization', self.command, self.native_query)
                changes.apply('rotate-' + pending['token'], pending['action'])
                write(self.path / role / 'seed.key', (self.path / role / 'next.key').read_text())
                identity, generation = pending['token'], pending['generation']
                self.command("worker-own-" + identity, {"own": {"pid": record["pid"], "worker": record["principal"], "expected_generation": generation}})
                write(self.path / role / "config.json", {"url": "http://node:8080" if self.profile == "compose" else self.url,
                    "realm": self.load()["realm"], "principal": record["principal"], "pid": record["pid"], "generation": generation + 1,
                    "seed_file": f"/{role}/seed.key" if self.profile == "compose" else str(self.path / role / "seed.key"), **self.worker_config(role)})
                pending_path.unlink()

    def validate_workload_update(self, name):
        process = self.process(name)
        if process["code"] != 1 or process["failure"] or process["lifecycle"] != "running" or process["binding"]:
            raise RuntimeError("Station native update requires compatible code=1 and a running, unbound PID")

    def request_path(self, identity):
        # Persist both the exact destination and operation before the first send.
        # Repetition after a lost response reopens the same Queue receipt.
        if not re.fullmatch(r'[A-Za-z0-9_-]{1,120}', identity):
            raise ValueError('Invalid request ID')
        return self.path / 'operator/enqueues' / (identity + '.json')

    def operator_config(self):
        return dict(definition=DEFINITION, url=self.url, connection=self.data_connection('operator'),
                    seed_file=str(self.path / 'operator/ledger.key'))

    def enqueue(self, identity, role, payload, operation=None):
        path = self.request_path(identity)
        deployment = json.loads((self.path / 'table/declared.json').read_text())
        mailbox = deployment['declarations'][role]['application'][role]
        with lock(self.path / 'operator/ledger.lock'):
            saved = json.loads(path.read_text()) if path.exists() else None
            if saved and 'destination' not in saved:
                raise RuntimeError('Request ID was already used for a query')
            if operation is None:
                operation = saved['operation'] if saved else secrets.randbelow((1 << 52) - 4096) + 4096
            request = dict(**self.operator_config(), destination=mailbox,
                           operation=operation, payload=payload)
            if saved and saved != request:
                raise RuntimeError('Request ID was already used with another input or destination')
            if not saved:
                write(path, request)
            return self.ledger_command('--enqueue', path)['first']

    def query(self, identity):
        path = self.request_path(identity)
        with lock(self.path / 'operator/ledger.lock'):
            if path.exists():
                if 'registration' not in json.loads(path.read_text()):
                    raise RuntimeError('Request ID was already used with another input')
            else:
                deployment = json.loads((self.path / 'table/declared.json').read_text())
                prepare = dict(**self.operator_config(), registration=deployment['query']['registration'],
                               namespace=1, table=deployment['resources']['ledger']['table']['definition'],
                               operation=secrets.randbelow((1 << 50) - 4096) * 4 + 16384,
                               endpoint=f'http://127.0.0.1:{self.load()["base_port"]}')
                original = path.with_suffix('.prepare.json')
                if not original.exists():
                    write(original, prepare)
                write(path, self.ledger_command('--prepare-query', original))
            return self.ledger_command('--submit-query', path)['first']

    def query_result(self, identity):
        return self.ledger_command('--query-result', self.request_path(identity))

    def ledger_observation(self):
        resources = json.loads((self.path / 'table/declared.json').read_text())['resources']
        config = dict(**self.operator_config(), namespace=1, table=resources['ledger']['table']['definition'],
                      requester_state=resources['requester']['state']['definition'],
                      coordinator_state=resources['coordinator']['state']['definition'], ledger_pid=self.records()['ledger']['pid'])
        path = self.path / 'operator/ledger-read.json'
        write(path, config)
        return self.ledger_command('--inspect', path)

    def send(self, identity, value):
        if value == 'query':
            return self.query(identity)
        return self.enqueue(identity, 'requester', value)

    def endpoints(self):
        result = {**super().endpoints(), "example": "station"}
        if (self.path / "station.json").exists():
            result["processes"] = self.records()
        return result
