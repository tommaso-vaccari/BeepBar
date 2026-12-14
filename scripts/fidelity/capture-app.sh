#!/bin/bash
# Captures the isolated preview harness for every reachable board into <run>/app/<Board>.png.
# Usage: capture-app.sh [--boards A,B,…] [--out FidelityReports/<run>] [--no-build]
# Needs Screen Recording permission for the terminal running it (screencapture -l).
set -u
. "$(dirname "$0")/lib.sh"
OUT="$FID_ROOT/FidelityReports/latest"; BOARDS=""; BUILD=1
while [ $# -gt 0 ]; do case "$1" in
  --boards) BOARDS="$2"; shift 2;; --out) OUT="$2"; shift 2;; --no-build) BUILD=0; shift;; *) echo "unknown $1" >&2; exit 2;; esac; done
MAP="$FID_ROOT/scripts/fidelity/boards-app.json"
mkdir -p "$OUT/app"
fid_tools || exit 1
[ "$BUILD" = 1 ] && { fid_build || exit 1; }
if [ -z "$BOARDS" ]; then BOARDS="$(json_get "$MAP" "','.join(k for k,v in d['boards'].items() if 'flags' in v)")"; fi
fail=0
for board in ${BOARDS//,/ }; do
  flags="$(json_get "$MAP" "' '.join(d['boards']['$board'].get('flags') or ['MISSING'])" 2>/dev/null)"
  if [ -z "$flags" ] || [ "$flags" = "MISSING" ]; then echo "skip $board (no flags: $(json_get "$MAP" "d['boards'].get('$board',{}).get('missing','unknown board')"))"; continue; fi
  # shellcheck disable=SC2086
  if ! launch_harness $flags; then echo "FAIL $board"; stop_harness; fail=$((fail+1)); continue; fi
  read -r wid x y w h < <("$FID_BIN/winid" "$PID" 5)
  if screencapture -l "$wid" -o -x "$OUT/app/$board.png" 2>"$OUT/.sc.err" && [ -s "$OUT/app/$board.png" ]; then
    echo "ok   $board  window ${w}x${h}"
  else
    echo "FAIL $board: screencapture: $(cat "$OUT/.sc.err")"; fail=$((fail+1))
  fi
  stop_harness
done
rm -f "$OUT/.sc.err"
[ "$fail" = 0 ] || { echo "$fail board(s) failed"; exit 1; }
