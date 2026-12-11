#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fixture="$(mktemp -d /private/tmp/KeylaneThemePreview.XXXXXX)"
trap 'rm -rf "$fixture"' EXIT
build="${KEYLANE_THEME_PREVIEW_BUILD:-/private/tmp/keylane-theme-preview-build}"
machine="$(uname -m)"
swift build --scratch-path "$build" --disable-sandbox
products="$(swift build --scratch-path "$build" --show-bin-path --disable-sandbox)"
objects="$build/out/Intermediates.noindex/Keylane.build/Debug/Keylane-p.build/Objects-normal/$machine"
if [[ ! -f "$objects/Keylane.swiftmodule" ]]; then
    echo 'Theme Preview fixture requires the Xcode SwiftPM object layout.' >&2
    exit 1
fi
swiftc -parse-as-library -emit-object -swift-version 5 -module-name KeylaneThemePreviewFixture \
    -target "$machine-apple-macos26.0" -I "$objects" -I "$products" \
    -I "$build/checkouts/Yams/Sources/CYaml/include" Tests/Integration/theme-preview-main.swift -o "$fixture/probe.o"
swiftc "$fixture/probe.o" "$objects/"*.o "$products/KeylaneCore.o" "$products/KeylaneProviderConfig.o" \
    "$products/Yams.o" "$products/CYaml.o" -lsqlite3 -Xlinker -dead_strip \
    -Xlinker -e -Xlinker _keylane_theme_preview_fixture_main -o "$fixture/verify"
# Prove this binary will run only the fixture entry, not the production app bootstrap.
python3 - "$fixture/verify" <<'PY'
import pathlib, struct, subprocess, sys
binary = pathlib.Path(sys.argv[1])
data = binary.read_bytes()
assert struct.unpack_from('<I', data)[0] == 0xfeedfacf
commands = struct.unpack_from('<I', data, 16)[0]
offset = 32
entry = text = None
for _ in range(commands):
    command, size = struct.unpack_from('<II', data, offset)
    if command == 0x80000028:
        entry = struct.unpack_from('<Q', data, offset + 8)[0]
    if command == 0x19 and data[offset + 8:offset + 24].rstrip(b'\0') == b'__TEXT':
        text = struct.unpack_from('<Q', data, offset + 24)[0]
    offset += size
symbols = subprocess.check_output(['nm', '-g', str(binary)], text=True).splitlines()
expected = next(int(line.split()[0], 16) for line in symbols if line.endswith(' _keylane_theme_preview_fixture_main'))
assert text is not None and entry is not None and text + entry == expected
PY
"$fixture/verify"
