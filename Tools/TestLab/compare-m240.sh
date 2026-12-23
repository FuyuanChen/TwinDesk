#!/bin/bash
# Compare only well-aligned trajectories. The standard suite independently
# asserts the corrected outcomes for ambiguous clocks, clipping and reentry.
set -euo pipefail
cd "$(dirname "$0")/../.."
previous=ef493baf874c1e2f8f1cbb37b291abf4f5676447
old=bce3fddd6b3a2be817885f7f4a3f19b0504e377f
scratch="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskContinuity.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
for rev in "$old" "$previous"; do
    mkdir "$scratch/$rev"
    git archive "$rev" Sources Tests/M240SimulatedDevice.swift | tar -x -C "$scratch/$rev"
done
compare_build() {
    local name="$1" src="$2"
    shift 2
    xcrun swiftc -O -whole-module-optimization -D LAB_NO_FORCE -warnings-as-errors -swift-version 5 \
        -module-cache-path "${LAB_MODULE_CACHE:-$scratch/cache}" -target "$(uname -m)-apple-macos13.0" \
        "$src"/{Model,DesktopInput,DesktopOutput,DesktopM240Worker,DesktopM240Travel}.swift "$@" \
        "$src"/../Tests/M240SimulatedDevice.swift Tools/TestLab/M240Continuity.swift -o "$scratch/$name"
    "$scratch/$name" > "$scratch/$name.bin"
    test -s "$scratch/$name.bin"
}
compare_build old "$scratch/$old/Sources"
compare_build previous "$scratch/$previous/Sources" "$scratch/$previous/Sources/DesktopM240Metrics.swift"
compare_build current Sources -D ADAPTIVE Sources/DesktopM240{Metrics,Motion}.swift
cmp "$scratch/previous.bin" "$scratch/current.bin"
cmp "$scratch/old.bin" "$scratch/current.bin"
echo "PASS: 10000 aligned trajectories match 1.1.1 and 1.1.2 with adaptive motion enabled, including first/next frames, gain and return position"
shasum -a 256 "$scratch/current.bin" | cut -d ' ' -f 1
echo "1.1.2 · 125 Hz · receiver sink"
"$scratch/previous" --fine
echo "1.1.3 · 125 Hz · receiver sink"
"$scratch/current" --fine
