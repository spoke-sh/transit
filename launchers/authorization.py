"""Explicit, resumable native authorization for trusted development provisioning.

The injected command owner journals exact native requests and receipts. This
layer freezes each policy basis before handing it a begin/advance/publish step.
Repeating provisioning recovers those changes; it never reinstates a revoked
grant by preparing a replacement change.
"""
import hashlib
import json
import struct

from common import write


class Changes:
    def __init__(self, directory, command, query):
        self.directory, self.command, self.query = directory, command, query
        self.definition = query({'capabilities': {}})['definition']

    def read(self, kind):
        return self.query({'authorization': {'role': None, 'kind': kind}})['body']['authorization']

    def apply(self, name, action):
        path = self.directory / (name + '.json')
        if path.exists():
            record = json.loads(path.read_text())
            if record['definition'] != self.definition or record['begin']['action'] != action:
                raise RuntimeError('Authorization provisioning definition or action changed')
        else:
            record = dict(definition=self.definition, begin=dict(
                expected_revision=self.read({'identity': {}})['revision'], role=None, action=action))
            write(path, record)
        change = self.command('auth-' + name + '-begin', {'authorization': {'begin': record['begin']}})
        for _ in range(128):
            status = self.read({'change': change})['body']['change']
            if status['status'] == 'published':
                return status['created_id']
            if status['status'] == 'ready':
                self.command('auth-' + name + '-publish', {'authorization': {'publish': change}})
            elif status['status'] == 'preparing':
                self.command('auth-' + name + '-step-' + str(status['steps']), {'authorization': {'advance': change}})
            else:
                raise RuntimeError('Authorization provisioning change was abandoned')
        raise RuntimeError('Authorization change remains pending; repeat the same provisioning')


def station(changes, realm, workers, registrar):
    """Create stable worker login roles and an explicitly selected data role.

    Workers contain principal, pid, resource and initial public_key. They are
    bound once, before activation; later credential rotation preserves roles.
    All mutations go through the public native administration protocol.
    """
    ledger = workers['ledger']
    roles = {}
    for name, worker in workers.items():
        role = changes.apply(name + '-login', {'create_role': {
            'name': f'station/{ledger["pid"]}/{name}'.encode().hex(), 'login': True}})
        roles[name] = role
        changes.apply(name + '-credential', {'bind_credential': dict(
            principal=worker['principal'], role=role, public_key=worker['public_key'], pid=worker['pid'])})
        changes.apply(name + '-native', {'grant': dict(
            object={'kind': 'process', 'id': worker['pid']}, grantee=role, privileges=88)})
        changes.command('auth-' + name + '-state', {'grant_resource': dict(
            resource=worker['resource'], subject=worker['principal'], permissions=7)})
    data = changes.apply('data-role', {'create_role': {
        'name': f'station/{ledger["pid"]}/data'.encode().hex(), 'login': False}})
    for name, role in roles.items():
        changes.apply(name + '-data-role', {'membership': dict(member=role, role=data, inherit=False, set=True)})
    registrar_role = changes.apply('registrar-login', {'create_role': dict(name=f'station/{ledger["pid"]}/registrar'.encode().hex(), login=True)})
    changes.apply('registrar-credential', {'bind_credential': dict(principal=registrar['principal'], role=registrar_role, public_key=registrar['public_key'], pid=None)})
    catalog = register_catalog(changes.apply, changes.definition, realm=realm, resource=ledger['resource'], owner=roles['ledger'],
                               registrar=registrar['principal'], audience=ledger['pid'], database_name='ledger')
    scope, profile = catalog['scope'], catalog['authority']
    database, schema = profile['database'], profile['initial_schema_authority']
    for name, identity in (('connect', database), ('usage', schema)):
        changes.apply(name, {'grant': dict(object={'kind': 'domain', 'id': identity}, grantee=data, privileges=1)})
    for name, identity, privileges in (('connect', database, 1), ('create', schema, 3)):
        changes.apply('owner-' + name, {'grant': dict(object={'kind': 'domain', 'id': identity}, grantee=roles['ledger'], privileges=privileges)})
    changes.apply('table-defaults', {'default_grant': dict(creator=roles['ledger'], schema={'kind': 'domain', 'id': schema},
        domain=profile['table_domain'], grantee=data, privileges=7)})
    binding = dict(definition=changes.definition, scope=scope, branch=1, audience=ledger['pid'],
        namespace=1, object=1, owner_role=roles['ledger'], executor=ledger['principal'])
    return dict(authorization=dict(role=data, data=binding), catalog=catalog)


