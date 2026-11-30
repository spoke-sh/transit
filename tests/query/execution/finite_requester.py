"""Process-loss boundary and exact value oracle for the direct SQL example."""
import json
import subprocess

from runtime.station.transactional import CapacityProxy


def interrupt_upload(url, intent, endpoint, seed, recovery, config_path, example):
    # Stop the actual requester after the owner accepts its first upload
    # write and before the HTTP response reaches that process.
    def accepted_upload(request, response):
        mutation = request["action"].get("kv", {}).get("mutate")
        return mutation is not None and mutation["binding"]["target"] == intent["registration"]["upload"]["object"]

    with CapacityProxy(url, hold_direct=accepted_upload) as proxy:
        data = dict(url=proxy.url, endpoint=endpoint,
                    seed_file=str(seed), recovery_file=str(recovery), intent=intent)
        config_path.write_text(json.dumps(data))
        with subprocess.Popen([example, config_path], stdout=subprocess.DEVNULL) as interrupted:
            try:
                assert proxy.stopped.wait(30), "No accepted upload reached the fault boundary"
                frozen = recovery.read_bytes()
            finally:
                interrupted.kill()
                interrupted.wait(timeout=10)
                proxy.resume.set()
    return frozen


def verify_rows(kind, rows):
    def atom(row, index):
        return row[index]["value"]["atom"]

    if kind == "table":
        assert [int(atom(row, 0)["signed"]) for row in rows] == [-(2**63), *range(1, 41)]
        assert int(atom(rows[1], 1)["signed"]) == 2**63 - 1
        for i, row in enumerate(rows):
            assert row[1] == ({"null": {}} if i % 5 == 0 else
                              {"value": {"atom": {"signed": str(2**63 - 1 if i == 1 else 9007199254740993)}}})
            assert atom(row, 2) == {"utf8": "query"}
            assert [atom(row[3]["value"]["list"], j)["utf8"] for j in range(2)] == ["東京", "Ada"]
    elif kind == "document":
        assert sorted((int(atom(row, 0)["signed"]), atom(row, 1)["utf8"]) for row in rows) == [(i, "東京") for i in range(12)]
    else:
        assert [bytes.fromhex(atom(row, 0)["binary"]) for row in rows] == [f"sample/{i:02}".encode() for i in range(41)]
        assert all(bytes.fromhex(atom(row, 1)["binary"]).decode() == "東京" for row in rows)
