#!/bin/bash
# Compare only well-aligned trajectories. The standard suite independently
# asserts the corrected outcomes for ambiguous clocks, clipping and reentry.
set -euo pipefail
cd "$(dirname "$0")/../.."
adaptive=7e0f24a898673c77fd7a71ae439b5497a49f88d8
previous=ef493baf874c1e2f8f1cbb37b291abf4f5676447
old=bce3fddd6b3a2be817885f7f4a3f19b0504e377f
scratch="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskContinuity.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
for rev in "$old" "$previous" "$adaptive"; do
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
compare_build adaptive "$scratch/$adaptive/Sources" -D ADAPTIVE "$scratch/$adaptive/Sources"/DesktopM240{Metrics,Motion}.swift
compare_build current Sources -D ADAPTIVE -D ORDERED_CORNERS Sources/DesktopM240{Metrics,Motion}.swift
cmp "$scratch/adaptive.bin" "$scratch/current.bin"
cmp "$scratch/previous.bin" "$scratch/current.bin"
cmp "$scratch/old.bin" "$scratch/current.bin"
echo "PASS: 10000 aligned trajectories match 1.1.1, 1.1.2 and 1.1.3 with adaptive motion enabled on the candidate, including first/next frames, gain and return position"
shasum -a 256 "$scratch/current.bin" | cut -d ' ' -f 1
echo "1.1.2 · 125 Hz · receiver sink"
"$scratch/previous" --fine
echo "1.1.3 · 125 Hz · receiver sink"
"$scratch/adaptive" --fine | tee "$scratch/adaptive.txt"
echo "1.1.4 · 125 Hz · receiver sink"
"$scratch/current" --fine | tee "$scratch/current.txt"
cmp "$scratch/adaptive.txt" "$scratch/current.txt"
"$scratch/adaptive" --continuous > "$scratch/adaptive.trace"
"$scratch/current" --continuous > "$scratch/current.trace"
test -s "$scratch/current.trace"
cmp "$scratch/adaptive.trace" "$scratch/current.trace"
echo "PASS: 4096 sustained strokes, 524288 reports plus returns match 1.1.3 byte for byte"
shasum -a 256 "$scratch/current.trace" | cut -d ' ' -f 1
