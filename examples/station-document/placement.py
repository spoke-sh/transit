"""Reuse physical operator tooling; Document semantics remain in Zig binaries."""
import base64
from contextlib import contextmanager
import json
from pathlib import Path
import secrets
import sys
import time
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "exchange"))
from compose import Compose as BaseCompose
from reference import Reference as BaseReference


class Compose(BaseCompose):
    binary_names = {'NODE': 'transit', 'CALLER': 'example-station-document'}
    def __init__(self, work):
        super().__init__(work, "document")
        self.command[-1] = str(Path(__file__).with_name("docker-compose.yaml"))

    def invoke(self, service, *args):
        return json.loads(self.call("run", "--rm", "--no-deps", "-T", service, *args, timeout=900))

    def stop_for_recovery(self, service, process):
        process.kill()
        process.wait(timeout=10)


class Reference(BaseReference):
    binary_names = Compose.binary_names

    def __init__(self, work, protocol="document"):
        super().__init__(work, protocol)
        self.editors = {}
        self.epochs = {}
        self.relay_host = f'document-reply.{self.namespace}.svc.cluster.local'

    def stop_for_recovery(self, service, process):
        # Hold replacements until the durable store has recovered. Deleting a
        # Deployment pod alone immediately creates another running executor.
        self.kube("scale", "deployment/" + service, "--replicas=0", "--current-replicas=1")
        process.kill()
        process.wait(timeout=10)
        deployment = self.get("deployment", service)
        selector = ",".join(k + "=" + v for k, v in deployment["spec"]["selector"]["matchLabels"].items())
        self.kube("wait", "--for=delete", "pod", "-l", selector, "--timeout=60s")

    def start(self, service):
        self.setup()
        if self.get("deployment", service)["spec"]["replicas"] == 0:
            self.kube("scale", "deployment/" + service, "--replicas=1", "--current-replicas=0")
        return super().start(service)

    def table_config(self, table):
        secret = self.get('secret', 'server-root')
        table = dict(table, registrar=dict(principal=0, seed_file='/secrets/root'))
        secret['data']['table.json'] = base64.b64encode(json.dumps(table).encode()).decode()
        self.kube('replace', '-f', '-', input=json.dumps(secret))
        self.values['node']['config']['external']['table_file'] = '/secrets/table.json'
        self.deploy()

    @contextmanager
    def lost_reply(self, port, operation):
        from editors import lost_acceptance
        # The sandbox may reach this one private relay. Its sole upstream is the
        # tested authority. MinIO and the provider APIs remain outside its policy.
        with lost_acceptance(port, operation, listen=self.cold_address) as (endpoint, receipts):
            target_port = urlsplit(endpoint).port
            name = 'document-reply'
            self.apply(dict(apiVersion='v1', kind='Service', metadata=dict(name=name),
                            spec=dict(ports=[dict(name='http', port=8080, protocol='TCP', targetPort=target_port)])))
            self.apply(dict(apiVersion='discovery.k8s.io/v1', kind='EndpointSlice',
                            metadata=dict(name=name, labels={'kubernetes.io/service-name': name}),
                            addressType='IPv4', ports=[dict(name='http', port=target_port, protocol='TCP')],
                            endpoints=[dict(addresses=[self.cold_address], conditions=dict(ready=True))]))
            try:
                yield f'http://{self.relay_host}:8080', receipts
            finally:
                self.kube('delete', 'service', name)
                self.kube('delete', 'endpointslice', name)

    def suspended(self, handle):
        phase = self.actor(handle)['status']['state']
        if phase == 'ACTOR_STATE_CRASHED':
            self.ate('revert', 'actor', handle['name'], '-a', self.namespace)
        elif phase == 'ACTOR_STATE_RUNNING':
            self.ate('suspend', 'actor', handle['name'], '-a', self.namespace)
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            if self.actor(handle)['status']['state'] == 'ACTOR_STATE_SUSPENDED':
                return
            time.sleep(.25)
        raise TimeoutError('Document editor did not suspend')

    def activate(self, name, config):
        handle = self.editors.get(name)
        if handle is None:
            handle = self.launch_actor(self.caller_template(name, config), extra_hosts=(self.relay_host,))
            self.editors[name] = handle
            return handle
        self.suspended(handle)
        self.counter += 1
        target = f'{name}-{self.counter}'
        template = self.caller_template(target, config)
        path = self.work / (target + '-template.json')
        path.write_text(json.dumps(template))
        created = json.loads(self.ate('create', 'actor-template', '-f', path))
        previous = handle.get('template_name', name)
        previous_uid = handle['template_uid']
        # The same Actor and data volume carry the editor's exact original
        # across a cold boot. A template name alone cannot select a replacement.
        self.ate('update', 'actor', name, '-a', self.namespace, '--expected-uid', handle['uid'],
                 '--expected-template', previous, '--template', target)
        handle.update(template_name=target, template_uid=created['metadata']['uid'])
        assert self.actor(handle)['status']['state'] == 'ACTOR_STATE_SUSPENDED'
        self.delete_owned('actor-template', previous, previous_uid, time.monotonic() + 120)
        self.resume_actor(name)
        return handle

    def wait_message(self, handle, tag, challenge):
        deadline = time.monotonic() + 150
        while time.monotonic() < deadline:
            messages = self.messages(handle)
            indexes = [i for i, record in enumerate(messages) if record.get(tag, {}).get('challenge') == challenge]
            if indexes:
                index, = indexes
                return messages, index
            time.sleep(.25)
        raise TimeoutError(f'Document editor did not emit {tag}')

    def editor(self, name, config, policy, role, *, pages, error):
        challenge = list(secrets.token_bytes(16))
        config = dict(config, directory='/runtime-data', registration=dict(challenge=challenge, role=role))
        handle = self.activate(name, config)
        messages, index = self.wait_message(handle, 'editor_registration', challenge)
        registered = messages[index]['editor_registration']
        connection = config['catalog']['connection']
        assert registered['connection'] == connection and registered['role'] == role
        public_key = registered['public_key']
        assert len(public_key) == 32 and all(type(b) is int and 0 <= b <= 255 for b in public_key)
        principal = connection['principal']
        if name in self.epochs:
            change = dict(rotate_credential=dict(principal=principal, expected_epoch=self.epochs[name], public_key=public_key))
        else:
            change = dict(bind_credential=dict(principal=principal, role=role, public_key=public_key, pid=None))
        epoch = policy.change_receipt(change)['id']
        self.epochs[name] = epoch
        messages, end = self.wait_message(handle, 'editor_complete', challenge)
        index, = [i for i, m in enumerate(messages) if m.get('editor_authorized') == dict(challenge=challenge, epoch=epoch)]
        assert end > index
        failure = messages[end]['editor_complete']['failure']
        if error:
            assert failure, config['command']
            return None
        assert failure is None, (config['command'], failure)
        values = messages[index + 1:end]
        if pages:
            return values
        value, = values
        return value

    def lose_editor_worker(self, name):
        handle = self.editors[name]
        assignment = self.actor(handle)['status']['workerAssignment']['workerPodUid']
        pods = json.loads(self.kube('get', 'pods', '-o', 'json'))['items']
        pod, = [x for x in pods if x['metadata']['uid'] == assignment]
        self.kube('delete', 'pod', pod['metadata']['name'], '--grace-period=0', '--force', '--wait=true')
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            if self.actor(handle)['status']['state'] in ('ACTOR_STATE_CRASHED', 'ACTOR_STATE_SUSPENDED'):
                return
            time.sleep(.5)
        raise TimeoutError('Provider did not observe editor worker loss')
