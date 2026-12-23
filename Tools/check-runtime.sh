#!/bin/bash
# Deliberately exclude App.swift: no real input, Keychain, login item or USB endpoint.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskRuntime.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
common=(-D LAB_TESTING -g -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos13.0"
    -module-cache-path "${LAB_MODULE_CACHE:-$tmp/cache}" Sources/{USBLink,Model,RememberedPeer,Session,Discovery,Paint}.swift
    Sources/Desk*.swift Tests/Fleet/Fleet.swift)
for mode in address thread; do
    echo "Checking Fleet with $mode sanitizer"
    /usr/bin/xcrun swiftc "-sanitize=$mode" "${common[@]}" -o "$tmp/fleet-$mode"
    ASAN_OPTIONS=halt_on_error=1 TSAN_OPTIONS=halt_on_error=1 "$tmp/fleet-$mode" standard
    echo "PASS: $mode sanitizer"
done
