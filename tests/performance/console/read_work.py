"""Private, bounded work attribution for the installed three-cycle console proof."""
from collections import Counter
import json
import secrets

from performance.console.console_latency import digest

from performance.console.gate import STATEMENT_CASES, require


def schedule():
    """The ordinary gate checks frequencies. This proof also needs exact order."""
    for cycle in range(3):
        for case in STATEMENT_CASES:
            if case in ('select_cold', 'document_select_cold') and cycle:
                continue
            if case in ('select_empty', 'document_select_empty') and not cycle:
                continue
            yield cycle, case
            if case.endswith('_warm'):
                yield cycle, case


EXPECTED = tuple(schedule())
OWNERS = ('catalog', 'table', 'inventory', 'objects', 'other')
OPERATIONS = ('inspect', 'stage', 'bind', 'update', 'pin', 'release', 'lookup',
              'snapshot', 'scan', 'other')
IO = ('logical', 'payload_bytes', 'writes', 'written_bytes', 'write_failed',
      'file_sync', 'file_ok', 'file_failed', 'dir_sync', 'dir_ok', 'dir_failed')
TIMING = ('calls', 'failures', 'admission_ns', 'work_ns', 'delivery_ns')
FIELDS = ('ordinal', 'activation', 'session', 'requests', 'finished', 'execute',
          'fetch', 'close_result', 'authorization', 'children', 'joined',
          'slot_inspect', 'first', 'replace', 'borrow', 'cleanup', 'closed', 'changed_lsn',
          'cut', 'confirmed', 'lost')


def numbers(values, keys):
    require(values.keys() == set(keys) and all(type(v) is int and 0 <= v < 2**64
                                             for v in values.values()), 'Invalid work counters')


def storage(row):
    numbers(row, IO)
    for kind in ('file', 'dir'):
        require(row[kind + '_sync'] == row[kind + '_ok'] + row[kind + '_failed'],
                'Incomplete sync accounting')
    require(row['write_failed'] <= row['writes'], 'Invalid write accounting')
    return Counter(row)


class Verifier:
    """Accept a summary only after the independent console oracle has returned."""
    def __init__(self, binaries, *, confirm=False):
        self.binaries = dict(binaries)
        self.confirm = confirm
        self.identity = None
        self.tickets = set()
        self.previous = None

    def inspect(self, cycle, case, ticket, row):
        """Check the join and all labels before exposing even a failed observation."""
        index = len(self.tickets)
        require(index < len(EXPECTED) and (cycle, case) == EXPECTED[index], 'Wrong statement order')
        return self.inspect_window(ticket, row)

    def inspect_window(self, ticket, row):
        """Check ticket, continuity and storage totals independently of the workload."""
        index = len(self.tickets)
        require(row.keys() == set(FIELDS) | {'ticket', 'operations', 'owners', 'background', 'unassigned'},
                'Invalid diagnostic fields')
        numbers({key: row[key] for key in FIELDS}, FIELDS)
        require(row['ticket'] == ticket and ticket not in self.tickets and row['ordinal'] == index + 1,
                'Missing, duplicate or foreign statement')
        identity = (row['activation'], row['session'])
        require(all(identity) and self.identity in (None, identity), 'SQL activation or session changed')
        owners, operations = row['owners'], row['operations']
        require(owners.keys() == set(OWNERS) and operations.keys() == set(OPERATIONS), 'Missing work class')
        storage(row['background'])
        storage(row['unassigned'])
        by_owner, foreground = Counter(), Counter()
        for item in owners.values():
            by_owner.update(storage(item))
        for item in operations.values():
            numbers({k: v for k, v in item.items() if k != 'io'}, TIMING)
            require(item['failures'] <= item['calls'], 'Invalid attempt accounting')
            foreground.update(storage(item['io']))
        require(foreground == by_owner, 'Foreground and owner counts disagree')
        calls = {k: op['calls'] for k, op in operations.items()}
        return identity, calls, foreground

    def accept(self, cycle, case, ticket, row, local_attempts):
        identity, calls, foreground = self.inspect(cycle, case, ticket, row)
        require(row['requests'] == row['finished'] > 0 and row['execute'] == 1 and
                row['children'] == row['joined'] >= sum(calls.values()) and not row['lost'], 'Incomplete work attribution')
        # Placement also covers other callers. It can disprove, never assign, a dispatch.
        require(0 < sum(calls.values()) <= local_attempts, 'Inconsistent placement counters')
        if case.startswith('select_'):
            self.table(case, row, calls, foreground)
        self.identity = identity
        self.tickets.add(ticket)

    def table(self, case, row, calls, foreground):
        new = case in ('select_after_write', 'select_after_update', 'select_after_delete')
        initial = case == 'select_cold'
        require((row['first'], row['replace'], row['borrow'], row['cleanup'], row['closed']) ==
                (int(initial), int(new), int(not (initial or new)), 0, 1), 'Unexpected cache lifecycle')
        require(not any(row['unassigned'].values()) and not any(row['owners']['other'].values()),
                'Unattributed Table work')
        require(row['slot_inspect'] == int(initial) and calls['inspect'] >= row['slot_inspect'],
                'Unexpected slot inspection')
        require(calls['scan'] and row['close_result'] == 1 and row['cut'] and row['authorization']
                and row['confirmed'] == int(self.confirm),
                'Missing Table observation')
        require([calls[k] for k in ('stage', 'bind', 'update', 'pin', 'release')] ==
                [int(initial or new), int(initial), int(new), int(initial or new), int(new)],
                'Unexpected recovery slot or pin work')
        if initial or new:
            for owner in ('catalog', 'table', 'inventory', 'objects'):
                item = row['owners'][owner]
                require(item['logical'] and item['payload_bytes'] and item['written_bytes'] and
                        item['writes'] and item['file_ok'] and item['dir_ok'], 'Missing storage work')
        cut = row['cut'], row['changed_lsn']
        if new:
            require(cut[0] != self.previous[0] and cut[1] > self.previous[1], 'Stale cut after mutation')
        elif not initial:
            require(cut == self.previous, 'Warm read switched cut')
            require(not any(foreground.values()), 'Warm read caused storage writes')
        self.previous = cut

    def complete(self, binaries):
        require(len(self.tickets) == len(EXPECTED), 'Incomplete console sequence')
        require(self.binaries == binaries, 'Executable changed during run')


