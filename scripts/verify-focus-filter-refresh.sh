#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory="$(mktemp -d /private/tmp/KeylaneFocusRefresh.XXXXXX)"
trap 'rm -rf "$task_directory"' EXIT
# Build the production runtime with a cancellation-insensitive fake App Intents
# endpoint; never register a fixture as the user's real system focus filter.
{
  printf 'import AppKit\nimport OSLog\n'
  sed -n '/^enum FocusFilterRuntime {/,$p' Sources/Keylane/FocusSystemFilterIntent.swift
} > "$task_directory/FocusFilterRuntime.swift"
swiftc -target "$(uname -m)-apple-macos26.0" -swift-version 5 -module-cache-path "$task_directory/modules" \
  Sources/KeylaneCore/FocusFilterRefreshState.swift "$task_directory/FocusFilterRuntime.swift" \
  Tests/Integration/focus-filter-refresh-main.swift -o "$task_directory/verify"
"$task_directory/verify"
