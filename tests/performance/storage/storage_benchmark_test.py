#!/usr/bin/env python3
"""Reject incomplete or misleading owner measurements before reporting success."""
import copy
import unittest
from unittest.mock import patch
from pathlib import Path
import tempfile
from performance.storage import sync_control
import performance.storage.storage_benchmark as driver
import performance.storage.storage_ingest_benchmark as ingestion
import storage.local.storage_growth as growth


def allocation_counts(acquired, released):
    return dict(alloc_attempts=1, alloc_successes=1, resize_attempts=0, resize_successes=0,
                growing_resize_attempts=0, remap_attempts=0, remap_successes=0,
                frees=1, requested_bytes=acquired, acquired_bytes=acquired,
                released_bytes=released, forbidden_attempts=0)


class CacheConditions(unittest.TestCase):
    def test_transient_conditioning_is_recorded_before_exact_success(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'input').write_bytes(b'fixture')
            with patch.object(driver, 'residency', side_effect=[(1, 1), (1, 0)]), \
                    patch.object(driver.os, 'fsync'), patch.object(driver.os, 'posix_fadvise') as advise:
                result = driver.condition(root, [dict(path='input')], 'cold')
            self.assertEqual(2, advise.call_count)
            self.assertEqual(0, result['resident_pages'])
            self.assertEqual([1, 0], [step['resident_pages'] for step in result['conditioning_attempts']])
            self.assertEqual('input', result['conditioning_attempts'][0]['first_mismatches'][0]['path'])

    def test_unachieved_cache_condition_fails_with_bounded_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'input').write_bytes(b'fixture')
            for cache, observed in [('cold', (1, 1)), ('warm', (1, 0))]:
                with patch.object(driver, 'residency', return_value=observed), \
                        patch.object(driver.os, 'fsync'), patch.object(driver.os, 'posix_fadvise'):
                    with self.assertRaises(driver.CacheConditionError) as failed:
                        driver.condition(root, [dict(path='input')], cache)
                self.assertEqual(3, len(failed.exception.observations))
                self.assertTrue(all(step['mismatched_files'] == 1 for step in failed.exception.observations))


