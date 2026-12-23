#!/bin/bash
# Package the independent app, auditable source and last recorded lab results.
set -euo pipefail
cd "$(dirname "$0")"
app="build/Pointer Lab.app"
test -s Docs/Validation.log
test -s Docs/Preview.png
test -s Docs/Validation.md
codesign --verify --strict --all-architectures "$app"
mkdir -p dist
stage="$(mktemp -d "$PWD/build/archive.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
out="$stage/PointerLab"
mkdir -p "$out/build"
cp -R README.md build.sh package.sh probe.sh test.sh Sources Tests Tools Docs "$out"
ditto --noextattr --norsrc "$app" "$out/$app"
ditto -c -k --norsrc --noextattr --keepParent "$out" "$stage/PointerLab.zip"
unzip -tq "$stage/PointerLab.zip"
ditto -x -k "$stage/PointerLab.zip" "$stage/restored"
cd "$stage/restored/PointerLab"
codesign --verify --strict --all-architectures "$app"
xcrun lipo "$app/Contents/MacOS/HIDProbe" -verify_arch arm64 x86_64
"$app/Contents/MacOS/HIDProbe" inventory
for item in probe.sh build.sh test.sh package.sh; do test -x "$item"; done
cd - >/dev/null
mv "$stage/PointerLab.zip" dist/PointerLab.zip
(cd dist && shasum -a 256 PointerLab.zip >SHA256SUMS && shasum -a 256 -c SHA256SUMS)
