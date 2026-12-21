"""Correlate staged SQL resets, signed replies, account usage and physical decisions."""
from contextlib import contextmanager
import os
import threading


class Resets:
    def __init__(self, account):
        self.account = account
        self.expected = {}
        self.bindings = {}
        self.receipts = {}
        self.combined = set()
        self.buffered = set()
        self.generated = []
        self.failure = None
        self.hold = None

    def watch(self, outcome, *, buffered=False):
        token = os.urandom(16)
        self.expected[token] = outcome
        if buffered:
            self.buffered.add(token)
        return list(token)

    def selected(self, key):
        token = bytes(key['token'])
        if key['account'] == self.account and token in self.expected:
            return token
        return None

    def before(self, table):
        # Observe even refused requests. In particular a failed bind or update
        # must not disappear from the proof because it left no durable record.
        request = table.get('client_token', {})
        for split in (request.get('bind'), table.get('client_progress', {}).get('update')):
            if split:
                assert self.selected(split['key']) is None, 'split reset'
        binding = request.get('commit_table')
        if not binding or binding['key']['account'] != self.account:
            return
        token = bytes(binding['key']['token'])
        reset = binding['intent']['table']['binding']['action'] == 'truncate'
        if token not in self.expected:
            if not reset:
                return
            # The adapters choose the token. The caller supplies the expected
            # counts independently, before any combined request can arrive.
            assert self.generated, 'unexpected adapter reset'
            self.expected[token] = self.generated.pop(0)
        assert reset
        assert self.bindings.setdefault(token, binding) == binding, 'changed staged reset'
        if self.hold and self.hold[0] == token:
            _, arrived, release = self.hold
            self.hold = None
            arrived.set()
            assert release.wait(25), 'staged reset was never released'

    def pause(self, token):
        assert self.hold is None
        arrived, release = threading.Event(), threading.Event()
        self.hold = bytes(token), arrived, release
        return arrived, release

    def observe(self, proxy, table, response):
        submitted = table.get('client_token', {}).get('commit_table')
        if submitted:
            receipt = response['client_token']
            if (token := self.selected(submitted['key'])) is None:
                return
            assert token not in self.buffered, 'revoked reset disclosed a combined reply'
            self.combined.add(token)
        else:
            state = response.get('client_progress', {}).get('state')
            if not state:
                return
            receipt = state['receipt']
            if (token := self.selected(receipt['binding']['key'])) is None:
                return
            assert not state['pending']
        assert receipt['binding'] == self.bindings[token]
        assert self.receipts.setdefault(token, receipt) == receipt, 'changed reset receipt'

    def usage(self, token, trace):
        prefix = ['inspect', bytes(self.account).hex(), bytes(token).hex()]
        return [tuple(map(int, row[3:])) for row in trace if row[:3] == prefix]

    @contextmanager
    def adapter(self, sample, *counts):
        before = sample()
        start = len(self.bindings)
        self.generated = list(counts)
        yield
        if self.failure:
            raise self.failure
        assert not self.generated, 'missing adapter reset'
        tokens = list(self.bindings)[start:]
        assert len(tokens) == len(counts)
        operations, size, pending = before
        for token in tokens:
            assert token in self.combined
            operations += 1
            size += self.bindings[token]['budget']['bytes']
            assert self.receipts[token]['operation_id'] == operations
        assert sample() == (operations, size, pending)

    def check(self, token, operation, trace):
        if self.failure:
            raise self.failure
        token = bytes(token)
        expected = self.expected[token]
        binding = self.bindings[token]
        samples = self.usage(token, trace)
        assert len(samples) >= 2, samples
        operations, size, pending = samples[0]
        if expected == 'denied':
            assert operation is None and token not in self.receipts
            assert all(sample == samples[0] for sample in samples)
            return
        receipt = self.receipts[token]
        assert token in self.combined or token in self.buffered, 'missing combined reply'
        assert receipt['operation_id'] == operation['identity']['id'] == operations + 1
        assert operation['token'] == list(token) and operation['phase'] == 'terminal'
        assert operation['command'] == 'truncate'
        assert operation['outcome'] == ('rejected' if expected == 'data_changed' else 'applied')
        count = 0 if expected == 'data_changed' else expected
        assert operation['matched'] == operation['changed'] == count
        assert samples[-1] == (operations + 1, size + binding['budget']['bytes'], pending), samples

    def verify(self, disk):
        if self.failure:
            raise self.failure
        assert self.bindings.keys() == self.expected.keys()
        for row in disk.values():
            progress = row['evidence'].get('progress')
            if progress:
                assert self.selected(progress['receipt']['binding']['key']) is None, 'Catalog reset'
        for token, expected in self.expected.items():
            target = self.bindings[token]['intent']['table']['binding']
            matches = []
            for pos, row in disk.items():
                decision = row['evidence'].get('decision') or {}
                for kind, op in decision.items():
                    if op['binding']['identity'] == target['identity']:
                        assert op['binding'] == target
                        matches.append((pos, kind, op))
            if expected == 'denied':
                assert not matches and token not in self.receipts
                continue
            assert len(matches) == 1, 'expected one durable reset decision'
            (part, lsn), kind, op = matches[0]
            receipt = self.receipts[token]
            position = dict(partition=part, next_lsn=lsn + 1)
            assert receipt['position'] == position
            evidence = disk[part, lsn]['evidence']
            assert evidence['through'] == lsn + 1
            assert evidence['count'] == disk[part, lsn - 1]['evidence']['count'] + 1
            if expected == 'data_changed':
                assert kind == 'operation' and op['phase'] == 'rejected' and op['reason'] == expected
                assert receipt['table_result'] == dict(rejected=expected)
            else:
                assert kind == 'mutation' and op['transaction'] is None
                assert op['outcome'] == dict(position=position, matched=expected, affected=expected, live_rows=0)
                assert receipt['table_result'] == dict(committed=op['outcome'])
