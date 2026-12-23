#!/bin/bash
# Check the virtual-device capability only. No signing or permission requests.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin || "$(/usr/bin/sw_vers -productVersion | cut -d. -f1)" -lt 15 ]]; then
    echo "SKIP: CoreHID requires macOS 15 or later"
    exit 77
fi
sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
if [[ ! -d "$sdk/System/Library/Frameworks/CoreHID.framework" ]]; then
    echo "SKIP: this macOS SDK does not include CoreHID"
    exit 77
fi
out="$PWD/build/virtual"
mkdir -p "$out"
/usr/bin/xcrun swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
    -target "$(uname -m)-apple-macos15.0" -module-cache-path "$out/cache" \
    Tools/VirtualFixture.swift -o "$out/VirtualFixture"
exec "$out/VirtualFixture" "$@"
