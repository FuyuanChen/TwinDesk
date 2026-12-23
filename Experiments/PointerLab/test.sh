#!/bin/bash
# Safe suite. Never tries to seize, hide, post events or request permissions.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$#" == 0 || ( "$#" == 1 && "$1" == --window ) ]] || { echo "Usage: ./test.sh [--window]"; exit 64; }
echo "Pointer Lab / $(sw_vers -productVersion) $(sw_vers -buildVersion) $(uname -m) / $(date '+%Y-%m-%d %H:%M:%S %Z')"
xcrun swiftc --version | head -n 1
bash build.sh
swift=(xcrun swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$PWD/build/cache")
for flags in -Onone -O -sanitize=address; do
    echo "=== Pure model, $flags ==="
    "${swift[@]}" "$flags" Sources/Core.swift Tests/CoreTests.swift -o build/CoreTests
    build/CoreTests
done
echo '=== Runtime fixtures ==='
"${swift[@]}" -O Sources/{Core,Hardware,Runtime,ReceiverPanel}.swift Tests/RuntimeTests.swift -o build/RuntimeTests
build/RuntimeTests
"${swift[@]}" -O Sources/ReceiverPanel.swift Tests/PanelTests.swift -o build/PanelTests
build/PanelTests build/Preview.png
bin="build/Pointer Lab.app/Contents/MacOS/HIDProbe"
bad_arguments() {
    rc=0
    "$bin" "$@" >/dev/null || rc=$?
    [[ "$rc" == 64 ]] || { echo "Expected 64, got $rc"; exit 1; }
}
bad_arguments seize 0 now 1 none
bad_arguments seize 0xZZ left 1 none
bad_arguments seize 1 left 11 none
bad_arguments seize 1 right 0 none
bad_arguments seize 1 auto 1 none
bad_arguments seize 1 now 1 invalid
echo 'PASS: 6 invalid argument sets refused before any device lookup'
"$bin" watchdog-test
echo '=== Read-only inventory: ordinary and sandboxed builds ==='
bash Tools/sandbox-check.sh
echo '=== Ordinary app via LaunchServices ==='
bash probe.sh inventory
bash probe.sh watchdog-test
# An impossible ID exercises the real worker and stops before it could open a service.
rc=0
bash probe.sh seize 0xffffffffffffffff now 1 none >build/missing-id.log || rc=$?
cat build/missing-id.log
[[ "$rc" == 77 ]] && grep -qx 'STOP id not present' build/missing-id.log || exit 1
echo 'PASS: nonexistent device ID rejected in supervised application'
if [[ "${1:-}" == --window ]]; then
    "${swift[@]}" -O -parse-as-library Tests/FocusWitness.swift -o build/FocusWitness
    build/FocusWitness
else
    echo 'SKIP: visible panel (use --window to opt in)'
fi
echo '=== Optional CoreHID capability, no activation, no reports ==='
rc=0
bash Tools/virtual-fixture.sh --mouse || rc=$?
if [[ "$rc" != 0 && "$rc" != 77 ]]; then exit "$rc"; fi
echo "virtual_capability_exit=$rc"
echo 'PASS: local suite complete. SKIP: physical seize, visible system arrow, selection color, real release and two-Mac transport.'
