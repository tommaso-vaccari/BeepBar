#!/usr/bin/env python3
"""Claude Code Stop hook: before the agent says "done", show it which checks the current diff needs.

It runs scripts/windows/affected.py on the working tree. When the diff needs commit-level checks and the diff
changed since the last reminder, it blocks the stop once with the list (`{"decision": "block", "reason": …}`),
so the agent runs exactly those checks, or says why it skipped them, and then stops. It never runs a check
itself and never blocks twice for the same diff (state in `.git/beepbar-affected-reminded`), so
conversational turns after the work are not interrupted.

Stdlib only.
"""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(os.environ.get("CLAUDE_PROJECT_DIR") or Path(__file__).resolve().parents[3])
sys.path.insert(0, str(ROOT / "scripts/windows"))

import affected  # noqa: E402


def diff_fingerprint(files: list[str]) -> str:
    h = hashlib.sha256()
    for args in (["diff", "HEAD"], ["rev-parse", "HEAD"]):
        h.update(subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True).stdout)
    for f in files:
        h.update(f.encode())
    return h.hexdigest()


def state_file() -> Path:
    git_dir = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--git-dir"], capture_output=True, text=True).stdout.strip()
    return (ROOT / git_dir if not os.path.isabs(git_dir) else Path(git_dir)) / "beepbar-affected-reminded"


def main() -> int:
    try:
        event = json.load(sys.stdin)
    except ValueError:
        event = {}
    if event.get("stop_hook_active"):
        return 0
    base = os.environ.get("BEEPBAR_AFFECTED_BASE", "origin/windows")
    try:
        files = affected.changed_files(base, committed_only=False)
    except subprocess.CalledProcessError:
        return 0
    result = affected.classify(files)
    if not any(c.level == "commit" for c in result.checks):
        return 0
    fingerprint = diff_fingerprint(files)
    marker = state_file()
    if marker.exists() and marker.read_text().strip() == fingerprint:
        return 0
    marker.write_text(fingerprint)
    reason = ("Before finishing, run the checks this diff needs (or say why you skip one); "
              "do not run anything else:\n" + affected.render(result, summary=True))
    print(json.dumps({"decision": "block", "reason": reason}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
