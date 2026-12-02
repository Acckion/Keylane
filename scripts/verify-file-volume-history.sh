#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fixture="$(mktemp -d /private/tmp/keylane-volume-history.XXXXXX)"
mounted=false
cleanup() {
  if "$mounted"; then hdiutil detach "$fixture/second" >/dev/null || return; fi
  rm -rf "$fixture"
}
trap cleanup EXIT
mkdir "$fixture/first" "$fixture/second"
swiftc -package-name Keylane -enable-testing -emit-library -emit-module -module-name KeylaneCore -module-cache-path "$fixture/cache" \
  Sources/KeylaneCore/*.swift -lsqlite3 -emit-module-path "$fixture/KeylaneCore.swiftmodule" -o "$fixture/libKeylaneCore.dylib"
swiftc -parse-as-library -module-cache-path "$fixture/cache" -I "$fixture" -L "$fixture" -lKeylaneCore \
  -Xlinker -rpath -Xlinker "$fixture" Tests/Integration/file-volume-history-main.swift -o "$fixture/check"
hdiutil create -size 128m -fs APFS -volname "Keylane Volume History Fixture" "$fixture/fixture.dmg" >/dev/null
hdiutil attach -nobrowse -mountpoint "$fixture/second" "$fixture/fixture.dmg" >/dev/null
mounted=true
mkdir "$fixture/second/root"
"$fixture/check" "$fixture/first" "$fixture/second/root"
