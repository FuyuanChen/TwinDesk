#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
d="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskTest.XXXXXXXX")"
trap 'rm -rf -- "$d"' EXIT
compile() {
    /usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors -module-cache-path "${LAB_MODULE_CACHE:-$d/cache}" -target "$(uname -m)-apple-macos13.0" "$@"
    if [[ -n "${CODE_SIGN_IDENTITY:-}" ]]; then
        /usr/bin/codesign --force --sign "$CODE_SIGN_IDENTITY" --timestamp=none "${!#}"
    fi
    /usr/bin/codesign --verify --strict "${!#}"
}
if [[ "${1:-}" == "--window-hit-test" ]]; then
    compile -D LAB_TESTING Sources/USBLink.swift Sources/Model.swift Sources/RememberedPeer.swift Sources/Session.swift Sources/Discovery.swift \
        Sources/Desk*.swift Sources/Paint.swift Tests/ControlWindowTests.swift -o "$d/hit"
    "$d/hit" "${2:-}"
    # Link simulated devices in place of DesktopCaptureSystem. No real input.
    compile Sources/{Model,DesktopInput,DesktopOutput,DesktopCapture,DesktopCursorPanel,DesktopHandoff}.swift \
        Tests/CaptureHandoffTests.swift -o "$d/capture"
    "$d/capture" "${2:-}"
    exit 0
fi
compile Sources/USBLink.swift Tests/USBLinkTests.swift -o "$d/usb"
compile Sources/Model.swift Tests/ModelTests.swift -o "$d/model"
compile Sources/Model.swift Sources/DesktopInput.swift Tests/DesktopInputTests.swift -o "$d/input"
compile Sources/Model.swift Sources/DesktopOutput.swift Tests/DesktopOutputTests.swift -o "$d/output"
compile Sources/Model.swift Sources/DesktopInput.swift Sources/DesktopOutput.swift Sources/DesktopHandoff.swift Sources/DesktopCapsLock.swift \
    Tests/DesktopHandoffTests.swift -o "$d/handoff"
"$d/usb"
"$d/model"
"$d/input"
"$d/output"
"$d/handoff"
compile Sources/USBLink.swift Sources/Model.swift Sources/RememberedPeer.swift Sources/Session.swift Sources/Discovery.swift Tests/RouteTests.swift -o "$d/route"
"$d/route"
if [[ "${1:-}" == "--loopback" ]]; then
    base=(Sources/USBLink.swift Sources/Model.swift Sources/RememberedPeer.swift Sources/Session.swift Sources/Discovery.swift)
    compile -D LAB_TESTING "${base[@]}" Tests/DiscoveryTests.swift -o "$d/discovery"
    compile -D LAB_TESTING "${base[@]}" Tests/ReconnectTests.swift -o "$d/reconnect"
    compile -D LAB_TESTING "${base[@]}" Tests/LinkTests.swift -o "$d/link"
    compile -D LAB_TESTING "${base[@]}" Sources/DesktopInput.swift Tests/DesktopLinkTests.swift -o "$d/desktop"
    compile -D LAB_TESTING "${base[@]}" Sources/Desk*.swift Sources/Paint.swift Tests/DeskTests.swift -o "$d/views"
    "$d/discovery"
    "$d/link"
    "$d/desktop"
    "$d/reconnect"
    "$d/views"
fi
