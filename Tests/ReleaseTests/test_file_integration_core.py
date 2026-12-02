"""Exercise cache identity/failure behavior without any real build or user data."""
import importlib.util
import pathlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = pathlib.Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('file_core', ROOT / 'scripts/file-integration-core.py')
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)


class FileIntegrationCoreTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = pathlib.Path(self.temporary.name)
        self.repo = self.root / 'repo'
        self.source = self.repo / 'Sources/KeylaneCore/Test.swift'
        self.source.parent.mkdir(parents=True)
        self.source.write_text('struct Synthetic {}')
        self.cache = self.root / 'job cache'
        self.commit = 'a' * 40
        self.compiler = '/synthetic/swiftc'
        self.version = 'Synthetic Swift 6'
        self.sdk = '/synthetic/SDK'
        self.sdk_version = '26.0'
        self.builds = 0
        self.change_during_build = False
        self.fail = False

        def output(args, **_):
            if args[:2] == ['xcrun', '--find']: return self.compiler
            if args[:2] == ['xcrun', '--show-sdk-path']: return self.sdk
            if args[:2] == ['xcrun', '--show-sdk-version']: return self.sdk_version
            if args[0] == 'git': return self.commit
            if args[-1] == '--version': return self.version
            raise AssertionError(args)

        def compile_core(args, **_):
            self.builds += 1
            pathlib.Path(args[args.index('-emit-module-path') + 1]).write_bytes(b'synthetic module')
            pathlib.Path(args[args.index('-o') + 1]).write_bytes(b'synthetic library')
            if self.change_during_build: self.source.write_text('struct Changed {}')
            if self.fail: raise subprocess.CalledProcessError(1, args)

        self.addCleanup(patch.stopall)
        patch.object(helper.subprocess, 'check_output', side_effect=output).start()
        patch.object(helper.subprocess, 'run', side_effect=compile_core).start()

    def prepare(self, optimization='-Onone', target='arm64-apple-macos26.0'):
        return helper.prepare(self.repo, self.cache, optimization, target)

    def test_exact_repeat_reuses_but_source_commit_architecture_and_options_do_not(self):
        first = self.prepare()
        self.assertEqual(self.prepare(), first)
        self.assertEqual(self.builds, 1)
        self.source.write_text('struct Revised {}')
        self.assertNotEqual(self.prepare(), first)
        self.commit = 'b' * 40
        self.prepare()
        self.prepare('-O')
        self.prepare(target='x86_64-apple-macos26.0')
        self.version = 'Synthetic Swift 7'
        self.prepare()
        self.sdk_version = '26.1'
        self.prepare()
        self.assertEqual(self.builds, 7)

    def test_missing_corrupt_or_incomplete_outputs_are_rebuilt(self):
        directory = self.prepare()
        for name in ['KeylaneCore.swiftmodule', 'libKeylaneCore.dylib', 'complete.json']:
            (directory / name).unlink()
            self.assertEqual(self.prepare(), directory)
        (directory / 'libKeylaneCore.dylib').write_bytes(b'corrupt')
        self.prepare()
        self.assertEqual(self.builds, 5)

    def test_failed_or_mutating_build_cannot_be_reused(self):
        self.fail = True
        with self.assertRaises(subprocess.CalledProcessError): self.prepare()
        self.assertFalse(list(self.cache.glob('*/complete.json')))
        self.fail = False
        self.change_during_build = True
        with self.assertRaisesRegex(ValueError, 'changed during'): self.prepare()
        self.assertFalse(list(self.cache.glob('*/complete.json')))
        self.change_during_build = False
        self.prepare()
        self.assertEqual(self.builds, 3)

    def test_symlinked_outputs_are_never_reused(self):
        directory = self.prepare()
        outside = self.root / 'unrelated'; outside.write_bytes(b'synthetic library')
        (directory / 'libKeylaneCore.dylib').unlink()
        (directory / 'libKeylaneCore.dylib').symlink_to(outside)
        self.prepare()
        self.assertEqual(self.builds, 2)
        self.assertEqual(outside.read_bytes(), b'synthetic library')
