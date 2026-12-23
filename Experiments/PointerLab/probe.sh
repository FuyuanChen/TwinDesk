#!/bin/bash
# Launch the independent application through LaunchServices without activating it.
# A terminal is never prompted for input-monitoring access.
set -euo pipefail
cd "$(dirname "$0")"
app="$PWD/build/Pointer Lab.app"
case "${1:-}" in
    inventory|preflight|focus-check|demo|watchdog-test|seize) ;;
    sandbox-inventory)
        [[ "$#" == 2 && ( "$2" == Sandbox || "$2" == SandboxDevices ) ]] || exit 64
        app="$PWD/build/sandbox/$2.app"
        set -- inventory ;;
    *) echo 'Usage: ./probe.sh inventory | preflight | demo | focus-check | watchdog-test | seize ID EDGE SECONDS MODE' >&2; exit 64 ;;
esac
test -x "$app/Contents/MacOS/HIDProbe" || { echo 'Build the application first.' >&2; exit 66; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/pointer-lab.XXXXXXXX")"
trap 'rm -f "$tmp/out" "$tmp/error"; rmdir "$tmp"' EXIT
touch "$tmp/out" "$tmp/error"
/usr/bin/open -g -n --stdout "$tmp/out" --stderr "$tmp/error" "$app" --args "$@"
line=1
for ((i=0;i<400;i++)); do
    while IFS= read -r msg; do
        printf '%s\n' "$msg"
        line=$((line+1))
        if [[ "$msg" =~ ^probe_exit=([0-9]+)$ ]]; then
            exit "${BASH_REMATCH[1]}"
        fi
    done < <(tail -n "+$line" "$tmp/out")
    sleep 0.1
done
echo "No completion result received from the application." >&2
head -c 800 "$tmp/error" >&2
exit 124
