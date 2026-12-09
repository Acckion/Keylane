#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir="$(mktemp -d /private/tmp/KeylaneIndexAttribution.XXXXXX)"
trap 'rm -rf "$task_dir"' EXIT
export CLANG_MODULE_CACHE_PATH="$task_dir/modules"
export KEYLANE_FILE_TEST_ROOT="$task_dir"
target="$(uname -m)-apple-macos26.0"
swiftc -O -disable-sandbox -whole-module-optimization -package-name Keylane -swift-version 5 -target "$target" -emit-library -emit-module \
  -module-name KeylaneCore Sources/KeylaneCore/*.swift -lsqlite3 \
  -emit-module-path "$task_dir/KeylaneCore.swiftmodule" -o "$task_dir/libKeylaneCore.dylib"
swiftc -Onone -disable-sandbox -swift-version 5 -target "$target" -I "$task_dir" -L "$task_dir" -lKeylaneCore -lsqlite3 \
  -Xlinker -rpath -Xlinker "$task_dir" Tests/Integration/file-index-attribution.swift -o "$task_dir/verify"
if [[ $# -eq 0 ]]; then set -- names verified backlog; fi
for mode in "$@"; do
  KEYLANE_INDEX_BENCH_MODE="$mode" "$task_dir/verify"
done
