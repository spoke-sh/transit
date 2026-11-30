"""Authenticate a replacement requester's fresh public registration."""
import json
from pathlib import Path
import selectors
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "launchers"))
from authorization import Changes
from common import write
from native_client import Client, public_key


class RequesterActivation:
    def __init__(self, directory, host, root_key, initial_seed, url, placement=None):
        self.directory, self.host, self.root, self.url = directory, host, root_key, url
        self.placement = placement
        self.initial_seed = initial_seed
        self.generation = None
        self.epoch = None
        self.previous_key = None
        directory.mkdir(mode=0o700)

    def execute(self, app, config):
        client = Client(self.host, self.url())
        binding = config["action"]["call"]["binding"]
        principal = int(binding["actor"]["connection"]["principal"])
        pid = int(binding["actor"]["pid"])
        realm = int(binding["activation"]["realm"])
        def query(kind):
            return client.query(self.root, dict(realm=realm, principal=0, kind=kind))
        native = query(dict(process=pid))["body"]["process"]["process"]
        expected = binding["activation"]
        workload = native["binding"]["workload"] if native["binding"] else None
        prior = int(expected["generation"]) if self.generation is None else self.generation
        if (native["pid"] != pid or native["owner"] != principal or native["generation"] != prior
                or native["code"] != int(expected["code"]) or native["lifecycle"] != "running"
                or workload != expected["workload"]):
            raise RuntimeError("Requester registration disagrees with the owned process")
        generation = native["generation"] + 1
        boot = dict(pid=pid, generation=generation)
        original = json.loads(json.dumps(config))
        original.pop("seed_file")
        original.update(bootstrap=boot)
        original["action"]["call"]["binding"]["activation"]["generation"] = str(generation)
        if self.epoch is None:
            identity = client.query(self.initial_seed, dict(realm=realm, principal=principal, kind=dict(
                authorization=dict(role=None, kind=dict(identity={})))))["body"]["authorization"]["body"]["identity"]
            assert identity["principal"] == principal
            self.epoch = identity["credential_epoch"]
            self.previous_key = public_key(self.initial_seed)

        def command(identity, body):
            path = self.directory / (identity + ".command")
            if path.exists():
                saved = json.loads(path.read_bytes())
                assert saved["body"] == body
            else:
                sequence = query(dict(capabilities={}))["principal_sequence"] + 1
                saved = dict(body=body, frozen=client.prepare(self.root, dict(
                    realm=realm, principal=0, sequence=sequence, command=body)))
                write(path, saved)
            receipt = client.call(saved["frozen"])
            return receipt["position"]

        changes = Changes(self.directory, command, query)
        proc = None
        try:
            if self.placement:
                handle, registration = self.placement.register(original)
            else:
                proc = subprocess.Popen([*app, "--bootstrap-json", json.dumps(original)],
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                with selectors.DefaultSelector() as readable:
                    readable.register(proc.stdout, selectors.EVENT_READ)
                    if not readable.select(15):
                        raise TimeoutError("Missing public requester registration")
                    registration = json.loads(proc.stdout.readline())["growing_bootstrap"]
            key = registration["public_key"]
            assert registration == dict(version=1, realm=realm, principal=principal, public_key=key, **boot)
            assert len(key) == 32 and key != self.previous_key
            name = f"exchange-{pid}-{generation}"
            rotation = changes.publish(name, dict(rotate_credential=dict(principal=principal, expected_epoch=self.epoch, public_key=key)))
            self.epoch = rotation["id"]
            self.previous_key = key
            command(name + "-own", dict(own=dict(pid=pid, expected_generation=generation - 1, worker=principal)))
            self.generation = generation
            if self.placement:
                try:
                    result = self.placement.finish(handle, accepts=lambda v: "correlation" in v or "disposition" in v)
                except RuntimeError as err:
                    return subprocess.CompletedProcess(app, 1, "", str(err))
                return subprocess.CompletedProcess(app, 0, json.dumps(result), "")
            stdout, stderr = proc.communicate(timeout=180)
            return subprocess.CompletedProcess(app, proc.returncode, stdout, stderr)
        finally:
            if proc is not None and proc.poll() is None:
                proc.kill()
                proc.wait(timeout=10)
