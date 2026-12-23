#!/bin/bash
# Fails when a Swift file prints more compiler warnings in a build log than its entry in
# scripts/warnings-allowlist.txt (a file missing from the list has none allowed) (#431).
#
#   scripts/check-warnings.sh <build-log>            check
#   scripts/check-warnings.sh <build-log> --update   rewrite the list; only from a clean build's log
#
# Works on incremental builds: a recompiled file prints all its warnings again, and a file that was
# not recompiled prints none, so counts are compared per file and a lower count is never an error.
# For the same reason a warning stops being reported once its file has been built: CI fails the build
# step before it saves the build cache, so the next run sees it again.
#
# The app's entries are the `nonisolated` AppKit callbacks of the lecture player and its windows.
# Isolating them silences the compiler but brings back a crash after the Mac wakes (#30, #241). Lower
# a count when you remove a warning; raising one needs a maintainer's decision.
set -euo pipefail
cd "$(dirname "$0")/.."
list=scripts/warnings-allowlist.txt
if [[ $# -lt 1 || $# -gt 2 || ( $# == 2 && "$2" != --update ) || ! -f "$1" ]]; then
    echo "Usage: $0 <build-log> [--update]" >&2
    exit 2
fi
# Only this checkout's own sources, each location and message once: a file can be compiled for more
# than one module, and dependencies are not ours to fix.
found=$(sed -E $'s/\x1b\\[[0-9;]*m//g' "$1" | awk -v root="$PWD/" '
    index($0, root) == 1 {
        line = substr($0, length(root) + 1)
        if (line ~ /^(Sources|Tests)\/.*\.swift:[0-9]+:[0-9]+: warning: / && !seen[line]++) print line
    }')
counts=$(printf '%s\n' "$found" | awk 'NF { sub(/:[0-9]+:[0-9]+: warning: .*/, ""); n[$0]++ } END { for (f in n) print f ":" n[f] }' | LC_ALL=C sort)
if [[ "${2:-}" == --update ]]; then printf '%s\n' "$counts" > "$list"; echo "Updated $list"; exit 0; fi
status=0
while IFS=: read -r file count; do
    [[ -n "$file" ]] || continue
    allowed=$(awk -F: -v f="$file" '$1 == f { print $2 }' "$list")
    if (( count > ${allowed:-0} )); then
        echo "$file: $count compiler warnings, ${allowed:-0} allowed (scripts/warnings-allowlist.txt)" >&2
        printf '%s\n' "$found" | awk -v f="$file:" 'index($0, f) == 1 { print "  " $0 }' >&2
        status=1
    fi
done <<< "$counts"
(( status == 0 )) && echo "Compiler warnings within the allowlist."
exit $status
