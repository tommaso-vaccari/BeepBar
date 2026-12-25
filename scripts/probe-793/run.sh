#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")"
sw_vers; swiftc --version
out=$(mktemp -d)
app="$out/Probe.app/Contents"; mkdir -p "$app/MacOS"
printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.probe793</string><key>CFBundleExecutable</key><string>probe</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$app/Info.plist"
swiftc -swift-version 6 -parse-as-library -O probe.swift -o "$app/MacOS/probe" 2>&1 | grep error: && exit 1
run() { perl -e 'alarm 30; exec @ARGV' "$app/MacOS/probe" "$@" 2>&1 | grep -vE "^\s*[0-9]+\s+\S+\s+0x" | grep -E "^  |Exception|rror" | head -25; echo "   exit ${PIPESTATUS[0]}"; }
for hooks in none report uncaught preprocessor; do
  for scenario in job timer event mainasync; do
    echo "== hooks=$hooks $scenario"; run "$scenario" "$hooks"
  done
done
echo "== unified log"
sleep 3
log show --last 3m --info --predicate 'subsystem == "probe793" AND category == "exceptions"' --style compact | cut -c1-600 | head -20
defaults write io.github.probe793 NSApplicationCrashOnExceptions -bool YES
for scenario in job timer event; do echo "== defaults ON $scenario"; run "$scenario" preprocessor; done
echo "== log after a crash"
sleep 3
log show --last 1m --predicate 'subsystem == "probe793" AND category == "exceptions"' --style compact | cut -c1-300 | tail -5
defaults delete io.github.probe793 NSApplicationCrashOnExceptions
echo "== defaults removed job"; run job none
