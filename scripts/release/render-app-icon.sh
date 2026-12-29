#!/bin/bash
# Regenerates the AppIcon PNGs from docs/new-ui/design/icons/*.svg (macOS only, no third-party tools).
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
exec /usr/bin/swift "$repo_root/scripts/release/render-app-icon.swift" "$repo_root"
