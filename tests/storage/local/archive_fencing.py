"""Expected Table transitions for the fixed, two-row partition 17 disk fixture."""
from hashlib import sha256
from io import BytesIO
import json
import struct

from storage.local.wal import frame_body


PUBLICATIONS = (
    {"maintenance": {"begin_archive": {}}},
    {"archive": {}},
    {"recovery": {}},
    {"maintenance": {"complete_archive": {}}},
)


def archive_state(steps):
    assert 0 <= steps <= len(PUBLICATIONS)
    return dict(archived=3 if steps >= 2 else 0, tail=3 + steps,
                rows=2, pinned=1, receipt=1, history=2, current=[1, 2],
                next_segment=1,
                target=(dict(through_lsn=3, source_lsn=3,
                             checkpoint_lsn=5 if steps >= 2 else None)
                        if 1 <= steps <= 3 else None),
                completed=3 if steps == 4 else 0,
                checkpoint=5 if steps >= 3 else 0)


def prefix(directory, steps, saved=()):
    wal = directory / "wal"
    paths = [wal / f"part-17-{lsn}.twal" for lsn in range(3 + steps)]
    # Recovery can truncate an interrupted write to an empty final file.
    files = set(wal.glob("*.twal"))
    empty = wal / f"part-17-{len(paths)}.twal"
    if empty in files and empty.stat().st_size == 0:
        files.remove(empty)
    assert files == set(paths), "wrong accepted frame inventory"
    frames = tuple(path.read_bytes() for path in paths)
    assert frames[:len(saved)] == saved, "accepted prefix changed"
    return frames


def octets(value):
    # Zig emits a fixed byte array as a JSON string when it is valid UTF-8.
    return value.encode() if isinstance(value, str) else bytes(value)


def decode(frames, definition, steps, change_at=None, epochs=(1, 1)):
    """Each file holds one frame. Return the accepted roots and payload hash chain."""
    assert len(frames) == 3 + steps, "wrong publication count"
    records = []
    chain = bytes(32)
    for lsn, raw in enumerate(frames):
        stream = BytesIO(raw)
        header = stream.read(128)
        body = frame_body(stream, header, definition.hex(), 17, lsn)
        assert not stream.read() and header[5] == (3 if lsn in (0, 2) else 6)
        expected = epochs if change_at is not None and lsn >= change_at else (1, 1)
        assert struct.unpack_from("<QQ", header, 16) == expected, ("wrong frame epochs", lsn)
        assert body[:40] == b"TACCEPT1" + definition
        size, = struct.unpack_from("<I", body, 40)
        assert 0 < size <= len(body) - 44
        record = json.loads(body[44:44 + size])
        assert record["definition"] == definition.hex() and octets(record["previous"]) == chain
        root = record["root"]
        assert root["partition"] == 17 and root["next_lsn"] == lsn + 1
        if lsn >= 3:
            assert size == len(body) - 44 and record["action"] == PUBLICATIONS[lsn - 3]
        chain = sha256(body).digest()
        records.append(record)
    return records, dict(root=root, chain=chain)


def check_archive(observed, steps, records, state, receipts):
    pin = records[1]["action"]["pin"]
    assert pin["owner"] == dict(scope=dict(realm=1, resource=2, catalog=3), principal=4, operation=100)
    handle = dict(owner=pin["owner"], content=pin["basis"])
    for lsn, receipt in zip((0, 2), receipts, strict=True):
        mutation = records[lsn]["action"]["mutation"]
        assert mutation["binding"]["identity"]["operation"] == 1 + lsn // 2
        assert mutation["outcome"] == receipt
    recovered = observed["state"]
    assert recovered["root"] == state["root"] and octets(recovered["chain"]) == state["chain"]
    expected = dict(archive_state(steps), handle=handle)
    actual = {key: value for key, value in observed.items() if key != "state"}
    assert actual == expected, ("wrong archive recovery", steps, actual, expected)


def staged_objects(directory, definition, before):
    """Check newly durable immutable descriptors and their content before any retry."""
    store = directory / "objects"
    after = set((store / "keys").iterdir())
    assert before < after
    for path in after - before:
        raw = path.read_bytes()
        assert len(raw) == 512 and raw[:40] == b"TOBJ\x01\0\0\0" + definition
        assert raw[40] == 1 and sha256(raw[:480]).digest() == raw[480:]
        length, = struct.unpack_from("<H", raw, 41)
        key = raw[120:120 + length]
        assert path.name == sha256(key).hexdigest()
        digest = raw[56:88]
        suffix = "tman" if key.endswith(b".tman") else "data"
        content = (store / "objects" / f"{path.name}-{digest.hex()}.{suffix}").read_bytes()
        assert len(content) == struct.unpack_from("<Q", raw, 48)[0] and sha256(content).digest() == digest
        yield key.decode(), digest, content


def staged_archive(directory, definition, before, frames):
    history = {f"table-history/{sha256(raw).hexdigest()}.twal": raw for raw in frames[:3]}
    pages = set()
    for key, digest, content in staged_objects(directory, definition, before):
        if key in history:
            assert content == history.pop(key)
        else:
            assert key == f"data-index/{digest.hex()}.data"
            assert content[:40] == b"TDIX\x01\0\0\0" + definition
            pages.add(digest)
    assert not history and pages
    return pages


def staged_checkpoint(directory, definition, before, frames):
    # A checkpoint freezes the accepted archive publication at position 5.
    # Compare both fields before a fresh writer can restage the object.
    _, state = decode(frames, definition, 2)
    (key, digest, content), = staged_objects(directory, definition, before)
    assert key == f"table-checkpoints/{digest.hex()}.tman"
    assert content[:40] == b"TCHECK1\0" + definition
    basis = json.loads(content[40:])
    assert basis["root"] == state["root"] and octets(basis["chain"]) == state["chain"]
    return len(content), digest
