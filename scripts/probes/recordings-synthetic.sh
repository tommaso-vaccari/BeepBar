#!/bin/bash
# Lists a synthetic Recordings archive (loopback only, no account) for 1, 10 and 50 courses with the
# app's own scripts in a real WKWebView, and prints one JSON line per pass: [--runs N] [--pages N].
# `--typecheck` only checks that it still compiles. It doesn't cover the sign-in entry, so it can't reproduce a stalled Polimi redirect.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/beepbar-recordings-synthetic.XXXXXX")"
trap 'rm -rf "$work"' EXIT
. "$root/scripts/probes/probe-sources.sh"
build=(swiftc -package-name beepbar -module-cache-path "$work/module-cache" -parse-as-library
  "$root/scripts/probes/recordings-synthetic/main.swift" "${core_sources[@]}" -framework WebKit -framework AppKit)
if [ "${1:-}" = --typecheck ]; then "${build[@]}" -typecheck; exit 0; fi
"${build[@]}" -O -o "$work/fixture"
python3 "$root/scripts/probes/recordings-synthetic/fixture.py" "$work/fixture" "$@"
