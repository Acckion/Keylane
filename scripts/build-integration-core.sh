#!/bin/bash
# Match Package.swift's KeylaneCore -> KeylaneBootstrapWire dependency when
# building the standalone integration fixtures outside SwiftPM.
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:?integration module directory required}"
shift
flags=(-package-name Keylane "$@")
# Embed the wire object in the fixture library so app bundles need only one
# dylib. Keep both Swift modules alongside each other for downstream imports.
swiftc "${flags[@]}" -parse-as-library -whole-module-optimization -emit-object -emit-module \
    -module-name KeylaneBootstrapWire Sources/KeylaneBootstrapWire/*.swift \
    -emit-module-path "$output/KeylaneBootstrapWire.swiftmodule" -o "$output/KeylaneBootstrapWire.o"
swiftc "${flags[@]}" -whole-module-optimization -emit-library -emit-module -module-name KeylaneCore \
    -I "$output" Sources/KeylaneCore/*.swift "$output/KeylaneBootstrapWire.o" -lsqlite3 \
    -emit-module-path "$output/KeylaneCore.swiftmodule" -o "$output/libKeylaneCore.dylib"