class Reports(unittest.TestCase):
    def sample(self):
        phase = dict(elapsed_ns=100, peak_live_bytes=16, baseline_live_bytes=0,
                     allocations=1, allocated_bytes=16, backing=allocation_counts(16, 16),
                     end_live_bytes=0, counters=dict(wal_appends=0, object_puts=0,
                                                   table_replay_frames=0, inventory_wal_appends=0,
                                                   inventory_wal_bytes=0, inventory_wal_syncs=0,
                                                   inventory_wal_startup_frames=0))
        phases = [dict(copy.deepcopy(phase), name=name) for name in ('physical_open', 'recover', 'measure')]
        phases[1]['counters']['table_replay_frames'] = 1
        values = driver.oracle(range(14, 18))
        return dict(record=dict(complete=True, build_mode='safe', **values,
                                visited=4, visited_sum=values['sum'], visited_digest=values['digest'],
                                position=4, checkpoint=3, image_peak_rss_kib=1000, phases=phases))

    def validate(self, value):
        driver.validate(value, 'table', 'measure', 32, 'range', 'checkpoint')

    def test_incomplete_or_changed_results(self):
        sample = self.sample()
        self.validate(sample)
        for name, value in [('count', 3), ('visited', 5), ('complete', False), ('build_mode', 'fast'),
                            ('digest', '0' * 64), ('visited_digest', '0' * 64), ('position', 3),
                            ('checkpoint', 0), ('image_peak_rss_kib', 0)]:
            bad = copy.deepcopy(sample)
            bad['record'][name] = value
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.validate(bad)

    def test_phase_coverage_and_measurements(self):
        for mutation in ('missing', 'duplicate', 'time', 'peak', 'publication', 'replay', 'inventory'):
            bad = self.sample()
            phases = bad['record']['phases']
            if mutation == 'missing':
                phases.pop()
            elif mutation == 'duplicate':
                phases.append(phases[-1])
            elif mutation == 'time':
                phases[0]['elapsed_ns'] = 0
            elif mutation == 'peak':
                phases[0]['end_live_bytes'] = 17
            elif mutation == 'publication':
                phases[2]['counters']['wal_appends'] = 1
            elif mutation == 'inventory':
                phases[2]['counters']['inventory_wal_appends'] = 1
            else:
                phases[1]['counters']['table_replay_frames'] = 0
            with self.subTest(mutation=mutation), self.assertRaises(ValueError):
                self.validate(bad)

    def test_percentiles_require_raw_coverage(self):
        samples = [dict(self.sample(), owner='table', rows=32, cache='cold', variant='checkpoint',
                        mode='range', warmup=False, repetition=i) for i in range(31)]
        self.assertIn('p95_ns', driver.summary(samples, 31)[0]['phases']['recover'])
        self.assertNotIn('p95_ns', driver.summary(samples[:1], 1)[0]['phases']['recover'])
        with self.assertRaises(ValueError):
            driver.summary(samples[:-1], 31)
        samples[-1]['repetition'] = 0
        with self.assertRaises(ValueError):
            driver.summary(samples, 31)

    def test_failed_attempts_and_in_place_growth_remain_visible(self):
        sample = self.sample()
        phase = sample['record']['phases'][-1]
        # One successful 8-byte allocation, one failed 40-byte request, one
        # failed 8-byte resize, then a successful 8-byte remap and a final free.
        phase['backing'].update(alloc_attempts=2, resize_attempts=1, growing_resize_attempts=1,
                                remap_attempts=1, remap_successes=1, requested_bytes=64)
        self.validate(sample)
        self.assertEqual(1, phase['allocations'])
        self.assertEqual(16, phase['allocated_bytes'])

    def test_missing_or_impossible_allocation_accounting_rejects(self):
        original = self.sample()
        for name in original['record']['phases'][0]['backing']:
            for value in (None, -1, True):
                bad = copy.deepcopy(original)
                counts = bad['record']['phases'][0]['backing']
                if value is None:
                    del counts[name]
                else:
                    counts[name] = value
                with self.subTest(name=name, value=value), self.assertRaises(ValueError):
                    self.validate(bad)
        for name, value in [('alloc_successes', 2), ('resize_successes', 1), ('remap_successes', 1),
                            ('growing_resize_attempts', 1), ('requested_bytes', 15),
                            ('released_bytes', 17), ('forbidden_attempts', 1)]:
            bad = copy.deepcopy(original)
            bad['record']['phases'][0]['backing'][name] = value
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.validate(bad)
        for name, value in [('allocations', 0), ('allocated_bytes', 17), ('peak_live_bytes', 17),
                            ('baseline_live_bytes', -1), ('end_live_bytes', 1), ('backing', None)]:
            bad = copy.deepcopy(original)
            bad['record']['phases'][0][name] = value
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.validate(bad)


