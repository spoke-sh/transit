"""Installed Stream expiry preserves accepted receipts and outstanding finite reads."""
import base64
import hashlib
import json
import struct
import time

from interfaces.installation.server_direct_projection import encoded_row, layout
from storage.tables.token_contention import frames


# Stream pages charge the row length, visibility and tombstone fields too.
ROW_HEADER = struct.Struct('>IQB')


class Stream:
    def __init__(self, fixture, name, operation, timed):
        policy = " WITH (retention='1s')" if timed else ''
        fixture.submit(name, f'CREATE STREAM {name} (value BIGINT NOT NULL){policy}')
        self.direct = fixture.direct
        record = fixture.record()
        connection = record['default_table']['connection']
        self.owner = dict(scope=connection['scope'], principal=connection['principal'], operation=operation)
        self.declaration = self.direct(dict(log_lookup=dict(namespace=1, name=name)))['log_lookup']
        definition = self.declaration['declaration']
        self.partition = definition['first_partition']
        declared = definition['stored']['declaration']
        assert declared['configuration']['retention']['max_age_ms'] == (1000 if timed else None)
        self.target = dict(definition=record['definition'], interpretation=declared['interpretation'], partition=0)
        # Independent two-row LOGBAT01, with the same FTR1 identity and
        # BIGINT encoding checked by the installed Table reader.
        object_id = declared['interpretation']['object']['object']
        self.rows = [
            encoded_row(object_id, (1,), dict(origin=self.owner['principal'] + 1, operation=operation,
                                              ordinal=i), (value,))
            for i, value in enumerate((10, 20))
        ]
        payload = (b'LOGBAT01' + bytes.fromhex(record['definition']) + layout(object_id, (1,))[1] +
                   struct.pack('>BI', 1, len(self.rows)) +
                   b''.join(ROW_HEADER.pack(len(row), 0, 0) + row for row in self.rows))
        content = dict(bytes=len(payload), sha256=list(hashlib.sha256(payload).digest()))
        append = dict(target=self.target, operation=self.owner, kind='stream', producer=None,
                      rows=2, payload=content, capture=None)
        self.append = dict(append=append)
        encoded = dict(base64=base64.b64encode(payload).decode())
        self.receipt = self.call(mutate=dict(work=self.append, payload=encoded))['operation']['append']
        assert self.receipt['append'] == append and (self.receipt['first'], self.receipt['next']) == (0, 2)
        assert self.receipt['accepted']['partition'] == self.partition
        assert self.receipt['observed_ms'] is not None, 'Trusted append time unavailable'
        assert self.observe()['retained_from'] == 0
        self.retained = self.consume(1)
        self.read(self.retained)

    def call(self, **request):
        return self.direct(dict(stream=request))['stream']

    def observe(self):
        cut = self.call(observe=self.target)['cut']
        assert cut['target'] == self.target and cut['next'] == 2
        assert cut['accepted']['partition'] == self.partition
        return cut

    def consume(self, index, expired=False):
        owner = dict(self.owner, operation=self.owner['operation'] + index)
        request = {'target': self.target, 'operation': owner, 'group': None, 'from': 0, 'until': None,
                   'timestamp': None}
        action = dict(mutate=dict(work=dict(consume=request), payload=None))
        if expired:
            assert self.direct(dict(stream=action), expected=409)['err'] == 'HistoryReclaimed'
            return
        receipt = self.call(**action)['operation']['consume']
        assert receipt['request'] == request and receipt['until'] == 2
        assert receipt['cut']['retained_from'] == 0 and receipt['cut']['next'] == 2
        return receipt

    @staticmethod
    def handle(receipt):
        return dict(owner=receipt['request']['operation'], source=receipt['source'])

    def read(self, receipt):
        handle = self.handle(receipt)
        cursor = self.call(cursor=dict(target=self.target, read=handle))['cursor']
        assert cursor['coverage']['through'] == 0 and cursor['coverage']['cut'] == receipt['cut']
        for i, expected in enumerate(self.rows):
            limits = dict(rows=1, encoded_bytes=65536, scanned_rows=1)
            page = self.call(page=dict(cursor=cursor, limits=limits))['page']
            assert page['source'] == self.declaration and page['examined'] == 1
            row, = page['rows']
            assert row['operation'] == self.owner and row['offset'] == row['ordinal'] == i
            assert row['execution'] is None and not row['tombstone']
            assert base64.b64decode(row['encoded']['base64'], validate=True) == expected
            assert page['encoded_bytes'] == ROW_HEADER.size + len(expected)
            cursor = page['cursor']
            coverage = cursor['coverage']
            assert cursor['read'] == handle and coverage['cut'] == receipt['cut']
            assert coverage['from'] == 0 and coverage['until'] == 2
            assert coverage['rows'] == coverage['through'] == i + 1 and coverage['complete'] == (i == 1)

    def release(self, receipt):
        handle = self.handle(receipt)
        owner = dict(self.owner, operation=handle['owner']['operation'] + 10)
        release = dict(target=self.target, operation=owner, read=handle)
        result = self.call(mutate=dict(work=dict(release=release), payload=None))
        assert result['operation']['release']['release'] == release

    def recover(self):
        assert self.call(operation=self.append)['operation']['append'] == self.receipt
        self.read(self.retained)
        self.release(self.retained)


def check_expiration(data, timed, kept, cut):
    definition = timed.target['definition']
    expired = []

    def visit(partition, lsn, body):
        if partition not in (timed.partition, kept.partition) or body[:8] != b'LOGPART1':
            return
        assert body[8:40].hex() == definition
        length = int.from_bytes(body[40:44], 'big')
        record = json.loads(body[44:44 + length])
        if 'expire' not in record['action']:
            return
        assert partition == timed.partition and lsn < cut['accepted']['next_lsn']
        root = record['root']
        assert root['initialization']['partition'] == partition and root['next_lsn'] == lsn + 1
        assert root['declared']['declaration']['interpretation'] == timed.target['interpretation']
        assert root['retained_from'] == root['next_offset'] == 2
        expiry = record['action']['expire']
        assert expiry['receipt'] == timed.receipt and expiry['protected_next'] == 2
        assert timed.receipt['observed_ms'] + 1000 <= expiry['observed_ms'] <= expiry['clock_ms']
        expired.append(expiry['observed_ms'] - timed.receipt['observed_ms'])

    frames(data, definition, visit)
    elapsed, = expired
    return elapsed


def stream_expiry(fixture):
    timed = Stream(fixture, 'short_events', 920001, True)
    kept = Stream(fixture, 'kept_events', 920101, False)
    assert timed.partition != kept.partition
    fixture.stop(kill=True)
    fixture.reopen(flush=True)
    deadline = time.monotonic() + 120
    while True:
        cut = timed.observe()
        assert kept.observe()['retained_from'] == 0
        if cut['retained_from'] == 2:
            break
        assert cut['retained_from'] == 0 and time.monotonic() < deadline, cut
        time.sleep(.5)
    fixture.stop(kill=True)
    elapsed = check_expiration(fixture.installation / 'data', timed, kept, cut)
    fixture.reopen()
    assert timed.observe()['retained_from'] == 2 and kept.observe()['retained_from'] == 0
    timed.consume(2, expired=True)
    fresh = kept.consume(2)
    kept.read(fresh)
    kept.release(fresh)
    timed.recover()
    kept.recover()
    print(f"Stream partitions {timed.partition}/{kept.partition} retained from 2/0, trusted age at least "
          f"{elapsed} ms. Fresh reads, both retained reads, append receipts and releases passed.", flush=True)
