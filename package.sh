#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Stage on the same volume so a failed build never replaces the last good ZIP.
mkdir -p dist
scratch="$(mktemp -d "$PWD/dist/.package.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
bash build.sh "$scratch"
app="$scratch/TwinDesk Lab.app"
zip="$scratch/TwinDesk.zip"
/usr/bin/ditto -c -k --keepParent --sequesterRsrc "$app" "$zip"
/usr/bin/ditto -x -k "$zip" "$scratch/check"
/usr/bin/codesign --verify --strict --all-architectures "$scratch/check/TwinDesk Lab.app"
/usr/bin/lipo "$scratch/check/TwinDesk Lab.app/Contents/MacOS/TwinDeskLab" -verify_arch arm64 x86_64
mv -f "$zip" dist/TwinDesk.zip
echo "已更新 dist/TwinDesk.zip"