class IngestionReports(unittest.TestCase):
    def sample(self, owner='table', operation='ingest'):
        write = operation == 'ingest'
        count = 16 if owner == 'table' else 1
        values = driver.oracle(range(32, 32 + count) if write else range(32 + count))
        phases = []
        names = ['physical_open', 'recover'] + (['prepare', 'commit'] if owner == 'native' and write else
                                              ['ingest'] if write else ['verify'] if owner == 'table' else ['measure'])
        for name in names:
            appends = 2 if name == 'prepare' else 1 if name in ('commit', 'ingest') else 0
            phases.append(dict(name=name, elapsed_ns=100, baseline_live_bytes=10, end_live_bytes=20,
                               allocations=1, allocated_bytes=20, backing=allocation_counts(20, 10),
                               peak_live_bytes=30, counters=dict(wal_appends=appends, wal_syncs=appends, object_puts=appends,
                                   inventory_wal_appends=appends if owner == 'native' else 0,
                                   inventory_wal_bytes=appends * 512 if owner == 'native' else 0,
                                   inventory_wal_syncs=appends * 3 if owner == 'native' else 0,
                                   inventory_wal_startup_frames=0),
                               timed_appends=appends if owner == 'table' else 0,
                               wal_append_ns=(30 if appends else 0) if owner == 'table' else None))
        return dict(record=dict(complete=True, build_mode='safe', **values, visited=values['count'],
                                visited_sum=values['sum'], visited_digest=values['digest'], phases=phases,
                                position=4 if owner == 'table' else 106, checkpoint=0, image_peak_rss_kib=1000))

    def test_independent_write_and_reopen_coverage(self):
        for owner in ('table', 'native'):
            for operation in ('ingest', 'verify'):
                original = self.sample(owner, operation)
                ingestion.validate(original, owner, 32, operation)
                for field, value in [('count', 0), ('digest', '0' * 64), ('visited', 0),
                                     ('position', 0), ('complete', False), ('checkpoint', 1)]:
                    bad = copy.deepcopy(original)
                    bad['record'][field] = value
                    with self.subTest(owner=owner, operation=operation, field=field), self.assertRaises(ValueError):
                        ingestion.validate(bad, owner, 32, operation)

    def test_durable_phase_and_timer_attribution(self):
        for owner in ('table', 'native'):
            for change in ('missing', 'append', 'sync', 'timer', 'memory', 'backing'):
                bad = self.sample(owner)
                phase = bad['record']['phases'][-1]
                if change == 'missing':
                    bad['record']['phases'].pop()
                elif change == 'append':
                    phase['counters']['wal_appends'] = 0
                elif change == 'sync':
                    phase['counters']['wal_syncs'] = 0
                elif change == 'timer':
                    phase['wal_append_ns'] = 101
                elif change == 'backing':
                    del phase['backing']
                else:
                    phase['peak_live_bytes'] = 1
                with self.subTest(owner=owner, change=change), self.assertRaises(ValueError):
                    ingestion.validate(bad, owner, 32, 'ingest')
            bad = self.sample(owner, 'verify')
            bad['record']['phases'][-1]['counters']['object_puts'] = 1
            with self.assertRaises(ValueError):
                ingestion.validate(bad, owner, 32, 'verify')

    def test_native_inventory_attribution_is_required_and_reads_cannot_append(self):
        original = self.sample('native')
        ingestion.validate(original, 'native', 32, 'ingest')
        for name in ('inventory_wal_appends', 'inventory_wal_bytes', 'inventory_wal_syncs'):
            for missing in (False, True):
                bad = copy.deepcopy(original)
                counters = bad['record']['phases'][-1]['counters']
                if missing:
                    del counters[name]
                else:
                    counters[name] = 0
                with self.subTest(name=name, missing=missing), self.assertRaises(ValueError):
                    ingestion.validate(bad, 'native', 32, 'ingest')
        bad = self.sample('native', 'verify')
        bad['record']['phases'][0]['counters']['inventory_wal_appends'] = 1
        with self.assertRaises(ValueError):
            ingestion.validate(bad, 'native', 32, 'verify')

    def test_summary_requires_all_repetitions(self):
        samples = [dict(write=self.sample(), owner='table', rows=32, cache='cold', mode='bulk',
                        warmup=False, repetition=i) for i in range(31)]
        self.assertIn('p95_ns', ingestion.summarize(samples, 31)[0]['timings']['wal_append'])
        self.assertNotIn('p95_ns', ingestion.summarize(samples[:1], 1)[0]['timings']['ingest'])
        with self.assertRaises(ValueError):
            ingestion.summarize(samples[:-1], 31)
        samples[-1]['repetition'] = 0
        with self.assertRaises(ValueError):
            ingestion.summarize(samples, 31)


