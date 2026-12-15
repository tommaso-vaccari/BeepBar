#!/bin/bash
# Renders the BeepBar 4.0 launch image set from the isolated --ui-preview harness (sample data only).
# Usage: docs/new-ui/design/marketing/capture.sh [--stills] [--clips] [--only NAME[,NAME…]] [--langs it,en] [--themes light,dark] [--no-build]
# Output: app/<lang>/<theme>/<name>@2x.png (window with its shadow, transparent background, Retina 2x)
#         clips/<lang>/<theme>/<name>.mp4 and .webm (60 fps, window on a plain backdrop)
# Needs a Retina display, Screen Recording permission and ffmpeg. Other sessions capture too, so every
# capture takes the lock dir $CAPTURE_LOCK (mkdir to take it, rmdir to release it).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../../../../scripts/fidelity/lib.sh"
CAPTURE_LOCK="${CAPTURE_LOCK:-/private/tmp/claude-501/s/772174688346/scratchpad/capture.lock}"
MAP="$HERE/assets.json"
STILLS=0; CLIPS=0; ONLY=""; LANGS="it,en"; THEMES="light,dark"; BUILD=1
while [ $# -gt 0 ]; do case "$1" in
  --stills) STILLS=1; shift;; --clips) CLIPS=1; shift;; --only) ONLY="$2"; shift 2;;
  --langs) LANGS="$2"; shift 2;; --themes) THEMES="$2"; shift 2;; --no-build) BUILD=0; shift;;
  *) echo "unknown $1" >&2; exit 2;; esac; done
[ "$STILLS$CLIPS" = 00 ] && { STILLS=1; CLIPS=1; }
fid_tools || exit 1
CUTOUT="$FID_BIN/panel-cutout"
if [ ! -x "$CUTOUT" ] || [ "$HERE/panel-cutout.swift" -nt "$CUTOUT" ]; then swiftc -O "$HERE/panel-cutout.swift" -o "$CUTOUT" || exit 1; fi
# A window that is not the active app draws grey traffic lights: bring it to the front again and let it settle.
activate() { osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true" >/dev/null 2>&1; sleep 0.8; }
[ "$BUILD" = 1 ] && { fid_build || exit 1; }
NOW="$(json_get "$MAP" "d['sampleNow']")"

take_lock() { until mkdir "$CAPTURE_LOCK" 2>/dev/null; do sleep 1; done; HAVE_LOCK=1; }
drop_lock() { [ "${HAVE_LOCK:-0}" = 1 ] && rmdir "$CAPTURE_LOCK" 2>/dev/null; HAVE_LOCK=0; }
trap 'stop_harness 2>/dev/null; drop_lock' EXIT INT TERM

names() { json_get "$MAP" "' '.join(i['name'] for i in d['$1'] if not '$ONLY' or i['name'] in '$ONLY'.split(','))"; }
field() { json_get "$MAP" "next(i for i in d['$1'] if i['name']=='$2').get('$3', '')"; }
flags_of() { json_get "$MAP" "' '.join(next(i for i in d['$1'] if i['name']=='$2')['flags'])"; }

fail=0
if [ "$STILLS" = 1 ]; then
  for name in $(names stills); do
    flags="$(flags_of stills "$name")"; only_themes="$(json_get "$MAP" "','.join(next(i for i in d['stills'] if i['name']=='$name').get('themes', []))")"
    for lang in ${LANGS//,/ }; do for theme in ${THEMES//,/ }; do
      [ -n "$only_themes" ] && [[ ",$only_themes," != *",$theme,"* ]] && continue
      dark=""; [ "$theme" = dark ] && dark="--appearance=dark"
      out="$HERE/app/$lang/$theme/$name@2x.png"; mkdir -p "$(dirname "$out")"
      take_lock
      # shellcheck disable=SC2086
      if launch_harness --ui-preview --shell-preview "--sample-now=$NOW" "--language=$lang" $dark $flags; then
        activate; read -r wid _ < <("$FID_BIN/winid" "$PID" 5)
        # No -o: keep the window's own shadow on a transparent background.
        if screencapture -l "$wid" -x "$out" && [ -s "$out" ]; then
          # The panel harness draws the panel 24 pt inside a wallpaper window: cut the panel out.
          [[ " $flags " == *" --panel="* ]] && "$CUTOUT" "$out" "$out" "$theme"
          echo "ok   $lang/$theme/$name"; else echo "FAIL $lang/$theme/$name"; fail=$((fail+1)); fi
      else echo "FAIL $lang/$theme/$name (harness)"; fail=$((fail+1)); fi
      stop_harness; drop_lock
    done; done
  done
fi

if [ "$CLIPS" = 1 ]; then
  for name in $(names clips); do
    flags="$(flags_of clips "$name")"; trig="$(field clips "$name" trigger)"; secs="$(field clips "$name" seconds)"
    for lang in ${LANGS//,/ }; do for theme in ${THEMES//,/ }; do
      dark=""; bg="0xECECEF"; [ "$theme" = dark ] && { dark="--appearance=dark"; bg="0x141416"; }
      dest="$HERE/clips/$lang/$theme"; mkdir -p "$dest"; raw="$(mktemp -d)"
      take_lock
      # shellcheck disable=SC2086
      if launch_harness --ui-preview --shell-preview "--sample-now=$NOW" "--language=$lang" $dark $flags "--trigger=$trig"; then
        read -r wid _ < <("$FID_BIN/winid" "$PID" 5)
        "$FID_BIN/record" "$wid" "$secs" "$raw/frames" 60 > "$raw/log" 2>&1
      fi
      stop_harness; drop_lock
      # Resample the timestamped frames (<ms>.png) to a constant 60 fps sequence, then encode.
      if python3 -I - "$raw/frames" "$raw/seq" <<'PY'
import os, sys
src, dst = sys.argv[1], sys.argv[2]
frames = sorted((int(f[:-4]), f) for f in os.listdir(src) if f.endswith('.png'))
if len(frames) < 10: sys.exit(1)
os.makedirs(dst); j = 0
for n in range(int(frames[-1][0] / (1000 / 60)) + 1):
    t = n * 1000 / 60
    while j + 1 < len(frames) and frames[j + 1][0] <= t: j += 1
    os.symlink(os.path.join(src, frames[j][1]), os.path.join(dst, f"{n:05d}.png"))
PY
      then
        # The window on a plain backdrop with a 96 pt margin; even dimensions for yuv420p.
        vf="format=rgba,scale=trunc(iw/2)*2:trunc(ih/2)*2,pad=iw+384:ih+384:192:192:color=black@0,split[a][b];[a]drawbox=c=$bg:t=fill[bg];[bg][b]overlay,format=yuv420p"
        ffmpeg -loglevel error -y -framerate 60 -i "$raw/seq/%05d.png" -vf "$vf" -c:v libx264 -preset slow -crf 16 -movflags +faststart "$dest/$name.mp4" \
          && ffmpeg -loglevel error -y -framerate 60 -i "$raw/seq/%05d.png" -vf "$vf" -c:v libvpx-vp9 -crf 30 -b:v 0 -row-mt 1 "$dest/$name.webm" \
          && echo "ok   clip $lang/$theme/$name" || { echo "FAIL clip $lang/$theme/$name (ffmpeg)"; fail=$((fail+1)); }
      else echo "FAIL clip $lang/$theme/$name (no frames: $(tail -1 "$raw/log" 2>/dev/null))"; fail=$((fail+1)); fi
      rm -rf "$raw"
    done; done
  done
fi
[ "$fail" = 0 ] || { echo "$fail capture(s) failed"; exit 1; }
