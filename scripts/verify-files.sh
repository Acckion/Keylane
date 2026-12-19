#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory="$(mktemp -d /private/tmp/KeylaneFilesIntegration.XXXXXX)"
trap 'rm -rf "$task_directory"' EXIT
export CLANG_MODULE_CACHE_PATH="$task_directory/modules"
export KEYLANE_FILE_TEST_ROOT="$task_directory"
swift_optimization=-Onone
if [[ "${KEYLANE_FILE_TEST_RELEASE:-0}" == "1" ]]; then swift_optimization=-O; fi
target="$(uname -m)-apple-macos26.0"
build_core() {
    local output="$1"
    bash scripts/build-integration-core.sh "$output" "$swift_optimization" -swift-version 5 -target "$target"
}
# An optional compiler output shared only within a single checkout/job.
# Ordinary invocations still compile and clean up their own private module.
core_directory="${KEYLANE_FILE_TEST_CORE_DIR:-$task_directory}"
if [[ -n "${KEYLANE_FILE_TEST_CORE_DIR:-}" ]]; then
    if ! git diff --quiet HEAD -- Sources/KeylaneCore Sources/KeylaneBootstrapWire scripts/build-integration-core.sh ||
       [[ -n "$(git ls-files --others --exclude-standard -- Sources/KeylaneCore Sources/KeylaneBootstrapWire scripts/build-integration-core.sh)" ]]; then
        echo "Shared file integration modules require an unchanged KeylaneCore checkout." >&2
        exit 1
    fi
    revision="$(git rev-parse HEAD)"
    core_stamp="$revision:$target:$swift_optimization"
fi
if [[ "${1:-}" == "--prepare-core" ]]; then
    : "${KEYLANE_FILE_TEST_CORE_DIR:?set an empty output directory for this job}"
    [[ -d "$core_directory" && -z "$(ls -A "$core_directory")" ]]
    build_core "$core_directory"
    printf '%s\n' "$core_stamp" > "$core_directory/build-stamp"
    exit 0
fi
if [[ -n "${KEYLANE_FILE_TEST_CORE_DIR:-}" ]]; then
    [[ -f "$core_directory/KeylaneBootstrapWire.swiftmodule" &&
       -f "$core_directory/KeylaneCore.swiftmodule" &&
       -f "$core_directory/libKeylaneCore.dylib" &&
       -f "$core_directory/build-stamp" &&
       "$(cat "$core_directory/build-stamp")" == "$core_stamp" ]] || {
        echo "File integration module does not match this checkout, architecture, and optimization level." >&2
        exit 1
    }
else
    build_core "$core_directory"
fi
cp "${KEYLANE_FILE_TEST_SOURCE:-Tests/Integration/files-main.swift}" "$task_directory/main.swift"
swiftc "$swift_optimization" -package-name Keylane -D KEYLANE_FILE_EVENT_TESTING -swift-version 5 -target "$target" -I "$core_directory" -L "$core_directory" -lKeylaneCore -lsqlite3 -Xlinker -rpath -Xlinker "$core_directory" Sources/Keylane/LauncherScrollRouting.swift Sources/Keylane/ResultFileDrag.swift Sources/Keylane/AIFileToolIndexSource.swift Sources/Keylane/IncrementalBody.swift Sources/Keylane/FileSearchController.swift "$task_directory/main.swift" -o "$task_directory/verify"
"$task_directory/verify"
