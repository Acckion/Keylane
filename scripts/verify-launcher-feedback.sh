#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fixture="$(mktemp -d /private/tmp/KeylaneLauncherFeedback.XXXXXX)"
trap 'rm -rf "$fixture"' EXIT
swiftc -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
  Sources/Keylane/LauncherConfirmationContent.swift Sources/Keylane/Toast.swift \
  Tests/Integration/launcher-feedback-main.swift -o "$fixture/verify"
"$fixture/verify"
