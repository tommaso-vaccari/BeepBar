#!/usr/bin/env python3
"""The one release `v<version>` with the Mac DMG and both Windows installers (#945).

Used by `.github/workflows/release-build.yml` and `release.yml`; tested by `scripts/test_publish_release.py`
against a fake `gh`. Standard library only.

Subcommands:

- `check-version`: the new version is above every released one, under the old tag names too.
- `windows-notes`: the Windows part of the notes, from CHANGELOG-windows.md; the gate of that file.
- `body`: the release body.
- `check-assets`: the folder holds exactly the files of a release.
- `publish`: draft with every file, public and latest in one edit, then the Windows feeds.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import windows_release as wr  # noqa: E402

# Fixed names, so `releases/latest/download/<name>` works for good. `00-Beepbar.dmg` and `appcast.xml` are
# read by installed Macs and must never change. `appcast-windows.xml` is here so that a re-run can prove
# that the public release holds what the feeds are about to offer.
MAC_ASSETS = ("00-Beepbar.dmg", "appcast.xml", "ffmpeg-source.tar.gz")
WINDOWS_ASSETS = (*wr.STABLE_INSTALLERS.values(), wr.STABLE_FFMPEG_SOURCE, wr.FEED_ASSET)
ASSETS = (*MAC_ASSETS, *WINDOWS_ASSETS)
# `windows-v*` are the stable Windows releases up to 4.1.0, `v*` the macOS ones and, since 4.1.1, both.
# `windows-dev-v*`, the feeds and the frozen `latest` release match neither.
RELEASE_TAG = re.compile(r"(?:windows-)?v(\d+\.\d+\.\d+)")
NO_WINDOWS_CHANGES = "No changes specific to Windows in this version."


def released_versions(tags: list[str]) -> list[str]:
    return [match[1] for tag in tags if (match := RELEASE_TAG.fullmatch(tag))]


def require_above(version: str, tags: list[str]) -> None:
    """Sparkle and WinSparkle offer only a higher version."""
    highest = max(released_versions(tags), key=wr.numbers, default=None)
    if highest and wr.numbers(version) <= wr.numbers(highest):
        raise SystemExit(f"version {version} is not above the released {highest}")


def newest_section(changelog: str) -> tuple[str, str] | None:
    """Date and body of the first `## YYYY-MM-DD` section."""
    match = re.search(r"^## (\d{4}-\d{2}-\d{2})\n(.*?)(?=^## |\Z)", changelog, re.M | re.S)
    return (match[1], match[2].strip()) if match else None


def windows_notes(changelog: str, previous: str, repository: str) -> str:
    """The gate of CHANGELOG-windows.md, as `release-notes.sh` is the gate of CHANGELOG.md, except that a
    version may have no Windows changes: then the newest section is the previous release's, or none."""
    unreleased = re.search(r"^## Unreleased\n(.*?)(?=^## |\Z)", changelog, re.M | re.S)
    if unreleased and unreleased[1].strip():
        raise SystemExit('CHANGELOG-windows.md: "## Unreleased" still has entries; move them under a dated heading')
    section = newest_section(changelog)
    if not section or section == newest_section(previous):
        return NO_WINDOWS_CHANGES + "\n"
    date, body = section
    if not body:
        raise SystemExit(f"CHANGELOG-windows.md: the section {date} is empty")
    return f"{body}\n\n[Read the full changelog](https://github.com/{repository}/blob/main/CHANGELOG-windows.md#{date}).\n"


def release_body(repository: str, version: str, sha: str, mac: str, windows: str) -> str:
    latest = f"https://github.com/{repository}/releases/latest/download"
    assets = f"https://github.com/{repository}/releases/download/v{version}"
    installers = wr.STABLE_INSTALLERS
    return f"""[**Download BeepBar for macOS**]({latest}/00-Beepbar.dmg) · [**Windows x64**]({latest}/{installers['x64']}) (most PCs) · [**Windows Arm64**]({latest}/{installers['arm64']})

Built from commit [`{sha}`](https://github.com/{repository}/commit/{sha}). The links above always give the newest release. The Mac app is ad-hoc signed, not notarized, and the Windows installer is not code-signed: see the [README](https://github.com/{repository}#tldr--install) for the first launch.

## macOS: what’s new in BeepBar {version}

{mac.strip()}

## Windows: what’s new in BeepBar {version}

{windows.strip()}

Uninstalling on Windows removes your sign-in from the PC and keeps your settings and your files.

---

Includes [FFmpeg](https://ffmpeg.org/) under the LGPL 2.1 or later. Corresponding source and build scripts: [macOS]({assets}/ffmpeg-source.tar.gz), [Windows]({assets}/{wr.STABLE_FFMPEG_SOURCE}).

Found a problem? [Issues](https://github.com/{repository}/issues) and pull requests are welcome.
"""


def check_assets(directory: Path) -> None:
    present = {path.name for path in directory.iterdir()}
    if present != set(ASSETS):
        raise SystemExit(f"{directory}: missing {sorted(set(ASSETS) - present)}, unexpected {sorted(present - set(ASSETS))}")
    if empty := [name for name in ASSETS if not (directory / name).stat().st_size]:
        raise SystemExit(f"{directory}: empty {empty}")


def github(*arguments: str) -> str:
    return subprocess.run(["gh", *arguments], check=True, stdout=subprocess.PIPE, text=True).stdout