class GrowthReports(unittest.TestCase):
    def setUp(self):
        self.previous = driver.RECORD_BYTES
        driver.RECORD_BYTES = growth.BODY_BYTES

    def tearDown(self):
        driver.RECORD_BYTES = self.previous

    def sample(self, owner):
        sample = IngestionReports().sample(owner, 'verify')
        values = driver.oracle(range(32))
        record = sample['record']
        record.update(values, visited=32, visited_sum=values['sum'], visited_digest=values['digest'],
                      fixture_body_bytes=growth.BODY_BYTES, image_peak_virtual_kib=32768,
                      position=3 if owner == 'table' else 103)
        record['phases'][-1]['name'] = 'verify-all' if owner == 'table' else 'measure'
        return sample

    def test_memory_configuration_and_complete_readback(self):
        limit = 64 * 1024**2
        for owner in ('table', 'native'):
            original = self.sample(owner)
            growth.validate(original, owner, 32, 'verify', limit)
            for field, value in [('complete', False), ('count', 31), ('digest', '0' * 64),
                                 ('visited', 31), ('fixture_body_bytes', 1024), ('position', 0),
                                 ('image_peak_virtual_kib', 65537), ('image_peak_rss_kib', 65537),
                                 ('image_peak_virtual_kib', 0)]:
                bad = copy.deepcopy(original)
                bad['record'][field] = value
                with self.subTest(owner=owner, field=field), self.assertRaises(ValueError):
                    growth.validate(bad, owner, 32, 'verify', limit)
            for field, value in [('peak_live_bytes', limit + 1), ('elapsed_ns', 0)]:
                bad = copy.deepcopy(original)
                bad['record']['phases'][-1][field] = value
                with self.assertRaises(ValueError):
                    growth.validate(bad, owner, 32, 'verify', limit)
            bad = copy.deepcopy(original)
            del bad['record']['phases'][-1]['backing']
            with self.assertRaises(ValueError):
                growth.validate(bad, owner, 32, 'verify', limit)
            bad = copy.deepcopy(original)
            bad['record']['phases'][-1]['counters']['wal_appends'] = 1
            with self.assertRaises(ValueError):
                growth.validate(bad, owner, 32, 'verify', limit)


