#!/bin/bash
# Times the parts of a Play that run without Polimi, against a loopback Webex stand-in (no account,
# no external network): the app's own Webex resolver and transport (player link + stream API), and
# AVPlayer from item creation to the first correct picture at a resume point, in three start
# strategies. Prints one JSON line per scenario and delay: [--runs N] [--delays 0,80] [--resume S].
# Needs ffmpeg for the clip. The Recman archive phase (WKWebView entry and preview page) needs the
# real Polimi site and is not covered; use the Play log line `play: timing …` for that.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/beepbar-playback-synthetic.XXXXXX")"
trap 'rm -rf "$work"' EXIT
core=()
for file in "$root"/Sources/BeepbarCore/Recordings/*.swift; do
  case "$(basename "$file")" in RecmanCourseKey+Course.swift|RecordingsListingCache.swift) ;; *) core+=("$file") ;; esac
done
swiftc -swift-version 6 -module-cache-path "$work/module-cache" -parse-as-library -O \
  "$root/scripts/playback-synthetic/bench.swift" \
  "$root/scripts/playback-synthetic/RemoteContentLinkStub.swift" \
  "${core[@]}" \
  "$root/Sources/BeepbarCore/Localization/AppLanguage.swift" "$root/Sources/BeepbarCore/Performance/PlaybackTimeline.swift" "$root/Sources/BeepbarCore/Performance/PerformanceTrace.swift" \
  "$root/Sources/BeepbarEngine/Platform/EngineClock.swift" \
  "$root/Sources/BeepbarEngine/Platform/EngineLog.swift" \
  "$root/Sources/BeepbarEngine/Recordings/RecmanSession.swift" \
  "$root/Sources/BeepbarEngine/Recordings/RecordingsBrowser.swift" \
  "$root/Sources/BeepbarEngine/Recordings/ScriptedPage.swift" \
  "$root/Sources/BeepbarApp/SystemEngineClock.swift" \
  "$root/Sources/BeepbarApp/RecmanWebSession.swift" \
  "$root/Sources/BeepbarApp/WebexURLSessionTransport.swift" \
  -framework WebKit -framework AVFoundation -framework AppKit -o "$work/bench"
python3 "$root/scripts/playback-synthetic/fixture.py" "$work/bench" "$@"
