#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then
  echo 'The reference renderer requires macOS, AppKit, WebKit and the Xcode command line tools.' >&2
  exit 1
fi
CACHE="${TMPDIR:-/tmp}/beepbar-fidelity-reference"
mkdir -p "$CACHE/modules"
SOURCE="$ROOT/scripts/fidelity/reference/render-reference.swift"
KEY="$(shasum -a 256 "$SOURCE" | cut -d ' ' -f 1)"
BIN="$CACHE/render-$KEY"
if [[ ! -x "$BIN" ]]; then
  TEMP="$(mktemp -d "$CACHE/build.XXXXXX")"
  trap 'rm -rf "$TEMP"' EXIT
  swiftc -swift-version 5 -parse-as-library -module-cache-path "$CACHE/modules" "$SOURCE" -o "$TEMP/render"
  mv "$TEMP/render" "$BIN"
  rm -rf "$TEMP"
  trap - EXIT
fi
exec "$BIN" --root "$ROOT" "$@"
