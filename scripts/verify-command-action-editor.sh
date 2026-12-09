#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory="$(mktemp -d /private/tmp/KeylaneCommandActions.XXXXXX)"
trap 'rm -rf "$task_directory"' EXIT
source_directory="$task_directory/source"
app="$task_directory/Fixture.app"
mkdir -p "$source_directory/Tests/KeylaneCoreTests" "$source_directory/Tests/KeylaneProviderConfigTests" \
    "$app/Contents/MacOS" "$task_directory/home/Library/Preferences"
cp -R Package.swift Package.resolved Sources "$source_directory/"
cp Tests/KeylaneCoreTests/LauncherTests.swift "$source_directory/Tests/KeylaneCoreTests/"
cp Tests/KeylaneProviderConfigTests/*.swift "$source_directory/Tests/KeylaneProviderConfigTests/"
python3 - "$source_directory" "$app" <<'PY'
import plistlib
import sys
import uuid
from pathlib import Path

main = Path(sys.argv[1]) / "Sources/Keylane/main.swift"
source = main.read_text()
entry = ("ConfigurationTransfer.finishPending()\n"
         "let delegate = Delegate()\napplication.delegate = delegate\napplication.run()\n")
if not source.endswith(entry):
    raise SystemExit("Update fixture for the changed application entry")
main.write_text(source.removesuffix(entry) + "\n" + Path("Tests/Integration/command-action-editor-main.swift").read_text())
(Path(sys.argv[2]) / "Contents/Info.plist").write_bytes(plistlib.dumps({
    "CFBundleIdentifier": "org.keylane.test.command-actions." + str(uuid.uuid4()),
    "CFBundleExecutable": "verify",
    "CFBundlePackageType": "APPL",
    "LSUIElement": True,
}))
PY
task_build="${KEYLANE_COMMAND_ACTION_BUILD_PATH:-$task_directory/build}"
swift build --package-path "$source_directory" --scratch-path "$task_build" --disable-sandbox --product Keylane -j 6
binary_directory="$(swift build --package-path "$source_directory" --scratch-path "$task_build" --disable-sandbox --show-bin-path)"
cp "$binary_directory/Keylane" "$app/Contents/MacOS/verify"
CFFIXED_USER_HOME="$task_directory/home" "$app/Contents/MacOS/verify"