def declared_station(changes, realm, pids, resource, principals, service_keys):
    """Keep declaration ownership, operator input and worker execution distinct."""
    ledger = pids['ledger']
    roles = {}
    for name, (principal, key) in service_keys.items():
        pid = pids.get(name)
        role = changes.apply(name + '-login', {'create_role': {
            'name': f'station/{ledger}/{name}'.encode().hex(), 'login': True}})
        roles[name] = role
        changes.apply(name + '-credential', {'bind_credential': dict(
            principal=principal, role=role, public_key=key, pid=ledger if name == 'lifecycle' else pid)})
        if pid is not None:
            changes.apply(name + '-process', {'grant': dict(object={'kind': 'process', 'id': pid},
                grantee=role, privileges=88)})
    catalog = register_catalog(changes.apply, changes.definition, realm=realm, resource=resource,
                               owner=roles['installer'], registrar=service_keys['registrar'][0],
                               audience=ledger, database_name='ledger')
    profile = catalog['authority']
    for name, role in roles.items():
        if name == 'registrar':
            continue
        for label, obj, privileges in (('database', profile['database'], 1),
                                      ('namespace', profile['initial_schema_authority'], 3 if name == 'installer' else 1)):
            changes.apply(name + '-' + label, {'grant': dict(object={'kind': 'domain', 'id': obj},
                          grantee=role, privileges=privileges)})
    for worker, pid in pids.items():
        changes.apply('viewer-' + worker, {'grant': dict(object={'kind': 'process', 'id': pid},
                      grantee=roles['viewer'], privileges=16)})
    # The registrar records control KV ownership in the worker role. Only the
    # install credential needs to select those owners when admitting their DDL.
    for worker in (*pids, "query", "operator"):
        changes.apply('install-owner-' + worker, {'membership': dict(member=roles['installer'],
                      role=roles[worker], inherit=False, set=True)})
    changes.apply('observer-inspect', {'grant': dict(object={'kind': 'realm', 'id': 0},
                  grantee=roles['observer'], privileges=16)})
    changes.apply('lifecycle-child', {'grant': dict(object={'kind': 'process', 'id': ledger},
                  grantee=roles['lifecycle'], privileges=17)})
    return dict(roles=roles, catalog=catalog,
                workers={name: dict(pid=pid, principal=principals[name], role=roles[name]) for name, pid in pids.items()})


def grant_station_resources(changes, installed, roles):
    resources = installed['resources']

    def grant(subject, name, target, privileges):
        changes.apply('direct-' + subject + '-' + name, {'grant': dict(
            object={'kind': 'domain', 'id': target['authorization']},
            grantee=roles[subject], privileges=privileges)})

    for worker, objects in resources.items():
        for name, rights in [('state', 7), ('table', 7), ('inbox', 31), ('outbox', 7), ('journal', 5)]:
            grant(worker, name, objects[name], rights)
        grant('operator', worker + '-input', objects['inbox'], 5)
        grant('viewer', worker + '-control', objects['control'], 3)
        for name in ('inbox', 'outbox', 'journal'):
            grant('viewer', worker + '-' + name, objects[name], 1)
    for sender, destination in [('requester', 'ledger'), ('requester', 'coordinator'),
                                ('ledger', 'requester'), ('coordinator', 'requester')]:
        grant(sender, destination + '-delivery', resources[destination]['inbox'], 5)
    for role in ('requester', 'coordinator'):
        grant(role, 'timers', installed['timers'], 5)
    query = installed['query']
    grant('query', 'query-queue', query['queue'], 27)
    grant('query', 'query-upload', query['upload'], 3)
    grant('operator', 'query-queue', query['queue'], 5)
    grant('observer', 'timers', installed['timers'], 27)
    for role in ('observer', 'lifecycle'):
        grant(role, 'supervisor-state', resources['coordinator']['state'], 3)
        grant(role, 'child-control', resources['ledger']['control'], 7 if role == 'lifecycle' else 3)
    grant('observer', 'supervisor-inbox', resources['coordinator']['inbox'], 5)
    grant('observer', 'requester-inbox', resources['requester']['inbox'], 5)
    grant('operator', 'ledger-table', resources['ledger']['table'], 1)
    grant('operator', 'supervisor-state', resources['coordinator']['state'], 3)
    grant('operator', 'requester-state', resources['requester']['state'], 3)


def register_catalog(apply, definition, *, realm, resource, owner, registrar, audience, database_name):
    """Register the direct data domains and bind their initial database and schema."""
    domains = [apply('domain-' + name, {'register_domain': dict(registrar=registrar, actions=mask, lifetime_resource=resource)})
               for name, mask in (('database', 1), ('schema', 3), ('table', 15), ('stream', 31), ('queue', 31), ('kv', 15), ('connection', 3), ('source', 1), ('sink', 3), ('document', 15))]

    def binding(kind, identity):
        return list(hashlib.sha256(b'transit.catalog.authorization.binding.v1\0' + bytes.fromhex(definition)
            + struct.pack('<QQQBQ', realm, resource, 1, kind, identity)).digest())

    database = apply('database', {'register_object': dict(domain=domains[0], owner=owner, schema=None, binding=binding(1, 0))})
    schema = apply('schema', {'register_object': dict(domain=domains[1], owner=owner,
        schema={'kind': 'domain', 'id': database}, binding=binding(2, 1))})
    profile = dict(database_domain=domains[0], schema_domain=domains[1], table_domain=domains[2], stream_domain=domains[3], queue_domain=domains[4], kv_domain=domains[5], connection_domain=domains[6], source_domain=domains[7], sink_domain=domains[8], document_domain=domains[9],
        database=database, initial_schema=1, initial_schema_authority=schema)
    scope = dict(realm=realm, resource=resource, catalog=1)
    def name(value):
        return dict(len=len(value), bytes=list(value.encode()) + [0] * (63 - len(value)))
    catalog = dict(scope=scope, branch=1, partition=1, audience=audience, authority=profile,
        database_name=name(database_name), initial_schema_name=name('public'))
    return catalog
