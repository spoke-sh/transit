"""Run independent direct Document editors against a tiered, isolated Compose or reference installation."""
from contextlib import ExitStack
import ipaddress
import json
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'examples'))
sys.path.insert(0, str(ROOT / 'launchers'))
from authorization import register_catalog
from placement import Compose, Reference
sys.path.insert(0, str(ROOT / 'tests'))
from editors import ExistingKey, Policy, create_login, editor_result, lost_acceptance, schedule
from server_config import configuration
from interfaces.installation.board_workbench import direct_client, document_create
from storage.providers.cold_storage import ColdStore


def seed_file(directory, name):
    path = directory / name
    path.touch(mode=0o600, exist_ok=False)
    path.write_text(secrets.token_hex(32))
    return path


def bridge_gateway(network):
    record, = json.loads(subprocess.check_output(['docker', 'network', 'inspect', network]))
    return next(item['Gateway'] for item in record['IPAM']['Config']
                if 'Gateway' in item and ipaddress.ip_address(item['Gateway']).version == 4)


def provision(policy, seed):
    realm = policy.fixture.config['realm']
    definition = policy.query(dict(capabilities={}))['definition']
    pid = policy.submit(dict(spawn=dict(allow_collection=False, code=1, work_before_ms=None, settle_before_ms=None)))
    resource = policy.submit(dict(create_resource=dict(writer=pid, owned=False, deadline_ms=None, history_ms=None)))
    principal = 91000
    owner = create_login(policy, 'notes_owner', principal, ExistingKey(seed.parent, seed).public)
    catalog = register_catalog(lambda _label, action: policy.change(action), definition,
                               realm=realm, resource=resource, owner=owner, registrar=0,
                               audience=pid, database_name='notes')
    database = dict(kind='domain', id=catalog['authority']['database'])
    schema = dict(kind='domain', id=catalog['authority']['initial_schema_authority'])
    policy.grant(database, owner, 1)
    policy.grant(schema, owner, 3)
    connection = dict(scope=catalog['scope'], branch=catalog['branch'], audience=pid, principal=principal, role=None)
    return definition, catalog, connection, owner, (database, schema)


def create_collection(fixture, definition, connection, owner, seed):
    direct, identity = direct_client(fixture, definition, connection, seed)
    assert identity['login_role'] == owner
    direct(dict(initialize={}))
    work = document_create(definition, connection, owner, 404, 10001, 'field_notes',
                           profile='causal_crdt', partitions=1, window=4)
    binding = work['binding']
    admitted = direct(dict(document_tree_admit=work))['document_tree_admitted']
    assert admitted['phase'] == 'admitted' and admitted['binding'] == binding
    for _ in range(16):
        response = direct(dict(document_tree_operation=dict(binding=binding, command='execute', steps=1)))
        observed = response['document_tree_operation']['operation']
        assert observed['binding'] == binding
        if observed['phase'] == 'complete':
            declaration = observed['resulting']
            target = dict(partition=dict(definition=definition,
                          interpretation=declaration['stored']['declaration']['interpretation'], partition=0), document=[17]*16)
            return target, dict(kind='domain', id=declaration['properties']['authorization'])
    raise AssertionError('Document collection did not finish initialization')


