#!/bin/bash
set -euo pipefail
script=$(cd "$(dirname "$0")" && pwd)/check-warnings.sh
tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir -p scripts/checks
cp "$script" scripts/checks/
check() { bash "$tmp/scripts/checks/check-warnings.sh" "$tmp/log"; }
# `cd` in the script resolves no links, so the root is spelled as here.
# Nothing recompiled; then only notes, snippets, tools and dependencies, which are not counted.
: > log; check
printf '%s\n' '  |   `- warning: snippet' 'warning: cache is not writable' \
    "$tmp/.build/checkouts/Dep/Sources/Dep/D.swift:1:1: warning: theirs" "$tmp/Sources/App/B.swift:1:1: note: here" > log; check
# A single warning fails, in the sources or the tests, coloured or not.
printf '%s\n' "$tmp/Sources/App/A.swift:1:2: warning: first" > log
if check; then exit 1; fi
printf '%s\n' "$tmp/Tests/New file.swift:1:1: warning: new" > log
if check; then exit 1; fi
printf '%s: \033[1;33mwarning: \033[0mcoloured\n' "$tmp/Sources/App/A.swift:1:2" > log
if check; then exit 1; fi
printf '%s\n' 'macro expansion #expect:1:35: warning: redundant' > log
if check; then exit 1; fi
if bash scripts/checks/check-warnings.sh missing-log; then exit 1; fi
echo 'All warning guard tests passed.'
