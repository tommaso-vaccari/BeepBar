#!/bin/bash
set -euo pipefail
script=$(cd "$(dirname "$0")" && pwd)/check-warnings.sh
tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir scripts
cp "$script" scripts/
printf 'Sources/App/A.swift:2\n' > scripts/warnings-allowlist.txt
check() { bash "$tmp/scripts/check-warnings.sh" "$tmp/log" "$@"; }
# `cd` in the script resolves no links, so the root is spelled as here.
one="$tmp/Sources/App/A.swift:1:2: warning: first"
two="$tmp/Sources/App/A.swift:3:4: warning: second"
# Nothing recompiled, fewer than allowed, exactly as many, repeated, coloured.
: > log; check
printf '%s\n' "$one" > log; check
printf '%s\n' "$one" "$two" "$one" > log; check
printf '\033[1m%s\033[0m\n' "$one" "$two" > log; check
# Notes, snippets, tools and dependencies are not counted.
printf '%s\n' "$one" "$two" '  |   `- warning: second' 'warning: cache is not writable' \
    "$tmp/.build/checkouts/Dep/Sources/Dep/D.swift:1:1: warning: theirs" "$tmp/Sources/App/B.swift:1:1: note: here" > log; check
# One more in a listed file, and one in a file that has none allowed.
printf '%s\n' "$one" "$two" "$tmp/Sources/App/A.swift:5:6: warning: third" > log
if check; then exit 1; fi
printf '%s\n' "$tmp/Tests/New file.swift:1:1: warning: new" > log
if check; then exit 1; fi
check --update
[[ "$(<scripts/warnings-allowlist.txt)" == 'Tests/New file.swift:1' ]]
check
if bash scripts/check-warnings.sh missing-log; then exit 1; fi
echo 'All warning guard tests passed.'