class SyncControlTests(unittest.TestCase):
    def test_pairs_are_observed_and_required(self):
        records = [dict(mode='fixed-data', round=i, writes_ns=[3] * sync_control.COUNT,
                        pairs_ns=[9] * (sync_control.COUNT // 2)) for i in range(sync_control.ROUNDS)]
        self.assertEqual(sync_control.summary(records, 'fixed-data')['pairs_ns']['p95'], 9)
        with self.assertRaises(ValueError):
            sync_control.summary(records[1:], 'fixed-data')
        records[0]['pairs_ns'].pop()
        with self.assertRaises(ValueError):
            sync_control.summary(records, 'fixed-data')

    def test_direct_support_cannot_change_during_a_comparison(self):
        rows = [dict(mode='fixed-direct', round=i, unavailable='EINVAL') for i in range(sync_control.ROUNDS)]
        self.assertTrue(sync_control.summary(rows, 'fixed-direct')['unavailable'])
        del rows[0]['unavailable']
        with self.assertRaises(ValueError):
            sync_control.summary(rows, 'fixed-direct')

    def test_segment_frontier_excludes_unpublished_and_detects_stale_slots(self):
        data = bytes([7]) * (sync_control.COUNT * sync_control.PAYLOAD)
        with tempfile.TemporaryDirectory() as tmp, patch.object(sync_control.os, 'fsync'):
            path = Path(tmp)
            sync_control.initialize(path, -1)
            self.assertEqual(0, sync_control.reopen(path, data))
            with sync_control.ThreadPoolExecutor(max_workers=1) as pool:
                previous = bytes(32)
                for index in range(sync_control.SLOTS + 1):
                    slot = bytearray(sync_control.SLOT)
                    start = sync_control.HEADER.size
                    slot[start:start + sync_control.PAYLOAD] = data[:sync_control.PAYLOAD]
                    with (path / str(index // sync_control.SLOTS)).open('r+b') as f:
                        previous = sync_control.publish(path, -1, pool, f.fileno(), 'segment-fsync',
                                                        slot, index, previous)
                    self.assertEqual(index + 1, sync_control.reopen(path, data))
            # A torn private suffix beyond the frontier has no authority.
            with (path / '1').open('r+b') as f:
                f.seek(sync_control.SLOT)
                f.write(b'partial')
            self.assertEqual(sync_control.SLOTS + 1, sync_control.reopen(path, data))
            with (path / '1').open('r+b') as f:
                f.write((path / '0').read_bytes()[:sync_control.SLOT])
            with self.assertRaisesRegex(ValueError, 'invalid slot'):
                sync_control.reopen(path, data)
            (path / 'frontier').write_bytes(b'partial')
            with self.assertRaisesRegex(ValueError, 'invalid frontier'):
                sync_control.reopen(path, data)

    def test_segment_sync_error_is_not_retried(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(sync_control.os, 'fsync'):
            path = Path(tmp)
            sync_control.initialize(path, -1)
            with (path / '0').open('r+b') as f, sync_control.ThreadPoolExecutor(max_workers=1) as pool, \
                    patch.object(sync_control.os, 'fdatasync', side_effect=OSError('uncertain')) as sync:
                with self.assertRaisesRegex(OSError, 'uncertain'):
                    sync_control.publish(path, -1, pool, f.fileno(), 'segment-data',
                                         bytearray(sync_control.SLOT), 0, bytes(32))
            sync.assert_called_once()
            self.assertEqual(0, sync_control.reopen(path, b''))

    def test_seals_require_complete_ordered_bodies_and_generation(self):
        disk = sync_control
        with tempfile.TemporaryDirectory() as tmp, patch.object(disk.os, 'fsync'):
            path = Path(tmp)
            seed = bytes(32)
            disk.initialize_seals(path, -1, seed)
            self.assertEqual((0, seed), disk.inspect_seals(path, seed))
            slot = bytearray(disk.SLOT)
            stamp = bytearray(disk.BLOCK)
            previous = seed
            for index in range(disk.SLOTS + 1):
                with (path / str(index // disk.SLOTS)).open('r+b', buffering=0) as file:
                    previous = disk.seal(file.fileno(), 'seal-fsync', slot, stamp, index, previous, seed)
            self.assertEqual((disk.SLOTS + 1, previous), disk.inspect_seals(path, seed))
            with self.assertRaises(ValueError):
                disk.inspect_seals(path, bytes([1]) * 32)
            start = disk.SLOTS * disk.SLOT
            for pos, change, error in [(start, disk.marker(seed, 0), 'publication gap'),
                                       (start, disk.marker(seed, 0)[:100], 'invalid seal'),
                                       (disk.HEADER.size, b'x', 'invalid seal'),
                                       (0, b'x', 'invalid slot')]:
                with self.subTest(pos=pos, error=error), (path / '0').open('r+b', buffering=0) as file:
                    saved = disk.os.pread(file.fileno(), len(change), pos)
                    disk.write(file.fileno(), change, pos, False)
                    with self.assertRaisesRegex(ValueError, error):
                        disk.inspect_seals(path, seed)
                    disk.write(file.fileno(), saved, pos, False)
            (path / '1').write_bytes(b'')
            with self.assertRaisesRegex(ValueError, 'wrong segment length'):
                disk.inspect_seals(path, seed)

    def test_seals_never_publish_before_body_sync_or_retry_an_uncertain_marker(self):
        disk = sync_control
        for n in (1, 2):
            with tempfile.TemporaryDirectory() as tmp, patch.object(disk.os, 'fsync'):
                path = Path(tmp)
                seed = bytes(32)
                disk.initialize_seals(path, -1, seed)
                errors = [None] * (n - 1) + [OSError('uncertain')]
                with (path / '0').open('r+b', buffering=0) as file, \
                        patch.object(disk.os, 'fdatasync', side_effect=errors) as sync:
                    with self.assertRaisesRegex(OSError, 'uncertain'):
                        disk.seal(file.fileno(), 'seal-data', bytearray(disk.SLOT),
                                  bytearray(disk.BLOCK), 0, seed, seed)
                self.assertEqual(n, sync.call_count)
                # Page cache visibility after failure is not a durable acknowledgement.
                self.assertEqual(n - 1, disk.inspect_seals(path, seed)[0])

    def test_segment_unavailable_path_never_wins(self):
        results = {'segment-direct': dict(unavailable=True),
                   'segment-fsync': dict(writes_ns=dict(p95=8)),
                   'segment-data': dict(writes_ns=dict(p95=5))}
        self.assertEqual('segment-data', sync_control.preferred(results))
        results['segment-data'] = dict(unavailable=True)
        self.assertEqual('segment-fsync', sync_control.preferred(results))

    def test_short_write_is_terminal(self):
        with patch.object(sync_control.os, 'pwrite', return_value=3) as write:
            with self.assertRaises(OSError):
                sync_control.write(0, b'abcd', 0, False)
            write.assert_called_once()


if __name__ == '__main__':
    unittest.main()
