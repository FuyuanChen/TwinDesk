#!/bin/bash
set -euo pipefail
[[ -f Sources/DeskFleet.swift ]] || exit 77
tmp="$(mktemp -d "${LAB_TMPDIR:-${TMPDIR:-/tmp}}/TwinDeskFleet.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
flags=(-D LAB_TESTING)
if [[ ! -f Sources/DesktopReceiverCursor.swift ]]; then flags+=(-D LEGACY_FLEET); fi
/usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors "${flags[@]}" \
    -module-cache-path "${LAB_MODULE_CACHE:-$tmp/cache}" -target "$(uname -m)-apple-macos13.0" \
    Sources/{USBLink,Model,RememberedPeer,Session,Discovery,Paint}.swift Sources/Desk*.swift \
    Tests/Fleet/Fleet.swift -o "$tmp/fleet"
"$tmp/fleet" "${1:-standard}"
