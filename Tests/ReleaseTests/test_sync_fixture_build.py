import importlib.util
import pathlib
import shlex
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / 'scripts/sync-fixture-build.py'
spec = importlib.util.spec_from_file_location('sync_fixture_build', SCRIPT)
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class SyncFixtureBuildTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = pathlib.Path(self.temporary.name)
        self.build = self.root / 'fresh build'
        self.binary = self.build / 'custom-products/Debug'
        self.binary.mkdir(parents=True)
        (self.binary / 'Keylane').write_bytes(b'fixture-executable')
        for name in ['KeylaneCore', 'KeylaneProviderConfig', 'Yams']:
            (self.binary / f'{name}.swiftmodule').write_bytes(name.encode())
        self.objects = self.build / 'custom-layout/Keylane/Objects-normal/arm64'
        self.objects.mkdir(parents=True)
        (self.objects / 'Keylane.swiftmodule').write_bytes(b'app module')
        self.first = self.objects / 'shared.o'
        self.first.write_bytes(b'first target')
        self.second = self.build / 'other-target/shared.o'
        self.second.parent.mkdir()
        self.second.write_bytes(b'second target')
        self.link = self.objects / 'Keylane.LinkFileList'
        self.link.write_text(shlex.join([str(self.first), str(self.second)]))
        (self.build / 'checkouts/Yams/Sources/CYaml/include').mkdir(parents=True)
        self.destination = self.root / 'Dependencies'

    def run_prepare(self):
        return helper.prepare(self.build, self.binary, self.destination, 'arm64')

    def test_actual_layout_and_duplicate_basenames_are_preserved(self):
        self.run_prepare()
        paths = shlex.split((self.root / 'objects.rsp').read_text())
        self.assertEqual([pathlib.Path(p).read_bytes() for p in paths], [b'first target', b'second target'])
        self.assertEqual((self.destination / 'Keylane.swiftmodule').read_bytes(), b'app module')

    def test_ambiguous_link_lists_are_rejected(self):
        other = self.build / 'old/Objects-normal/arm64'
        other.mkdir(parents=True)
        (other / 'Keylane.LinkFileList').write_text(self.link.read_text())
        with self.assertRaisesRegex(ValueError, 'found 2'):
            self.run_prepare()
        self.assertFalse(self.destination.exists())

    def test_missing_current_module_does_not_fall_back_to_another_build(self):
        (self.binary / 'Yams.swiftmodule').unlink()
        with self.assertRaises(FileNotFoundError):
            self.run_prepare()
        self.assertFalse(self.destination.exists())

    def test_external_or_symlinked_stale_objects_are_rejected(self):
        old = self.root / 'old.o'
        old.write_bytes(b'old build')
        self.first.unlink()
        self.first.symlink_to(old)
        with self.assertRaisesRegex(ValueError, 'outside its fresh build'):
            self.run_prepare()
        self.assertFalse(self.destination.exists())
