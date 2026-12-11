#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
directory="$(mktemp -d /private/tmp/keylane-launcher-registration.XXXXXX)"
trap 'rm -rf "$directory"' EXIT
mkdir -p "$directory/home/Library/Preferences" "$directory/home/Library/Application Support"
products="$(swift build --scratch-path .build-current --disable-sandbox --show-bin-path)"
CFFIXED_USER_HOME="$directory/home" "$products/Keylane" --verify-launcher-registration
