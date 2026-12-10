#!/usr/bin/env python3
"""Exercise the signed M2 driver with fixed first-party inputs and no install."""
import argparse
import csv
import fcntl
import hashlib
import io
import importlib.util
import json
from pathlib import Path
import plistlib
import re
import sqlite3
import shutil
import subprocess
import tarfile
import time

from extension_builder import archive_bytes

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('broker', ROOT/'scripts/verify-macos-broker-m0.py')
broker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(broker)


def verify_batch_01(host, task, compiler_archive, api_archive):
    fixture = ROOT / 'Tests/ExtensionPrototype/MacOSRuntimeM2'
    with (ROOT / 'docs/MACOS-RAYCAST-API-BATCHES.csv').open(newline='') as source:
        rows = [(row['package'], row['interface']) for row in csv.DictReader(source) if row['batch'] == '01']
    if len(rows) != 579 or len(set(rows)) != len(rows):
        raise ValueError('Batch 01 must account for 579 distinct entries')
    sdk_bytes = api_archive.read_bytes()
    if hashlib.sha256(sdk_bytes).hexdigest() != 'bf3dba2b5aaada428f22026623c3c787aae036bcc18c5e50baf09f13a39b514f':
        raise ValueError('Expected official @raycast/api 2.11.1 archive')
    with tarfile.open(fileobj=io.BytesIO(sdk_bytes)) as archive:
        text = archive.extractfile('package/types/index.d.ts').read().decode()
    icon_block = re.search(r'(?m)^export declare enum Icon \{([\s\S]*?)^\}', text).group(1)
    icons = dict(re.findall(r'^\s+(\w+) = "([^"]+)"', icon_block, flags=re.M))
    if {'Icon.' + name for name in icons} != {name for _, name in rows if name.startswith('Icon.')}:
        raise ValueError('Icon declarations and coverage rows differ')
    expected = json.loads(subprocess.check_output(['node', str(fixture/'Batch01Expected.cjs')], timeout=10))
    expected.update(rows=rows, sdkIcons=icons)
    (task/'batch-01-expected.json').write_text(json.dumps(expected, ensure_ascii=False))
    bundle_reviewed_fixture(host, task, compiler_archive, 'Batch01')
    return len(rows)


def bundle_reviewed_fixture(host, task, compiler_archive, command):
    fixture = ROOT / 'Tests/ExtensionPrototype/MacOSRuntimeM2'
    shutil.copyfile(fixture/(command + '.mjs'), task/(command + '.mjs'))
    if not (task/'node_modules').exists():
        subprocess.run([str(host), 'reviewed-adapter', str(task)], check=True, timeout=10)
    compiler = task/'fixture-esbuild'
    if not compiler.exists():
        with tarfile.open(fileobj=io.BytesIO(archive_bytes(compiler_archive))) as archive:
            compiler.write_bytes(archive.extractfile('package/bin/esbuild').read())
        compiler.chmod(0o700)
    aliases = []
    if command == 'Batch02Assets':
        for name in ['fs', 'node:fs']:
            aliases += [f'--alias:{name}=./node_modules/@keylane/reviewed-assets/index.js',
                        f'--alias:{name}/promises=./node_modules/@keylane/reviewed-assets/promises.js']
    subprocess.run([str(compiler), command + '.mjs', '--bundle', '--platform=neutral', '--format=iife',
                    '--global-name=__keylaneCommandExports', '--outfile=' + command + '.js', *aliases],
                   cwd=task, capture_output=True, check=True, timeout=10)


def stage_react_fixture_packages(task, archive_directory):
    # Fixture dependencies only. Production dependency admission is unchanged.
    hashes = {
        'react': '2178ec02d41c09f60b5a7dc21844787afd0a41f268faa6ea9ac7a06ccf64eca6',
        'react-reconciler': '9f41ac53213ff6cfab8be60cea2513572893a15b0e976c63f42571a97b494323',
        'scheduler': '8aac2da6decb09c1dacf8c106f62d2fb4454fbb1fdf2f6fe6d4ef1a57b7c6914',
    }
    for name, digest in hashes.items():
        path = archive_directory/(name + '.tgz')
        with path.open('rb') as source:
            raw = source.read(2 * 1024 * 1024 + 1)
        if len(raw) > 2 * 1024 * 1024 or hashlib.sha256(raw).hexdigest() != digest:
            raise ValueError('Unexpected pinned React fixture archive: ' + name)
        with tarfile.open(fileobj=io.BytesIO(raw)) as archive:
            for member in archive.getmembers():
                parts = Path(member.name).parts
                if not member.isfile() or not parts or parts[0] != 'package' or '..' in parts:
                    raise ValueError('Unexpected React fixture archive entry')
                output = task/'node_modules'/name/Path(*parts[1:])
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(archive.extractfile(member).read())


