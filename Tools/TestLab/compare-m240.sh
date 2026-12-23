#!/bin/bash
# Compare only well-aligned trajectories. The standard suite independently
# asserts the corrected outcomes for ambiguous clocks, clipping and reentry.
set -euo pipefail
cd "$(dirname "$0")/../.."
old=bce3fddd6b3a2be817885f7f4a3f19b0504e377f
scratch="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskContinuity.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
git archive "$old" Sources | tar -x -C "$scratch"
compare_build() {
    local name="$1" src="$2"
    shift 2
    xcrun swiftc -O -whole-module-optimization -D LAB_NO_FORCE -warnings-as-errors -swift-version 5 \
        -module-cache-path "${LAB_MODULE_CACHE:-$scratch/cache}" -target "$(uname -m)-apple-macos13.0" \
        "$src"/{Model,DesktopInput,DesktopM240Worker,DesktopM240Travel}.swift "$@" \
        Tests/M240SimulatedDevice.swift Tools/TestLab/M240Continuity.swift -o "$scratch/$name"
    "$scratch/$name" > "$scratch/$name.bin"
    test -s "$scratch/$name.bin"
}
compare_build old "$scratch/Sources"
compare_build current Sources Sources/DesktopM240Metrics.swift
cmp "$scratch/old.bin" "$scratch/current.bin"
echo "PASS: 10000 aligned trajectories match 1.1.1, including first/next frames, gain and return position"
shasum -a 256 "$scratch/current.bin" | cut -d ' ' -f 1
