#!/usr/bin/env python3
"""Map a diff to the checks it needs (docs/windows/ui-workflow.md, "Test policy").

Usage:
    python scripts/windows/affected.py                 # origin/dev...HEAD plus uncommitted changes
    python scripts/windows/affected.py --base origin/main
    python scripts/windows/affected.py --summary       # short form, used by the Claude Code Stop hook
    python scripts/windows/affected.py --json          # machine-readable
    python scripts/windows/affected.py --files a b c   # classify an explicit list (no git)

The script only reads: it runs `git diff --name-only` and `git status --porcelain`, never a build or a test.
It exits 0 unless git itself fails, so it is safe in a hook.

Levels (the columns of §5):
    commit  run before committing (implementing agent)
    pr      run once before opening the PR (lead agent)
    ci      runs in CI anyway; listed so nobody runs it locally "just in case"

Stdlib only, Python 3.9+ (Windows checkout and macOS).
"""

from __future__ import annotations

import argparse
import fnmatch
import json
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[2]

# Core paths whose bugs can lose or corrupt user files. AGENTS.md "Verification": these need a regression check,
# fault injection when a guarantee cannot otherwise be exercised, the full suite and an independent review.
DATA_SAFETY = [
    "Sources/BeepbarCore/Sync/**",
    "Sources/BeepbarCore/Filesystem/**",
    "Sources/BeepbarCore/Persistence/**",
    "Sources/BeepbarCore/Credentials/**",
    "Sources/CWinFilesystem/**",
    "Tests/SyncOracle/**",
]

# Paths of the Windows Core workflow's `changes` filter (.github/workflows/windows-core.yml), minus the
# engine, ABI and Windows-only paths classified separately below.
CORE = [
    "Sources/BeepbarCore/**",
    "Sources/CSQLite/**",
    "Sources/CWinHTTP/**",
    "Sources/CWinFilesystem/**",
    "Tests/BeepbarCoreTests/**",
    "Tests/SyncOracle/**",
    "Package.swift",
    "Package.resolved",
]
ENGINE = ["Sources/BeepbarEngine/**", "Tests/BeepbarEngineTests/**", "scripts/checks/check-engine-imports.sh"]
ABI = ["Sources/BeepbarHeadless/**", "Sources/BeepbarHeadlessSwift/**", "windows/headless-smoke/**"]
MAC_APP = ["Sources/BeepbarApp/**", "Tests/BeepbarAppTests/**", "Beepbar.xcodeproj/**"]

APP = "windows/app/"
APP_GENERATED = ["windows/app/*/Theme/**", "windows/app/*/Strings/**"]
APP_ASSETS = ["windows/app/*/Assets/**"]
# Files that go through the engine boundary or hold view state rather than drawing pixels.
APP_LOGIC = ["*Interop*", "*Native*", "*/Engine/*", "*/Core/*", "*/Services/*", "*/ViewModels/*", "*ViewModel.cs"]
APP_VIEW = ["*.xaml", "*.xaml.cs", "*/Views/*", "*/Controls/*", "*/Pages/*"]
APP_TESTS = ["windows/app/*Tests*/**"]

DOCS = ["docs/**", "*.md", "LICENSE*", ".github/ISSUE_TEMPLATE/**"]


def match(path: str, patterns: list[str]) -> bool:
    # fnmatch's `*` already crosses `/`, so `a/**` and `a/*` both mean "anything below a".
    return any(fnmatch.fnmatchcase(path, p.replace("**", "*")) for p in patterns)


@dataclass
class Check:
    level: str            # commit | pr | ci
    command: str
    why: str


@dataclass
class Result:
    files: list[str]
    areas: list[str] = field(default_factory=list)
    checks: list[Check] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)

    def add(self, level: str, command: str, why: str) -> None:
        if not any(c.command == command for c in self.checks):
            self.checks.append(Check(level, command, why))

    def area(self, name: str) -> None:
        if name not in self.areas:
            self.areas.append(name)


def suites_for(paths: list[str], test_dir: str, root: Path) -> list[str]:
    """Swift Testing suite names likely to cover the changed files: `FooTests` for `Foo.swift` when that test
    file exists, and any changed test file itself. Missing mappings are reported, not guessed."""
    suites: set[str] = set()
    for p in paths:
        stem = PurePosixPath(p).stem
        if p.startswith(test_dir + "/") and p.endswith(".swift"):
            suites.add(stem)
        elif p.endswith(".swift") and (root / test_dir / f"{stem}Tests.swift").exists():
            suites.add(f"{stem}Tests")
    return sorted(suites)


