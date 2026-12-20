"""Decode published local WAL metadata and bounded frames in disk proofs."""
import hashlib
import struct


def metadata(directory, definition, expected_partition):
    data = (directory / f"part-{expected_partition}.meta").read_bytes()
    assert len(data) == 128 and data[:8] == b"LWMT\x01\0\0\0"
    assert data[8:40].hex() == definition and hashlib.sha256(data[:96]).digest() == data[96:]
    partition, writer, policy, floor, tail, cleaned = struct.unpack_from("<6Q", data, 40)
    assert partition == expected_partition and writer > 0 and policy > 0 and cleaned <= floor < tail
    return floor, tail, cleaned


def frame_body(stream, header, definition, partition, lsn):
    assert len(header) == 128 and header[:5] == b"TWAL\x01"
    assert header[64:96].hex() == definition
    assert struct.unpack_from("<HQ", header, 6) == (128, partition)
    assert struct.unpack_from("<Q", header, 32)[0] == lsn
    size, = struct.unpack_from("<I", header, 48)
    assert size <= 4 * 1024 * 1024
    body = stream.read(size)
    assert len(body) == size and hashlib.sha256(body).digest()[:8] == header[56:64]
    assert stream.read(-size % 64) == bytes(-size % 64)
    return body


def native_record(directory, definition, lsn, kind):
    """Read one committed partition-zero frame, even in a partially trimmed file."""
    floor, tail, _ = metadata(directory, definition, 0)
    assert floor <= lsn < tail
    first, path = max((int(path.stem.split('-')[2]), path)
                      for path in directory.glob('part-0-*.twal') if int(path.stem.split('-')[2]) <= lsn)
    with path.open('rb') as stream:
        for position in range(first, lsn + 1):
            header = stream.read(128)
            body = frame_body(stream, header, definition, 0, position)
        assert header[5] == kind
        return body
