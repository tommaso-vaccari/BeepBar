#!/bin/bash
# Times the parts of a Play that run without Polimi, against a loopback Webex stand-in (no account,
# no external network): the app's own Webex resolver and transport (player link + stream API), and
# AVPlayer from item creation to the first correct picture at a resume point, in three start
# strategies. Prints one JSON line per scenario and delay: [--runs N] [--delays 0,80] [--resume S].
# Needs ffmpeg for the clip. The Recman archive phase (WKWebView entry and preview page) needs the
# real Polimi site and is not covered; use the Play log line `play: timing …` for that.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/beepbar-playback-synthetic.XXXXXX")"
trap 'rm -rf "$work"' EXIT
. "$root/scripts/probes/probe-sources.sh"
build=(swiftc -swift-version 6 -package-name beepbar -module-cache-path "$work/module-cache" -parse-as-library
  "$root/scripts/probes/playback-synthetic/bench.swift" "${core_sources[@]}" "${session_sources[@]}"
  -framework WebKit -framework AVFoundation -framework AppKit)
if [ "${1:-}" = --typecheck ]; then "${build[@]}" -typecheck; exit 0; fi
"${build[@]}" -O -o "$work/bench"
python3 "$root/scripts/probes/playback-synthetic/fixture.py" "$work/bench" "$@"