def boards_for(view_files: list[str], root: Path) -> list[str]:
    """Parity boards whose `page` matches a changed view (HomePage.xaml → page "home")."""
    board_map = root / "scripts/windows/parity-boards.json"
    if not view_files or not board_map.exists():
        return []
    try:
        boards = json.loads(board_map.read_text(encoding="utf-8")).get("boards", {})
    except (OSError, ValueError):
        return []
    stems = set()
    for f in view_files:
        s = PurePosixPath(f).name.split(".")[0].lower()
        for suffix in ("page", "view", "flyout", "dialog", "control"):
            if s.endswith(suffix) and len(s) > len(suffix):
                s = s[: -len(suffix)]
                break
        stems.add(s)
    return sorted(b for b, spec in boards.items() if str(spec.get("page", "")).lower() in stems)


def filter_arg(suites: list[str], fallback: str) -> str:
    return f"swift test --filter '{'|'.join(suites)}'" if suites else f"swift test --filter {fallback}"


def classify(files: list[str], root: Path = ROOT) -> Result:
    r = Result(files=sorted({p.replace("\\", "/") for p in files}))
    f = r.files

    safety = [p for p in f if match(p, DATA_SAFETY)]
    core = [p for p in f if match(p, CORE)]
    engine = [p for p in f if match(p, ENGINE)]
    abi = [p for p in f if match(p, ABI)]
    mac = [p for p in f if match(p, MAC_APP)]
    app = [p for p in f if p.startswith(APP)]
    generated = [p for p in app if match(p, APP_GENERATED)]
    assets = [p for p in app if match(p, APP_ASSETS)]
    app_tests = [p for p in app if match(p, APP_TESTS)]
    app_src = [p for p in app if p not in generated and p not in assets and p not in app_tests and not p.endswith(".md")]
    logic = [p for p in app_src if match(p, APP_LOGIC)]
    views = [p for p in app_src if p not in logic and match(p, APP_VIEW)]
    win_scripts = [p for p in f if p.startswith("scripts/windows/")]
    win_py = [p for p in win_scripts if p.endswith(".py")]
    fidelity = [p for p in f if p.startswith("scripts/fidelity/")]
    workflows = [p for p in f if p.startswith(".github/workflows/") or p == "scripts/ci-local.ps1"]
    known = set(safety + core + engine + abi + mac + app + win_scripts + fidelity + workflows)
    docs = [p for p in f if p not in known and match(p, DOCS)]
    other = [p for p in f if p not in known and p not in docs]

    core_suites = suites_for(core, "Tests/BeepbarCoreTests", root)
    if safety:
        r.area("core-data-safety")
        r.add("commit", filter_arg(core_suites, "<touched suites>"), "targeted suites for the changed Core files")
        r.add("commit", "add or update a regression / fault-injection test for the guarantee you touched",
              "AGENTS.md: data-safety changes need a regression check, fault injection when needed")
        r.add("pr", "./scripts/ci-local.ps1 -Arch x64", "full Core suite once, before the PR")
        r.add("pr", "independent review (second agent or maintainer)", "AGENTS.md: sync, recovery, persisted data")
        r.add("ci", "full gate on dev; before merging, Windows Core by hand on the branch (x64 and arm64)",
              "data-safety: dispatch arm64 by hand before merging")
    elif core:
        r.area("core")
        r.add("commit", filter_arg(core_suites, "<touched suites>"), "targeted Core suites")
        r.add("pr", "./scripts/ci-local.ps1 -Arch x64", "full Core suite once, before the PR")
        r.add("ci", "full gate on dev, after the merge", "shared code goes to dev first (ADR-5)")
    if core and not core_suites:
        r.notes.append("no test file matched the changed Core files by name: pick the suites by hand")

    if engine:
        r.area("engine")
        r.add("commit", filter_arg(suites_for(engine, "Tests/BeepbarEngineTests", root), "BeepbarEngineTests"),
              "targeted engine suites")
        r.add("commit", "bash scripts/checks/check-engine-imports.sh", "the engine must not import platform frameworks")
        r.add("ci", "full gate on dev, after the merge", "shared code goes to dev first (ADR-5)")

    if abi:
        r.area("c-abi")
        r.add("commit", "swift build --product BeepbarCore && python windows/headless-smoke/run.py", "C ABI contract")
        if any(p.endswith(".h") for p in abi):
            r.notes.append("C header changed: update docs/windows-c-api.md in the same PR")

    if mac:
        r.area("mac-app")
        r.notes.append("Mac app files changed: that part is a PR into dev, built and verified on macOS (ADR-5)")

    if generated:
        r.area("app-generated")
        if any("/Theme/" in p for p in generated):
            r.add("commit", "python scripts/windows/gen-tokens.py --check", "Theme/ is generated from win.css")
        if any("/Strings/" in p for p in generated):
            r.add("commit", "python scripts/windows/string-parity.py --check", "Strings/ is generated from the Mac strings")
        r.notes.append("never hand-edit generated Theme/ or Strings/: change the source and regenerate")
    if assets:
        r.area("app-assets")
        r.notes.append("icon assets changed: regenerate with scripts/windows/render-icons.sh (macOS) and review the contact sheet")

    if app_src or app_tests:
        r.area("app")
        r.add("commit", "dotnet build windows/app/BeepBar.sln -p:Platform=x64", "the edit hook already runs it")
    if app_src:
        r.add("commit", "python scripts/windows/lint-visual-values.py", "no hard-coded colours, font sizes or radii")
    if views:
        r.area("app-view")
        boards = boards_for(views, root)
        arg = ",".join(boards) if boards else "<the issue's boards>"
        r.add("commit", f"capture with BeepBar.exe --parity <Board>, then python scripts/windows/parity.py --run <dir> --boards {arg}",
              "views change pixels: compare against the references")
        r.add("pr", "attach the parity report (light and dark) to the PR", "ui-workflow.md: done means a report")
    if logic or app_tests:
        r.area("app-logic")
        r.add("commit", "dotnet test windows/app/BeepBar.sln --filter <Area>", "targeted app tests")
        r.add("pr", "dotnet test windows/app/BeepBar.sln", "full app tests once (fast)")
    if app_src or app_tests:
        r.add("ci", "full gate on dev, after the merge", "app build and tests")

    if win_scripts:
        r.area("windows-scripts")
        tests = set()
        for p in win_py:
            path = PurePosixPath(p)
            if path.name.startswith("test_"):
                tests.add(p)
            elif (root / path.with_name("test_" + path.name)).exists():
                tests.add(str(path.with_name("test_" + path.name)))
        if tests:
            r.add("commit", "python -m unittest " + " ".join(sorted(tests)), "unit tests of the changed scripts")
    if fidelity:
        r.area("reference-renderer")
        r.notes.append("reference renderer changed (macOS): re-render a few Mac and Win boards and diff them against the committed ones")

    if workflows:
        r.area("ci")
        r.notes.append("CI definition changed: PRs run nothing; run the workflow by hand on the branch, or ./scripts/ci-local.ps1")

    if docs and not r.areas:
        r.area("docs")
    if other:
        r.area("other")
        r.notes.append("unclassified, decide by hand: " + ", ".join(other[:8]) + (" …" if len(other) > 8 else ""))
    return r


