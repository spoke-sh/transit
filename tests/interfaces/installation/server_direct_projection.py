"""Independent oracle for the installed two-row BIGINT storage lifecycle."""
import base64
from collections import Counter
import hashlib
import struct

from catalog.tables.table_schema import DEFINITION, ROWS, TYPES
from interfaces.sql_sessions.result_frame import Reader, column_cells
from query.logical.fuze_types import TAGS


def identity_bytes(identity):
    return struct.pack('>QQI', identity['origin'], identity['operation'], identity['ordinal'])


def cell(value):
    return b'\x03' + struct.pack('<q', value)


def layout(object_id, columns):
    # Column 3 was dropped. Reusing its name must allocate column 4.
    descriptor = b'FTY1' + bytes([len(TYPES)]) + TYPES + bytes([TAGS['structure'], len(columns)])
    for column in columns:
        descriptor += b'\x10' + f'{column:016x}'.encode() + bytes([column != 1, TAGS['int64']])
    fingerprint = hashlib.sha256(b'transit.table.layout.v1\0' + DEFINITION +
                                 struct.pack('<Q', object_id) + hashlib.sha256(descriptor).digest()).digest()
    return descriptor, fingerprint


def encoded_row(object_id, columns, identity, values):
    descriptor, fingerprint = layout(object_id, columns)
    return (b'FTR1' + bytes([len(ROWS)]) + ROWS + fingerprint + identity_bytes(identity) +
            b'FVL1' + struct.pack('<H', len(descriptor)) + descriptor + b'\0\3' +
            b''.join(map(cell, values)))


def segment_row(root, definition, entry, columns, values):
    return segment_rows(root, definition, [entry], columns, [values])


def segment_rows(root, definition, entries, columns, rows):
    """Verify a complete single-group segment in this schedule's primary key order."""
    entry = entries[0]
    count = len(entries)
    assert len(rows) == count
    segment = entry['location']['segment']
    content = segment['content']
    digest = bytes(content['sha256'])
    path, = root.rglob('*-' + digest.hex() + '.tseg')
    assert path.resolve().is_relative_to(root.resolve())
    assert path.stat().st_size == content['bytes'] <= 16 * 1024 * 1024
    data = path.read_bytes()
    assert hashlib.sha256(data).digest() == digest
    assert data[:8] == b'TSEG\x01\0\0\0' and data[-4:] == b'TSEG'
    offset, size = struct.unpack_from('<QI', data, 40)
    assert (offset, size) == struct.unpack_from('<QI', data, len(data) - 16)
    assert offset % 64 == 0 and offset + size == len(data) - 16
    footer = data[offset:offset + size]
    assert hashlib.sha256(footer[:-32]).digest() == footer[-32:]
    reader = Reader(footer[:-32])
    assert reader.take(36) == b'TSF1' + bytes.fromhex(definition)
    object_id = entry['physical']['interpretation']['object']['object']
    header = reader.take(24)
    assert header == data[8:32]
    assert struct.unpack_from('<Q', header, 8)[0] == object_id, 'Wrong segment object'
    assert header == struct.pack('<QQQ', segment['id'], object_id, entry['schema_revision'])
    assert reader.take(32) == layout(object_id, columns)[1]
    assert reader.take(8) == data[32:40] == struct.pack('<IHH', count, 1, len(columns))
    minimum = reader.take(reader.number(2))
    maximum = reader.take(reader.number(2))
    assert reader.take(8) == struct.pack('<II', count, 0)
    for values in zip(*rows, strict=True):
        start, length = reader.number(8), reader.number(4)
        assert start >= 64 and start % 64 == 0 and start + length <= offset
        page = data[start:start + length]
        assert hashlib.sha256(page).digest() == reader.take(32)
        assert column_cells(page, TAGS['int64'], count, definition) == [cell(value).hex() for value in values]
    for _ in columns:
        # Skip zone-map keys, five state counters and the Bloom mask.
        reader.take(reader.number(2))
        reader.take(reader.number(2))
        reader.take(28)
    keys = []
    for index, item in enumerate(entries):
        assert item['location']['segment'] == dict(segment, row=index)
        keys.append(reader.take(reader.number(2)))
        assert reader.take(20) == identity_bytes(item['identity'])
        assert reader.take(8) == struct.pack('<HHI', 0, index, index)
    assert keys == sorted(set(keys)) and (keys[0], keys[-1]) == (minimum, maximum)
    reader.done()
    return path


