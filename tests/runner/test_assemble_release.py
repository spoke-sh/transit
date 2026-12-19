"""Require a complete, source-matched runtime release without external packages."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tasks'))
try:
    import assemble_release as release
finally:
    sys.path.pop(0)


class Assembly(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.runtime, self.arm, self.docs = [Path(folder.name) / name for name in ('runtime', 'arm', 'docs')]
        identity = dict(release='0.0.1', source_revision='a' * 40, definition=[1] * 32, identity={'tag': 'v0.0.1'})
        for directory, arch in ((self.runtime, 'x86_64'), (self.arm, 'aarch64'), (self.docs, None)):
            directory.mkdir()
            data = identity.copy()
            if arch:
                names = (f'transit-0.0.1-linux-{arch}.tar.gz', 'transit-0.0.1.tgz', 'install.sh')
                data.update(target=f'{arch}-linux-musl', flake_lock_sha256='x', binaries={}, images={})
                (directory / 'images').mkdir()
                (directory / 'SHA256SUMS').touch()
            else:
                names = ('transit-handbook-0.0.1.tar.gz',)
            for name in names:
                (directory / name).write_text(name)
            data['assets'] = {name: release.sha256(directory / name) for name in names}
            (directory / ('release-manifest.json' if arch else 'handbook-manifest.json')).write_text(json.dumps(data))

    def test_runtime_only(self):
        with patch.object(release, 'combine', return_value={}) as combine:
            release.assemble(self.runtime, self.arm, self.docs)
            combine.assert_called_once()
        manifest = json.loads((self.runtime / 'release-manifest.json').read_text())
        self.assertEqual(set(manifest['platforms']), {'x86_64', 'aarch64'})
        self.assertNotIn('sdks', manifest)
        self.assertNotIn('sdk_revision', manifest)
        checksums = {entry.split()[1]: entry.split()[0] for entry in (self.runtime / 'SHA256SUMS').read_text().splitlines()}
        self.assertEqual(set(checksums), set(manifest['assets']) | {'release-manifest.json'})
        for name, digest in checksums.items():
            self.assertEqual(release.sha256(self.runtime / name), digest)
        self.assertIn('transit.rb', checksums)
        self.assertIn('handbook-manifest.json', checksums)

    def test_mismatch_before_mutation(self):
        original = (self.runtime / 'release-manifest.json').read_bytes()
        for path in (self.arm / 'release-manifest.json', self.docs / 'handbook-manifest.json'):
            data = json.loads(path.read_text())
            for field in ('identity', 'source_revision', 'definition', 'release'):
                path.write_text(json.dumps(data | {field: 'foreign'}))
                with self.assertRaisesRegex(ValueError, field + ' mismatch'):
                    release.assemble(self.runtime, self.arm, self.docs)
                self.assertEqual((self.runtime / 'release-manifest.json').read_bytes(), original)
            path.write_text(json.dumps(data))

    def test_unexpected_or_corrupted_assets(self):
        for directory in (self.runtime, self.arm, self.docs):
            extra = directory / 'sdk-manifest.json'
            extra.touch()
            with self.assertRaisesRegex(ValueError, 'inventory'):
                release.assemble(self.runtime, self.arm, self.docs)
            extra.unlink()
            archive = next(directory.glob('*.tar.gz'))
            original = archive.read_bytes()
            archive.write_bytes(b'corrupt')
            with self.assertRaisesRegex(ValueError, 'checksum'):
                release.assemble(self.runtime, self.arm, self.docs)
            archive.write_bytes(original)


if __name__ == '__main__':
    unittest.main()
