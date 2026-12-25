#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
app="$out/Probe.app/Contents"; mkdir -p "$app/MacOS"
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.probe793</string><key>CFBundleExecutable</key><string>probe</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>' > "$app/Info.plist"
swiftc -swift-version 6 -parse-as-library -O probe.swift ../../Sources/BeepbarApp/ExceptionLog.swift -o "$app/MacOS/probe" || exit 1
run() { perl -e 'alarm 30; exec @ARGV' "$app/MacOS/probe" "$@" 2>&1 | grep -vE "^\s*[0-9]+\s+\S+\s+0x" | head -12; echo "   exit ${PIPESTATUS[0]}"; }
for s in job timer; do echo "== $s"; run $s; done
defaults write io.github.probe793 NSApplicationCrashOnExceptions -bool YES
echo "== job, crash setting on"; run job
defaults delete io.github.probe793 NSApplicationCrashOnExceptions
sleep 3
echo "== log"
log show --last 2m --predicate 'subsystem == "io.github.tvaccari.beepbar" AND category == "exceptions"' --style compact | cut -c1-900
