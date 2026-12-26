#!/bin/bash
# First-party synthetic data only. Compile the grid without launching the app or any extension.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/KeylaneExtensionGrid.XXXXXX)"
trap 'rm -rf "$scratch"' EXIT
export CLANG_MODULE_CACHE_PATH="$scratch/modules"
flags=(-package-name Keylane -swift-version 5 -target "$(uname -m)-apple-macos26.0")
swiftc "${flags[@]}" -enable-testing -emit-library -emit-module -module-name KeylaneCore \
    -emit-module-path "$scratch/KeylaneCore.swiftmodule" Sources/KeylaneCore/*.swift -lsqlite3 -o "$scratch/libKeylaneCore.dylib"
swiftc "${flags[@]}" -I "$scratch" -L "$scratch" -lKeylaneCore -Xlinker -rpath -Xlinker "$scratch" \
    Sources/Keylane/{LauncherScrollRouting,ResultGrid,ExtensionGridLayout,ExtensionDropdown,ResultList,ResultFileDrag,ResultTypeFilter,VisualStyle,ThemeStore,ThemeStyle,ContentActionButtonStyle,NativeHoverButton,SearchField,ResourceCache,WorkspaceItemIcon}.swift \
    Sources/Keylane/MacOSLauncherExtensionArtwork.swift Tests/Integration/extension-grid-main.swift -o "$scratch/verify"
"$scratch/verify"
