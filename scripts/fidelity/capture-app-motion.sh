#!/bin/bash
# Records the harness window at 60 fps around a motion trigger into <run>/app-motion/<Motion>/<ms>.png,
# with ms relative to the trigger (0 = the harness fired the action).
# Usage: capture-app-motion.sh <Motion>[,<Motion>…] [--out FidelityReports/<run>] [--no-build] [--fps 60]
# Needs Screen Recording permission (ScreenCaptureKit). Names come from scripts/fidelity/motions-app.json.
set -u
. "$(dirname "$0")/lib.sh"
OUT="$FID_ROOT/FidelityReports/latest"; BUILD=1; FPS=60; NAMES=""
while [ $# -gt 0 ]; do case "$1" in
  --out) OUT="$2"; shift 2;; --no-build) BUILD=0; shift;; --fps) FPS="$2"; shift 2;;
  -*) echo "unknown $1" >&2; exit 2;; *) NAMES="$1"; shift;; esac; done
MAP="$FID_ROOT/scripts/fidelity/motions-app.json"
REF="$FID_ROOT/scripts/fidelity/motions.json"
[ -n "$NAMES" ] || { echo "usage: capture-app-motion.sh <Motion>[,…] [--out dir]"; json_get "$MAP" "' '.join(k for k,v in d.items() if 'trigger' in v)"; exit 2; }
fid_tools || exit 1
[ "$BUILD" = 1 ] && { fid_build || exit 1; }
for m in ${NAMES//,/ }; do
  flags="$(json_get "$MAP" "' '.join(d['$m']['flags'])" 2>/dev/null)"
  if [ -z "$flags" ]; then echo "skip $m: $(json_get "$MAP" "d.get('$m',{}).get('missing','unknown motion')")"; continue; fi
  trig="$(json_get "$MAP" "d['$m']['trigger']")"
  dur_ms=600; [ -f "$REF" ] && dur_ms="$(json_get "$REF" "d['$m']['duration']" 2>/dev/null || echo 600)"
  delay="${trig##*@}"
  # shellcheck disable=SC2086
  launch_harness --ui-preview --shell-preview $flags --language=it "--trigger=$trig" || { stop_harness; continue; }
  read -r wid x y w h < <("$FID_BIN/winid" "$PID" 5)
  raw="$(mktemp -d)"
  # The trigger fires `delay` s after the window appeared; READY came ~1.2 s after that. Record until it is over.
  rec_s=$(python3 -c "print(max(1.0, $delay - 1.2 + $dur_ms/1000 + 1.0))")
  "$FID_BIN/record" "$wid" "$rec_s" "$raw" "$FPS" > "$raw.log" 2>&1
  t0="$(grep '^t0 ' "$raw.log" | cut -d' ' -f2)"
  trig_t="$(grep 'shell-preview-trigger' "$LOG" | awk '{print $3}' | head -1)"
  dest="$OUT/app-motion/$m"; rm -rf "$dest"; mkdir -p "$dest"
  if [ -z "$t0" ] || [ -z "$trig_t" ]; then echo "FAIL $m: no t0/trigger time ($(tail -2 "$raw.log"))"; stop_harness; continue; fi
  python3 -I - "$raw" "$dest" "$t0" "$trig_t" "$dur_ms" <<'PY'
import os, shutil, sys
raw, dest, t0, trig, dur = sys.argv[1], sys.argv[2], float(sys.argv[3]), float(sys.argv[4]), int(sys.argv[5])
offset = (trig - t0) * 1000  # ms from first frame to the trigger
kept = 0
for f in os.listdir(raw):
    if not f.endswith('.png'): continue
    ms = round(int(f[:-4]) - offset)
    if -100 <= ms <= dur + 200:
        shutil.copy(os.path.join(raw, f), os.path.join(dest, f"{max(ms,0) if ms>=0 else ms}.png")); kept += 1
print(f"kept {kept} frames")
PY
  rm -rf "$raw" "$raw.log"
  echo "ok   $m -> $dest"
  stop_harness
done
