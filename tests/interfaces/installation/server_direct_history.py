"""Join installed SQL receipts to retained Table history through physical recovery."""
import base64
from functools import partial
import hashlib
import json
import time
from unittest import TestCase

from interfaces.cli.table_console import records
from interfaces.http.serving import compact
from interfaces.installation.server_direct_projection import (
    RetainedCut, check_original, encoded_row, identity_bytes, segment_rows,
)
from storage.tables.token_contention import frames
from storage.tables.token_retention import check_trim, table_roots, wal


ORIGINAL = [(1, 10), (2, 20)]
UPDATED = [(1, 11), (2, 20)]


class Mutation:
    def __init__(self, fixture, index, sql, counts, values):
        self.saved, self.operation = fixture.submit(index, sql)
        assert (self.operation['matched'], self.operation['changed']) == counts
        progress = fixture.sql_progress(self.operation['identity'])
        self.receipt = progress['operation']['receipt']
        self.binding = self.receipt['binding']['intent']['table']['binding']
        self.terminal = progress['terminal']
        assert (self.terminal['matched'], self.terminal['changed']) == counts
        for name in ('principal', 'operation'):
            assert self.terminal[name] == self.binding['identity'][name]
        assert self.terminal['object'] == self.binding['target']['object']
        self.position = dict(partition=self.terminal['partition'], next_lsn=self.terminal['next_lsn'])
        self.values = values

    def recover(self, fixture):
        status = fixture.sql_session(dict(status=dict(token=json.loads(self.saved.read_text()))))
        assert status['operation'] == self.operation
        progress = fixture.sql_progress(self.operation['identity'])
        assert progress['operation']['receipt'] == self.receipt and progress['terminal'] == self.terminal


def check_entries(entries, expected):
    assert len(entries) == len(expected), 'Incomplete history'
    for entry, mutation in zip(entries, expected, strict=True):
        assert entry['receipt'] == mutation.history_receipt, 'Wrong receipt'
        assert entry['point'] == mutation.point, 'Wrong point'
        assert entry['changed_lsn'] == mutation.changed and entry['row_count'] == len(mutation.values)


def check_rows(rows, expected):
    assert rows == expected, 'Incomplete or incorrect historical rows'


