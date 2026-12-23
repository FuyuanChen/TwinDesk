#!/bin/bash
# A separate, ad hoc signed App Sandbox fixture. Verify only offline network behavior.
# This executable has no application entry, no HID hooks and no live Keychain storage.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskSandbox.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
app="$tmp/TwinDesk Network Check.app"
bin="$app/Contents/MacOS/TwinDeskNetworkCheck"
info="$app/Contents/Info.plist"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$info"
/usr/bin/plutil -replace CFBundleIdentifier -string "local.twindesk.preflight.SandboxPair" "$info"
/usr/bin/plutil -replace CFBundleExecutable -string TwinDeskNetworkCheck "$info"
/usr/bin/plutil -replace CFBundleName -string "TwinDesk Network Check" "$info"
/usr/bin/plutil -replace CFBundleDisplayName -string "TwinDesk Network Check" "$info"
/usr/bin/plutil -remove CFBundleIconFile "$info"
/usr/bin/plutil -insert LSBackgroundOnly -bool true "$info"
/usr/bin/xcrun swiftc -swift-version 5 -warnings-as-errors -D LAB_TESTING \
    -module-cache-path "${LAB_MODULE_CACHE:-$tmp/cache}" -target "$(uname -m)-apple-macos13.0" \
    Sources/{USBLink,Model,RememberedPeer,Session,Discovery}.swift Tests/Network/NetworkTests.swift -o "$bin"
/usr/bin/codesign --force --sign - --options runtime --entitlements Tools/Sandbox.entitlements --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/codesign -d --entitlements - --xml "$app" 2>/dev/null > "$tmp/actual.plist"
/usr/bin/python3 -B - "$tmp/actual.plist" <<'PY'
import plistlib
from pathlib import Path
import sys
expected = plistlib.loads(Path("Tools/Sandbox.entitlements").read_bytes())
if not expected.get('com.apple.security.app-sandbox') or expected != plistlib.loads(Path(sys.argv[1]).read_bytes()):
    raise SystemExit("FAIL: sandbox entitlement mismatch")
print("PASS: ad hoc sandbox network fixture has the expected entitlements")
PY
"$bin" 6
echo "PASS: sandbox loopback only. Real USB and cross-app control remain unverified."
