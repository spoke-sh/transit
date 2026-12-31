"""Verify the two allocation epochs independently of the installed owner."""
import json
from pathlib import Path
import subprocess
import tempfile
from unittest import TestCase

from storage.local.collection import Allocation, checkpoint, inventory
from storage.local.wal import metadata, native_record


KEY = 'table-segments/reused.tseg'
BODY = b'r' * 65537


def check_intent(state, target, cursor, item):
    assert all(state[k] == v for k, v in target.items()), 'Replaced collection target'
    assert state['phase'] == 'deleting' and state['pending'] == dict(
        cursor=cursor, allocation=item.allocation), 'Wrong pending allocation'


def check_consume(records, cursor):
    # New allocations can append at an unchanged cursor. An empty record
    # advances the consumed prefix. The old item cannot be carried forward.
    previous, activity, _ = next(records)
    assert previous == cursor
    found = False
    for position, source, item in records:
        assert position >= previous, 'Retreating FIFO'
        if previous == cursor and position > cursor:
            assert (position, source, item) == (cursor + 1, activity, None), 'Wrong consume'
            found = True
        elif position == previous and item is None:
            raise AssertionError('Duplicate consume')
        previous, activity = position, source
    assert found, 'Missing consume'


class Reuse:
    def __init__(self, root, definition, seed):
        self.root = root
        self.definition = definition
        self.queue = root / 'data-allocations/queue'
        self.cursor = seed['reuse']
        self.old = Allocation(definition, seed['epoch'], KEY, BODY)
        cursor, _, marker = self.record(self.cursor)
        assert cursor == 0 and marker == self.old.marker
        self.old.verify(root)

    def record(self, position):
        return inventory(self.queue, 'data', self.definition, position)

    def head(self):
        _, tail, _ = metadata(self.queue, self.definition, 0)
        cursor, source, _ = self.record(tail - 1)
        return dict(tail=tail, cursor=cursor, source_activity=source)

    def stage(self, directory, helper, target):
        self.saved = checkpoint(self.root, 'data', self.definition)
        check_intent(self.saved, target, self.cursor, self.old)
        before = self.head()
        self.position = before['tail']
        assert before['cursor'] == self.cursor < target['inventory_end'] <= self.position
        assert self.record(self.cursor)[2] == self.old.marker
        self.old.verify(self.root)

        wal = self.root / 'wal'
        basis = metadata(wal, self.definition, 0)
        head = json.loads(native_record(wal, self.definition, basis[1] - 1, 5))['operation']['next']
        assert head['position'] == basis[1] and head['genesis'] == target['cut']['genesis']
        assert self.old.epoch < target['cut']['storage_epoch'] <= head['storage_epoch']
        self.new = Allocation(self.definition, head['storage_epoch'], KEY, BODY)
        result = json.loads(subprocess.check_output(
            [helper, 'reuse', str(self.cursor)], cwd=directory, timeout=60))
        assert metadata(wal, self.definition, 0) == basis
        self.activity = before['source_activity'] + 1
        after = dict(before, tail=self.position + 1, source_activity=self.activity)
        assert self.head() == after
        assert result == dict(epoch=self.new.epoch, before=before, after=after)
        self.blocked()
        print(f'Direct reuse {KEY} at FIFO {self.cursor} -> {self.position}, '
              f'epochs {self.old.epoch} -> {self.new.epoch}, source {self.activity}', flush=True)

        # Corrupt only copies of the observations. Never change installed files.
        case = TestCase()
        with case.assertRaisesRegex(AssertionError, 'Wrong pending allocation'):
            changed = dict(self.saved['pending'], cursor=self.cursor + 1)
            check_intent(dict(self.saved, pending=changed), target, self.cursor, self.old)
        with case.assertRaisesRegex(AssertionError, 'Replaced collection target'):
            changed = dict(self.saved['cut'], position=head['position'] + 1)
            check_intent(dict(self.saved, cut=changed), target, self.cursor, self.old)
        with tempfile.TemporaryDirectory(dir=directory) as temporary:
            copy = Path(temporary)
            for path, content in self.new.files.items():
                (copy / path).parent.mkdir(exist_ok=True)
                (copy / path).write_bytes(content)
            self.new.verify(copy)
            marker = copy / 'data-allocations' / self.new.name
            marker.write_bytes(self.old.marker)
            with case.assertRaisesRegex(AssertionError, 'data-allocations'):
                self.new.verify(copy)
            marker.write_bytes(self.new.marker)
            sidecar, = (copy / 'objects').glob('*.checks')
            sidecar.unlink()
            with case.assertRaises(FileNotFoundError) as missing:
                self.new.verify(copy)
            assert missing.exception.filename == str(sidecar)

    def intact(self):
        assert self.record(self.position) == (self.cursor, self.activity, self.new.marker)
        self.new.verify(self.root)

    def blocked(self):
        assert checkpoint(self.root, 'data', self.definition) == self.saved
        assert self.head()['cursor'] == self.cursor
        assert self.record(self.cursor)[2] == self.old.marker
        self.intact()

    def settled(self):
        self.intact()
        end = self.saved['inventory_end']
        floor, tail, cleaned = metadata(self.queue, self.definition, 0)
        assert self.head()['cursor'] == cleaned == floor == end <= self.position
        # Both the reuse and the later consume were appended beyond the
        # fixed end. The original entry can already be physically gone.
        check_consume((self.record(i) for i in range(self.position, tail)), self.cursor)
        initial = self.record(self.position)
        consumed = (self.cursor + 1, self.activity, None)
        case = TestCase()
        with case.assertRaisesRegex(AssertionError, 'Missing consume'):
            check_consume(iter([initial]), self.cursor)
        with case.assertRaisesRegex(AssertionError, 'Duplicate consume'):
            check_consume(iter([initial, consumed, consumed]), self.cursor)
        print(f'Direct FIFO consumed {self.cursor} once, cleaned through {end}, '
              f'retained {self.position} and verified all four files', flush=True)