def bundle_react_fixture(task, archive_directory):
    stage_react_fixture_packages(task, archive_directory)
    source = ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2/Batch03React.cjs'
    shutil.copyfile(source, task/source.name)
    subprocess.run([str(task/'fixture-esbuild'), source.name, '--bundle', '--platform=neutral',
                    '--format=iife', '--global-name=__keylaneCommandExports',
                    '--define:process.env.NODE_ENV="production"', '--legal-comments=inline',
                    '--outfile=Batch03React.js'], cwd=task, check=True, capture_output=True, timeout=15)


def bundle_native_view_fixtures(host, task, batch04, batch05, chmod_source, batch06, batch07, countdown, batch08, batch09, batch10_ask=False, batch11_exec=False):
    # The previous fixture has no Raycast adapter yet. Use a separate project
    # for the exact production adapter so the two @raycast/api modules cannot mix.
    view = task/'view-adapter'
    view.mkdir()
    (view/'node_modules').mkdir()
    for name in ['react', 'react-reconciler', 'scheduler']:
        shutil.copytree(task/'node_modules'/name, view/'node_modules'/name)
    subprocess.run([str(host), 'reviewed-view-adapter', str(view)], check=True, timeout=10)
    fixtures = ['Batch10AIAsk', 'Batch10UseAI'] if batch10_ask else ['Batch03NativeView', 'Batch03LegacyRender', 'Batch03ViewEffects']
    if batch11_exec:
        fixtures.append("Batch11UseExec")
        shutil.copyfile(ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2/Batch11UseExecPrototype.mjs', view/'Batch11UseExecPrototype.mjs')
        # Expose the shared hook only in the first-party fixture bundle.
        with (view/'node_modules/@raycast/utils/index.js').open('a') as fixture_utils:
            fixture_utils.write('\nexport { useManualViewRequest as __fixtureManualViewRequest };\n')
    if batch04:
        fixtures.extend(['Batch04DataHooks', 'Batch04DataAccess', 'Batch04HTTPMethods', 'Batch04HTTPAuth', 'Batch04Stream', 'Batch04SelectedSQLite'])
    if batch07:
        fixtures.append("Batch07Menu")
    if countdown:
        folder, dependency = countdown
        for name, digest in (
            ("index.tsx", "70c9f96a94937f89796d1c416675ba5a7838ec782418bd1fa58ac822d68a9d93"),
            ("utils/time.ts", "6e578a075ee61e472c6196b20e67b1140874a085eafdb46e4c28fdd82aeb791c"),
        ):
            with (folder/name).open("rb") as stream:
                blob = stream.read(64 * 1024 + 1)
            if hashlib.sha256(blob).hexdigest() != digest:
                raise ValueError("Unexpected pinned countdown source")
            target = view/("Batch07Countdown.tsx" if name == "index.tsx" else name)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(blob)
        with dependency.open("rb") as stream:
            payload = stream.read(1024 * 1024)
        if hashlib.sha512(payload).hexdigest() != (
            "7430a7c87d969e72aeb2abd967afa30353b9d486edf193113640d97720322b861f6"
            "c3c1afdc126bb3b731b9a64ea1aa5a7d69204f61c8ce964b6ab9a846c0678"
        ):
            raise ValueError("Unexpected pinned date-fns archive")
        total = 0
        with tarfile.open(fileobj=io.BytesIO(payload)) as tar:
            for member in tar:
                parts = Path(member.name).parts
                total += member.size
                if not member.isfile() or len(parts) < 2 or parts[0] != "package" or ".." in parts or total > 20 * 1024 * 1024:
                    raise ValueError("Out-of-scope package entry")
                target = view/"node_modules"/"date-fns"/Path(*parts[1:])
                target.parent.mkdir(parents=True, exist_ok=True)
                with target.open("xb") as output:
                    output.write(tar.extractfile(member).read())
        fixtures.append("Batch07Countdown")
    if batch09:
        fixtures.append("Batch09Windows")
    if batch08:
        fixtures.append("Batch08Desktop")
    if batch06:
        fixtures.extend(["Batch06GridForm", "Batch06FormState"])
    if batch05:
        fixtures.extend(['Batch05List', 'Batch05DropdownStorage'])
    if chmod_source:
        for name, digest in (
            ('chmod.tsx', '0c996ac57110b5898b3abd52ad8ee9690afc4561372aea9c0e576a10e8db4ba2'),
            ('permissions.ts', 'b3ed6d29108df134b8dcf485f63ffee71db9688f4da149a00eeefe2d9ac931f6'),
        ):
            with (chmod_source/name).open('rb') as stream:
                source = stream.read(64 * 1024 + 1)
            if len(source) > 64 * 1024 or hashlib.sha256(source).hexdigest() != digest:
                raise ValueError('Unexpected pinned CHMOD Lookup source: ' + name)
            (view/name).write_bytes(source)
    if chmod_source:
        fixtures.append('Batch05Chmod')
    for name in fixtures:
        if name == 'Batch05Chmod':
            shutil.copyfile(view/'chmod.tsx', view/f'{name}.tsx')
        elif name != 'Batch07Countdown':
            shutil.copyfile(ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2'/f'{name}.tsx', view/f'{name}.tsx')
        subprocess.run([str(task/'fixture-esbuild'), f'{name}Entry.mjs', '--bundle', '--platform=neutral',
                        '--format=iife', '--global-name=__keylaneCommandExports', '--jsx=automatic', '--main-fields=module,main',
                        '--define:process.env.NODE_ENV="production"', '--legal-comments=inline',
                        *(['--alias:node:fs/promises=./node_modules/@keylane/reviewed-assets/promises.js'] if name == 'Batch08Desktop' else []),
                        f'--outfile={task}/{name}.js'], cwd=view, check=True, timeout=15)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--products', type=Path, required=True)
    parser.add_argument('--package-name', default=re.sub(r'\W', '_', ROOT.name.lower()))
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--batch-01', nargs=2, type=Path, metavar=('COMPILER_ARCHIVE', 'API_ARCHIVE'))
    parser.add_argument('--batch-02', type=Path, metavar='COMPILER_ARCHIVE')
    parser.add_argument('--batch-03', type=Path, metavar='COMPILER_ARCHIVE')
    parser.add_argument('--batch-03-react-archives', type=Path)
    parser.add_argument('--batch-04', action='store_true', help='Also exercise reviewed view data hooks')
    parser.add_argument('--batch-05', action='store_true', help='Exercise reviewed native list and detail frames')
    parser.add_argument('--batch-05-chmod-source', type=Path, help='Pinned public files from CHMOD Lookup')
    parser.add_argument("--batch-08", action="store_true")
    parser.add_argument("--batch-09", action="store_true")
    parser.add_argument("--batch-10-tools", action="store_true", help="Run the first-party signed AI Tool and approval fixture only")
    parser.add_argument("--batch-10-ask", nargs=2, type=Path, metavar=("COMPILER_ARCHIVE", "REACT_ARCHIVE_DIRECTORY"))
    parser.add_argument("--batch-11-exec", action="store_true", help="Add the offline useExec prototype to the signed batch-10-ask run")
    parser.add_argument("--batch-06", action="store_true")
    parser.add_argument("--batch-07", action="store_true")
    parser.add_argument("--launcher-restart", action="store_true", help="Run only first-party cross-process menu and form recovery")
    parser.add_argument("--batch-07-countdown", nargs=2, type=Path, metavar=("SOURCES", "DATE_FNS_ARCHIVE"))
    args = parser.parse_args()
    if args.launcher_restart and (not (args.batch_03 and args.batch_03_react_archives) or any(
        vars(args)[name] for name in ('batch_01', 'batch_02', 'batch_04', 'batch_05', 'batch_05_chmod_source',
                                     'batch_06', 'batch_07', 'batch_07_countdown', 'batch_08', 'batch_09',
                                     'batch_10_tools', 'batch_10_ask', 'batch_11_exec')
    )):
        parser.error("--launcher-restart requires only --batch-03 and --batch-03-react-archives")
    if args.batch_11_exec and not args.batch_10_ask:
        parser.error("--batch-11-exec requires --batch-10-ask")
    if args.batch_10_ask and (args.batch_10_tools or any(vars(args)[name] for name in (
        'batch_01', 'batch_02', 'batch_03', 'batch_03_react_archives', 'batch_04', 'batch_05',
        'batch_05_chmod_source', 'batch_06', 'batch_07', 'batch_07_countdown', 'batch_08', 'batch_09'
    ))):
        parser.error("--batch-10-ask runs by itself")
    if args.batch_10_tools and any(vars(args)[name] for name in (
        'batch_01', 'batch_02', 'batch_03', 'batch_03_react_archives', 'batch_04', 'batch_05',
        'batch_05_chmod_source', 'batch_06', 'batch_07', 'batch_07_countdown', 'batch_08', 'batch_09'
    )):
        parser.error("--batch-10-tools runs without any older extension inputs")
    if args.batch_07 and not (args.batch_03 and args.batch_03_react_archives):
        parser.error("--batch-07 requires --batch-03-react-archives")
    if args.batch_07_countdown and not args.batch_07:
        parser.error("--batch-07-countdown requires --batch-07")
    if args.batch_09 and not (args.batch_03 and args.batch_03_react_archives):
        parser.error("--batch-09 requires --batch-03 and --batch-03-react-archives")
    if args.batch_08 and not args.batch_03_react_archives:
        parser.error("--batch-08 requires --batch-03-react-archives")
    if args.batch_06 and not args.batch_03_react_archives:
        parser.error("--batch-06 requires --batch-03-react-archives")
    if args.batch_05 and not args.batch_03_react_archives:
        parser.error('--batch-05 requires --batch-03-react-archives')
    if args.batch_05_chmod_source and not args.batch_05:
        parser.error('--batch-05-chmod-source requires --batch-05')
    if args.batch_04 and not args.batch_03_react_archives:
        parser.error('--batch-04 requires --batch-03-react-archives')
    if args.batch_03_react_archives and not args.batch_03:
        parser.error('--batch-03-react-archives requires --batch-03')
    identity = broker.m0.resolve_identity()
    cases = {}
    with broker.slots.owned_directory() as task:
        app = task/'Host.app'
        host = app/'Contents/MacOS/host'
        runtime = app/'Contents/Helpers/KeylaneExtensionRun.app'
        helper = runtime/'Contents/MacOS/keylane-extension-run'
        host.parent.mkdir(parents=True)
        helper.parent.mkdir(parents=True)
        host_id = 'org.keylane.tests.runtime-m2.host'
        for bundle, identifier, executable in [(runtime, 'org.keylane.tests.runtime-m2.helper', helper.name),
                                                (app, host_id, host.name)]:
            (bundle/'Contents/Info.plist').write_bytes(plistlib.dumps({
                'CFBundleIdentifier': identifier, 'CFBundleExecutable': executable, 'CFBundlePackageType': 'APPL',
                'CFBundleShortVersionString': '9.8.7'}))
        shutil.copy2(args.products/helper.name, helper)
        rights = {'com.apple.security.app-sandbox': True}
        sandbox = task/'sandbox.plist'
        sandbox.write_bytes(plistlib.dumps(rights))
        empty = task/'empty.plist'
        empty.write_bytes(plistlib.dumps({}))
        provisional = task/'identity-check'
        shutil.copy2(helper, provisional)
        sign = ['codesign', '--force', '--sign', identity, '--options', 'runtime', '--timestamp=none']
        subprocess.run([*sign, str(provisional)], check=True, capture_output=True)
        detail = subprocess.check_output(['codesign', '-dv', '--verbose=4', str(provisional)], stderr=subprocess.STDOUT, text=True)
        team = next(line.split('=', 1)[1] for line in detail.splitlines() if line.startswith('TeamIdentifier='))
        constraint = task/'parent.plist'
        constraint.write_bytes(plistlib.dumps({'signing-identifier': host_id, 'team-identifier': team}))
        subprocess.run([*sign, '--entitlements', str(sandbox), '--launch-constraint-parent', str(constraint), str(runtime)],
                       check=True, capture_output=True)
        digest = hashlib.sha256(helper.read_bytes()).hexdigest()
        constants = task/'Digest.swift'
        requirement = f'anchor apple generic and identifier "org.keylane.tests.runtime-m2.helper" and certificate leaf = H"{identity}"'
        constants.write_text('enum FixtureSigning { static let digest = ' + json.dumps(digest)
                             + '; static let requirement = ' + json.dumps(requirement) + ' }\n')
        extra_sources = ['-D', 'BATCH_10_FIXTURE', str(ROOT/'Sources/Keylane/AIToolRuntime.swift'),
                         str(ROOT/'Sources/Keylane/AIReviewedExtensionTool.swift'),
                         str(ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2/Batch10ToolFixture.swift')] if args.batch_10_tools else []
        if args.batch_10_ask:
            extra_sources += ['-D', 'BATCH_10_ASK_FIXTURE', str(ROOT/'Sources/Keylane/AIToolRuntime.swift'),
                              str(ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2/Batch10AIAskFixture.swift'),
                              str(ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2/Batch10UseAIFixture.swift'),
                              str(ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2/Batch11UseExecFixture.swift')]
        compile_result = subprocess.run(['swiftc', '-parse-as-library', '-target', 'arm64-apple-macos26.0',
                        '-package-name', args.package_name, '-I', str(args.products),
                        str(args.products/'KeylaneCore.o'), str(constants),
                        str(ROOT/'Tests/ExtensionPrototype/MacOSRuntimeM2/DriverHost.swift'), *extra_sources,
                        '-o', str(host)], capture_output=True, text=True)
        if compile_result.returncode:
            raise RuntimeError(compile_result.stderr)
        subprocess.run([*sign, '--entitlements', str(empty), str(app)], check=True, capture_output=True)
        broker.m0.verify_signature(runtime, identity, rights)
        broker.m0.verify_signature(app, identity, {})
        if args.launcher_restart:
            bundle_reviewed_fixture(host, task, args.batch_03, 'Batch03HUD')
            bundle_react_fixture(task, args.batch_03_react_archives)
            bundle_native_view_fixtures(host, task, False, False, None, True, True, None, False, False)
            try:
                verified = []
                for phase in ("seed", "open"):
                    result = subprocess.run([str(host), "launcher-restart-" + phase, str(task)], timeout=25,
                                            capture_output=True, text=True)
                    if result.returncode:
                        print(f"launcher-restart-{phase}: {result.stderr}")
                    cases[phase] = result.returncode == 0 and not broker.helper_pids(helper)
                    if not cases[phase]:
                        break
                    if phase == "open":
                        verified = [line.removeprefix("restart-verified:") for line in result.stdout.splitlines()
                                    if line.startswith("restart-verified:")]
                scenarios = ("neverActivated", "activated", "disabled", "formSaved", "formIndependent")
                for scenario in scenarios:
                    cases[scenario] = verified.count(scenario) == 1
            finally:
                subprocess.run([str(host), "launcher-restart-cleanup", str(task)], check=True, timeout=8)
            broker.m0.verify_signature(runtime, identity, rights)
            broker.m0.verify_signature(app, identity, {})
            with args.report.open('x') as output:
                json.dump({'fixtureOnly': True, 'scope': 'Menu and form recovery across two signed host processes',
                           'cases': cases, 'gate': 'incomplete' if all(cases.values()) else 'blocked'}, output, indent=2)
            return 0 if all(cases.values()) else 2
        if args.batch_10_ask:
            compiler, archives = args.batch_10_ask
            bundle_reviewed_fixture(host, task, compiler, 'Batch03HUD')
            bundle_react_fixture(task, archives)
            bundle_native_view_fixtures(host, task, False, False, None, False, False, None, False, False, batch10_ask=True, batch11_exec=args.batch_11_exec)
            for name in ('allow', 'no-bridge', 'no-grant', 'deny', 'change-endpoint', 'change-model', 'revoke', 'cancel', 'timeout',
                         'mapped', 'unmapped', 'unknown', 'missing-symbol', 'override-target', 'mapped-route-change', 'mapped-revoke'):
                result = subprocess.run([str(host), 'batch-10-ask-' + name, str(task)], timeout=12, capture_output=True, text=True)
                if result.returncode:
                    print(f'{name}: {result.stderr}')
                cases[name] = result.returncode == 0
            for name in ('allow', 'deny', 'no-bridge', 'change-before-approval', 'change', 'push', 'unmount', 'disable', 'revoke', 'close'):
                result = subprocess.run([str(host), 'batch-10-use-ai-' + name, str(task)], timeout=12, capture_output=True, text=True)
                if result.returncode:
                    print(f'useAI {name}: {result.stderr}')
                cases['use-ai-' + name] = result.returncode == 0
            if args.batch_11_exec:
                result = subprocess.run([str(host), 'batch-11-use-exec', str(task)], timeout=12, capture_output=True, text=True)
                if result.returncode:
                    print(f'useExec prototype: {result.stderr}')
                cases['use-exec-prototype'] = result.returncode == 0
            broker.m0.verify_signature(runtime, identity, rights)
            broker.m0.verify_signature(app, identity, {})
            with args.report.open('x') as output:
                scope = 'Signed view AI.ask, explicit model routing and useAI with local synthetic provider'
                if args.batch_11_exec:
                    scope += ' plus in-memory useExec prototype'
                json.dump({'fixtureOnly': True, 'scope': scope, 'cases': cases,
                           'gate': 'incomplete' if all(cases.values()) else 'blocked'}, output, indent=2)
            print(json.dumps(cases))
            return 0 if all(cases.values()) else 2
        if args.batch_10_tools:
            for scenario in ['allowed', 'denied', 'no-recipient', 'stale', 'wrong-digest',
                             'revoke', 'cancel', 'timeout', 'revoke-publication', 'async-allowed', 'async-rejected',
                             'async-pending', 'async-non-string', 'async-too-large', 'thenable', 'async-timeout']:
                mode = 'batch-10-' + scenario
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0
            broker.m0.verify_signature(runtime, identity, rights)
            broker.m0.verify_signature(app, identity, {})
            report = {'fixtureOnly': True, 'scope': 'Batch 10 signed pure-JS tools and native approval broker', 'cases': cases,
                      'gate': 'incomplete' if all(cases.values()) else 'blocked'}
            with args.report.open('x') as output:
                json.dump(report, output, indent=2)
            print(json.dumps(report))
            return 0 if all(cases.values()) else 2
        rows_verified = None
        if args.batch_01:
            rows_verified = verify_batch_01(host, task, *args.batch_01)
            for mode in ['batch-01-values', 'batch-01-no-grants']:
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        if args.batch_02:
            bundle_reviewed_fixture(host, task, args.batch_02, 'Batch02')
            bundle_reviewed_fixture(host, task, args.batch_02, 'Batch02Assets')
            for mode in ['batch-02-write', 'batch-02-failed', 'batch-02-reopen', 'batch-02-denied', 'batch-02-ordinary-only',
                         'batch-02-files-write', 'batch-02-files-reopen', 'batch-02-files-denied']:
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        if args.batch_03:
            bundle_reviewed_fixture(host, task, args.batch_03, 'Batch03HUD')
            for mode in ['view-session-updates', 'view-session-stale-action', 'view-session-revoked',
                         'view-session-feedback-confirm-toast', 'view-session-feedback-dismiss',
                         'view-session-feedback-blocked', 'view-session-feedback-blocked-toast',
                         'batch-03-hud-allowed', 'batch-03-hud-denied']:
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        if args.batch_04:
            with sqlite3.connect(task/'batch-04-fixture.sqlite') as fixture:
                fixture.execute('CREATE TABLE records (id INTEGER, title TEXT, bytes BLOB)')
                fixture.execute('INSERT INTO records VALUES (?, ?, ?)', (1, '测试', bytes([0, 128, 255])))
            fixture.close()
            shutil.copyfile(task/'batch-04-fixture.sqlite', task/'batch-04-selected.sqlite')
            with sqlite3.connect(task/'batch-04-selected.sqlite') as fixture:
                fixture.execute("CREATE TABLE padding (bytes BLOB)")
                fixture.execute("INSERT INTO padding VALUES (zeroblob(131072))")
            fixture.close()
            if not 128 * 1024 < (task/'batch-04-selected.sqlite').stat().st_size <= 512 * 1024:
                raise ValueError('Selected SQLite fixture did not exceed the ordinary reply frame')
        if args.batch_03_react_archives:
            bundle_react_fixture(task, args.batch_03_react_archives)
            bundle_native_view_fixtures(host, task, args.batch_04, args.batch_05, args.batch_05_chmod_source, args.batch_06, args.batch_07, args.batch_07_countdown, args.batch_08, args.batch_09)
            modes = ['view-session-react', 'view-session-react-group-denied',
                         'view-production-confirm', 'view-production-decline', 'view-production-remembered', 'view-production-legacy',
                         'view-production-revoked', 'view-production-no-grant', 'view-production-no-presentation',
                         'view-production-effects', 'view-production-effects-denied']
            if args.batch_04:
                modes.extend(['view-production-b04-storage', 'view-production-b04-denied', 'view-production-b04-hidden',
                              'view-production-b04-data-allowed', 'view-production-b04-data-denied',
                              'view-production-b04-data-close', 'view-production-b04-write-allowed', 'view-production-b04-write-denied',
                              'view-production-b04-auth-allowed', 'view-production-b04-auth-denied',
                              'view-production-b04-stream-allowed', 'view-production-b04-stream-denied',
                              'view-production-b04-selected-sqlite-allowed', 'view-production-b04-selected-sqlite-denied',
                              'view-production-b04-selected-sqlite-revoked'])
            if args.batch_05:
                modes.extend(['view-production-b05-list', 'view-production-b05-stale', 'view-production-b05-denied',
                              'view-production-b05-persist', 'view-production-b05-persist-denied'])
            if args.batch_05_chmod_source:
                modes.append('view-production-b05-chmod')
            if args.batch_09:
                modes.extend(["view-production-b09-allowed", "view-production-b09-active-only", "view-production-b09-denied", "view-production-b09-write",
                              "view-production-b09-browser-allowed", "view-production-b09-browser-revoked"])
            if args.batch_08:
                modes.extend(["view-production-b08-submit", "view-production-b08-read", "view-production-b08-no-grant",
                              "view-production-b08-forged", "view-production-b08-foreign", "view-production-b08-read-file",
                              "view-production-b08-history", "view-production-b08-history-file", "view-production-b08-history-cancel", "view-production-b08-history-no-cap",
                              "view-production-b08-trash", "view-production-b08-trash-cancel", "view-production-b08-trash-partial",
                              "view-production-b08-open", "view-production-b08-open-with", "view-production-b08-paste", "view-production-b08-paste-failed"])
            if args.batch_06:
                modes.extend(["view-production-b06-grid-form", "view-production-b06-file-denied",
                              "view-production-b06-form-state", "view-production-b06-form-state-denied"])
            if args.batch_07:
                modes.extend(["view-production-b07-menu", "view-production-b07-alternate", "view-production-b07-right-click", "view-production-b07-background", "view-production-b07-invalid"])
            if args.batch_07_countdown:
                modes.append("view-production-b07-countdown")
            for mode in modes:
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        if args.batch_04:
            for source in ['Batch04Cache', 'Batch04SQLite']:
                bundle_reviewed_fixture(host, task, args.batch_03, source)
            for mode in ['batch-04-cache-write', 'batch-04-cache-reopen', 'batch-04-cache-denied',
                         'batch-04-sqlite-allowed', 'batch-04-sqlite-denied']:
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        if args.batch_07:
            bundle_reviewed_fixture(host, task, args.batch_03, "Batch07Lifecycle")
            for mode in ["batch-07-no-view-forward", "batch-07-no-view-background", "batch-07-no-view-denied"]:
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        if args.batch_08:
            bundle_reviewed_fixture(host, task, args.batch_03, "Batch08NoView")
            for suffix in ["allowed", "failed-paste", "background", "denied", "file-ui-accepted", "file-ui-cancelled", "file-ui-revoked"]:
                mode = "batch-08-no-view-" + suffix
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        if args.batch_09:
            bundle_reviewed_fixture(host, task, args.batch_03, "Batch09NoView")
            for suffix in ["allowed", "denied", "background", "no-window", "write-allowed", "write-denied", "write-stale",
                           "browser-allowed", "browser-all-grants", "browser-revoked", "browser-denied", "browser-no-connection"]:
                mode = "batch-09-no-view-" + suffix
                result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True, text=True)
                if result.returncode:
                    print(f'{mode}: {result.stderr}')
                cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
        for mode in ['normal', 'exception', 'digest', 'helper-digest', 'replay', 'timeout',
                     'capabilities', 'capability-denied', 'capability-error', 'capability-revoked', 'registry-capabilities',
                     'default-async', 'default-rejection', 'default-pending',
                     'live-toast', 'live-toast-revoked', 'live-toast-failure']:
            started_at = time.monotonic()
            result = subprocess.run([str(host), mode, str(task)], timeout=10, capture_output=True)
            cases[mode] = result.returncode == 0 and not broker.helper_pids(helper)
            if mode == 'timeout':
                cases[mode] = cases[mode] and 4.5 <= time.monotonic() - started_at < 8
        result = subprocess.run([str(helper)], input=b'1', timeout=8, capture_output=True)
        cases['wrongParent'] = result.returncode < 0 and not result.stdout
        for mode in ['cancel', 'parent-loss', 'registry-disable']:
            with subprocess.Popen([str(host), mode, str(task)]) as parent:
                try:
                    end = time.monotonic() + 3
                    while parent.poll() is None and time.monotonic() < end and not broker.helper_pids(helper):
                        time.sleep(0.01)
                    started = bool(broker.helper_pids(helper))
                    stopping_at = time.monotonic()
                    if mode == 'cancel':
                        (task/'cancel').touch()
                    elif mode == 'registry-disable':
                        (task/'disable').touch()
                    else:
                        parent.kill()
                    status = parent.wait(timeout=8)
                    broker.confirm_helper_exit(helper)
                    cases[mode] = (started and status == (-9 if mode == 'parent-loss' else 0)
                                   and time.monotonic() - stopping_at < 3)
                finally:
                    if parent.poll() is None:
                        parent.kill()
                    parent.wait(timeout=5)
                    broker.confirm_helper_exit(helper)
        lock_path = task/'owner.lock'
        with lock_path.open('xb'):
            lock_path.chmod(0o600)
        with lock_path.open('rb') as contender, subprocess.Popen([str(host), 'owner-loss', str(task)]) as parent:
            child = None
            try:
                end = time.monotonic() + 3
                while parent.poll() is None and time.monotonic() < end:
                    children = broker.helper_pids(helper)
                    if len(children) == 1:
                        child = children[0]
                        break
                    time.sleep(0.01)
                if child is None:
                    raise RuntimeError('Owned helper did not start')
                def is_excluded():
                    try:
                        fcntl.flock(contender, fcntl.LOCK_SH | fcntl.LOCK_NB)
                    except BlockingIOError:
                        return True
                    fcntl.flock(contender, fcntl.LOCK_UN)
                    return False

                cases['secondHostExcludedDuringRun'] = is_excluded()
                parent.kill()
                parent.wait(timeout=5)
                # The helper may already have exited when the kernel returns
                # from wait. Acquiring while the exact helper is alive fails.
                excluded = is_excluded()
                cases['noTakeoverBeforeHelperExit'] = excluded or child not in broker.helper_pids(helper)
            finally:
                if parent.poll() is None:
                    parent.kill()
                    parent.wait(timeout=5)
                broker.confirm_helper_exit(helper)
            fcntl.flock(contender, fcntl.LOCK_SH | fcntl.LOCK_NB)
            cases['ownerReleasedAfterHelperExit'] = True
        broker.m0.verify_signature(runtime, identity, rights)
        broker.m0.verify_signature(app, identity, {})
    report = {'fixtureOnly': True, 'scope': 'M2 native no-view and supervised view processes', 'cases': cases,
              'gate': 'incomplete' if all(cases.values()) else 'blocked'}
    if rows_verified and cases['batch-01-values'] and cases['batch-01-no-grants']:
        report['batch01JavaScriptEntries'] = rows_verified
    with args.report.open('x') as output:
        json.dump(report, output, indent=2)
    print(json.dumps(report))
    return 0 if all(cases.values()) else 2


if __name__ == '__main__':
    raise SystemExit(main())
