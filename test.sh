#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
d="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskTest.XXXXXXXX")"
trap 'rm -rf -- "$d"' EXIT
flags=(-swift-version 5 -warnings-as-errors)
if [[ "${LAB_NO_FORCE:-0}" == 1 ]]; then flags+=(-D LAB_NO_FORCE); fi
compile() {
    /usr/bin/xcrun swiftc "${flags[@]}" -module-cache-path "${LAB_MODULE_CACHE:-$d/cache}" -target "$(uname -m)-apple-macos13.0" "$@"
    if [[ -n "${CODE_SIGN_IDENTITY:-}" ]]; then
        /usr/bin/codesign --force --sign "$CODE_SIGN_IDENTITY" --timestamp=none "${!#}"
    fi
    /usr/bin/codesign --verify --strict "${!#}"
}
compile_capture() {
    compile Sources/{Model,DesktopInput,DesktopM240Motion,DesktopOutput,DesktopCapture,DesktopCursorPanel,DesktopHandoff}.swift \
        Sources/DesktopM240{Worker,Metrics,Controller,Travel}.swift Tests/M240SimulatedDevice.swift Tests/CaptureHandoffTests.swift -o "$d/capture"
}
if [[ "${1:-}" == "--window-hit-test" ]]; then
    compile -D LAB_TESTING Sources/USBLink.swift Sources/Model.swift Sources/RememberedPeer.swift Sources/Session.swift Sources/Discovery.swift \
        Sources/Desk*.swift Sources/Paint.swift Tests/ControlWindowTests.swift -o "$d/hit"
    "$d/hit" "${2:-}"
    # Link simulated devices in place of DesktopCaptureSystem. No real input.
    compile_capture
    "$d/capture" "${2:-}"
    exit 0
fi
compile Sources/DesktopM240Device.swift Tests/M240DeviceTests.swift -o "$d/m240-device"
compile Sources/DesktopM240{Worker,Metrics,Controller}.swift Tests/M240SimulatedDevice.swift Tests/M240WorkerTests.swift -o "$d/m240-worker"
"$d/m240-device"
"$d/m240-worker"
compile Sources/{Model,DesktopInput,DesktopM240Motion,DesktopM240Worker,DesktopM240Metrics,DesktopM240Travel}.swift \
    Tests/{M240SimulatedDevice,M240TravelTests}.swift -o "$d/m240-travel"
"$d/m240-travel"
compile Sources/{Model,DesktopInput,DesktopM240Motion}.swift Tests/M240MotionTests.swift -o "$d/m240-motion"
"$d/m240-motion"
compile Sources/{Model,DesktopInput,DesktopM240Motion}.swift Tests/M240WheelTests.swift -o "$d/m240-wheel"
"$d/m240-wheel"
compile_capture
"$d/capture" --m240-only
compile Sources/USBLink.swift Tests/USBLinkTests.swift -o "$d/usb"
compile Sources/Model.swift Tests/ModelTests.swift -o "$d/model"
compile Sources/Model.swift Sources/{DesktopInput,DesktopM240Motion}.swift Tests/DesktopInputTests.swift -o "$d/input"
compile Sources/Model.swift Sources/DesktopOutput.swift Tests/DesktopOutputTests.swift -o "$d/output"
compile Sources/Model.swift Sources/{DesktopInput,DesktopM240Motion}.swift Sources/DesktopOutput.swift Sources/DesktopHandoff.swift Sources/DesktopCapsLock.swift \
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
    compile -D LAB_TESTING "${base[@]}" Sources/{DesktopInput,DesktopM240Motion}.swift Tests/DesktopLinkTests.swift -o "$d/desktop"
    compile -D LAB_TESTING "${base[@]}" Sources/{DesktopInput,DesktopM240Motion}.swift Sources/DesktopOutput.swift Tests/M240LinkTests.swift -o "$d/m240-link"
    compile -D LAB_TESTING "${base[@]}" Sources/Desk*.swift Sources/Paint.swift Tests/M240MenuTests.swift -o "$d/m240-menu"
    compile -D LAB_TESTING "${base[@]}" Sources/Desk*.swift Sources/Paint.swift Tests/DeskTests.swift -o "$d/views"
    "$d/discovery"
    "$d/link"
    "$d/desktop"
    "$d/m240-link"
    "$d/m240-menu"
    "$d/reconnect"
    "$d/views"
fi