class Driver:
    """One private ticket, one bounded result, no identifier on the SQL wire."""
    def __init__(self, directory, binaries, confirm):
        self.directory = directory
        self.directory.mkdir(mode=0o700)
        self.marker = directory / 'request'
        self.result = directory / 'result'
        self.installation = secrets.token_hex(16)
        self.binaries = binaries
        self.verifier = Verifier(self.hashes(), confirm=confirm)
        self.pending = None

    def hashes(self):
        return {name: digest(path) for name, path in self.binaries.items()}

    def begin(self, cycle, case):
        # Reaching the next call means the previous case's independent row,
        # completion and count assertions have returned successfully.
        self.verified()
        ticket = secrets.token_hex(16)
        self.pending = dict(phase='read_work', installation=self.installation,
                            cycle=cycle, case=case, ticket=ticket,
                            ordinal=len(self.verifier.tickets) + 1)
        with self.marker.open('x') as marker:
            marker.write(ticket)

    def stop(self):
        self.marker.unlink()

    def read(self):
        with self.result.open('rb') as stream:
            data = stream.read(16385)
        require(len(data) <= 16384, 'Work record overflow')
        return json.loads(data)

    def collect(self, attempts):
        row = self.read()
        current = self.pending
        self.verifier.accept(current['cycle'], current['case'], current['ticket'], row, sum(attempts.values()))
        self.result.unlink()
        current.update(row)

    def verified(self):
        if self.pending is not None:
            require('owners' in self.pending, 'Missing diagnostic result')
            print(json.dumps(dict(self.pending, outcome='verified')), flush=True)
            self.pending = None

    def interrupt(self, probe):
        if self.pending is None:
            return
        try:
            if self.marker.exists():
                self.stop()
                probe.snapshot()
            if 'owners' not in self.pending:
                row = self.read()
                current = self.pending
                self.verifier.inspect(current['cycle'], current['case'], current['ticket'], row)
                current.update(row)
        except Exception:
            self.pending['lost'] = 1  # Preserve the original failure even if the owner is gone.
        print(json.dumps(dict(self.pending, outcome='interrupted')), flush=True)

    def complete(self):
        self.verified()
        self.verifier.complete(self.hashes())
        print(json.dumps(dict(phase='read_work_complete', installation=self.installation,
                              confirmed=self.verifier.confirm, statements=len(EXPECTED))), flush=True)
