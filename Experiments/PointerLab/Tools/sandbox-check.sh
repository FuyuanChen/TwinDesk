#!/bin/bash
# Inventory only. No exclusive calls, no permission dialogs.
set -euo pipefail
cd "$(dirname "$0")/.."
src="build/Pointer Lab.app"
test -x "$src/Contents/MacOS/HIDProbe"
echo '=== Normal ==='
"$src/Contents/MacOS/HIDProbe" inventory
mkdir -p build/sandbox
for kind in Sandbox SandboxDevices; do
    echo "=== $kind ==="
    app="build/sandbox/$kind.app"
    ditto "$src" "$app"
    plutil -replace CFBundleIdentifier -string "local.pointerlab.hidprobe.$kind" "$app/Contents/Info.plist"
    codesign --force --sign - --timestamp=none --entitlements "Tools/$kind.plist" "$app"
    codesign --verify --strict --all-architectures "$app"
    codesign -d --entitlements - --xml "$app" 2>/dev/null | plutil -p -
    result=0
    "$app/Contents/MacOS/HIDProbe" inventory || result=$?
    echo "inventory_exit=$result"
    if [[ "$result" != 0 ]]; then exit "$result"; fi
    echo "=== $kind via LaunchServices ==="
    bash probe.sh sandbox-inventory "$kind"
done
