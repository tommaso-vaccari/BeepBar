#!/bin/bash
# Fails when a test file holds more real-time waits than its entry in scripts/checks/test-waits-allowlist.txt
# (a file missing from the list has none allowed). Counted: Task.sleep, Thread.sleep, usleep,
# asyncAfter, RunLoop run(until:). A test waits for a condition (a gate, a continuation, an injected
# Sleeper), not for the clock; see "Writing tests" in AGENTS.md. Lower a count when you remove a wait;
# `--update` rewrites the list from the current counts.
set -euo pipefail
cd "$(dirname "$0")/../.."
list=scripts/checks/test-waits-allowlist.txt
pattern='Task\.sleep|Thread\.sleep|usleep\(|asyncAfter|RunLoop\.(main|current)\.run\(until'
counts=$(grep -rcE "$pattern" Tests --include='*.swift') || {
    result=$?
    (( result == 1 )) || exit "$result"
}
counts=$(printf '%s\n' "$counts" | awk -F: '$2 > 0 { print $1 ":" $2 }' | LC_ALL=C sort)
base=
if [[ "${1:-}" == --base && $# == 2 ]]; then
    if [[ ! "$2" =~ ^[0-9a-fA-F]{4,64}$ ]] || ! git rev-parse --verify --quiet "$2^{commit}" >/dev/null; then
        echo "Invalid baseline: $2" >&2
        exit 1
    fi
    base=$2
    baseline=$(git grep -cE "$pattern" "$base" -- 'Tests/*.swift') || {
        result=$?
        (( result == 1 )) || exit "$result"
    }
    baseline=$(printf '%s\n' "$baseline" | sed 's/^[^:]*://')
    # A moved file keeps the baseline of its old path: "R<score> TAB old TAB new".
    renames=$(git -c core.quotePath=false diff -M --name-status --diff-filter=R "$base" -- Tests)
elif [[ $# -gt 0 && !( $# == 1 && "$1" == --update ) ]]; then
    echo "Usage: $0 [--update | --base <git-sha>]" >&2
    exit 1
fi
if [[ "${1:-}" == --update ]]; then printf '%s\n' "$counts" > "$list"; echo "Updated $list"; exit 0; fi
status=0
while IFS=: read -r file count; do
    [[ -n "$file" ]] || continue
    allowed=$(awk -F: -v f="$file" '$1 == f { print $2 }' "$list")
    if (( count > ${allowed:-0} )); then
        echo "$file: $count real-time waits, ${allowed:-0} allowed (scripts/checks/test-waits-allowlist.txt)" >&2
        status=1
    fi
    if [[ -n "$base" ]]; then
        was=$(printf '%s\n' "$renames" | awk -F'\t' -v f="$file" '$3 == f { print $2 }')
        old=$(printf '%s\n' "$baseline" | awk -F: -v f="${was:-$file}" '$1 == f { print $2 }')
        old=${old:-0}
        if (( count > old )); then
            echo "$file: $count real-time waits, $old at baseline $base" >&2
            status=1
        fi
    fi
done <<< "$counts"
# A wait for "the next generation" must take it from the snapshot it checked: with a second read, a publish between
# the two is waited for and never comes, and the test hangs until its time limit.
if grep -rnE 'waitForGeneration\([^)]*snapshot\(\)\.generation[[:space:]]*\+' Tests --include='*.swift' >&2; then
    echo "Read one snapshot per turn, as untilSnapshot does." >&2
    status=1
fi
(( status == 0 )) && echo "Test waits within the allowlist."
exit $status
