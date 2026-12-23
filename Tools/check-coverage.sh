#!/bin/bash
# Collect reproducible, host-only source coverage without installing Xcode or launching App.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-build/test-lab/coverage}"
mkdir -p "$out"
out="$(cd "$out" && pwd -P)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/TwinDeskCoverage.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
sources=(Sources/{USBLink,Model,RememberedPeer,Session,Discovery,Paint}.swift Sources/Desk*.swift)
flags=(-D LAB_TESTING -module-name TwinDeskTests -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos13.0"
    -module-cache-path "${LAB_MODULE_CACHE:-$tmp/cache}" -profile-generate -profile-coverage-mapping -whole-module-optimization -Onone)
binaries=()
export LAB_FLEET_PREVIEWS="$tmp"
collect() {
    local label="${1##*/}"
    label="${label%.swift}"
    echo "Coverage · $label"
    /usr/bin/xcrun swiftc "${flags[@]}" "${sources[@]}" "$1" -o "$tmp/$label"
    shift
    LLVM_PROFILE_FILE="$tmp/$label-%p.profraw" "$tmp/$label" "$@"
    if (( ${#binaries[@]} == 0 )); then binaries+=("$tmp/$label"); else binaries+=(-object "$tmp/$label"); fi
}
for suite in USBLinkTests ModelTests DesktopInputTests DesktopOutputTests DesktopHandoffTests RouteTests \
             DiscoveryTests ReconnectTests LinkTests DesktopLinkTests DeskTests; do
    collect "Tests/$suite.swift"
done
collect Tests/Fleet/Fleet.swift standard
collect Tests/Network/NetworkTests.swift 6
collect Tests/Stress/DesktopStress.swift 1000 34042026
case "${2:-}" in
    --window) collect Tests/ControlWindowTests.swift ;;
    --controls) collect Tests/ControlWindowTests.swift --controls-only ;;
esac
/usr/bin/xcrun llvm-profdata merge -sparse "$tmp"/*.profraw -o "$tmp/coverage.profdata"
args=("${binaries[@]}" -instr-profile="$tmp/coverage.profdata" -ignore-filename-regex='(^|/)Tests/')
/usr/bin/xcrun llvm-cov report "${args[@]}" >"$out/summary.txt"
/usr/bin/xcrun llvm-cov export "${args[@]}" -summary-only >"$out/coverage.json"
/usr/bin/xcrun llvm-cov show "${args[@]}" -format=html -output-dir="$out"
cat "$out/summary.txt"
