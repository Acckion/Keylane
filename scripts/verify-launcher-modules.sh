#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory="$(mktemp -d /private/tmp/KeylaneModulesIntegration.XXXXXX)"
trap 'rm -rf "$task_directory"' EXIT
export CLANG_MODULE_CACHE_PATH="$task_directory/modules"
swiftc -package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0" -emit-library -emit-module -module-name KeylaneBootstrapWire Sources/KeylaneBootstrapWire/*.swift -emit-module-path "$task_directory/KeylaneBootstrapWire.swiftmodule" -o "$task_directory/libKeylaneBootstrapWire.dylib"
swiftc -package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0" -emit-library -emit-module -module-name KeylaneCore Sources/KeylaneCore/*.swift -I "$task_directory" -L "$task_directory" -lKeylaneBootstrapWire -lsqlite3 -emit-module-path "$task_directory/KeylaneCore.swiftmodule" -o "$task_directory/libKeylaneCore.dylib"
cp Tests/Integration/launcher-modules-main.swift "$task_directory/main.swift"
swiftc -package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0" -I "$task_directory" -L "$task_directory" -lKeylaneCore -lKeylaneBootstrapWire -Xlinker -rpath -Xlinker "$task_directory" Sources/Keylane/PermissionFeature.swift Sources/Keylane/AIActionSource.swift Sources/Keylane/LauncherCommandConfiguration.swift Sources/Keylane/LauncherModuleRegistry.swift Sources/Keylane/ExtensionStoreMenu.swift Sources/Keylane/AIToolRuntime.swift Sources/Keylane/LauncherCommandSearch.swift Sources/Keylane/ResourceCache.swift Sources/Keylane/ModuleArtwork.swift Sources/Keylane/ModifierShortcuts.swift Sources/Keylane/ModifierGestureMonitor.swift Sources/Keylane/PhysicalShortcutEventTap.swift Sources/Keylane/ShortcutManager.swift "$task_directory/main.swift" -o "$task_directory/verify"
"$task_directory/verify" "$@"

cp Tests/Integration/inline-layout-main.swift "$task_directory/main.swift"
swiftc -package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    -I "$task_directory" -L "$task_directory" -lKeylaneCore -Xlinker -rpath -Xlinker "$task_directory" \
    Sources/Keylane/SearchField.swift Sources/Keylane/InlineArgumentBar.swift \
    "$task_directory/main.swift" -o "$task_directory/verify-layout"
"$task_directory/verify-layout"