def publish(gh, repository: str, version: str, sha: str, directory: Path, notes: Path) -> None:
    """Safe to run again at any point. Nothing is public until the one edit that also marks the release
    latest; a public release is never written to again; the feeds only move up."""
    check_assets(directory)
    tag = f"v{version}"
    repo = ("--repo", repository)

    def releases() -> list[dict]:
        out = gh("api", "--paginate", f"repos/{repository}/releases?per_page=100", "--jq", ".[] | {id, tag_name, draft}")
        return [json.loads(line) for line in out.splitlines() if line.strip()]

    def latest() -> str:
        return gh("release", "view", *repo, "--json", "tagName", "--jq", ".tagName").strip()

    def asset_names(release: str) -> list[str]:
        return gh("release", "view", release, *repo, "--json", "assets", "--jq", ".assets[].name").split()

    listed = releases()
    if any(r["tag_name"] == tag and not r["draft"] for r in listed):
        # A re-run after a failure past publication: only the feeds are left, and only if the public
        # release holds exactly the files this run's appcasts sign (#823).
        print(f"::notice::{tag} is already public: only the feeds are updated")
        with tempfile.TemporaryDirectory() as downloaded:
            gh("release", "download", tag, *repo, "--dir", downloaded)
            if differences := wr.published_differences(Path(downloaded), directory):
                raise SystemExit(f"the public release differs from this run's files: {', '.join(differences)}. Its assets "
                                 "are never replaced: re-run the failed jobs of the run that published it")
        expected_latest = latest()
    else:
        require_above(version, [r["tag_name"] for r in listed if not r["draft"]])
        # A draft left by a failed attempt has no tag and the same name: the edit below must not publish it.
        for stale in (r for r in listed if r["tag_name"] == tag):
            gh("api", "-X", "DELETE", f"repos/{repository}/releases/{stale['id']}")
        gh("release", "create", tag, *repo, "--target", sha, "--draft", "--latest=false", "--title", tag,
           "--notes-file", str(notes), *(str(directory / name) for name in ASSETS))
        if set(uploaded := asset_names(tag)) != set(ASSETS):
            raise SystemExit(f"the draft {tag} holds {sorted(uploaded)}, expected {sorted(ASSETS)}")
        gh("release", "edit", tag, *repo, "--draft=false", "--prerelease=false", "--latest")
        expected_latest = tag

    # Installed Windows apps read the feeds (4.1.0 too): they move only now that the files are public.
    exists = {r["tag_name"] for r in releases()}
    with tempfile.TemporaryDirectory() as tmp:
        current = {}
        for feed in wr.FEEDS.values():
            if feed in exists and wr.FEED_ASSET in asset_names(feed):
                path = Path(tmp, f"{feed}.xml")
                gh("release", "download", feed, *repo, "--pattern", wr.FEED_ASSET, "--output", str(path))
                current[feed] = wr.feed_version(path)
        targets = wr.feed_targets("stable", version, current)
    if not targets:
        print(f"::warning::the feeds already offer {version} or newer: left as they are")
    for feed in targets:
        if feed not in exists:
            gh("release", "create", feed, *repo, "--target", sha, "--prerelease", "--latest=false",
               "--title", f"Windows update feed ({feed})", "--notes",
               "Read by BeepBar for Windows to find updates. Download the app from the newest release.")
        gh("release", "upload", feed, *repo, "--clobber", str(directory / wr.FEED_ASSET))
    # Every Mac reads `releases/latest/download/appcast.xml`.
    if (now := latest()) != expected_latest:
        raise SystemExit(f"the latest release is {now}, expected {expected_latest}: mark the newest v* release as latest")


def read(path: str | None) -> str:
    return Path(path).read_text(encoding="utf-8") if path and Path(path).is_file() else ""


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    v = commands.add_parser("check-version", help="fail unless the version is above every released tag")
    v.add_argument("version")
    v.add_argument("--tags", required=True, help="file with one tag per line")
    v.set_defaults(run=lambda a: require_above(a.version, read(a.tags).split()))
    w = commands.add_parser("windows-notes", help="print the Windows part of the notes")
    w.add_argument("changelog")
    w.add_argument("previous", nargs="?", help="CHANGELOG-windows.md of the last release, if it had one")
    w.add_argument("--repository", default="tommaso-vaccari/BeepBar")
    w.set_defaults(run=lambda a: print(windows_notes(Path(a.changelog).read_text(encoding="utf-8"), read(a.previous), a.repository), end=""))
    b = commands.add_parser("body", help="print the release body")
    for name in ("repository", "version", "sha", "mac-notes", "windows-notes"):
        b.add_argument(f"--{name}", required=True)
    b.set_defaults(run=lambda a: print(release_body(a.repository, a.version, a.sha, Path(a.mac_notes).read_text(encoding="utf-8"),
                                                    Path(a.windows_notes).read_text(encoding="utf-8")), end=""))
    c = commands.add_parser("check-assets", help="fail unless the folder holds exactly the files of a release")
    c.add_argument("directory")
    c.set_defaults(run=lambda a: check_assets(Path(a.directory)))
    p = commands.add_parser("publish", help="publish the release and move the Windows feeds")
    for name in ("repository", "version", "sha", "assets", "notes"):
        p.add_argument(f"--{name}", required=True)
    p.set_defaults(run=lambda a: publish(github, a.repository, a.version, a.sha, Path(a.assets), Path(a.notes)))
    args = parser.parse_args(argv)
    args.run(args)


if __name__ == "__main__":
    main()
