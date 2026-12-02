#!/bin/bash
# Production settings components, isolated defaults, no Model, services, or real cloud access.
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory="$(mktemp -d /private/tmp/keylane-sync-ui.XXXXXX)"
trap 'rm -rf "$task_directory"' EXIT
export CLANG_MODULE_CACHE_PATH="$task_directory/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$task_directory/modules"
task_build_directory="$task_directory/build"
task_architecture="$(uname -m)"
# swift test may use native SwiftPM output on the runner. Build this fixture's
# production target explicitly in a fresh, owned Swift Build directory instead.
task_build_args=(--scratch-path "$task_build_directory" --build-system swiftbuild -c debug --arch "$task_architecture" --disable-sandbox --product Keylane -Xswiftc -enable-testing)
swift build "${task_build_args[@]}" >&2
task_binary_directory="$(swift build "${task_build_args[@]}" --show-bin-path)"
if [[ "$task_binary_directory" != /* || "$task_binary_directory" == *$'\n'* || ! -x "$task_binary_directory/Keylane" ]]; then
    printf 'Current Debug Keylane executable missing: %s\n' "$task_binary_directory" >&2
    exit 1
fi
if [[ "$(xcrun lipo -archs "$task_binary_directory/Keylane")" != "$task_architecture" ]]; then
    printf 'Sync fixture production executable architecture mismatch\n' >&2
    exit 1
fi
task_cyaml_include="$(python3 scripts/sync-fixture-build.py "$task_build_directory" "$task_binary_directory" "$task_directory/Dependencies" "$task_architecture")"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos26.0" -parse-as-library \
    -module-name KeylaneSyncFixture -I "$task_directory/Dependencies" -I "$task_cyaml_include" \
    Tests/Integration/icloud-sync-settings.swift Tests/Integration/icloud-conversation-sync.swift @"$task_directory/objects.rsp" -lsqlite3 \
    -Xlinker -e -Xlinker _KeylaneSyncFixtureMain -o "$task_directory/KeylaneSyncFixture"
if [[ "${KEYLANE_SYNC_HEADLESS:-0}" == "1" ]]; then
    "$task_directory/KeylaneSyncFixture"
    echo 'Headless production sync/session adapters passed; temporary databases and isolated defaults only.'
    exit 0
fi
mkdir -p "${KEYLANE_SYNC_UI_EVIDENCE:?Set KEYLANE_SYNC_UI_EVIDENCE to the screenshot directory}"
task_app="$task_directory/KeylaneSyncFixture.app"
mkdir -p "$task_app/Contents/MacOS"
mv "$task_directory/KeylaneSyncFixture" "$task_app/Contents/MacOS/KeylaneSyncFixture"
python3 - "$task_app" <<'PY'
import pathlib, plistlib, subprocess, sys
sys.path.insert(0, 'scripts')
from signing import signing_identity
app = pathlib.Path(sys.argv[1])
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(
    CFBundleExecutable='KeylaneSyncFixture', CFBundleIdentifier='org.keylane.tests.icloud-sync',
    CFBundleName='Keylane Sync Preview', CFBundlePackageType='APPL', NSHighResolutionCapable=True)))
identity = signing_identity(require_apple_development=True)
subprocess.run(['codesign', '--force', '--sign', identity, '--timestamp=none', str(app)], check=True)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
PY
export KEYLANE_SYNC_UI_IMAGE="$KEYLANE_SYNC_UI_EVIDENCE/icloud-sync-dark.png"
"$task_app/Contents/MacOS/KeylaneSyncFixture"
codesign --verify --deep --strict "$task_app"
test -s "$KEYLANE_SYNC_UI_IMAGE"
echo 'Isolated sync settings window captured; Apple Development signature verified; no installation or cloud access.'