class History:
    def __init__(self, fixture):
        self.fixture = fixture
        self.direct = fixture.direct
        self.record = fixture.record()
        self.data = fixture.installation / 'data'
        self.definition = self.record['definition']
        self.target = self.record['default_table']['binding']['target']
        self.mutations = []
        self.pins = []
        self.insert = self.write('INSERT INTO items (id, value) VALUES (1, 10), (2, 20)', (2, 2), ORIGINAL)
        observed = self.observe()
        assert observed['pending']['complete'] and observed['pending']['rows'] == 2
        self.partition = observed['position']['partition']
        self.declaration = observed['interpretation']
        self.physical = [(1, self.declaration)] * 2
        self.original = self.pin(observed, 910001)
        self.wal_rows = check_original(self.original)
        observed = self.observe()
        owner = dict(self.original.snapshot['handle']['owner'], operation=910002)
        acquisition = dict(object=self.target, owner=owner, expected=observed['position'],
                           selection='exact', interpretation=self.declaration['interpretation'])
        self.handle = self.direct(dict(retain_history=acquisition))['pin']
        assert self.handle['owner'] == owner
        self.snapshot = dict(object=self.target, handle=self.handle)
        self.start = self.direct(dict(history_start=self.snapshot))['history_source']['point']
        assert self.start['position'] == observed['position'] and self.start['lease'] == self.handle
        self.scan(self.start, self.insert)

    def write(self, sql, counts, values):
        mutation = Mutation(self.fixture, len(self.mutations), sql, counts, values)
        if self.mutations:
            assert mutation.position['next_lsn'] > self.mutations[-1].position['next_lsn']
        mutation.changed = mutation.position['next_lsn'] if counts[1] else self.mutations[-1].changed
        self.mutations.append(mutation)
        self.observe()
        self.current_rows()
        return mutation

    def observe(self):
        observed = self.direct(dict(storage=dict(object=self.target, pending_limit=1024)))['storage']
        latest = self.mutations[-1]
        assert observed['history_floor'] == 0 and observed['changed_lsn'] == latest.changed
        assert observed['live_rows'] == len(latest.values)
        assert observed['position']['partition'] == latest.position['partition']
        assert observed['position']['next_lsn'] >= latest.position['next_lsn']
        assert latest.binding['target'] == self.target
        assert latest.binding['expected_definition'] == observed['interpretation']['interpretation']
        return observed

    def current_rows(self):
        rows = records(self.fixture.console('SELECT id, value FROM items;\n')[-1])
        assert sorted((int(row['id']), int(row['value'])) for row in rows) == self.mutations[-1].values

    def pin(self, observed, owner):
        return RetainedCut(self.direct, self.record, observed, owner, self.insert.binding['identity'], ORIGINAL)

    def bound(self):
        request = dict(object=self.target, owner=self.handle['owner'])
        state = self.direct(dict(pin_status=request))['pin_state']
        assert state['handle'] == self.handle and not state['released']
        return state['position']

    def capture(self, expected):
        # Read stopped, untrimmed WAL once per interval. Require the exact
        # accepted frame digests and receipts again through the public reader.
        found = set()

        def visit(partition, lsn, body):
            if partition != self.partition:
                return
            assert body[:40] == b'TACCEPT1' + bytes.fromhex(self.definition)
            position = dict(partition=partition, next_lsn=lsn + 1)
            point = dict(lease=self.handle, position=position, commitment=list(hashlib.sha256(body).digest()))
            if position == self.start['position']:
                assert point == self.start
                found.add('start')
            for mutation in expected:
                if mutation.position != position:
                    continue
                record = json.loads(body[44:44 + int.from_bytes(body[40:44], 'little')])
                action = record['action']['mutation']
                assert action['binding'] == mutation.binding and action['transaction'] is None
                assert action['outcome'] == dict(position=position, matched=mutation.operation['matched'],
                                                 affected=mutation.operation['changed'], live_rows=len(mutation.values))
                mutation.history_receipt = {key: action[key] for key in ('binding', 'changes', 'outcome', 'transaction')}
                mutation.point = point
                found.add(mutation)
        frames(self.data, self.definition, visit)
        if self.insert in expected:
            assert 'start' in found
        assert set(expected) <= found

    def expected_rows(self, mutation):
        return [encoded_row(self.target['object'], (1, 2), self.original.identities[i], values)
                for i, values in enumerate(mutation.values)]

    def scan(self, point, mutation, interrupt=False):
        request = dict(object=self.target, point=point)
        result = self.direct(dict(history_source=request))['history_source']
        source = result['source']
        assert result['point'] == point and source['snapshot'] == self.snapshot
        assert source['accepted'] == point['position'] and source['interpretation'] == self.declaration
        assert source['changed_lsn'] == mutation.changed and source['row_count'] == len(mutation.values)
        cursor = compact(point)
        digest = hashlib.sha256(b'transit.table.history.cursor.v1\0' + bytes.fromhex(self.definition) + cursor)
        expected = self.expected_rows(mutation)
        after = None
        rows = []
        for i, row in enumerate(expected):
            scan = dict(source=request, after=after, limits=dict(rows=1, encoded_bytes=65536))
            result = self.direct(dict(history_scan=scan))['history_page']
            page = result['page']
            assert result['point'] == point and page['snapshot'] == self.snapshot
            assert page['accepted'] == point['position'] and page['interpretation'] == self.declaration
            assert page['changed_lsn'] == mutation.changed and page['total_rows'] == len(expected)
            value, = page['rows']
            rows.append(base64.b64decode(value['base64'], validate=True))
            assert rows[-1] == row and page['encoded_bytes'] == len(row)
            after = page['next']
            if i + 1 < len(expected):
                assert after['source'] == dict(bytes=len(cursor), sha256=list(digest.digest()))
                assert bytes(after['after']) == identity_bytes(self.original.identities[i])
                if interrupt:
                    return
        assert after is None and not interrupt
        check_rows(rows, expected)
        return rows

    def interval(self, start, through, expected, interrupt=False):
        at = start
        entries, rows = [], []
        assert expected and start['partition'] == through['partition'] == self.partition
        assert start['next_lsn'] < through['next_lsn']
        while at != through:
            request = {'snapshot': self.snapshot, 'from': at, 'through': through, 'frames': 1}
            page = self.direct(dict(history=request))['history']
            assert page['snapshot'] == self.snapshot and page['through'] == through
            assert page['scanned'] == 1 and page['next'] == dict(at, next_lsn=at['next_lsn'] + 1)
            at = page['next']
            assert at['next_lsn'] <= through['next_lsn']
            if page['entries']:
                entry, = page['entries']
                assert entry['point']['position'] == at and entry['interpretation'] == self.declaration
                entries.append(entry)
                assert len(entries) <= len(expected), 'Unexpected history entry'
                mutation = expected[len(entries) - 1]
                check_entries([entry], [mutation])
                rows.append(self.scan(entry['point'], mutation, interrupt))
                if interrupt:
                    return
        check_entries(entries, expected)
        assert through['next_lsn'] - start['next_lsn'] > len(entries)
        return entries, rows

    def recover(self):
        for mutation in self.mutations:
            mutation.recover(self.fixture)
        self.current_rows()
        assert check_original(self.original) == self.wal_rows
        for cut, locations in self.pins:
            assert cut.inspect(self.physical) == locations
        assert self.direct(dict(history_start=self.snapshot))['history_source']['point'] == self.start
        self.scan(self.start, self.insert)
        return self.observe()

    def checkpoint(self, minimum, *, final=False):
        current = table_roots(self.data, self.definition, self.partition)[self.partition]
        metadata = wal(self.data, self.definition, self.partition)
        floor, tail, cleaned = metadata
        assert cleaned <= floor <= current['archive']['through'] < tail and current['history_floor'] == 0
        if final:
            check_trim(current, metadata, self.mutations[-1].position['next_lsn'])
        recovery = current['recovery']
        assert minimum <= recovery['next_lsn'] < tail
        content = recovery['content']
        digest = bytes(content['sha256'])
        native = self.data / 'native'
        path, = native.rglob('*-' + digest.hex() + '.tman')
        assert path.resolve().is_relative_to(native.resolve())
        assert path.stat().st_size == content['bytes'] <= 16 * 1024 * 1024
        capsule = path.read_bytes()
        assert hashlib.sha256(capsule).digest() == digest
        assert capsule[:40] == b'TCHECK1\0' + bytes.fromhex(self.definition)
        basis = json.loads(capsule[40:])['root']
        assert basis['partition'] == self.partition and basis['next_lsn'] == recovery['next_lsn']
        assert basis['interpretation'] == self.declaration['interpretation']
        print(f"Checkpoint {basis['next_lsn']}, WAL cleaned/floor/tail {cleaned}/{floor}/{tail}", flush=True)

    def phase(self, label, reached, *, checkpoint=None, final=False, stopped=None, **settings):
        self.fixture.stop(kill=True)
        self.fixture.reopen(**settings)
        deadline = time.monotonic() + 180
        while True:
            before = self.observe()
            if reached(before):
                break
            assert time.monotonic() < deadline, (label, before)
            time.sleep(.15)
        self.fixture.stop(kill=True)
        if stopped is not None:
            stopped()
        if checkpoint is not None:
            self.checkpoint(checkpoint, final=final)
        self.fixture.reopen()
        after = self.recover()
        assert after['position']['next_lsn'] >= before['position']['next_lsn']
        assert after['archive_through'] >= before['archive_through']
        assert (after['recovery_through'] or 0) >= (before['recovery_through'] or 0)
        target = before['maintenance']['archive_target']
        if target and after['maintenance']['archived_source_lsn'] < target['source_lsn']:
            resumed = after['maintenance']['archive_target']
            for field in ('source_lsn', 'through_lsn'):
                assert resumed[field] == target[field], label
            if target['checkpoint_lsn'] is not None:
                assert resumed['checkpoint_lsn'] == target['checkpoint_lsn']
        print(f"{label} recovered at {after['position']['next_lsn']}, archive "
              f"{after['archive_through']}, archive target {after['maintenance']['archive_target']}, "
              f"compaction target {after['maintenance']['compaction_target']}", flush=True)
        return before, after

    def release_during_compaction(self, flushed, locations):
        extra = self.pin(self.observe(), 910005)
        assert extra.inspect(self.physical) == locations
        target = dict(source_lsn=flushed['maintenance']['compaction_source_lsn'],
                      before_segment=flushed['next_segment'], after_segment=0)

        def active(state):
            work = state['maintenance']
            assert work['compacted_source_lsn'] < target['source_lsn'], 'Missed active compaction'
            assert work['compaction_target'] in (None, target), work
            return work['compaction_target'] is not None

        _, paused = self.phase('compaction target', active, compact=True)
        assert active(paused)
        extra.release()
        assert active(self.observe())
        assert self.direct(dict(snapshot=extra.snapshot), expected=409)['err'] == 'QueryExpired'
        return extra.snapshot, target

    def check_publications(self, snapshot, target):
        # The signed observations can race the merge. Recover its actual order
        # against the exact release from the joined, untrimmed installation.
        handle = snapshot['handle']
        release = dict(owner=handle['owner'], basis=handle['content'])
        positions = {}

        def visit(partition, lsn, body):
            if partition != self.partition:
                return
            assert body[:40] == b'TACCEPT1' + bytes.fromhex(self.definition)
            record = json.loads(body[44:44 + int.from_bytes(body[40:44], 'little')])
            action, root = record['action'], record['root']
            if action.get('release') == release:
                name = 'release'
            elif 'compaction' in action:
                name = 'merge'
                assert root['next_segment'] == target['before_segment'] + 1
            else:
                return
            assert root['maintenance']['compaction_target'] == target
            assert root['changed_lsn'] == self.mutations[-1].changed
            assert root['next_lsn'] == lsn + 1 and name not in positions
            positions[name] = lsn + 1

        frames(self.data, self.definition, visit)
        assert positions.keys() == {'release', 'merge'}, positions
        print(f"Compaction source {target['source_lsn']}, accepted positions {positions}", flush=True)

    def relocate(self, release_during_merge):
        _, flushed = self.phase('flush', lambda s: s['pending']['complete'] and s['pending']['rows'] == 0,
                                flush=True)
        native = self.data / 'native'
        separate = self.pin(flushed, 910003)
        entries = separate.inspect(self.physical)
        paths = {segment_rows(native, self.definition, [entry], separate.columns, [row])
                 for entry, row in zip(entries, ORIGINAL, strict=True)}
        assert len(paths) == 2
        self.pins.append((separate, entries))

        def compacted(state):
            work = state['maintenance']
            return (work['compaction_target'] is None and
                    work['compacted_source_lsn'] == work['compaction_source_lsn'] > 0)

        stopped = None
        if release_during_merge:
            snapshot, target = self.release_during_compaction(flushed, entries)
            stopped = partial(self.check_publications, snapshot, target)

        _, merged = self.phase('compaction', compacted, compact=True, stopped=stopped)
        if release_during_merge:
            assert self.direct(dict(snapshot=snapshot), expected=409)['err'] == 'QueryExpired'
            assert merged['maintenance']['compacted_source_lsn'] == target['source_lsn']
            for entry, row in zip(separate.inspect(self.physical), ORIGINAL, strict=True):
                assert segment_rows(native, self.definition, [entry], separate.columns, [row]) in paths
        latest = self.pin(merged, 910004)
        entries = latest.inspect(self.physical)
        assert segment_rows(native, self.definition, entries, latest.columns, ORIGINAL) not in paths
        self.pins.append((latest, entries))

    def archive(self):
        first = self.bound()
        observed, paused = self.phase('target', lambda s: s['maintenance']['archive_target'] is not None,
                                      archive=True)
        target = observed['maintenance']['archive_target']
        assert target['through_lsn'] >= first['next_lsn'] and target['checkpoint_lsn'] is None
        assert paused['maintenance']['archive_target'] == target
        deletion = self.write('DELETE FROM items WHERE id = 2', (1, 1), [(1, 10)])
        assert deletion.position['next_lsn'] > target['through_lsn']
        self.fixture.stop(kill=True)
        self.capture([deletion])

        def published(state):
            active = state['maintenance']['archive_target']
            assert active and active['source_lsn'] == target['source_lsn']
            assert active['through_lsn'] == target['through_lsn']
            return state['archive_through'] >= target['through_lsn']

        before, _ = self.phase('publication', published, archive=True, work_frames=8)
        checkpoint = before['maintenance']['archive_target']['checkpoint_lsn']
        assert checkpoint > target['through_lsn']
        self.phase('recovery', lambda s: (s['recovery_through'] or 0) >= checkpoint,
                   checkpoint=checkpoint, archive=True, work_frames=8)

        def settled(state):
            work = state['maintenance']
            floor, _, cleaned = wal(self.data, self.definition, self.partition)
            return (work['archive_target'] is None and
                    work['archived_source_lsn'] == work['archive_source_lsn'] >= deletion.position['next_lsn'] and
                    cleaned == floor >= deletion.position['next_lsn'])

        self.phase('cleanup', settled, checkpoint=checkpoint, final=True, archive=True, work_frames=8)
        return first, self.bound()

    def replay(self, first, second):
        start = self.start['position']
        updates = self.mutations[1:4]
        self.interval(start, first, updates, interrupt=True)
        self.fixture.stop(kill=True)
        self.fixture.reopen()
        self.recover()
        entries, rows = self.interval(start, first, updates)
        self.interval(first, second, self.mutations[4:])
        case = TestCase()
        with case.assertRaisesRegex(AssertionError, 'Incomplete history'):
            check_entries(entries[::2], updates)
        with case.assertRaisesRegex(AssertionError, 'Wrong receipt'):
            check_entries([entries[0], entries[0], entries[2]], updates)
        with case.assertRaisesRegex(AssertionError, 'Wrong point'):
            check_entries([dict(entries[0], point=entries[1]['point']), *entries[1:]], updates)
        with case.assertRaisesRegex(AssertionError, 'Incomplete or incorrect historical rows'):
            check_rows(rows[-1][:-1], self.expected_rows(updates[-1]))

    def release(self, first, second):
        start = self.start['position']
        update = self.mutations[1]
        point = dict(object=self.target, point=update.point)
        empty = {'snapshot': self.snapshot, 'from': second, 'through': second, 'frames': 1}
        self.fixture.set_default_table_privileges(1, grant=False)
        for request in (dict(history=empty), dict(history_source=point)):
            assert self.direct(request, expected=403)['err'] == 'AccessDenied'
        self.fixture.set_default_table_privileges(1, grant=True)
        self.scan(update.point, update)
        assert self.direct(dict(release=self.snapshot)) == {'released': {}}
        for request in (dict(history=empty), dict(history_source=point)):
            assert self.direct(request, expected=409)['err'] == 'QueryExpired'
        assert check_original(self.original) == self.wal_rows
        for cut, locations in self.pins:
            assert cut.inspect(self.physical) == locations
            cut.release()
        self.original.release()
        accepted = [(item.binding['identity']['operation'], item.position['next_lsn'], item.changed)
                    for item in self.mutations]
        print(f"Retained Table partition {self.partition}, cuts {start['next_lsn']}/{first['next_lsn']}/"
              f"{second['next_lsn']}, operation/accepted/changed {accepted}. Replay, denial and release passed.",
              flush=True)


def prepare_history(fixture, *, release_during_merge=False):
    history = History(fixture)
    history.write('UPDATE items SET value = 11 WHERE id = 1', (1, 1), UPDATED)
    history.write('UPDATE items SET value = 10 WHERE id = 1', (1, 1), ORIGINAL)
    history.write('UPDATE items SET value = 10 WHERE id = 1', (1, 0), ORIGINAL)
    fixture.stop(kill=True)
    history.capture(history.mutations)
    history.relocate(release_during_merge)
    return history, history.archive()


def retained_history(fixture):
    history, bounds = prepare_history(fixture, release_during_merge=True)
    history.replay(*bounds)
    history.release(*bounds)
