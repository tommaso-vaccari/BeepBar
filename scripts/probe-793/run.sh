#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")"
sw_vers; swiftc --version
out=$(mktemp -d)
swiftc -swift-version 6 -parse-as-library -O probe.swift -o "$out/checks" || exit 1
swiftc -swift-version 6 -parse-as-library -O -Xfrontend -disable-dynamic-actor-isolation probe.swift -o "$out/noflagged" || exit 1
for build in checks noflagged; do
    echo "== $build: calls into the executor check"
    xcrun otool -tvV "$out/$build" | grep -E "bl?\s.*(swift_task_isCurrentExecutor|checkExpectedExecutor|reportUnexpectedExecutor|checkIsolated)" | awk '{print $NF, $(NF-1)}' | sort | uniq -c
done
for build in checks noflagged; do
  for scenario in control raise after-await; do
    for round in 1 2 3; do
      echo "== $build $scenario hop #$round"
      perl -e 'alarm 30; exec @ARGV' "$out/$build" "$scenario" hop 2>&1 | grep -v "^ *[0-9]* *[A-Za-z]* *0x" | head -30
      echo "   exit ${PIPESTATUS[0]}"
    done
  done
done
