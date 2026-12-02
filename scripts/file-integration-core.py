"""Reuse only identical, locally built Core inputs within a file-test job.

This is not a downloaded cache or a SwiftPM/Swift Build object lookup. Standalone
callers default to their own disposable directory; CI supplies a job-owned root.
"""
import fcntl
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build_identity(repo, optimization, target):
    if optimization not in ('-Onone', '-O'):
        raise ValueError('Unsupported Core test optimization')
    compiler = subprocess.check_output(['xcrun', '--find', 'swiftc'], text=True).strip()
    sdk = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
    flags = [optimization, '-package-name', 'Keylane', '-swift-version', '5',
             '-target', target, '-sdk', sdk, '-emit-library', '-emit-module',
             '-module-name', 'KeylaneCore', '-lsqlite3']
    sources = sorted(repo.glob('Sources/KeylaneCore/*.swift'))
    if not sources:
        raise ValueError('Core sources missing')
    return {
        'checkout': str(repo),
        'commit': subprocess.check_output(['git', '-C', str(repo), 'rev-parse', 'HEAD'], text=True).strip(),
        'compiler': compiler,
        'toolchain': subprocess.check_output([compiler, '--version'], text=True).strip(),
        'sdk_version': subprocess.check_output(['xcrun', '--show-sdk-version'], text=True).strip(),
        'flags': flags,
        'inputs': {str(p.relative_to(repo)): digest(p) for p in sources},
        'builder': digest(pathlib.Path(__file__)),
    }


def valid(directory, identity):
    try:
        manifest = json.loads((directory / 'complete.json').read_text())
        outputs = manifest['outputs']
        return (manifest['identity'] == identity
                and isinstance(outputs, dict)
                and set(outputs) == {'KeylaneCore.swiftmodule', 'libKeylaneCore.dylib'}
                and all(not (directory / name).is_symlink()
                        and digest(directory / name) == checksum for name, checksum in outputs.items()))
    except (OSError, ValueError, KeyError, TypeError):
        return False


def prepare(repo, cache, optimization, target):
    repo = pathlib.Path(repo).resolve(strict=True)
    cache = pathlib.Path(cache).resolve()
    identity = build_identity(repo, optimization, target)
    key = hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()
    cache.mkdir(parents=True, exist_ok=True)
    directory = cache / key
    # Compile into the final path: the dylib install name must remain valid when
    # the next fixture links it. A completion manifest is published only on success.
    with (cache / (key + '.lock')).open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if directory.is_symlink():
            raise ValueError('Core test cache entry cannot be a symlink')
        if valid(directory, identity):
            print('Reusing exact file-test Core: ' + key, file=sys.stderr)
            return directory
        if directory.exists():
            shutil.rmtree(directory)
        directory.mkdir()
        environment = {**os.environ, 'CLANG_MODULE_CACHE_PATH': str(directory / 'modules')}
        try:
            print('Building file-test Core: ' + key, file=sys.stderr)
            subprocess.run([identity['compiler'], *identity['flags'],
                            *[str(repo / name) for name in identity['inputs']],
                            '-emit-module-path', str(directory / 'KeylaneCore.swiftmodule'),
                            '-o', str(directory / 'libKeylaneCore.dylib')],
                           cwd=repo, env=environment, check=True, stdout=sys.stderr)
            outputs = {name: digest(directory / name)
                       for name in ('KeylaneCore.swiftmodule', 'libKeylaneCore.dylib')}
            # Reject source/configuration changes while compilation was running.
            if build_identity(repo, optimization, target) != identity:
                raise ValueError('Core inputs changed during compilation')
            (directory / 'complete.json').write_text(json.dumps({'identity': identity, 'outputs': outputs}, sort_keys=True))
        except BaseException:
            shutil.rmtree(directory)
            raise
    return directory


if __name__ == '__main__':
    try:
        print(prepare(*sys.argv[1:]))
    except (OSError, ValueError, subprocess.CalledProcessError) as failure:
        raise SystemExit(f'Cannot build current file-test Core: {failure}')
