#!/usr/bin/env python3
"""Non-networked packager controls; no native app is launched."""
import importlib.util
import os
from pathlib import Path
import tempfile
import subprocess
import unittest
import zipfile

spec = importlib.util.spec_from_file_location('release', Path(__file__).with_name('release.py'))
assert spec is not None and spec.loader is not None
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='quietshot-package-', dir=os.environ['TMPDIR'])
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / 'source'
        self.root.mkdir()
        (self.root / 'release-files.txt').write_text('release-files.txt\napp\n')
        (self.root / 'app').write_text('#!/bin/sh\nexit 0\n')
        (self.root / 'app').chmod(0o755)

    def test_roundtrip_preserves_bytes_modes_and_determinism(self):
        files = release.payload(self.root)
        for name in ['one.zip', 'two.zip']:
            release.archive_bytes(self.base / name, files)
        self.assertEqual((self.base / 'one.zip').read_bytes(), (self.base / 'two.zip').read_bytes())
        tree = release.verify_extract(self.base / 'one.zip', self.base / 'fresh', files)
        self.assertEqual(release.payload(tree), files)
        self.assertEqual((tree / 'app').stat().st_mode & 0o777, 0o755)

    def test_extra_archive_member_is_refused(self):
        files = release.payload(self.root)
        archive = self.base / 'bad.zip'
        release.archive_bytes(archive, files)
        with zipfile.ZipFile(archive, 'a') as out:
            out.writestr('outside.txt', 'not approved')
        with self.assertRaises(ValueError):
            release.verify_extract(archive, self.base / 'fresh', files)

    def test_duplicate_and_escape_manifest_are_refused(self):
        for body in ['app\napp\n', '../private\n', '/private\n', './app\n']:
            (self.root / 'release-files.txt').write_text(body)
            with self.assertRaises(ValueError):
                release.payload(self.root)

    def test_symlink_is_refused(self):
        (self.root / 'app').unlink()
        (self.root / 'app').symlink_to(self.root / 'release-files.txt')
        with self.assertRaises(ValueError):
            release.payload(self.root)

    def test_private_material_is_refused_without_echoing_it(self):
        for text in ['/' + 'Users/' + 'example/private', '-----BEGIN ' + 'PRIVATE KEY-----']:
            (self.root / 'app').write_text(text)
            with self.assertRaisesRegex(ValueError, 'private path or key marker in: app'):
                release.payload(self.root)

    def test_hardlink_is_refused(self):
        os.link(self.root / 'app', self.base / 'alias')
        with self.assertRaises(ValueError):
            release.payload(self.root)


    def test_public_fixture_has_no_consumer_archive_operations(self):
        fixture = Path(__file__).resolve().parents[1] / 'tests/interrupt-fixture.sh'
        out = self.base / 'must-not-exist'
        for operation, args in [
            ('freeze', [str(self.root), str(out), '/usr/bin/true', '/usr/bin/true', '/usr/bin/true']),
            ('compare-v2', [str(self.root), str(self.root / 'missing')]),
            ('verify-freeze', [str(self.root), str(out)]),
            ('pause-handoff-mutant', [str(self.root), str(out)]),
        ]:
            result = subprocess.run(['bash', str(fixture), operation, *args], capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 2, operation)
            self.assertFalse(out.exists())


if __name__ == '__main__':
    unittest.main()
