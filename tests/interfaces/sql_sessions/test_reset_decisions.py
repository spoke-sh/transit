"""Negative controls for the installed reset verifier, without a running node."""
from copy import deepcopy
import unittest

from interfaces.sql_sessions.reset_decisions import Resets


class ResetDecisions(unittest.TestCase):
    def setUp(self):
        self.probe = Resets([1] * 32)
        self.token = self.probe.watch(2)
        self.key = dict(account=self.probe.account, token=self.token, connection=dict(principal=1235))
        target = dict(identity=dict(operation=17), action='truncate')
        self.binding = dict(key=self.key, intent=dict(table=dict(binding=target)), budget=dict(bytes=512))
        self.request = dict(client_token=dict(commit_table=self.binding))
        self.probe.before(self.request)
        position = dict(partition=2, next_lsn=2)
        outcome = dict(position=position, matched=2, affected=2, live_rows=0)
        self.receipt = dict(binding=self.binding, position=position, operation_id=3, table_result=dict(committed=outcome))
        mutation = dict(binding=target, outcome=outcome, transaction=None)
        self.disk = {(2, 0): dict(evidence=dict(count=0)),
                     (2, 1): dict(evidence=dict(count=1, through=2, decision=dict(mutation=mutation)))}
        self.operation = dict(identity=dict(id=3), token=self.token, phase='terminal', command='truncate',
                              outcome='applied', matched=2, changed=2)
        prefix = ['inspect', bytes(self.key['account']).hex(), bytes(self.token).hex()]
        self.trace = [prefix + ['2', '1024', '0'], prefix + ['3', '1536', '0']]

    def reply(self):
        self.probe.observe(None, self.request, dict(client_token=self.receipt))

    def test_repeat_transport_and_unrelated_account(self):
        self.reply()
        self.probe.before(self.request)
        self.reply()
        other = dict(self.key, account=[9] * 32)
        self.probe.before(dict(client_token=dict(bind=dict(self.binding, key=other))))
        self.probe.check(self.token, self.operation, self.trace)
        self.probe.verify(self.disk)

    def test_split_even_if_refused(self):
        for request in (dict(client_token=dict(bind=self.binding)), dict(client_progress=dict(update=dict(key=self.key)))):
            with self.assertRaisesRegex(AssertionError, 'split reset'):
                self.probe.before(request)

    def test_lookup_cannot_replace_combined_reply(self):
        state = dict(pending=False, receipt=self.receipt)
        self.probe.observe(None, {}, dict(client_progress=dict(state=state)))
        with self.assertRaisesRegex(AssertionError, 'missing combined'):
            self.probe.check(self.token, self.operation, self.trace)

    def test_missing_generated_token(self):
        with self.assertRaisesRegex(AssertionError, 'missing adapter reset'):
            with self.probe.adapter(lambda: (3, 1536, 0), 1, 0):
                pass

    def test_same_token_cannot_switch_connections(self):
        changed = deepcopy(self.request)
        changed['client_token']['commit_table']['key']['connection']['principal'] += 1
        with self.assertRaisesRegex(AssertionError, 'changed staged reset'):
            self.probe.before(changed)

    def test_second_decision(self):
        self.reply()
        self.disk[2, 2] = self.disk[2, 1]
        with self.assertRaisesRegex(AssertionError, 'one durable'):
            self.probe.verify(self.disk)

    def test_changed_retry(self):
        self.reply()
        retry = deepcopy(self.receipt)
        retry['table_result']['committed']['affected'] = 0
        with self.assertRaisesRegex(AssertionError, 'changed reset receipt'):
            self.probe.observe(None, self.request, dict(client_token=retry))

    def test_second_charge(self):
        self.reply()
        self.trace[-1][-2] = '2048'
        with self.assertRaises(AssertionError):
            self.probe.check(self.token, self.operation, self.trace)


if __name__ == '__main__':
    unittest.main()
