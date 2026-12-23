#!/bin/bash
# A local-only smoke check with the production USB discovery filter. No actual connection.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskLocal.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
/usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors \
    -module-cache-path "${LAB_MODULE_CACHE:-$tmp/cache}" -target "$(uname -m)-apple-macos13.0" \
    Sources/{USBLink,Model,RememberedPeer,Session,Discovery}.swift Tests/LocalAdapterTests.swift -o "$tmp/probe"
outcome=0
for kind in LocalBaseline SandboxProbe; do
    app="$tmp/$kind.app"
    info="$app/Contents/Info.plist"
    mkdir -p "$app/Contents/MacOS"
    cp "$tmp/probe" "$app/Contents/MacOS/$kind"
    cp Resources/Info.plist "$info"
    /usr/bin/plutil -replace CFBundleIdentifier -string "local.twindesk.preflight.$kind" "$info"
    /usr/bin/plutil -replace CFBundleExecutable -string "$kind" "$info"
    /usr/bin/plutil -replace CFBundleName -string "TwinDesk $kind" "$info"
    /usr/bin/plutil -replace CFBundleDisplayName -string "TwinDesk $kind" "$info"
    /usr/bin/plutil -remove CFBundleIconFile "$info"
    /usr/bin/plutil -insert LSBackgroundOnly -bool true "$info"
    if [[ "$kind" == SandboxProbe ]]; then
        /usr/bin/codesign --force --sign - --options runtime --entitlements Tools/Sandbox.entitlements --timestamp=none "$app"
    else
        /usr/bin/codesign --force --sign - --options runtime --timestamp=none "$app"
    fi
    /usr/bin/codesign --verify --strict "$app"
    echo "CHECK $kind"
    rc=0
    "$app/Contents/MacOS/$kind" || rc=$?
    if [[ "$rc" -ne 0 && "$rc" -ne 77 ]]; then outcome=1; fi
    if [[ "$rc" -eq 77 && "$outcome" -eq 0 ]]; then outcome=77; fi
done
exit "$outcome"