def git(*args: str) -> list[str]:
    out = subprocess.run(["git", "-C", str(ROOT), *args], check=True, capture_output=True, text=True).stdout
    return [line for line in out.splitlines() if line.strip()]


def changed_files(base: str, committed_only: bool) -> list[str]:
    files = set(git("diff", "--name-only", f"{base}...HEAD"))
    if not committed_only:
        for line in git("status", "--porcelain", "--untracked-files=all"):
            path = line[3:]
            if " -> " in path:          # rename: keep the new name
                path = path.split(" -> ", 1)[1]
            files.add(path.strip('"'))
    return sorted(files)


HEADINGS = {"commit": "Before commit:", "pr": "Before the PR (once):", "ci": "CI runs it (do not run locally):"}


def render(r: Result, summary: bool) -> str:
    if not r.files:
        return "affected: no changes"
    if not r.checks and not r.notes:
        return f"affected: {len(r.files)} file(s) ({', '.join(r.areas)}): no checks needed"
    lines = [f"affected: {len(r.files)} file(s) ({', '.join(r.areas)})"]
    for level in ("commit", "pr", "ci"):
        checks = [c for c in r.checks if c.level == level]
        if checks:
            lines.append(HEADINGS[level])
            lines += [f"  - {c.command}" + ("" if summary else f"    # {c.why}") for c in checks]
    lines += [f"Note: {n}" for n in r.notes]
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Map a diff to the checks it needs.")
    ap.add_argument("--base", default="origin/dev", help="merge base ref (default origin/dev)")
    ap.add_argument("--committed", action="store_true", help="ignore uncommitted and untracked changes")
    ap.add_argument("--files", nargs="*", help="classify these paths instead of asking git")
    ap.add_argument("--summary", action="store_true", help="short output for hooks")
    ap.add_argument("--json", action="store_true", help="JSON output")
    args = ap.parse_args(argv)

    try:
        files = args.files if args.files is not None else changed_files(args.base, args.committed)
    except subprocess.CalledProcessError as e:
        print(f"affected: git failed: {e.stderr.strip()}", file=sys.stderr)
        return 2
    r = classify(files)
    if args.json:
        print(json.dumps({"files": r.files, "areas": r.areas, "notes": r.notes,
                          "checks": [c.__dict__ for c in r.checks]}, indent=2))
    else:
        print(render(r, args.summary))
    return 0


if __name__ == "__main__":
    sys.exit(main())
