#!/bin/bash
# Usage: bash Tools/check-release.sh [local zip] [previous local zip]
# Inspect an internally built artifact without installing, launching or changing user settings.
set -euo pipefail
cd "$(dirname "$0")/.."
zip="${1:-dist/TwinDesk.zip}"
old="${2:-}"
temp="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskRelease.XXXXXXXX")"
trap 'rm -rf -- "$temp"' EXIT
signer="$(cat Tools/release-signing.sha1)"
[[ "$signer" =~ ^[A-F0-9]{40}$ ]]
id=local.twindesk.windowlab
requirement="identifier \"$id\" and certificate leaf = H\"$signer\""
property() { /usr/bin/plutil -extract "$2" raw -o - "$1/Contents/Info.plist"; }

inspect_release() {
    local input="$1" target="$2" app="$2/TwinDesk Lab.app" bin="$2/TwinDesk Lab.app/Contents/MacOS/TwinDeskLab"
    /usr/bin/unzip -tq "$input" > /dev/null
    /usr/bin/ditto -x -k "$input" "$target"
    /usr/bin/codesign --verify --strict --all-architectures -R "=$requirement" "$app"
    /usr/bin/lipo "$bin" -verify_arch arm64 x86_64
    [[ "$(property "$app" CFBundleIdentifier)" == "$id" && -x "$bin" ]]
    for arch in arm64 x86_64; do
        /usr/bin/codesign -d --arch "$arch" -r- "$app" 2>&1 |
            sed -n 's/^designated => //p' > "$target/$arch.rule"
        [[ -s "$target/$arch.rule" ]]
    done
    cmp "$target/arm64.rule" "$target/x86_64.rule"
    echo "PASS: TwinDesk $(property "$app" CFBundleShortVersionString) ($(property "$app" CFBundleVersion)) · arm64 + x86_64 · fixed local identity"
}

inspect_release "$zip" "$temp/new"
new="$temp/new/TwinDesk Lab.app"
cmp Resources/Info.plist "$new/Contents/Info.plist"
cmp Resources/AppIcon.icns "$new/Contents/Resources/AppIcon.icns"
[[ "$(property "$new" LSMinimumSystemVersion)" == "13.0" ]]
[[ -n "$(property "$new" NSLocalNetworkUsageDescription)" ]]
[[ "$(find "$new" -type f | wc -l)" -eq 4 ]]
/usr/bin/strings -a "$new/Contents/MacOS/TwinDeskLab" > "$temp/strings"
if grep -E 'testWithholdHeartbeat|testEngaged|testReceived|LAB_TESTING|expireForTesting|loopback listener ready' "$temp/strings"; then
    echo "FAIL: found test fixture markers in the release" >&2
    exit 1
fi
echo "PASS: expected app files and permissions description, no known test markers"
if [[ -n "$old" ]]; then
    inspect_release "$old" "$temp/old"
    for arch in arm64 x86_64; do
        cmp "$temp/old/$arch.rule" "$temp/new/$arch.rule"
    done
    [[ "$(property "$new" CFBundleVersion)" -gt "$(property "$temp/old/TwinDesk Lab.app" CFBundleVersion)" ]]
    echo "PASS: both designated requirements match previous version, build number increased"
fi
/usr/bin/shasum -a 256 "$zip"
