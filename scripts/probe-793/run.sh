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
    for check in thunk assume hop; do
      for round in 1 2; do
        echo "== $build $scenario $check #$round"
        perl -e 'alarm 30; exec @ARGV' "$out/$build" "$scenario" "$check" 2>&1 | grep -v "^ *[0-9]* *[A-Za-z]* *0x" | head -30
        echo "   exit ${PIPESTATUS[0]}"
      done
    done
  done
done
echo "== crash on exceptions"
perl -e 'alarm 30; exec @ARGV' "$out/checks" raise thunk -NSApplicationCrashOnExceptions YES 2>&1 | head -15; echo "   exit ${PIPESTATUS[0]}"
for build in checks noflagged; do
  for check in thunk assume hop; do
    echo "== backtrace $build raise $check"
    perl -e 'alarm 90; exec @ARGV' xcrun lldb --batch -o run -k 'bt 20' -k quit -- "$out/$build" raise "$check" 2>&1 | grep -E "stop reason|frame #|check ran|passed|back|end$|exited" | head -30
  done
done