def run(profile):
    reference = profile == 'reference'
    assert reference or profile == 'compose'
    work = Path(tempfile.mkdtemp(prefix='transit-placed-document-', dir='/var/tmp'))
    try:
        for directory in (('operator', 'owner') if reference else ('operator', 'owner', 'left', 'right', 'left-originals', 'right-originals')):
            (work / directory).mkdir(mode=0o700)
        seed_file(work / 'operator', 'root.seed')
        owner_seed = seed_file(work / 'owner', 'owner.seed')
        with ExitStack() as cleanup:
            placement = Reference(work) if reference else Compose(work)
            cleanup.callback(placement.close)
            if reference:
                storage_bridge = bridge_gateway('kind')
            else:
                placement.prepare_storage_network()
                storage_bridge = bridge_gateway(placement.project + '_storage')
                client_bridge = bridge_gateway(placement.project + '_client')
            cold = cleanup.enter_context(ColdStore(bind_address=storage_bridge))
            placement.cold_address, placement.cold_port = storage_bridge, cold.port
            realm = secrets.randbelow(2**30) + 1
            config = configuration(realm, '/operator/root.seed', object_storage=cold.placement_config(work))
            config['external']['delivery'] = 'actor_outboxes'
            config_file = work / 'operator/node.json'
            config_file.write_text(json.dumps(config))
            placement.initialize()
            server = placement.start('node')
            fixture = SimpleNamespace(root=work, installation=work / 'operator', config=dict(ports={}, realm=realm))
            def connect():
                url = urlsplit(placement.url('node'))
                fixture.node_host = url.hostname
                fixture.config['ports']['node'] = url.port
            connect()
            policy = Policy(fixture)
            definition, catalog, owner_connection, owner, parents = provision(policy, owner_seed)
            table = dict(catalog=catalog, registrar=dict(principal=0, seed_file='/operator/root.seed'))
            (work / 'operator/table.json').write_text(json.dumps(table))

            def restart():
                nonlocal server
                placement.stop_for_recovery('node', server)
                config_file.write_text(json.dumps(config))
                server = placement.start('node')
                connect()

            if reference:
                placement.table_config(table)
                server = placement.start('node')
                connect()
            else:
                config['external']['table_file'] = '/operator/table.json'
                restart()
            target, obj = create_collection(fixture, definition, owner_connection, owner, owner_seed)
            denied = [f'{storage_bridge}:{cold.port}', '1.1.1.1:443']
            assert placement.invoke('caller-probe', 'probe', placement.authority, *denied) == dict(authority='reachable', denied=len(denied))
            configs, roles = {}, {}
            for index, name in enumerate(('left', 'right'), 1):
                principal = 91000 + index
                if reference:
                    role = policy.change(dict(create_role=dict(name=('notes_' + name).encode().hex(), login=True, create_role=False)))
                else:
                    seed = seed_file(work / name, 'editor.seed')
                    role = create_login(policy, 'notes_' + name, principal, ExistingKey(work, seed).public)
                roles[name] = role
                for parent in parents:
                    policy.grant(parent, role, 1)
                policy.grant(obj, role, 15 if name == 'left' else 7)
                configs[name] = dict(catalog=dict(url=placement.authority, connection=dict(owner_connection, principal=principal)),
                                     replica=[index]*16, target=target)

            def invoke(role, operation, command, *, service=None, pages=False, error=False):
                request = dict(configs[role], operation=operation, command={command: {}} if isinstance(command, str) else command)
                if service:
                    request['catalog'] = dict(request['catalog'], service_url=service)
                if reference:
                    return placement.editor(role, request, policy, roles[role], pages=pages, error=error)
                request.update(seed_file='/editor/editor.seed', directory='/originals')
                (work / role / 'config.json').write_text(json.dumps(request))
                result = subprocess.run([*placement.command, 'run', '--rm', '--no-deps', '-T', role],
                                        env=placement.env, capture_output=True, text=True, timeout=120)
                return editor_result(result, command, pages, error)

            def recover():
                if reference:
                    placement.lose_editor_worker('left')
                restart()

            def lose_reply(operation):
                port = fixture.config['ports']['node']
                if reference:
                    return placement.lost_reply(port, operation)
                return lost_acceptance(port, operation, listen=client_bridge, destination=fixture.node_host)

            schedule(invoke, recover, lambda: policy.revoke(obj, roles['left'], 4),
                     lambda: policy.grant(obj, roles['left'], 4), lose_reply)
            objects = cold.native_data_objects()
            assert objects > 0, 'The example must publish data to the private object tier'
            print(json.dumps(dict(profile=profile, independent_editors=2, cold_objects=objects,
                                  cold_bytes=cold.file_bytes(), denied_destinations=len(denied))), flush=True)
    except BaseException:
        print(f'Document editor originals retained at {work}', file=sys.stderr)
        raise
    else:
        shutil.rmtree(work)
