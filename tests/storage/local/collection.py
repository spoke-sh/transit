"""Independent disk observations for native and direct collection schedules."""
import hashlib
import json
from pathlib import Path
import struct

from storage.local.wal import native_record


def digest(data):
    return hashlib.sha256(data).digest()


def checkpoint(native, owner, definition):
    assert owner in ('native', 'data')
    try:
        with (native / f'.{owner}-collection').open('rb') as stream:
            data = stream.read(256 * 1024 + 33)
    except FileNotFoundError:
        return None
    assert 32 < len(data) <= 256 * 1024 + 32 and digest(data[:-32]) == data[-32:], 'Invalid checkpoint'
    state = json.loads(data[:-32])
    cut = state['cut']
    assert state['definition'] == cut['definition'] == definition
    assert not state['aborted'] and 0 < state['source_activity'] <= state['inventory_end']
    assert cut['storage_epoch'] >= 2 and cut['position'] > cut['history_floor']
    assert (state['pending'] is not None) == (state['phase'] == 'deleting')
    if owner == 'data':
        assert state['cuts']['genesis'] == cut['genesis'] and state['cuts']['epoch'] == cut['storage_epoch']
        if state['phase'] != 'mark':
            assert state['cuts']['complete'] and state['active'] is None and state['work']['queue'] is None
    elif state['phase'] != 'mark':
        assert state['roots']['phase'] == 'complete' and state['walk'] is None
    return state


def inventory(queue, owner, definition, lsn):
    record = native_record(queue, definition, lsn, 6)
    magic, size = {'native': (b'TNALQ1\0\0', 160), 'data': (b'TDALQ1\0\0', 512)}[owner]
    assert len(record) == 72 + size and record[:40] == magic + bytes.fromhex(definition)
    position, cursor, present, activity = struct.unpack_from('<4Q', record, 40)
    assert cursor <= position == lsn and present in (0, 1) and activity <= position + 1
    if not present:
        assert record[72:] == bytes(size)
    return cursor, activity, record[72:] if present else None


class Allocation:
    """Compute every expected file from the original key, epoch and known payload."""
    def __init__(self, definition, epoch, key, body):
        self.key = key
        self.epoch = epoch
        definition = bytes.fromhex(definition)
        key_hash = digest(key.encode()).hex()
        if key.startswith('native/b/'):
            self.owner = 'native'
            address = bytes.fromhex(key.split('/')[-1])
            assert len(address) == 32
            self.name = f'{epoch:016x}-b-{address.hex()}'
            payload = b'TNAT\x01b\0\0' + definition + body
            marker = b'TALLOC1\0' + definition + struct.pack('<Qb7x', epoch, ord('b')) + address
            marker += struct.pack('<Q', len(payload)) + digest(payload)
            identity = dict(kind='block', address=list(address))
        else:
            self.owner = 'data'
            self.name = key_hash
            payload = body
            marker = b'TDALLOC1' + definition + struct.pack('<QH6xQ', epoch, len(key), len(payload))
            marker += digest(payload) + key.encode().ljust(384, b'\0')
            identity = dict(object_key=key.encode().hex())
        self.marker = marker + digest(marker)
        self.meta = dict(size=len(payload), sha256=list(digest(payload)))
        self.allocation = dict(epoch=epoch, meta=self.meta, **identity)
        checks = b''.join(digest(payload[i:i+65536]) for i in range(0, len(payload), 65536))
        descriptor = b'TOBJ\x01\0\0\0' + definition + struct.pack('<BH5xQ', 1, len(key), len(payload))
        descriptor += digest(payload) + digest(checks) + key.encode().ljust(360, b'\0')
        content = Path('objects') / f'{key_hash}-{digest(payload).hex()}'
        self.files = {
            Path('keys') / key_hash: descriptor + digest(descriptor),
            content.with_suffix('.tseg' if key.endswith('.tseg') else '.data'): payload,
            content.with_suffix('.checks'): checks if len(payload) > 65536 else None,
            Path(f'{self.owner}-allocations') / self.name: self.marker,
        }

    def verify(self, native, *, removed=False, unlinked=0):
        # DiskObjects unpublishes the descriptor before the content and any
        # checksums. The allocation marker is removed last.
        for path, expected in self.files.items():
            if expected is not None and unlinked:
                unlinked -= 1
                expected = None
            if removed or expected is None:
                assert not (native / path).exists(), path
            else:
                with (native / path).open('rb') as stream:
                    assert stream.read(len(expected) + 1) == expected, path
        assert unlinked == 0, 'Excess unlinks'
