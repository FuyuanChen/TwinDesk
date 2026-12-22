#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
identity="${CODE_SIGN_IDENTITY:-$(cat Tools/release-signing.sha1)}"
dest="${1:-$PWD/build}"
mkdir -p "$dest"
dest="$(cd "$dest" && pwd -P)"
app="$dest/TwinDesk Lab.app"
if [[ -e "$app" ]]; then
    echo "该目录已有 TwinDesk Lab.app，请使用新的输出目录。"
    exit 1
fi
scratch="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskBuild.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
for arch in arm64 x86_64; do
    echo "Building $arch"
    /usr/bin/xcrun swiftc -swift-version 5 -O -whole-module-optimization -target "$arch-apple-macos13.0" \
        -module-cache-path "${LAB_MODULE_CACHE:-$scratch/cache}" -module-name TwinDeskLab \
        Sources/*.swift -o "$scratch/$arch"
done
stage="$scratch/TwinDesk Lab.app"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
cp Resources/Info.plist "$stage/Contents/Info.plist"
cp Resources/AppIcon.icns "$stage/Contents/Resources/"
/usr/bin/xcrun lipo -create "$scratch/arm64" "$scratch/x86_64" -output "$stage/Contents/MacOS/TwinDeskLab"
/usr/bin/plutil -lint "$stage/Contents/Info.plist"
/usr/bin/codesign --sign "$identity" --timestamp=none "$stage"
/usr/bin/codesign --verify --strict --all-architectures "$stage"
/usr/bin/ditto "$stage" "$app"
echo "$app"