class RetainedCut:
    """An exact Table pin, with a separately authored expected row sequence."""

    def __init__(self, direct, record, observed, operation, insert, values):
        self.direct = direct
        self.insert = insert
        self.values = values
        self.columns = (1, 2, 4) if len(values[0]) == 3 else (1, 2)
        self.identities = [dict(origin=insert['principal'] + 1, operation=insert['operation'], ordinal=i)
                           for i in range(len(values))]
        connection = record['default_table']['connection']
        target = record['default_table']['binding']['target']
        logical = observed['interpretation']['interpretation']
        assert target == logical['object'] and observed['live_rows'] == len(values)
        owner = dict(scope=connection['scope'], principal=connection['principal'], operation=operation)
        handle = direct(dict(pin=dict(object=target, owner=owner, expected=observed['position'],
                                      selection='current', interpretation=logical)))['pin']
        assert handle['owner'] == owner
        self.snapshot = dict(object=target, handle=handle)
        source = direct(dict(snapshot=self.snapshot))['snapshot']
        assert source['snapshot'] == self.snapshot and source['interpretation'] == observed['interpretation']
        assert source['changed_lsn'] == observed['changed_lsn'] and source['row_count'] == len(values)
        accepted = source['accepted']
        # Physical maintenance can advance the log even with flushing off.
        # Preserve the first frozen position and require the same logical cut.
        assert accepted['partition'] == observed['position']['partition']
        assert accepted['next_lsn'] >= observed['position']['next_lsn']
        self.observed = observed
        self.accepted = accepted
        self.rows = [encoded_row(target['object'], self.columns, identity, row)
                     for identity, row in zip(self.identities, values, strict=True)]

    def pages(self, action):
        after = None
        # At most one non-empty page per row, even for distinct physical schemas.
        for _ in self.values:
            request = dict(snapshot=self.snapshot, after=after)
            scan = action == 'scan'
            if scan:
                request['limits'] = dict(rows=1, encoded_bytes=65536)
            page = self.direct({action: request})['page' if scan else action]
            assert page['snapshot'] == (self.snapshot if scan else self.snapshot['handle'])
            assert page['interpretation' if scan else 'logical'] == self.observed['interpretation']
            assert page['accepted'] == self.accepted and page['total_rows'] == len(self.values)
            yield page
            after = page['next']
            if after is None:
                return
            assert after['source'] == self.snapshot['handle']['content']
        raise AssertionError('Retained traversal did not terminate')

    def definitions(self, physical):
        expected = Counter(revision for revision, _ in physical)
        declarations = dict(physical)
        revisions = []
        for page in self.pages('projection_definitions'):
            entry = page['entry']
            revision = entry['schema_revision']
            revisions.append(revision)
            assert entry['rows'] == expected[revision] > 0
            assert entry['physical'] == declarations[revision]
            assert entry['column_count'] == len(self.columns)
            mappings = [dict(column=i, source=dict(physical=i)) for i in self.columns]
            if revision == 1 and 4 in self.columns:
                mappings[-1]['source'] = dict(initial=dict(
                    definition=self.observed['interpretation']['interpretation'], state='value'))
            assert entry['columns'][:len(mappings)] == mappings and not any(entry['columns'][len(mappings):])
            if page['next']:
                assert page['next']['after'] == revision
        assert revisions == sorted(expected)

    def inspect(self, physical):
        self.definitions(physical)
        locations = []
        for page in self.pages('projection_locations'):
            count = page['count']
            assert 0 < count <= 8 and not any(page['entries'][count:])
            locations.extend(page['entries'][:count])
            if page['next']:
                assert bytes(page['next']['after']) == identity_bytes(locations[-1]['identity'])
        self.check_locations(locations, physical)
        rows = []
        for page in self.pages('scan'):
            assert page['changed_lsn'] == self.observed['changed_lsn']
            row, = page['rows']
            encoded = base64.b64decode(row['base64'], validate=True)
            assert page['encoded_bytes'] == len(encoded)
            rows.append(encoded)
            if page['next']:
                assert bytes(page['next']['after']) == identity_bytes(self.identities[len(rows) - 1])
        assert rows == self.rows
        return locations

    def check_locations(self, locations, physical):
        assert len(locations) == len(self.values), 'Incomplete retained traversal'
        for entry, identity, (revision, stored) in zip(locations, self.identities, physical, strict=True):
            assert entry['identity'] == identity and entry['physical'] == stored
            assert entry['schema_revision'] == revision

    def release(self):
        assert self.direct(dict(release=self.snapshot)) == {'released': {}}


def check_original(cut):
    locations = cut.inspect([(1, cut.observed['interpretation'])] * 2)
    pending = cut.observed['pending']
    for entry, row in zip(locations, cut.rows, strict=True):
        wal = entry['location']['wal']
        assert wal['lsn'] == pending['oldest_lsn'] < cut.observed['position']['next_lsn']
        assert wal['bytes'] == len(row) and bytes(wal['row_digest']) == hashlib.sha256(row).digest()
    first, second = (entry['location']['wal'] for entry in locations)
    assert first['offset'] == 0 and second['offset'] == first['bytes']
    assert first['bytes'] + second['bytes'] == pending['bytes']
    return locations
