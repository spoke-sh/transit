"""Exercise the installed SQL oracle without a process, socket or credentials."""
from copy import deepcopy
from io import StringIO
import json
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

from performance.console import installed_sql, sql_cases
from performance.console.sql_adapters import check_pg


def cases(profile='warm', repeats=2, rounds=2):
    for index in range(rounds):
        for clients in sql_cases.groups(profile, index):
            for restart in (False, True):
                for client in clients:
                    schedule = [('restart', [sql_cases.read(10)])] if restart else sql_cases.schedule(profile, repeats)
                    for ordinal, (case, statements) in enumerate(schedule, 1):
                        yield dict(round=index, client=client, case=case, ordinal=ordinal, ns=ordinal+50,
                                   steps=[dict(ns=2, response_ns=1, cleanup_pending=False) for _ in statements])


class Inventory(unittest.TestCase):
    def test_summary_excludes_setup_and_restart(self):
        rows = list(cases())
        self.assertEqual([s['client'] for s in rows if s['case'] == 'restart'],
                         ['native', 'postgres', 'postgres', 'native'])
        summaries = sql_cases.summarize(rows, 'warm', 2, 2)
        self.assertEqual([(s['n'], s['p50_ns'], s['p95_ns']) for s in summaries], [(4, 54, 55)] * 2)

    def test_missing_duplicate_stale_and_out_of_order(self):
        rows = list(cases())
        for invalid in (rows[:-1], rows[1:], rows + rows[:1], rows[::-1],
                        [rows[1], rows[0], *rows[2:]], [rows[0], *rows[:-1]]):
            with self.assertRaises(ValueError):
                sql_cases.summarize(invalid, 'warm', 2, 2)

    def test_bad_intervals(self):
        rows = list(cases())
        for field, value in [('response_ns', -1), ('response_ns', 3), ('ns', 100),
                             ('ns', True), ('cleanup_pending', True)]:
            copy = deepcopy(rows)
            copy[0]['steps'][0][field] = value
            with self.assertRaises(ValueError):
                sql_cases.summarize(copy, 'warm', 2, 2)

    def test_mixed_requires_all_commands_and_separates_cleanup(self):
        rows = list(cases('mixed'))
        sample = next(s for s in rows if s['case'] == 'read_10')
        self.assertEqual(len(sample['steps']), 12)
        sample['steps'][-1]['cleanup_pending'] = True
        result = sql_cases.summarize(rows, 'mixed', 2, 2)
        self.assertEqual([s['n'] for s in result if s['cleanup_pending']], [1])
        sample['steps'].pop()
        with self.assertRaises(ValueError):
            sql_cases.summarize(rows, 'mixed', 2, 2)

    def test_work_inventory(self):
        from performance.console import sql_work
        rows = []
        for client in sql_cases.CLIENTS:
            rows.append((0, client, 'idle', 1))
            for case, statements in sql_cases.schedule('mixed', 4):
                for i in range(len(statements)):
                    rows.append((0, client, case, i+1))
            rows.append((0, client, 'restart', None))
        self.assertLessEqual(len(rows)//2 - 1, 159)
        sql_work.complete(rows, 4, 1)
        for invalid in (rows[::-1], rows[:-1], rows[1:], rows + rows[-1:]):
            with self.assertRaises(ValueError):
                sql_work.complete(invalid, 4, 1)

    def test_restricted_selection_on_one_catalog(self):
        from performance.console import sql_work
        tx = dict(examined=9, selected=4, acquired=4, members=15, stages=dict(selection=dict(spans=1)))
        sql_work.acquired(tx, 9, 4)
        sql_work.acquired(dict(tx, examined=18, selected=8, stages=dict(selection=dict(spans=2))), 9, 4)
        with self.assertRaises(ValueError):
            sql_work.acquired(dict(tx, members=23), 9, 4)
        for key in ('examined', 'selected', 'acquired'):
            with self.assertRaises(ValueError):
                sql_work.acquired(dict(tx, **{key: 5}), 9, 4)
        rows = []
        for index, clients in enumerate([('postgres', 'reader'), ('reader', 'postgres')]):
            for client in clients:
                for case, steps in [('idle', 1), ('point', 1), ('read_0', 2), ('read_1', 3)]:
                    rows.extend((index, client, case, i+1) for i in range(steps))
            rows.extend((index, client, 'restart', None) for client in clients)
        sql_work.complete(rows, 1, 2, 4)
        with self.assertRaises(ValueError):
            sql_work.complete(rows[:-1], 1, 2, 4)

    def test_rollback_oracle(self):
        plan = dict(sql_cases.schedule('mixed', 1))
        self.assertEqual(plan['rollback'][2]['row'], [1, 11])
        self.assertTrue(plan['rollback'][1]['provisional'])
        self.assertEqual(plan['restored'][0]['row'], [1, 10])
        self.assertIsNone(plan['absent'][0]['row'])
        self.assertEqual(plan['after_insert'], plan['restored'])

    def test_incomplete_installation_never_summarized(self):
        args = SimpleNamespace(observe_tables=None, grant_tables=None, profile='mixed', repeats=1, rounds=1,
                               server='server', client='client', parent='.')
        output = StringIO()
        with patch.dict('sys.modules', psycopg=SimpleNamespace(pq=SimpleNamespace(version=lambda: 1))), \
             patch.object(installed_sql, 'digest', return_value='digest'), \
             patch.object(installed_sql.subprocess, 'check_output', return_value='revision'), \
             patch.object(installed_sql, 'installation', side_effect=TimeoutError):
            with self.assertRaises(TimeoutError):
                installed_sql.run(args, output)
        self.assertEqual([json.loads(line)['event'] for line in output.getvalue().splitlines()],
                         ['manifest', 'failed'])


class WireOracle(unittest.TestCase):
    pq = SimpleNamespace(ExecStatus=SimpleNamespace(TUPLES_OK=1, COMMAND_OK=2))

    def test_row_schema_and_value(self):
        result = Mock(status=1, nfields=2, ntuples=1)
        result.fname.side_effect = [b'id', b'value'].__getitem__
        result.ftype.return_value = 20
        result.get_value.side_effect = lambda row, col: (b'1', b'10')[col]
        check_pg(self.pq, result, sql_cases.read(10), 1)
        for expected in (11, None):
            with self.assertRaises(ValueError):
                check_pg(self.pq, result, sql_cases.read(expected), 1)
        result.ftype.return_value = 25
        with self.assertRaises(ValueError):
            check_pg(self.pq, result, sql_cases.read(10), 1)

    def test_wrong_command_or_count(self):
        statement = sql_cases.command('DELETE FROM items WHERE id = 1')
        for tag, count in [(b'UPDATE 1', 1), (b'DELETE 0', 0)]:
            with self.assertRaises(ValueError):
                check_pg(self.pq, Mock(status=2, command_status=tag, command_tuples=count), statement, 1)


if __name__ == '__main__':
    unittest.main()
