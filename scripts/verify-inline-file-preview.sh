#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d /private/tmp/KeylaneInlinePreview.XXXXXX)"
trap 'rm -rf "$temp"' EXIT
cp Tests/Integration/inline-file-preview-main.swift "$temp/main.swift"
swiftc -target "$(uname -m)-apple-macos26.0" -swift-version 5 -disable-sandbox -D KEYLANE_INLINE_PREVIEW_FIX \
  Sources/Keylane/InlineTextPreview.swift Sources/Keylane/ResultDetailPane.swift "$temp/main.swift" -o "$temp/verify"
"$temp/verify" "$temp" "$@"
