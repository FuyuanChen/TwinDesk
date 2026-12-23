#!/bin/bash
set -euo pipefail
case "${1:-standard}" in
    quick) cycles=0 ;;
    standard) cycles=6 ;;
    endurance) cycles=32 ;;
    *) echo "Usage: Tests/Network/run.sh [quick|standard|endurance]" >&2; exit 2 ;;
esac
[[ $(uname -s) == Darwin ]] || exit 77
src="${LAB_SOURCE_ROOT:-$PWD}/Sources"
flags=(-D LAB_TESTING)
if ! grep -q 'struct ReconnectDiscovery' "$src/Discovery.swift"; then flags+=(-D LEGACY_NETWORK); fi
tmp=$(mktemp -d "${LAB_TMPDIR:-${TMPDIR:-/tmp}}/TwinDeskNetwork.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
/usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors "${flags[@]}" \
    -module-cache-path "${LAB_MODULE_CACHE:-$tmp/cache}" -target "$(uname -m)-apple-macos13.0" \
    "$src"/{USBLink,Model,RememberedPeer,Session,Discovery}.swift Tests/Network/NetworkTests.swift -o "$tmp/network"
"$tmp/network" "$cycles"
