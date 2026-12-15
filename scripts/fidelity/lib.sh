# Shared helpers for the fidelity scripts (sourced). Isolated preview harness only: never the installed app.
FID_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FID_BIN="$FID_ROOT/.build/fidelity"
HARNESS="$FID_ROOT/.build/debug/BeepbarGlass"

fid_tools() {
  mkdir -p "$FID_BIN"
  for t in winid record; do
    if [ ! -x "$FID_BIN/$t" ] || [ "$FID_ROOT/scripts/fidelity/$t.swift" -nt "$FID_BIN/$t" ]; then
      swiftc -O "$FID_ROOT/scripts/fidelity/$t.swift" -o "$FID_BIN/$t" || return 1
    fi
  done
}

# Builds the isolated harness (glass-linked copy), once per script run.
fid_build() {
  ( cd "$FID_ROOT" && swift build --product Beepbar >&2 \
    && cp .build/debug/Beepbar .build/debug/BeepbarTmp \
    && xcrun vtool -set-build-version macos 14.0 27.2 -replace -output .build/debug/BeepbarGlass .build/debug/BeepbarTmp \
    && codesign --force -s - .build/debug/BeepbarGlass >&2 )
}

# json_get <file> <python expression over d>
json_get() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"; }

# Launches the harness with the flags given as arguments; sets PID and LOG. Waits for READY (up to 40 s).
launch_harness() {
  LOG="$(mktemp)"
  "$HARNESS" "$@" >/dev/null 2>"$LOG" &
  PID=$!
  for _ in $(seq 1 200); do
    if grep -q "shell-preview-ready" "$LOG" 2>/dev/null; then
      # A harness started from a script is not the active app, and an inactive window draws grey traffic
      # lights and flatter materials (glass sheets, sidebar): bring it to the front so captures match the boards.
      osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true" >/dev/null 2>&1 && sleep 0.6
      return 0
    fi
    kill -0 "$PID" 2>/dev/null || { echo "harness exited early:" >&2; tail -5 "$LOG" >&2; return 1; }
    sleep 0.2
  done
  echo "timeout waiting for READY" >&2; return 1
}
stop_harness() { kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; rm -f "$LOG"; }
