#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory="$(mktemp -d /private/tmp/KeylaneClipboardIntegration.XXXXXX)"
trap 'rm -rf "$task_directory"' EXIT
export CLANG_MODULE_CACHE_PATH="$task_directory/modules"
export KEYLANE_CLIPBOARD_TEST_ROOT="$task_directory"
# Compile the same storage and controller used by the app; never read .general.
bash scripts/build-integration-core.sh "$task_directory" -swift-version 5 -target "$(uname -m)-apple-macos26.0"
cp Tests/Integration/clipboard-main.swift "$task_directory/main.swift"
swiftc -package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0" -I "$task_directory" -L "$task_directory" -lKeylaneCore -Xlinker -rpath -Xlinker "$task_directory" Sources/Keylane/LauncherScrollRouting.swift Sources/Keylane/ResultFileDrag.swift Sources/Keylane/ClipboardPasteSequence.swift Sources/Keylane/ClipboardCapture.swift Sources/Keylane/ResourceCache.swift Sources/Keylane/ClipboardController.swift Sources/Keylane/ImageRecognitionWorker.swift Sources/Keylane/ClipboardLinkPreview.swift Sources/Keylane/UniversalClipboardMonitor.swift Sources/Keylane/ImageTextRecognition.swift "$task_directory/main.swift" -o "$task_directory/verify"
"$task_directory/verify"
