"""Finite operator placement in an isolated namespace of the owned reference cluster.

The caller runs in Substrate/gVisor; the trusted effect worker runs in an egress-
confined pod. This does not create growing runtime bindings or a second authority.
"""
import base64
import json
import os
from pathlib import Path
import socket
import shutil
import subprocess
import sys
import time
import uuid

from exchange.compose import Compose, ROOT
from server_config import wait_started


class Pod:
    def __init__(self, placement, name, uid):
        self.placement, self.name, self.uid = placement, name, uid

    def poll(self):
        value = self.placement.get("pod", self.name, missing=True)
        if value is None or value["metadata"]["uid"] != self.uid: return 0
        return None if value["status"]["phase"] in ("Pending", "Running") else 0

    def kill(self):
        value = self.placement.get("pod", self.name, missing=True)
        if value and value["metadata"]["uid"] == self.uid:
            self.placement.kube("delete", "pod", self.name, "--grace-period=0", "--force", "--wait=true")

    def wait(self, timeout):
        deadline = time.monotonic() + timeout
        while self.poll() is None:
            if time.monotonic() >= deadline: raise TimeoutError("Pod did not stop")
            time.sleep(.1)


class Reference(Compose):
    def __init__(self, work, protocol="http"):
        if sys.platform != "linux" or os.uname().machine != "x86_64":
            raise RuntimeError("The reference exchange example currently requires Linux x86_64")
        if not (ROOT / ".cache/reference/state.json").exists() or not (ROOT / ".cache/reference/runtime-image.json").exists():
            raise RuntimeError("Prepare the owned reference infrastructure and runtime image before this task; see the reference launcher guide")
        self.state = json.loads((ROOT / ".cache/reference/state.json").read_text())
        self.pins = json.loads((ROOT / "deploy/reference/versions.json").read_text())
        self.runtime = json.loads((ROOT / ".cache/reference/runtime-image.json").read_text())
        if self.runtime["registry"] != self.state["registry_id"] or self.runtime["revision"] != self.pins["substrate"]:
            raise RuntimeError("Reference runtime image does not match the owned infrastructure")
        self.context = ["--kubeconfig", str(ROOT / ".cache/reference/kubeconfig"), "--context", "kind-" + self.state["cluster"]]
        self.namespace = "transit-" + protocol + "-" + uuid.uuid4().hex[:10]
        self.namespace_uid = None
        self.forwards = {}
        self.actors = []
        self.counter = 0
        self.values = None
        super().__init__(work, protocol)
        prefix = ROOT / f".cache/{self.protocol}-example/images"
        subprocess.run(["zig", "build", "probe", "-Doptimize=ReleaseSafe", "-Dtarget=x86_64-linux-musl", "--prefix", str(prefix / "static")], cwd=ROOT, check=True, timeout=300)
        probe = prefix / "probe"
        probe.mkdir(exist_ok=True)
        (probe / "app").unlink(missing_ok=True)
        shutil.copyfile(prefix / "static/bin/isolation-probe", probe / "app")
        (probe / "app").chmod(0o555)
        (probe / "Dockerfile").write_text('FROM scratch\nCOPY app /bin/app\nENTRYPOINT ["/bin/app"]\n')
        self.env["EXCHANGE_PROBE_IMAGE"] = self.image(probe)
        # Only publish the images built for this example, never update services
        # or provider infrastructure in an existing application namespace.
        for role in (*(self.binary_names or dict(NODE=None, CALLER=None, CONNECTOR=None)), "PEER", "PROBE"):
            image = self.env["EXCHANGE_" + role + "_IMAGE"]
            repository = f"localhost:{self.state['port']}/transit-{self.protocol}-example-{role.lower()}"
            tag = repository + ":" + image.split(":")[1][:16]
            subprocess.run(["docker", "tag", image, tag], check=True, timeout=15)
            subprocess.run(["docker", "push", tag], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=180)
            records = json.loads(subprocess.check_output(["docker", "inspect", tag], text=True))
            self.env["EXCHANGE_" + role + "_IMAGE"] = next(d for d in records[0]["RepoDigests"] if d.startswith(repository + "@"))

    @property
    def authority(self):
        return f"http://node.{self.namespace}.svc.cluster.local:8080"

    def kube(self, *args, input=None, timeout=180, missing=False):
        result = subprocess.run(["kubectl", *self.context, "-n", self.namespace, *args], input=input,
                                text=True, capture_output=True, timeout=timeout)
        if result.returncode:
            if missing and "NotFound" in result.stderr: return None
            raise RuntimeError(result.stderr[-4000:])
        return result.stdout

    def ate(self, *args, missing=False):
        result = subprocess.run(["kubectl-ate", *self.context, "-o", "json", *map(str, args)],
                                text=True, capture_output=True, timeout=45)
        if result.returncode:
            if missing and ("NotFound" in result.stderr or "not found" in result.stderr): return None
            raise RuntimeError(result.stderr[-4000:])
        return result.stdout

    def get(self, kind, name, missing=False):
        value = self.kube("get", kind, name, "-o", "json", missing=missing)
        return json.loads(value) if value else None

    def apply(self, value):
        self.kube("apply", "-f", "-", input=json.dumps(value))

    def setup(self):
        if self.namespace_uid is not None: return
        # Create, never adopt. Cleanup checks the recorded UID before deletion.
        self.kube("create", "namespace", self.namespace)
        self.namespace_uid = self.get("namespace", self.namespace)["metadata"]["uid"]
        if self.server_owned:
            operator = self.work / 'operator'
            root_seed = operator / ('root.seed' if (operator / 'root.seed').exists() else 'seed.key')
            data = dict(root=base64.b64encode(root_seed.read_bytes()).decode())
            for name in ('object-credentials.json', 'object-ca.pem'):
                if (operator / name).exists():
                    data[name] = base64.b64encode((operator / name).read_bytes()).decode()
            self.apply(dict(apiVersion='v1', kind='Secret', metadata=dict(name='server-root'), data=data))
        elif not hasattr(self, 'node_volumes'):
            self.apply(dict(apiVersion='v1', kind='PersistentVolumeClaim', metadata=dict(name='native-authority'),
                spec=dict(accessModes=['ReadWriteOnce'], resources=dict(requests=dict(storage='1Gi')))))
        node_config = json.loads((self.work / 'operator/node.json').read_text())
        if self.server_owned:
            tier = node_config.get('storage', {}).get('object_storage')
            if tier:
                for field in ('credentials_file', 'ca_file'):
                    if tier.get(field): tier[field] = '/secrets/' + Path(tier[field]).name
        self.values = {"node": {"nameOverride": "node", "enabled": False, "image": self.env["EXCHANGE_NODE_IMAGE"],
                                  "config": node_config, "existingSecret": "server-root"},
                       "workerPool": {"nameOverride": "caller", "enabled": True, "labels": {"transit.dev/exchange-example": self.namespace},
                           "spec": {"replicas": 2, "workerImage": self.runtime["image"], "template": {
                               "nodeSelector": {"ate.dev/substrate-version": self.pins["substrate"][:8]},
                               "resources": {"requests": {"cpu": "100m", "memory": "512Mi"}, "limits": {"cpu": "1", "memory": "1Gi"}}}}}}
        self.deploy()
        self.ate("create", "atespace", self.namespace)

    def deploy(self):
        values = self.work / "reference-values.json"
        values.write_text(json.dumps(self.values))
        result = subprocess.run(["helm", "--kubeconfig", self.context[1], "--kube-context", self.context[3],
            "upgrade", "--install", "exchange-example", str(ROOT / "deploy/reference/chart"), "--namespace", self.namespace,
            "--values", str(values), "--wait", "--wait-for-jobs", "--timeout", "180s", "--history-max", "3"],
            capture_output=True, text=True, timeout=200)
        if result.returncode: raise RuntimeError(result.stderr[-4000:])

    def initialize(self):
        self.setup()
        if not self.server_owned:
            self.secret('native-fixture', self.work / 'operator')
            self.apply(dict(apiVersion='batch/v1', kind='Job', metadata=dict(name='native-initialize'),
                spec=dict(backoffLimit=0, activeDeadlineSeconds=120, template=dict(
                    metadata=dict(labels=self.native_fixture_labels()), spec=dict(
                    restartPolicy='Never', automountServiceAccountToken=False,
                    securityContext=dict(runAsUser=65532, runAsGroup=65532, runAsNonRoot=True, fsGroup=65532),
                    containers=[dict(name='initialize', image=self.env['EXCHANGE_NODE_IMAGE'],
                        args=['/operator/node.json', '--initialize'],
                        volumeMounts=[dict(name='files', mountPath='/operator', readOnly=True), dict(name='authority', mountPath='/authority')])],
                    volumes=[dict(name='files', secret=dict(secretName='native-fixture')), dict(name='authority', persistentVolumeClaim=dict(claimName='native-authority'))])))))
            self.kube('wait', '--for=condition=complete', 'job/native-initialize', '--timeout=150s')
            # The completed initializer shares the chart's storage-access labels;
            # remove it before recovery waits select the authority deployment.
            self.kube('delete', 'job/native-initialize', '--wait=true')
            Reference.start(self, 'node')
            return
        self.values["node"]["enabled"] = True
        self.deploy()

    def stop_for_recovery(self, service, process):
        # Hold replacements until the durable store has recovered. Deleting a
        # Deployment pod alone immediately creates another running executor.
        self.kube("scale", "deployment/" + service, "--replicas=0", "--current-replicas=1")
        process.kill()
        process.wait(timeout=10)
        deployment = self.get("deployment", service)
        selector = ",".join(k + "=" + v for k, v in deployment["spec"]["selector"]["matchLabels"].items())
        self.kube("wait", "--for=delete", "pod", "-l", selector, "--timeout=60s")

    def table_config(self, table):
        secret = self.get('secret', 'server-root')
        table = dict(table, registrar=dict(principal=0, seed_file='/secrets/root'))
        secret['data']['table.json'] = base64.b64encode(json.dumps(table).encode()).decode()
        self.kube('replace', '-f', '-', input=json.dumps(secret))
        self.values['node']['config']['external']['table_file'] = '/secrets/table.json'
        self.deploy()

    def wait_pod(self, service):
        self.kube("rollout", "status", "deployment/" + service, "--timeout=180s")
        deployment = self.get("deployment", service)
        selector = deployment["spec"]["selector"]["matchLabels"]
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline:
            pods = json.loads(self.kube("get", "pods", "-l", ",".join(k + "=" + v for k, v in selector.items()), "-o", "json"))["items"]
            for pod in pods:
                if not pod["metadata"].get("deletionTimestamp") and any(c["type"] == "Ready" and c["status"] == "True" for c in pod["status"].get("conditions", [])):
                    process = Pod(self, pod["metadata"]["name"], pod["metadata"]["uid"])
                    if service == "node" and self.server_owned:
                        wait_started(process, lambda: self.kube("logs", process.name, "-c", "node"))
                    return process
            time.sleep(.2)
        raise TimeoutError("No ready pod for " + service)

    def start(self, service):
        self.setup()
        if service == 'node' and not self.server_owned:
            self.secret('native-fixture', self.work / 'operator')
            self.pod_deployment('node', dict(name='node', image=self.env['EXCHANGE_NODE_IMAGE'],
                args=['/operator/node.json'], volumeMounts=[dict(name='files', mountPath='/operator', readOnly=True), dict(name='authority', mountPath='/authority')],
                readinessProbe=dict(httpGet=dict(path='/health', port=8080), periodSeconds=1)),
                [dict(name='files', secret=dict(secretName='native-fixture')), dict(name='authority', persistentVolumeClaim=dict(claimName='native-authority'))],
                labels=self.native_fixture_labels())
            self.apply(dict(apiVersion='v1', kind='Service', metadata=dict(name='node'),
                spec=dict(selector=self.native_fixture_labels(), ports=[dict(port=8080, targetPort=8080)])))
            return self.wait_pod('node')
        if service == "peer":
            self.secret("peer-files", self.work / "peer")
            container = {"name": "peer", "image": self.env["EXCHANGE_PEER_IMAGE"], "args": ["/peer/config.json"],
                         "volumeMounts": [{"name": "files", "mountPath": "/peer", "readOnly": True}, {"name": "output", "mountPath": "/peer-output"}],
                         "readinessProbe": {"tcpSocket": {"port": 8443}, "periodSeconds": 1}}
            self.pod_deployment("peer", container, [{"name": "files", "secret": {"secretName": "peer-files"}}, {"name": "output", "emptyDir": {}}])
            self.apply({"apiVersion": "v1", "kind": "Service", "metadata": {"name": "peer"},
                        "spec": {"selector": {"app": "exchange-peer"}, "ports": [{"port": 8443, "targetPort": 8443}]}})
        return self.wait_pod(service)

    def url(self, service, port=None):
        previous = self.forwards.get(service)
        if previous:
            previous[0].terminate(); previous[0].wait(timeout=10)
            previous[2].close()
        if port is None:
            with socket.socket() as listener:
                listener.bind(("127.0.0.1", 0))
                port = listener.getsockname()[1]
        log = (self.work / (service + "-forward.log")).open("w+")
        forward = subprocess.Popen(["kubectl", *self.context, "-n", self.namespace, "port-forward", "service/" + service, f"{port}:8080"], stdout=log, stderr=subprocess.STDOUT)
        self.forwards[service] = (forward, port, log)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            if forward.poll() is not None:
                raise RuntimeError(f"Port forward for {service} exited before accepting connections")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=.25):
                    return f"http://127.0.0.1:{port}"
            except (ConnectionError, TimeoutError):
                time.sleep(.05)
        raise TimeoutError(f"Port forward for {service} did not start")

    def address(self, service, network=None):
        return self.get("service", service)["spec"]["clusterIP"]

    def secret(self, name, directory):
        data = {p.name: base64.b64encode(p.read_bytes()).decode() for p in directory.iterdir() if p.is_file() and p.name in ("node.json", "seed.key", "credential", "ca.pem", "tls.key", "config.json", "object-credentials.json", "object-ca.pem")}
        self.apply({"apiVersion": "v1", "kind": "Secret", "metadata": {"name": name}, "data": data})

    def native_fixture_labels(self):
        # Identify this fixture's authority independently of application pods.
        return {'app': 'node', 'app.kubernetes.io/name': 'transit',
                'app.kubernetes.io/instance': 'exchange-example',
                'app.kubernetes.io/component': 'node'}

    def pod_deployment(self, name, container, volumes, init_containers=(), *, labels=None):
        labels = labels or {'app': 'exchange-' + name}
        container.update(securityContext={"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}},
                         resources={"requests": {"cpu": "100m", "memory": "64Mi"}, "limits": {"cpu": "1", "memory": "512Mi"}})
        self.apply({"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": name}, "spec": {
            "replicas": 1, "strategy": {"type": "Recreate"}, "selector": {"matchLabels": labels},
            "template": {"metadata": {"labels": labels}, "spec": {"automountServiceAccountToken": False,
                "securityContext": {"runAsUser": 65532, "runAsGroup": 65532, "runAsNonRoot": True, "fsGroup": 65532},
                "initContainers": list(init_containers), "containers": [container], "volumes": volumes}}}})

    def caller_template(self, name, config):
        document = json.dumps(config, separators=(",", ":"), ensure_ascii=True)
        # Substrate bounds each argument at 4096 bytes. Exchange accepts its
        # complete bounded public configuration in adjacent UTF-8 fragments.
        chunks = [document[i:i+4096] for i in range(0, len(document), 4096)] if self.protocol in ("http", "grpc") else [document]
        return {"metadata": {"atespace": self.namespace, "name": name},
            "workerSelector": {"matchLabels": {"transit.dev/exchange-example": self.namespace}},
            "containers": [{"name": "caller", "image": self.env["EXCHANGE_CALLER_IMAGE"],
                "command": ["/bin/app", "--bootstrap-json", *chunks],
                "volumeMounts": [{"name": "runtime-data", "mountPath": "/runtime-data"}]}],
            "volumes": [{"name": "runtime-data", "durableDir": {}}],
            "resources": {"limits": [{"name": "cpu", "quantity": "1"}, {"name": "memory", "quantity": "512Mi"}]},
            "snapshotsConfig": {"storageLocation": f"gs://ate-snapshots/{self.namespace}/", "onPause": "SNAPSHOT_CONTENT_SCOPE_DATA",
                                "onCommit": "SNAPSHOT_CONTENT_SCOPE_DATA", "onResume": {"fromData": "RESUME_SOURCE_COLD_BOOT"}},
            "sandboxConfig": {"sandboxClass": "SANDBOX_CLASS_GVISOR", "configName": "gvisor-default"}}

    def actor(self, handle):
        actor = json.loads(self.ate("get", "actor", handle["name"], "-a", self.namespace))
        assert actor["metadata"]["uid"] == handle["uid"] and actor["actorTemplate"] == {"atespace": self.namespace, "name": handle.get("template_name", handle["name"])}
        if actor["status"]["state"] == "ACTOR_STATE_RUNNING":
            assert actor["status"]["currentActorTemplateUid"] == handle["template_uid"]
        return actor

    def messages(self, handle):
        output = self.actor_logs(handle)
        values = []
        for line in output.splitlines():
            if line.startswith('error: '):
                raise RuntimeError(line)
            try:
                value = json.loads(line)
                if "message" in value:
                    if value['message'].startswith('error: '):
                        raise RuntimeError(value['message'])
                    value = json.loads(value["message"])
                else:
                    # Substrate attaches a physical log timestamp to JSON
                    # stdout; it is not part of the caller's durable result.
                    value.pop("time", None)
                if isinstance(value, dict): values.append(value)
            except (ValueError, TypeError): pass
        return values

    def actor_logs(self, handle):
        before = self.actor(handle)
        if before["status"]["state"] != "ACTOR_STATE_RUNNING": return ""
        worker = before["status"]["workerAssignment"]["workerPodUid"]
        pods = json.loads(self.kube("get", "pods", "-o", "json"))["items"]
        assert any(p["metadata"]["uid"] == worker for p in pods), "Registration came from an unexpected worker"
        output = self.ate("logs", "actor", handle["name"], "-a", self.namespace, "-c", "caller")
        after = self.actor(handle)
        assert after["status"]["workerAssignment"] == before["status"]["workerAssignment"] and after["status"]["state"] == "ACTOR_STATE_RUNNING"
        return output

    def launch_actor(self, template, *, extra_hosts=()):
        name = template["metadata"]["name"]
        path = self.work / (name + "-template.json")
        path.write_text(json.dumps(template))
        created = json.loads(self.ate("create", "actor-template", "-f", path))
        actor = json.loads(self.ate("create", "actor", name, "-a", self.namespace, "--template", self.namespace + "/" + name))
        handle = {"name": name, "uid": actor["metadata"]["uid"], "template_uid": created["metadata"]["uid"]}
        self.actors.append(handle)
        policy = self.work / "caller-egress.json"
        policy.write_text(json.dumps({"rules": [{"hostnames": {"patterns": ["node." + self.namespace + ".svc.cluster.local", *extra_hosts]}}]}))
        self.ate("create", "egress-policy", name, "-a", self.namespace, "-f", policy)
        assert json.loads(self.ate("get", "egress-policy", name, "-a", self.namespace))["rules"] == json.loads(policy.read_text())["rules"]
        self.resume_actor(name)
        return handle

    def resume_actor(self, name):
        deadline = time.monotonic() + 120
        while True:
            try:
                self.ate("resume", "actor", name, "-a", self.namespace)
                return
            except RuntimeError as error:
                if "ResourceExhausted" not in str(error) or time.monotonic() >= deadline: raise
                # A killed worker needs replacement capacity; a recorded Transit
                # owner is not a promise that the provider can place it yet.
                time.sleep(1)

    def register(self, config):
        for handle in self.actors:
            if handle.get("stopped"): continue
            previous = self.actor(handle)
            if previous["status"]["state"] == "ACTOR_STATE_RUNNING":
                self.ate("suspend", "actor", handle["name"], "-a", self.namespace)
            handle["stopped"] = True
        self.counter += 1
        name = "caller-" + str(self.counter)
        config = config | {"url": self.authority, "park_after_result_ms": 300000}
        handle = self.launch_actor(self.caller_template(name, config))
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline:
            registrations = [m["growing_bootstrap"] for m in self.messages(handle) if "growing_bootstrap" in m]
            if len(registrations) > 1: raise RuntimeError("Ambiguous physical registration")
            if registrations: return handle, registrations[0]
            time.sleep(.2)
        raise TimeoutError("Substrate caller did not register")

    def finish(self, handle, accepts=lambda record: "phase" in record):
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline:
            values = [m for m in self.messages(handle) if accepts(m)]
            if values:
                assert len(values) == 1
                return values[0]
            time.sleep(.2)
        raise TimeoutError("Substrate caller did not complete: " +
            self.actor(handle)['status']['state'] + '\n' + self.actor_logs(handle)[-2000:])

    def kill_caller_worker(self):
        handle = self.actors[-1]
        actor = self.actor(handle)
        uid = actor["status"]["workerAssignment"]["workerPodUid"]
        pods = json.loads(self.kube("get", "pods", "-o", "json"))["items"]
        pod = next(p for p in pods if p["metadata"]["uid"] == uid)
        self.kube("delete", "pod", pod["metadata"]["name"], "--grace-period=0", "--force", "--wait=true")

    def peer_requests(self):
        pod = self.wait_pod("peer")
        executable = str(Path(sys.executable).resolve())
        return json.loads(self.kube("exec", pod.name, "-c", "peer", "--", executable, "-c", "print(open('/peer-output/requests.json').read())"))

    def stop_peer(self, peer):
        self.kube("scale", "deployment/peer", "--replicas=0")
        # Allow the Kubernetes termination grace period plus deletion propagation.
        peer.wait(timeout=90)

    def invoke(self, service, *args):
        if service == "caller-probe":
            template = self.caller_template("caller-probe", {})
            checks = [{"label": "target-" + str(i), "url": "http://" + target + "/"} for i, target in enumerate(args[2:])]
            checks += [{"label": "kubernetes", "url": "http://kubernetes.default.svc.cluster.local:443/"},
                       {"label": "substrate", "url": "http://api.ate-system.svc.cluster.local:443/"}]
            template["containers"][0].update(image=self.env["EXCHANGE_PROBE_IMAGE"], command=["/bin/app", json.dumps({"authority": self.authority + "/health", "checks": checks})])
            handle = self.launch_actor(template)
            deadline = time.monotonic() + 180
            while time.monotonic() < deadline:
                logs = self.actor_logs(handle)
                if "denied=false" in logs or "error:" in logs: raise RuntimeError("Caller isolation probe failed: " + logs[-2000:])
                if "ISOLATION_PROOF_PASSED" in logs:
                    self.ate("suspend", "actor", handle["name"], "-a", self.namespace)
                    handle["stopped"] = True
                    return {"authority": "reachable", "denied": len(args[2:])}
                time.sleep(.2)
            raise TimeoutError("Caller isolation probe did not complete")
        if service != "connector": raise RuntimeError("Unsupported reference invocation")
        self.counter += 1
        name = "connector-" + str(self.counter)
        self.secret(name, self.work / "connector")
        dns = json.loads(self.kube("get", "service", "kube-dns", "-n", "kube-system", "-o", "json"))["spec"]["clusterIP"]
        node_ip, peer_ip = self.address("node"), self.address("peer")
        rules = f'''set -eu
iptables -w -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -w -A OUTPUT -p tcp -d {node_ip} --dport 8080 -j ACCEPT
iptables -w -A OUTPUT -p tcp -d {peer_ip} --dport 8443 -j ACCEPT
iptables -w -A OUTPUT -p udp -d {dns} --dport 53 -j ACCEPT
iptables -w -A OUTPUT -p tcp -d {dns} --dport 53 -j ACCEPT
iptables -w -A OUTPUT -p tcp -j REJECT --reject-with tcp-reset
iptables -w -A OUTPUT -j REJECT
ip6tables -w -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
ip6tables -w -A OUTPUT -p tcp -j REJECT --reject-with tcp-reset
ip6tables -w -A OUTPUT -j REJECT
'''
        denied = ["1.1.1.1:443"]
        for namespace, target in (("default", "kubernetes"), ("ate-system", "api")):
            address = json.loads(self.kube("get", "service", target, "-n", namespace, "-o", "json"))["spec"]["clusterIP"]
            denied.append(address + ":443")
        secure = {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}}
        self.apply({"apiVersion": "v1", "kind": "Pod", "metadata": {"name": name}, "spec": {
            "restartPolicy": "Never", "automountServiceAccountToken": False,
            "securityContext": {"runAsUser": 65532, "runAsGroup": 65532, "runAsNonRoot": True, "fsGroup": 65532},
            "initContainers": [
                {"name": "egress", "image": self.pins["kind_node"], "command": ["sh", "-ec", rules],
                 "securityContext": {"runAsUser": 0, "runAsNonRoot": False, "allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"], "add": ["NET_ADMIN"]}}},
                {"name": "probe", "image": self.env["EXCHANGE_PEER_IMAGE"], "args": ["probe", self.authority, *denied], "securityContext": secure}],
            "containers": [{"name": "connector", "image": self.env["EXCHANGE_CONNECTOR_IMAGE"], "args": list(args) or ["/connector/config.json"],
                "securityContext": secure, "env": [{"name": "LOG_LEVEL", "value": "warn"}],
                "resources": {"requests": {"cpu": "100m", "memory": "64Mi"}, "limits": {"cpu": "1", "memory": "512Mi"}},
                "volumeMounts": [{"name": "files", "mountPath": "/connector", "readOnly": True}]}],
            "volumes": [{"name": "files", "secret": {"secretName": name}}]}})
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline:
            pod = self.get("pod", name)
            if pod["status"]["phase"] in ("Succeeded", "Failed"):
                stdout = self.kube("logs", name, "-c", "connector")
                if pod["status"]["phase"] != "Succeeded": raise RuntimeError("Connector failed: " + stdout[-3000:])
                values = [json.loads(line) for line in stdout.splitlines() if line.startswith('{"exchange"')]
                transactional = args == ("--transactional", "/connector/config.json")
                if not transactional:
                    assert len(values) == 1
                self.kube("delete", "pod", name, "--wait=true")
                self.kube("delete", "secret", name)
                return None if transactional else values[0]
            time.sleep(.2)
        raise TimeoutError("Reference connector did not finish")

    def call(self, *args, timeout=120):
        # Diagnostic compatibility with the runner; no Docker lifecycle here.
        if args[0] == "ps": return self.kube("get", "pods", "-o", "wide")
        if args[0] == "logs": return self.kube("logs", "-l", "app.kubernetes.io/instance=exchange-example", "--all-containers", "--tail=40", missing=True) or ""
        raise RuntimeError("Unsupported reference diagnostic operation")

    def delete_owned(self, kind, name, uid, deadline):
        # Provider deletion can outlive its RPC and temporarily lock the actor's
        # template. Observe removal before deleting dependent resources; every
        # repeated physical cleanup request remains bound to the recorded UID.
        while True:
            current = self.ate("get", kind, name, "-a", self.namespace, missing=True)
            if current is None: return
            if json.loads(current)["metadata"]["uid"] != uid:
                raise RuntimeError("Owned provider resource changed; refusing cleanup")
            if time.monotonic() >= deadline:
                raise TimeoutError("Provider did not remove owned " + kind)
            try:
                self.ate("delete", kind, name, "-a", self.namespace, missing=True)
            except RuntimeError as error:
                if "code = Aborted desc = another operation is in progress" not in str(error):
                    raise
            time.sleep(.2)

    def close(self):
        for child, _, log in self.forwards.values():
            if child.poll() is None: child.terminate()
            child.wait(timeout=10); log.close()
        if self.namespace_uid is None: return
        current = self.get("namespace", self.namespace, missing=True)
        if not current or current["metadata"]["uid"] != self.namespace_uid: raise RuntimeError("Owned namespace changed; refusing cleanup")
        for handle in reversed(self.actors):
            actor = self.actor(handle)
            if actor["status"]["state"] == "ACTOR_STATE_RUNNING":
                self.ate("suspend", "actor", handle["name"], "-a", self.namespace)
            deadline = time.monotonic() + 120
            while self.actor(handle)["status"]["state"] in ("ACTOR_STATE_RUNNING", "ACTOR_STATE_SUSPENDING"):
                if time.monotonic() >= deadline: raise TimeoutError("Actor did not suspend for cleanup")
                time.sleep(.2)
            self.delete_owned("actor", handle["name"], handle["uid"], deadline)
            self.delete_owned("actor-template", handle.get("template_name", handle["name"]), handle["template_uid"], deadline)
        self.ate("delete", "atespace", self.namespace, missing=True)
        self.kube("delete", "namespace", self.namespace, "--wait=true", timeout=180)
