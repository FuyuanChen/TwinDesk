#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/bin
cache="${PROBE_CACHE:-$PWD/build/cache}"
mkdir -p "$cache"
for arch in arm64 x86_64; do
    echo "Compiling $arch for macOS 13+"
    xcrun swiftc -swift-version 5 -O -whole-module-optimization -warnings-as-errors -module-name HIDProbe \
        -target "$arch-apple-macos13.0" -module-cache-path "$cache" Sources/*.swift -o "build/bin/probe-$arch"
done
app="build/Pointer Lab.app"
mkdir -p "$app/Contents/MacOS"
cp Tools/Info.plist "$app/Contents/"
xcrun lipo -create build/bin/probe-{arm64,x86_64} -output "$app/Contents/MacOS/HIDProbe"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --all-architectures "$app"
xcrun lipo "$app/Contents/MacOS/HIDProbe" -verify_arch arm64 x86_64
echo "PASS: universal probe, independent ad hoc signature"
