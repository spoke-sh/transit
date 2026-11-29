"""Development provisioning through the shared client; never an execution authority."""
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import subprocess
import time
import urllib.error
import urllib.request
from urllib.parse import urlsplit

import settings
from native_client import Client, ClientError, public_key

ROOT = Path(__file__).resolve().parents[1]
DEFINITION = json.loads((ROOT / "contracts/transit-v1.schema.json").read_text())["x-transit"]["definition"]
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, url):
        return None


HTTP = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
SERVICES = ("node", "counter", "board")


def read_json(response, limit=256 * 1024):
    data = response.read(limit + 1)
    if len(data) > limit:
        raise RuntimeError("Response exceeded the public protocol size bound")
    return json.loads(data)


def run(argv, *, capture=False, timeout=60, own_session=False, **kwargs):
    args = list(map(str, argv))
    if not own_session:
        result = subprocess.run(args, check=True, text=True,
                                stdout=subprocess.PIPE if capture else None,
                                timeout=timeout, **kwargs)
        return result.stdout if capture else None
    with subprocess.Popen(args, text=True, stdout=subprocess.PIPE if capture else None,
                          start_new_session=True, **kwargs) as process:
        try:
            stdout, stderr = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired as error:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            stdout, stderr = process.communicate()
            raise subprocess.TimeoutExpired(args, timeout, output=stdout, stderr=stderr) from error
        except BaseException:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
            raise
        if process.returncode != 0:
            raise subprocess.CalledProcessError(process.returncode, args, output=stdout, stderr=stderr)
        return stdout if capture else None


