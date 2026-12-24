#!/bin/bash
# Lists a synthetic Recordings archive (loopback only, no account) for 1, 10 and 50 courses with the
# app's own scripts in a real WKWebView, and prints one JSON line per pass: [--runs N] [--pages N].
# It doesn't cover the sign-in entry, so it can't reproduce a stalled Polimi redirect.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/beepbar-recordings-synthetic.XXXXXX")"
trap 'rm -rf "$work"' EXIT
core=()
for file in "$root"/Sources/BeepbarCore/Recordings/*.swift; do
  [ "$(basename "$file")" = "RecmanCourseKey+Course.swift" ] || core+=("$file")
done
swiftc -module-cache-path "$work/module-cache" -parse-as-library -O "$root/scripts/recordings-synthetic/main.swift" "$root/Sources/BeepbarCore/Filesystem/PrivateFile.swift" "$root/scripts/playback-synthetic/RemoteContentLinkStub.swift" "$root/Sources/BeepbarCore/Localization/AppLanguage.swift" "$root/Sources/BeepbarCore/Performance/PlaybackTimeline.swift" "$root/Sources/BeepbarCore/Performance/PerformanceTrace.swift" "${core[@]}" -framework WebKit -framework AppKit -o "$work/fixture"
python3 "$root/scripts/recordings-synthetic/fixture.py" "$work/fixture" "$@"
