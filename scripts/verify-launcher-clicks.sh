#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory="$(mktemp -d /private/tmp/KeylaneLauncherClicks.XXXXXX)"
trap 'rm -rf "$task_directory"' EXIT
export CLANG_MODULE_CACHE_PATH="$task_directory/modules"
swiftc -package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0" -emit-library -emit-module \
  -module-name KeylaneCore Sources/KeylaneCore/*.swift -lsqlite3 \
  -emit-module-path "$task_directory/KeylaneCore.swiftmodule" -o "$task_directory/libKeylaneCore.dylib"
for task_fixture in launcher-click launcher-scroll; do
cp "Tests/Integration/$task_fixture-main.swift" "$task_directory/main.swift"
swiftc -package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
  -I "$task_directory" -L "$task_directory" -lKeylaneCore -Xlinker -rpath -Xlinker "$task_directory" \
  Sources/Keylane/{ThemeStore,ThemeStyle,VisualStyle,LauncherScrollRouting,ResultFileDrag,ResultList,WindowLoadingIndicator}.swift "$task_directory/main.swift" -o "$task_directory/verify"
"$task_directory/verify"
done
