import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('ci-swift-inputs.py').resolve()


class InputTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        subprocess.run(['git', 'init', '-q'], cwd=self.root, check=True)
        (self.root / 'Sources').mkdir()
        self.file = self.root / 'Sources' / 'a.swift'
        self.file.write_text('hello')
        subprocess.run(['git', 'add', '.'], cwd=self.root, check=True)
        os.utime(self.file, ns=(1_600_000_000_123_456_700,) * 2)

    def run_script(self, *arguments):
        subprocess.run([sys.executable, str(SCRIPT), *arguments], cwd=self.root, check=True, stdout=subprocess.DEVNULL)

    def add(self, path):
        (self.root / path).write_text('new')
        subprocess.run(['git', 'add', '.'], cwd=self.root, check=True)

    def saved_then_touched(self):
        self.run_script('save')
        old = self.file.stat().st_mtime_ns
        os.utime(self.file, ns=(old + 5_000_000_000,) * 2)
        return old

    def test_added_swift_restores_the_others_only_when_allowed(self):
        old = self.saved_then_touched()
        self.add('Sources/b.swift')
        added = (self.root / 'Sources' / 'b.swift').stat().st_mtime_ns
        self.run_script('restore')
        self.assertNotEqual(self.file.stat().st_mtime_ns, old)
        self.run_script('restore', '--allow-added-swift')
        self.assertEqual(self.file.stat().st_mtime_ns, old)
        self.assertEqual((self.root / 'Sources' / 'b.swift').stat().st_mtime_ns, added)

    def test_added_header_restores_nothing(self):
        old = self.saved_then_touched()
        self.add('Sources/b.h')
        self.run_script('restore', '--allow-added-swift')
        self.assertNotEqual(self.file.stat().st_mtime_ns, old)

    def test_removed_or_renamed_restores_nothing(self):
        self.add('Sources/b.swift')
        old = self.saved_then_touched()
        subprocess.run(['git', 'mv', 'Sources/b.swift', 'Sources/c.swift'], cwd=self.root, check=True)
        self.run_script('restore', '--allow-added-swift')
        self.assertNotEqual(self.file.stat().st_mtime_ns, old)
        subprocess.run(['git', 'rm', '-qf', 'Sources/c.swift'], cwd=self.root, check=True)
        self.run_script('restore', '--allow-added-swift')
        self.assertNotEqual(self.file.stat().st_mtime_ns, old)

    def test_restore_and_same_size_change(self):
        self.run_script('save')
        old = self.file.stat().st_mtime_ns
        os.utime(self.file, ns=(old + 5_000_000_000,) * 2)
        self.run_script('restore')
        self.assertEqual(self.file.stat().st_mtime_ns, old)
        self.file.write_text('world')
        os.utime(self.file, ns=(old,) * 2)
        self.run_script('restore')
        self.assertNotEqual(self.file.stat().st_mtime_ns, old)

    def test_missing_manifest_and_paths_changed(self):
        self.run_script('restore')
        self.run_script('save')
        old = self.file.stat().st_mtime_ns
        os.utime(self.file, ns=(old + 5_000_000_000,) * 2)
        (self.root / 'Package.swift').write_text('new')
        subprocess.run(['git', 'add', '.'], cwd=self.root, check=True)
        self.run_script('restore')
        self.assertEqual(self.file.stat().st_mtime_ns, old + 5_000_000_000)

    def test_symlink_not_followed(self):
        self.run_script('save')
        target = self.root / 'target'
        target.write_text('hello')
        before = target.stat().st_mtime_ns
        self.file.unlink()
        self.file.symlink_to(target)
        self.run_script('restore')
        self.assertEqual(target.stat().st_mtime_ns, before)

    def test_symlink_parent_not_followed(self):
        self.run_script('save')
        outside = self.root / 'outside'
        outside.mkdir()
        target = outside / 'a.swift'
        target.write_text('hello')
        before = target.stat().st_mtime_ns
        self.file.unlink()
        (self.root / 'Sources').rmdir()
        (self.root / 'Sources').symlink_to(outside, target_is_directory=True)
        self.run_script('restore')
        self.assertEqual(target.stat().st_mtime_ns, before)

    @unittest.skipIf(os.name == 'nt', 'Windows has no executable bit')
    def test_mode_change_with_same_mtime(self):
        self.run_script('save')
        old = self.file.stat().st_mtime_ns
        self.file.chmod(0o755)
        self.run_script('restore')
        self.assertNotEqual(self.file.stat().st_mtime_ns, old)

    def test_manifest_paths_not_targets(self):
        self.run_script('save')
        manifest = self.root / '.build' / 'ci-inputs.json'
        records = json.loads(manifest.read_text())
        records['../target'] = records.pop('Sources/a.swift')
        manifest.write_text(json.dumps(records))
        self.run_script('restore')


if __name__ == '__main__':
    unittest.main()
