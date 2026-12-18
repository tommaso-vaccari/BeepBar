#!/bin/bash
# Regenerates the Windows icons (tray ICOs, BeepBar.ico, Start/taskbar PNG tiles) from the SVG masters in
# windows/app/BeepBar.App/Assets (macOS only, no third-party tools; outputs are committed).
#   bash scripts/windows/render-icons.sh                    write everything
#   bash scripts/windows/render-icons.sh --check            fail when committed files are stale
#   bash scripts/windows/render-icons.sh --contact-sheet DIR  also write Assets/contact-sheet.png; DIR holds
#                                                           WinTrayIcons.png and WinAppIcon.png (2x design boards)
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
exec /usr/bin/swift "$repo_root/scripts/windows/render-icons.swift" "$repo_root" "$@"
