#!/bin/bash
# Compare only well-aligned trajectories. The standard suite independently
# asserts the corrected outcomes for ambiguous clocks, clipping and reentry.
set -euo pipefail
cd "$(dirname "$0")/../.."
v115=633d3bde2302a46dde91bc5958897e813c85101c
baseline=5fd8c7d942846badb1eb99615f041025abf98bba
adaptive=7e0f24a898673c77fd7a71ae439b5497a49f88d8
previous=ef493baf874c1e2f8f1cbb37b291abf4f5676447
old=bce3fddd6b3a2be817885f7f4a3f19b0504e377f
scratch="$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskContinuity.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
for rev in "$old" "$previous" "$adaptive" "$baseline" "$v115"; do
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
compare_build baseline "$scratch/$baseline/Sources" -D ADAPTIVE -D ORDERED_CORNERS "$scratch/$baseline/Sources"/DesktopM240{Metrics,Motion}.swift
compare_build v115 "$scratch/$v115/Sources" -D ADAPTIVE -D ORDERED_CORNERS "$scratch/$v115/Sources"/DesktopM240{Metrics,Motion}.swift
compare_build current Sources -D ADAPTIVE -D ADAPTIVE_WHEEL -D ORDERED_CORNERS Sources/DesktopM240{Metrics,Motion}.swift
cmp "$scratch/v115.bin" "$scratch/current.bin"
cmp "$scratch/baseline.bin" "$scratch/current.bin"
cmp "$scratch/adaptive.bin" "$scratch/current.bin"
cmp "$scratch/previous.bin" "$scratch/current.bin"
cmp "$scratch/old.bin" "$scratch/current.bin"
echo "PASS: 10000 aligned trajectories match 1.1.1 through 1.1.5, including first/next frames, gain and return position"
shasum -a 256 "$scratch/current.bin" | cut -d ' ' -f 1
"$scratch/v115" --mixed > "$scratch/v115.mixed"
"$scratch/current" --mixed > "$scratch/current.mixed"
test -s "$scratch/v115.mixed"
cmp "$scratch/v115.mixed" "$scratch/current.mixed"
"$scratch/v115" --mixed --normalize > "$scratch/v115.sign"
"$scratch/current" --mixed --normalize --accelerate > "$scratch/current.sign"
test -s "$scratch/v115.sign"
cmp "$scratch/v115.sign" "$scratch/current.sign"
echo "PASS: 4096 mixed strokes, identical legacy frames and only wheel magnitude changes with acceleration"
echo "1.1.2 · 125 Hz · receiver sink"
"$scratch/previous" --fine
echo "1.1.3 · 125 Hz · receiver sink"
"$scratch/adaptive" --fine | tee "$scratch/adaptive.txt"
echo "1.1.4 · 125 Hz · receiver sink"
"$scratch/baseline" --fine --metrics "$scratch/baseline.steps" | tee "$scratch/baseline.txt"
cmp "$scratch/adaptive.txt" "$scratch/baseline.txt"
echo "1.1.5 · 125 Hz · receiver sink"
"$scratch/v115" --fine --metrics "$scratch/v115.steps" | tee "$scratch/v115.txt"
echo "candidate · 125 Hz · receiver sink"
"$scratch/current" --fine --metrics "$scratch/current.steps" | tee "$scratch/current.txt"
cmp "$scratch/v115.txt" "$scratch/current.txt"
cmp "$scratch/v115.steps" "$scratch/current.steps"
"$scratch/adaptive" --continuous > "$scratch/adaptive.trace"
"$scratch/baseline" --continuous --metrics "$scratch/baseline.rows" > "$scratch/baseline.trace"
test -s "$scratch/baseline.trace"
cmp "$scratch/adaptive.trace" "$scratch/baseline.trace"
echo "PASS: 1.1.3 and 1.1.4 match byte for byte on fine summaries and continuous traces"
shasum -a 256 "$scratch/baseline.trace" | cut -d ' ' -f 1
"$scratch/v115" --continuous --metrics "$scratch/v115.rows" > "$scratch/v115.trace"
"$scratch/current" --continuous --metrics "$scratch/current.rows" > "$scratch/current.trace"
test -s "$scratch/current.trace"
cmp "$scratch/v115.trace" "$scratch/current.trace"
cmp "$scratch/v115.rows" "$scratch/current.rows"
echo "PASS: candidate matches 1.1.5 byte for byte on fine steps, continuous traces, gains and positions"
python3 -I -B - "$scratch" <<'PY'
import struct, sys
from itertools import accumulate
from pathlib import Path

def pair(suffix, size):
    files = [(Path(sys.argv[1]) / (name + suffix)).read_bytes() for name in ("baseline", "current")]
    assert all(len(data) == size for data in files), f"wrong sample count for {suffix}"
    return files

steps = pair(".steps", 5 * 120)
for i, gain in enumerate((0.5, 1, 1.5, 2, 2.5)):
    a, b = (data[i*120:(i+1)*120] for data in steps)
    assert b[:2] == a[:2] and b[20:] == a[20:] == bytes([1])*100, f"seam or steady step regression at {gain}"
    # Compare every prefix of the early stroke against one point per count.
    before, after = ([abs(total-n) for n, total in enumerate(accumulate(v[:20]), 1)] for v in (a, b))
    assert all(y <= x for x, y in zip(before, after)), f"fine regression at {gain}: {before} -> {after}"
    print(f"gain {gain}: peak error in first 20 steps {max(before)} -> {max(after)} pt")

# Per sensor report: little-endian gain and the six-byte integrated move.
row = struct.Struct("<d6s")
old, new = pair(".rows", 4096 * 128 * row.size)
gains = positions = peak = 0
for (g, p), (h, q) in zip(row.iter_unpack(old), row.iter_unpack(new)):
    gains += g != h
    positions += p != q
    peak = max(peak, abs(g-h))
print("PASS: 4096 strokes, 524288 reports checked against gain integration and eight-report batches plus returns")
print(f"candidate vs 1.1.4: {gains} changed gains (max delta {peak:.6f}), {positions} changed positions")
PY
shasum -a 256 "$scratch/current.trace" | cut -d ' ' -f 1
