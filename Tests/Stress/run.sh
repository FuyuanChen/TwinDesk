#!/bin/bash
set -euo pipefail
# Run from the project root. Sources can be an untouched release snapshot.
case "${1:-standard}" in
    quick) count=1000 ;;
    standard) count=12000 ;;
    endurance) count=60000 ;;
    *) echo "Usage: Tests/Stress/run.sh [quick|standard|endurance]" >&2; exit 2 ;;
esac
[[ $(uname -s) == Darwin ]] || exit 77
source_root="${LAB_SOURCE_ROOT:-$PWD}"
tmp=$(mktemp -d "${LAB_TMPDIR:-${TMPDIR:-/tmp}}/TwinDeskStress.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
sources=("$source_root"/Sources/{Model,DesktopInput,DesktopHandoff,DesktopOutput}.swift)
if [[ -f "$source_root/Sources/DesktopM240Motion.swift" ]]; then
    sources+=("$source_root/Sources/DesktopM240Motion.swift")
fi
/usr/bin/xcrun swiftc -O -swift-version 5 -warnings-as-errors -D LAB_TESTING \
    -module-cache-path "${LAB_MODULE_CACHE:-$tmp/cache}" -target "$(uname -m)-apple-macos13.0" \
    "${sources[@]}" Tests/Stress/DesktopStress.swift -o "$tmp/stress"
"$tmp/stress" "$count" "${LAB_SEED:-34042026}"