def write(path, value):
    """Publish a complete private file, including across a launcher interruption."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temp = path.with_name(path.name + ".tmp-" + secrets.token_hex(4))
    fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as stream:
        stream.write(value if isinstance(value, str) else json.dumps(value, indent=2) + "\n")
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temp, path)
    fd = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


@contextmanager
def lock(path):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with path.open("a") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield


def healthy(url, headers=None):
    try:
        with HTTP.open(urllib.request.Request(url, headers=headers or {}), timeout=1) as response:
            return response.status == 200
    except (urllib.error.URLError, TimeoutError, ConnectionError):
        return False


def wait_for(url, seconds=45, headers=None):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if healthy(url, headers):
            return
        time.sleep(.2)
    raise RuntimeError(f"Not ready: {url}; inspect launcher status and logs")


class Installation:
    example = "counter"
    workloads = ("counter",)
    service_names = SERVICES
    local_topology = ROOT / "process-compose.yaml"
    compose_topology = ROOT / "docker-compose.yaml"
    def __init__(self, profile, name="default", base_port=None, board_settings=None):
        if not re.fullmatch(r"[a-z][a-z0-9-]{0,23}", name):
            raise ValueError("Name must be 1–24 lowercase letters, digits or hyphens, starting with a letter")
        self.profile, self.name = profile, name
        self.path = ROOT / ".cache/launchers" / profile / name
        self.base_port = base_port
        self.board_overrides = board_settings or {}
        self.manifest = self.path / "installation.json"
        self.lifecycle_lock = self.path.parent / (name + ".lock")

    @property
    def artifacts(self):
        from artifacts import Artifacts
        return Artifacts(self)

    @property
    def client_host(self):
        return self.artifacts.binary("transit-client-host")

    def load(self):
        value = json.loads(self.manifest.read_text())
        if (value["version"], value["profile"], value["name"]) != (1, self.profile, self.name):
            raise RuntimeError("Unrecognized launcher installation; refusing to adopt it")
        if value.get("protocol") != "native_v1":
            raise RuntimeError("Incompatible launcher protocol; preserve this installation and use its matching build")
        if value.get("runtime") != "server_native_v1":
            raise RuntimeError("Incompatible component installation; preserve its original binaries and data and use its matching launcher")
        if value.get("definition") != DEFINITION:
            raise RuntimeError("Incompatible launcher definition; preserve this installation and use its matching build")
        if value.get("example", "counter") != self.example:
            raise RuntimeError("This installation runs another example; choose a new name")
        if self.path.is_symlink():
            raise RuntimeError("Launcher state must not be a symbolic link")
        return value

    @property
    def url(self):
        return f'http://127.0.0.1:{self.load()["base_port"] + 1}'

    @property
    def origin(self):
        return self.board["public_origin"]

    @property
    def board(self):
        config = self.load()
        return config.get("board", settings.defaults(config["base_port"]))

    @property
    def board_probe_host(self):
        return "127.0.0.1" if self.board["host"] == "0.0.0.0" else self.board["host"]

    @property
    def board_url(self):
        return f'http://{self.board_probe_host}:{self.board["port"]}'

    @property
    def board_headers(self):
        return {"Host": urlsplit(self.origin).netloc}

    def configure_board(self):
        # Called only after verifying that this installation is stopped.
        # Environment changes never alter status/down or a running listener.
        config = self.load()
        board = settings.resolve(self.board, self.board_overrides, config["base_port"])
        self.check_ports(board)
        diagnostics = settings.observability(config.get("observability", {}), self.profile, self.artifacts.roles([]))
        write(self.manifest, {**config, "board": board, "observability": diagnostics})

    def service_environment(self, name):
        values = self.load().get("observability", {}).get(name, {})
        return {"LOG_LEVEL": values.get("level", "info"),
                "LOG_FORMAT": values.get("format", "text" if self.profile == "local" else "json")}

    def key(self, relative):
        path = self.path / relative
        if not path.exists():
            write(path, secrets.token_hex(32))
        return public_key(path)

    def prepare(self):
        if self.manifest.exists():
            config = self.load()
            if self.base_port is not None and self.base_port != config["base_port"]:
                raise RuntimeError("Ports are persisted; choose another launcher name to use different ports")
            return
        if self.path.exists():
            raise RuntimeError("Incomplete installation directory; inspect and move it aside before provisioning")
        self.artifacts.initialize()
        base = self.base_port if self.base_port is not None else (18100 if self.profile == "local" else 18200)
        if not 1024 <= base <= 65533:
            raise ValueError("Base port must be between 1024 and 65533")
        self.path.mkdir(parents=True, mode=0o700)
        self.key('operator/root.key')
        self.key("board/seed.key")
        write(self.path / "operator/sequence.json", {"sequence": 0, "pending": None})
        write(self.manifest, {"version": 1, "profile": self.profile, "name": self.name, "example": self.example,
              "protocol": "native_v1", "definition": DEFINITION, "runtime": "server_native_v1",
              "project": "transit-" + self.profile + "-" + secrets.token_hex(6),
              "realm": secrets.randbelow(2**31 - 1) + 1, "base_port": base})
        self.configs()

    def configs(self):
        config = self.load()
        container = self.profile == "compose"
        base = config["base_port"]
        self.upstream = "http://node:8080" if container else self.url
        placed = self.profile in ('compose', 'reference')
        (self.path / 'server-data').mkdir(exist_ok=True, mode=0o700)
        node = dict(version=1, installation='/data/installation' if placed else str(self.path / 'server-data/installation'),
            realm=config['realm'], ports=dict(node=8080 if placed else base+1, gateway=19105),
            sql={'native': {'local': False}}, applications=None,
            storage={'maintenance': {'compact': False, 'archive': {'enabled': False}, 'flush': {'enabled': False}}}, logging=config.get('observability', {}).get('node', {}),
            external=dict(listen='0.0.0.0' if placed else '127.0.0.1',
                root_seed_file='/secrets/root' if self.profile == 'reference' else '/operator/root.key' if placed else str(self.path / 'operator/root.key')))
        if config.get('runtime_replacement'):
            node['startup'] = dict(require_existing=True, replace_runtime=config['runtime_replacement'])
        write(self.path / 'transit.json', node)
        pid_file = self.path / "pid.json"
        pid = json.loads(pid_file.read_text()) if pid_file.exists() else None
        write(self.path / "board/config.json", {"upstream": self.upstream, "realm": config["realm"],
              "principal": 2, "seed_file": "/board/seed.key" if container else str(self.path / "board/seed.key"),
              "public_origin": self.origin, "listen": "0.0.0.0" if container else self.board["host"],
              "port": 8080 if container else self.board["port"],
              "development_allow_insecure_http": self.board["allow_insecure_http"]})

    def initialize(self):
        # Bootstrap and retained-history refusal belong to transit server.
        # Component-era manifests reject in load() before this path is reached.
        self.load()

    def attach_server(self):
        """Service readiness and a signed observation precede operator writes."""
        wait_for(self.url + '/health')
        with lock(self.path / 'operator/lock'):
            state = json.loads((self.path / 'operator/sequence.json').read_text())
            # Settle the original request before adopting bootstrap's sequence.
            # Once ready, the server's retained grants need no new root writes;
            # launcher commands serialize through this receipt-backed journal.
            self._flush(state)
            sequence = self.native_query({'capabilities': {}})['principal_sequence']
            if sequence < state['sequence']:
                raise RuntimeError('Server authority is behind the retained operator sequence')
            state['sequence'] = sequence
            write(self.path / 'operator/sequence.json', state)
        write(self.path / 'initialized.json', True)

    def check_ports(self, board=None):
        board = board or self.board
        base = self.load()["base_port"]
        listeners = []
        try:
            for host, port in (("127.0.0.1", base), ("127.0.0.1", base + 1), (board["host"], board["port"])):
                listener = socket.socket()
                listeners.append(listener)
                listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                listener.bind((host, port))
        except OSError as error:
            raise RuntimeError(f"Port {port} is already in use; refusing to adopt another service") from error
        finally:
            for listener in listeners:
                listener.close()

    def _flush(self, state):
        pending = state["pending"]
        if pending is None:
            return
        # sequence.json already durably owns the pending request. The shared
        # client consumes its document directly; no second handoff file is needed.
        client = Client(self.client_host, self.url)
        frozen = client.prepare(self.path / "operator/root.key", pending["request"])
        deadline = time.monotonic() + 20
        while True:
            try:
                receipt = client.call(frozen)
                break
            except ClientError as error:
                if error.status not in (5, 6) or error.detail == {"err": "InvalidAuthorityResponse"}:
                    raise
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Outcome uncertain for {pending['id']}; saved request will be retried unchanged") from error
            time.sleep(.2)
        write(self.path / "operator/receipts" / (pending["id"] + ".json"), {**pending, "receipt": receipt})
        state.update(sequence=pending["request"]["sequence"], pending=None)
        write(self.path / "operator/sequence.json", state)

    def command(self, identity, body):
        if not re.fullmatch(r"[a-zA-Z0-9_-]{1,80}", identity):
            raise ValueError("Request ID must contain 1–80 letters, digits, underscores or hyphens")
        with lock(self.path / "operator/lock"):
            state = json.loads((self.path / "operator/sequence.json").read_text())
            self._flush(state)
            receipt = self.path / "operator/receipts" / (identity + ".json")
            if receipt.exists():
                recorded = json.loads(receipt.read_text())
                if recorded["request"]["command"] != body:
                    raise RuntimeError("Request ID was already used with different content")
                return recorded["receipt"]["position"]
            state["pending"] = {"id": identity, "request": {"realm": self.load()["realm"],
                "principal": 0, "sequence": state["sequence"] + 1, "command": body}}
            write(self.path / "operator/sequence.json", state)
            self._flush(state)
            return json.loads(receipt.read_text())["receipt"]["position"]

    def provision(self):
        self.attach_server()
        pid = self.command("spawn-counter", {"create": {"required": [b"counter".hex(), None, None, None]}})
        write(self.path / "pid.json", pid)
        for principal, label, permissions in ((2, "board", 16),):
            self.command("grant-" + label, {"grant": {"subject": principal,
                "public_key": self.key(label + "/seed.key"), "permissions": permissions}})
        resource = self.command("create-counter-state", {"create_resource": {"writer": pid}})
        write(self.path / "state-resource.json", resource)
        self.command("inspect-counter-state", {"grant_resource": {"resource": resource, "subject": 0, "permissions": 7}})
        self.command("associate-counter-state", {"associate": {"pid": pid, "name": b"counter".hex(), "resource": resource}})
        self.command("board-counter-state", {"grant_resource": {"resource": resource, "subject": 2, "permissions": 1}})
        self.command("initialize-counter", {"initialize": {"pid": pid, "expected_generation": 1}})
        for value in (7, 5):
            self.command(f"seed-{value}", {"send": {"pid": pid, "value": str(value).encode().hex()}})
        self.configs()

    def activate(self, name="counter"):
        if name != "counter":
            raise ValueError("Unknown workload")
        # The launcher is a trusted operator for a caller without a provider
        # binding. Never manufacture Substrate observations or runtime authority.
        with lock(self.path / "activation.lock"):
            pid = json.loads((self.path / "pid.json").read_text())
            with lock(self.path / "operator/lock"):
                self._flush(json.loads((self.path / "operator/sequence.json").read_text()))
            view = self.native_query({"process": pid})["body"]["process"]["process"]
            if view["lifecycle"] != "running" or view["failure"] or view["binding"]:
                raise RuntimeError("Counter is retired, blocked or provider-bound; refusing automatic replacement")
            identity = secrets.token_hex(12)
            write(self.path / "counter/seed.key", secrets.token_hex(32))
            public = self.key("counter/seed.key")
            self.command("worker-grant-" + identity, {"grant": {"subject": 1, "public_key": public, "permissions": 24, "pid": pid}})
            self.grant_counter_state(identity)
            self.command("worker-own-" + identity, {"own": {"pid": pid, "worker": 1, "expected_generation": view["generation"]}})
            write(self.path / "counter/config.json", {"url": "http://node:8080" if self.profile == "compose" else self.url,
                "realm": self.load()["realm"], "principal": 1, "pid": pid, "generation": view["generation"] + 1,
                "seed_file": "/counter/seed.key" if self.profile == "compose" else str(self.path / "counter/seed.key"),
                **self.counter_config()})

    def counter_config(self):
        return {"state_association": "counter"}

    def grant_counter_state(self, identity):
        resource = json.loads((self.path / "state-resource.json").read_text())
        self.command("worker-state-" + identity, {"grant_resource": {"resource": resource, "subject": 1, "permissions": 7}})

    def native_query(self, kind, *, principal=0, seed=None):
        client = Client(self.client_host, self.url)
        frozen = client.prepare(seed if seed is not None else self.path / "operator/root.key",
                                {"realm": self.load()["realm"], "principal": principal, "kind": kind}, query=True)
        deadline = time.monotonic() + 20
        while True:
            try:
                return client.call(frozen)
            except ClientError as error:
                if not error.retryable_read or time.monotonic() >= deadline:
                    raise
            time.sleep(.1)

    def counter_value(self):
        # Example-specific decoding belongs in the example/operator tools, not Board.
        resource = json.loads((self.path / "state-resource.json").read_text())
        entries = self.native_query({"read_entries": {"resource": resource,
            "keys": [b"value".hex()] + [None] * 7}})["body"]["read_entries"]["entries"]
        return int(bytes.fromhex(entries[0]["value"])) if entries[0] else 0

    def view(self):
        pid = json.loads((self.path / "pid.json").read_text())
        return self.native_query({"process": pid})["body"]["process"]["process"]

    def validate_counter_update(self):
        process = self.view()
        if process["code"] != 1 or process["failure"] or process["lifecycle"] != "running":
            raise RuntimeError("Counter update requires the compatible code=1 contract and a running, unblocked PID")
        if process["binding"] and self.profile != "reference":
            raise RuntimeError("Provider-bound code must be upgraded by its reference launcher")

    def validate_workload_update(self, name):
        if name != "counter":
            raise ValueError("Unknown workload")
        self.validate_counter_update()

    def send(self, identity, value):
        return self.command(identity, self.send_value(value))

    def send_value(self, value):
        number = int(value)
        if not -(2**63) <= number < 2**63:
            raise ValueError("Counter input must fit a signed 64-bit integer")
        return {"send": {"pid": self.endpoints()["pid"], "value": str(number).encode().hex()}}

    def endpoints(self):
        return {"profile": self.profile, "name": self.name, "realm": self.load()["realm"],
                "pid": json.loads((self.path / "pid.json").read_text()) if (self.path / "pid.json").exists() else None,
                "board": self.origin, "transit": self.url, "state": str(self.path),
                "board_host": self.board["host"], "board_port": self.board["port"]}

    def inspect(self):
        request = urllib.request.Request(self.board_url + "/api/v1/processes", headers=self.board_headers)
        with HTTP.open(request, timeout=5) as response:
            return read_json(response)
