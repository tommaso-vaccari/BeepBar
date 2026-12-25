#!/bin/bash
# Fails when a build log holds any compiler warning from a Swift file of this checkout (#431).
#
#   scripts/checks/check-warnings.sh <build-log>
#
# A warning is reported only when its file is compiled, so an incremental build shows the warnings
# of what it recompiles. It can't slip through CI: the job fails before it saves the build cache or
# hands on the build products, so the next run compiles that file and sees the warning again.
#
# AppKit callbacks: never silence a warning with `@MainActor` or `MainActor.assumeIsolated`, that
# brings back the crash after the Mac wakes (#30, #241). See Sources/BeepbarApp/App/AppKitMainThread.swift.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ $# != 1 || ! -f "$1" ]]; then
    echo "Usage: $0 <build-log>" >&2
    exit 2
fi
# Only this checkout's own sources (dependencies are not ours to fix), each location and message
# once: a file can be compiled for more than one module.
found=$(sed -E $'s/\x1b\\[[0-9;]*m//g' "$1" | awk -v root="$PWD/" '
    # A warning inside a macro expansion (`#expect`, `@Test`…) names no file on its own line.
    /^macro expansion .*: warning: / && !seen[$0]++ { print }
    index($0, root) == 1 {
        line = substr($0, length(root) + 1)
        if (line ~ /^(Sources|Tests)\/.*\.swift:[0-9]+:[0-9]+: warning: / && !seen[line]++) print line
    }')
if [[ -n "$found" ]]; then
    echo "Compiler warnings are not allowed (#431):" >&2
    printf '%s\n' "$found" | sed 's/^/  /' >&2
    exit 1
fi
echo "No compiler warnings."
