#!/usr/bin/env python3
"""Claude Code PostToolUse hook (Edit|Write|MultiEdit): build what the edit touched, never run tests.

- windows/app/**/*.cs|*.xaml  → incremental `dotnet build` of the solution, then the visual-values lint.
- Sources/<Target>/**/*.swift, Tests/<Target>/**/*.swift → `swift build --target <Target>`.
- Anything else → nothing.

On failure it prints the tail of the output to stderr and exits 2, which Claude Code feeds back to the agent,
so a compile error surfaces on the edit that caused it. Missing tools (no dotnet on macOS, no solution before
#468) are a silent skip, not a failure. See docs/windows/ui-harness-plan.md §4 and
scripts/windows/claude-settings.example.json for the wiring.

Stdlib only. The real waits here are the builds themselves; there is no polling or sleeping.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path, PurePosixPath

ROOT = Path(os.environ.get("CLAUDE_PROJECT_DIR") or Path(__file__).resolve().parents[3])
SOLUTION = "windows/app/BeepBar.sln"
TAIL = 40

# SwiftPM targets that build on each platform (Package.swift). BeepbarApp/Benchmarks are macOS-only.
SWIFT_TARGETS = {
    "win32": {"CSQLite", "CWinHTTP", "CWinFilesystem", "BeepbarCore", "BeepbarEngine", "BeepbarHeadlessSwift",
              "BeepbarCoreTests", "BeepbarEngineTests"},
    "darwin": {"CSQLite", "BeepbarCore", "BeepbarEngine", "BeepbarApp", "BeepbarBenchmarkKit", "BeepbarHeadlessSwift",
               "BeepbarCoreTests", "BeepbarEngineTests", "BeepbarBenchmarkKitTests", "BeepbarAppTests"},
}


def relative(path: str) -> str | None:
    try:
        return Path(path).resolve().relative_to(ROOT.resolve()).as_posix()
    except (ValueError, OSError):
        return None


def commands_for(rel: str, platform: str = sys.platform) -> list[list[str]]:
    p = PurePosixPath(rel)
    if rel.startswith("windows/app/") and p.suffix in (".cs", ".xaml"):
        if "/Theme/" in rel or "/Strings/" in rel:
            return []          # generated; the generator's --check covers it
        cmds = []
        if shutil.which("dotnet") and (ROOT / SOLUTION).exists():
            cmds.append(["dotnet", "build", SOLUTION, "-c", "Debug", "-p:Platform=x64", "--no-restore", "-nologo", "-v", "q"])
        lint = ROOT / "scripts/windows/lint-visual-values.py"
        if lint.exists():
            cmds.append([sys.executable, str(lint)])
        return cmds
    if p.suffix == ".swift" and len(p.parts) >= 3 and p.parts[0] in ("Sources", "Tests"):
        target = p.parts[1]
        if target in SWIFT_TARGETS.get(platform, set()) and shutil.which("swift"):
            return [["swift", "build", "--target", target]]
    return []


def main() -> int:
    try:
        event = json.load(sys.stdin)
    except ValueError:
        return 0
    tool_input = event.get("tool_input") or {}
    path = tool_input.get("file_path") or tool_input.get("path")
    rel = relative(path) if path else None
    if not rel:
        return 0
    for cmd in commands_for(rel):
        proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
        if proc.returncode != 0:
            out = (proc.stdout + proc.stderr).strip().splitlines()
            print(f"post-edit check failed after editing {rel}: {' '.join(cmd)}", file=sys.stderr)
            print("\n".join(out[-TAIL:]), file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
