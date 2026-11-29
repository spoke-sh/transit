"""Test-only ctypes driver for current generated C ABIs and exact saved bytes."""
from runner.paths import ROOT
import ctypes as c
import json
from pathlib import Path
import subprocess


class TransitError(Exception):
    def __init__(self, status, detail=None):
        self.status, self.detail = status, detail
        super().__init__(f"Transit status {status}: {detail}")


def negotiate_station(exchange):
    definition = json.loads((ROOT / 'packages/zig/transit-station-bindings/abi-v1.json').read_text())['definition']
    assert exchange({'hello': {'definition': definition}}) == {
        'host_version': 1, 'station_version': 1, 'transit_version': 1, 'definition': definition,
    }


def host_messages(host, config, requests):
    definition = json.loads((ROOT / 'packages/zig/transit-station-bindings/abi-v1.json').read_text())['definition']
    hello = {'hello': {'definition': definition}}
    result = subprocess.run([host, config], input=''.join(json.dumps(value) + '\n' for value in [hello, *requests]),
                            text=True, capture_output=True, timeout=30, check=True)
    identity, *responses = [json.loads(line) for line in result.stdout.splitlines()]
    assert identity == {'status': 0, 'value': {'definition': definition, 'host_version': 1, 'station_version': 1, 'transit_version': 1}}
    return responses


class _Library:
    def __init__(self, directory, family):
        self.family = family
        self.lib = c.CDLL(str(Path(directory).resolve() / f"libtransit_{family}.so"))
        contract = json.loads((ROOT / f"packages/zig/transit-{family}{'-bindings' if family == 'station' else ''}/abi-v1.json").read_text())
        def datatype(value, result=False):
            if value == "void":
                return None
            if value == "uint32_t":
                return c.c_uint32
            if value == "uint64_t":
                return c.c_uint64
            if value == "size_t":
                return c.c_size_t
            if value.endswith("**"):
                return c.POINTER(c.c_void_p)
            if value.endswith("*"):
                return c.c_void_p
            raise ValueError(f"Unsupported generated ABI type {value}")
        for function in contract["functions"]:
            native = getattr(self.lib, function["name"])
            native.argtypes = [datatype(t) for t in function["parameters"]]
            native.restype = datatype(function["result"], True)
        prefix = "station" if family == "station" else "transit"
        self.data = getattr(self.lib, f"{prefix}_buffer_data")
        self.size = getattr(self.lib, f"{prefix}_buffer_size")
        self.destroy = getattr(self.lib, f"{prefix}_buffer_destroy")
        version = self.lib.station_abi_version() if family == "station" else self.lib.transit_client_abi_version()
        match = self.lib.station_abi_definition_matches if family == "station" else self.lib.transit_client_abi_definition_matches
        definition = contract["definition"].encode()
        if version != contract["version"] or match(definition, len(definition)) != 1:
            raise TransitError(10, "ABI version mismatch")

    def take(self, pointer):
        if not pointer.value:
            return None
        try:
            return json.loads(c.string_at(self.data(pointer), self.size(pointer)))
        finally:
            self.destroy(pointer)

    def call(self, name, *args):
        result = c.c_void_p()
        status = getattr(self.lib, name)(*args, c.byref(result))
        value = self.take(result)
        if status:
            raise TransitError(status, value)
        return value
