"""Moved drivers retain arguments and imports without contaminating consumers."""
import fcntl
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import tempfile
import unittest

from physical_disk import admission, driver_mode

ROOT = Path(__file__).resolve().parents[2]


class Launch(unittest.TestCase):
    def test_disk_owners(self):
        for path in ('performance/console/gate.py', 'performance/load/scenarios.py',
                     'interfaces/installation/server_logging.py',
                     'interfaces/installation/server_board_package.py',
                     'interfaces/installation/server_direct_collection.py',
                     'storage/providers/growing.py',
                     'runtime/effects/grpc_transactional.py',
                     'runtime/effects/grpc_worker.py',
                     'runtime/effects/http_transactional.py',
                     'runtime/effects/http_worker.py',
                     'runtime/station/server_activation.py',
                     'interfaces/installation/server_managed_tables.py'):
            self.assertTrue((ROOT / 'tests' / path).is_file())
            self.assertEqual(driver_mode(path, []), 'exclusive')
        self.assertIsNone(driver_mode('performance/console/gate.py', ['--from-dir=records']))
        self.assertEqual(driver_mode('performance/console/console_latency.py', ['--read-work']), 'exclusive')
        self.assertIsNone(driver_mode('performance/console/console_latency.py', ['--instrument']))
        self.assertIsNone(driver_mode('runner/test_layout.py', []))
        checks = json.loads((ROOT / 'tests/runner/checks.json').read_text())
        for check in checks['profiles']['fast']:
            command = check['command']
            if 'tests/runner/launch.py' in command:
                index = command.index('tests/runner/launch.py') + 1
                self.assertIsNone(driver_mode(command[index].removeprefix('tests/'), command[index + 1:]))
        direct = 'storage/tables/direct_table_service.py'
        for mode in ('managed', 'maintenance', 'exchange-lifecycle-gc'):
            self.assertEqual(driver_mode(direct, ['node', 'client', mode]), 'exclusive')
        for mode in ('managed-board', 'stream-maintenance', 'token-capacity', 'token-retention', 'mixed-transaction'):
            self.assertEqual(driver_mode(direct, ['node', 'client', mode]), 'shared')
        self.assertEqual(driver_mode(direct, ['node', 'client']), 'shared')
        self.assertEqual(driver_mode('interfaces/native/growing_service.py', []), 'shared')

    def test_disk_wait_precedes_execution_and_process_death_releases_it(self):
        suite = json.loads((ROOT / 'tests/runner/suite.json').read_text())
        direct = 'storage/tables/direct_table_service.py'
        for task, path, args in (
            ('query-transactional', 'query/execution/query_transactional.py', ['transit', 'host', 'proof']),
            ('exchange-storage', direct, ['node', 'client', 'exchange-storage', 'proof']),
            ('station-transaction', direct, ['node', 'client', 'station-transaction', 'transit']),
        ):
            with self.subTest(task=task):
                self.assertTrue((ROOT / 'tests' / path).is_file())
                self.assertEqual(driver_mode(path, args), 'exclusive')
                # A shared lock around Just would deadlock its exclusive child.
                self.assertNotIn('test::' + task, suite['shared_disk_tasks'])
                self.check_exclusive_driver(path, args)

    def check_exclusive_driver(self, path, args):
        child_code = """
from pathlib import Path
from physical_disk import admission, driver_mode
import sys
with admission(driver_mode(sys.argv[2], sys.argv[3:]), parent=Path(sys.argv[1])):
    print('started', flush=True)
    sys.stdin.read()
"""
        with tempfile.TemporaryDirectory() as directory, selectors.DefaultSelector() as selector:
            root = Path(directory)
            with admission('shared', parent=root):
                # Independent shared participants can progress together.
                with admission('shared', parent=root):
                    pass
                child = subprocess.Popen([sys.executable, '-B', '-c', child_code, directory, path, *args],
                                         cwd=ROOT / 'tests/runner', stdin=subprocess.PIPE,
                                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                self.addCleanup(child.__exit__, None, None, None)
                self.addCleanup(child.kill)
                selector.register(child.stderr, selectors.EVENT_READ)
                self.assertTrue(selector.select(timeout=5))
                self.assertIn(b'Waiting for exclusive', child.stderr.readline())
                # The earlier shared proof is still live. A new arrival
                # cannot acquire even the entry lock to join that reader.
                entry = os.open(next(root.iterdir()) / 'entry', os.O_RDONLY | os.O_DIRECTORY)
                try:
                    with self.assertRaises(BlockingIOError):
                        fcntl.flock(entry, fcntl.LOCK_EX | fcntl.LOCK_NB)
                finally:
                    os.close(entry)
                selector.unregister(child.stderr)
                selector.register(child.stdout, selectors.EVENT_READ)
                self.assertFalse(selector.select(timeout=0))
            self.assertTrue(selector.select(timeout=5))
            self.assertEqual(child.stdout.readline(), b'started\n')
            fd = os.open(next(root.iterdir()), os.O_RDONLY | os.O_DIRECTORY)
            try:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
                child.kill()
                child.wait(timeout=5)
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            finally:
                os.close(fd)

    def test_disk_lock_rejects_redirects_and_nonprivate_directories(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            lock = root / f'transit-proof-disk-{os.getuid()}'
            lock.symlink_to(root)
            with self.assertRaises(OSError), admission('exclusive', parent=root):
                self.fail('followed a redirected lock')
            lock.unlink()
            lock.mkdir()
            lock.chmod(0o755)
            with self.assertRaises(PermissionError), admission('shared', parent=root):
                self.fail('used a nonprivate lock')

    def test_nested_driver_from_any_directory_and_private_child_imports(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            runner = root / "tests/runner"
            runner.mkdir(parents=True)
            for name in ("launch.py", "paths.py", "physical_disk.py"):
                (runner / name).write_bytes((ROOT / "tests/runner" / name).read_bytes())
            domain = root / "tests/query/files"
            domain.mkdir(parents=True)
            (domain / "oracle.py").write_text("value = 'independent fixture'\n")
            driver = domain / "driver.py"
            driver.write_text('''import json, os, subprocess, sys
from pathlib import Path
from query.files.oracle import value
from runner.paths import ROOT
child = subprocess.run([sys.executable, '-c', 'import query.files.oracle'],
                       cwd=ROOT / 'consumer', capture_output=True)
print(json.dumps(dict(argv=sys.argv[1:], cwd=str(Path.cwd()), root=str(ROOT),
                      oracle=value, pythonpath=os.getenv('PYTHONPATH'), child=child.returncode)))
sys.exit(int(sys.argv[1]))
''')
            (root / "consumer").mkdir()
            env = {key: value for key, value in os.environ.items() if key != "PYTHONPATH"}
            for cwd in (root, domain, root / "consumer"):
                for code in (0, 23):
                    result = subprocess.run([sys.executable, '-B', runner / 'launch.py',
                                             'tests/query/files/driver.py', str(code), 'literal argument $()'],
                                            cwd=cwd, env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, code, result.stderr)
                    value = json.loads(result.stdout)
                    self.assertEqual(value['argv'], [str(code), 'literal argument $()'])
                    self.assertEqual(value['cwd'], str(cwd))
                    self.assertEqual(value['root'], str(root))
                    self.assertEqual(value['oracle'], 'independent fixture')
                    self.assertIsNone(value['pythonpath'])
                    self.assertNotEqual(value['child'], 0)
            # Moving to a deeper owner needs no path-depth changes in the driver.
            moved = domain / 'deeper/driver.py'
            moved.parent.mkdir()
            driver.rename(moved)
            result = subprocess.run([sys.executable, '-B', runner / 'launch.py', moved, '0'],
                                    cwd=root, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            for target in ('missing.py', '../outside.py', 'tests/runner/../..'):
                result = subprocess.run([sys.executable, '-B', runner / 'launch.py', target],
                                        cwd=root, env=env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('not a Python test', result.stderr)


if __name__ == '__main__':
    unittest.main()
