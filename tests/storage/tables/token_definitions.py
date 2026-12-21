"""Reject incompatible Table decisions on both sides of a lost reply."""
import copy
import hashlib
from http.client import HTTPConnection
import json
from pathlib import Path
import shutil
import struct
import tempfile

from interfaces.http.serving import Key, compact
from storage.tables.token_contention import events, frames


RETIRED = "b5f36ce0a7ac789a5d8b14293159141ebe9a1e8ecfa660006303a9f466d06bb7"


def sign(request, signer):
    body = {k: v for k, v in request.items() if k != "proof"}
    claim = request["proof"]["claim"]
    claim["context"] = list(hashlib.sha256(b"transit.table.direct.request.v1\0" + compact(body)).digest())
    request["proof"]["signature"] = signer.sign(hashlib.sha256(b"transit.authorization.subject.v1\0" + compact(claim)).digest())


def variants(request, signer):
    # Reproduce the caller's signature before changing exactly one field.
    control = copy.deepcopy(request)
    sign(control, signer)
    assert request == control
    for path in ((), ("key",), ("intent", "table"), ("intent", "table", "binding")):
        for change in ("missing", "retired"):
            altered = copy.deepcopy(request)
            target = altered["action"]["client_token"]["commit_table"] if path else altered
            for field in path:
                target = target[field]
            assert target["definition"] == request["definition"] != RETIRED
            if change == "missing":
                del target["definition"]
            else:
                target["definition"] = RETIRED
            sign(altered, signer)
            yield ".".join((*path, change)), altered


class DecisionFault:
    def __init__(self, root, port):
        self.root = root
        self.port = port
        self.original = None
        self.receipt = None

    def refuse(self):
        before = events(self.root)
        rejected = []
        with tempfile.TemporaryDirectory() as directory:
            signer = Key(Path(directory), "direct-test-caller", 29)
            for name, request in variants(self.original, signer):
                connection = HTTPConnection("127.0.0.1", self.port, timeout=10)
                try:
                    connection.request("POST", "/table/v1", compact(request), {"Content-Type": "application/json"})
                    reply = connection.getresponse()
                    assert reply.status == 400 and json.loads(reply.read()) == {"err": "InvalidRequest"}, name
                    rejected.append(name)
                finally:
                    connection.close()
        assert len(rejected) == 8 and events(self.root) == before
        return rejected

    def before(self, request):
        action = request.get("action")
        if self.original is not None or not isinstance(action, dict):
            return
        proposed = action.get("client_token", {}).get("commit_table")
        if proposed and proposed["key"]["token"] == [2] * 16:
            self.original = request
            self.fresh = self.refuse()

    def lose(self, request, data):
        if request != self.original or self.receipt is not None:
            return False
        receipt = json.loads(data)["result"]["client_token"]
        assert receipt["binding"] == request["action"]["client_token"]["commit_table"]
        assert "committed" in receipt["table_result"]
        self.receipt = receipt
        return True


def damage(wal, gate, receipt):
    current = bytes.fromhex(receipt["binding"]["key"]["definition"])
    previous = bytes.fromhex(RETIRED)
    assert current != previous
    position = receipt["position"]
    part = position["partition"]
    if gate in ("missing", "directory"):
        marker = wal / ".definition"
        assert marker.read_bytes() == current
        if gate == "missing":
            marker.unlink()
        else:
            marker.write_bytes(previous)
    elif gate == "partition":
        meta = wal / f"part-{part}.meta"
        data = bytearray(meta.read_bytes())
        assert data[8:40] == current and data[96:] == hashlib.sha256(data[:96]).digest()
        data[8:40] = previous
        data[96:] = hashlib.sha256(data[:96]).digest()
        meta.write_bytes(data)
    else:
        assert gate == "frame"
        # Change the exact complete decision behind the withheld receipt.
        target = position["next_lsn"] - 1
        first = max(lsn for path in wal.glob(f"part-{part}-*.twal")
                    if (lsn := int(path.stem.split("-")[-1])) <= target)
        with (wal / f"part-{part}-{first}.twal").open("r+b") as stream:
            for lsn in range(first, target + 1):
                header = stream.read(128)
                assert header[64:96] == current and struct.unpack_from("<Q", header, 32) == (lsn,)
                if lsn == target:
                    stream.seek(-64, 1)
                    stream.write(previous)
                    return
                size, = struct.unpack_from("<I", header, 48)
                stream.seek(size + (-size % 64), 1)


def reject_copies(root, receipt, shutdown):
    native = root / "native"
    original = root / "original"
    wal = native / "wal"
    log = root / "node.log"
    position = receipt["position"]
    assert (position["partition"], position["next_lsn"] - 1) in frames(root, receipt["binding"]["key"]["definition"])

    def segments():
        return {path.name: hashlib.sha256(path.read_bytes()).digest() for path in wal.glob("*.twal")}

    rejected = []
    for gate in ("missing", "directory", "partition", "frame"):
        native.rename(original)
        shutil.copytree(original, native)
        damage(wal, gate, receipt)
        before = segments()
        offset = log.stat().st_size
        try:
            shutdown(reopen=True)
        except RuntimeError as failure:
            assert str(failure) == "Service exited before readiness", failure
        else:
            raise AssertionError(f"Ready with incompatible {gate}")
        message = log.read_bytes()[offset:]
        assert b"service.failed" in message and b"IncompatibleDefinition" in message, message[-500:]
        assert before and before == segments()
        rejected.append(gate)
        shutil.rmtree(native)
        original.rename(native)
    return rejected
