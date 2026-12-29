#!/usr/bin/env python3
"""The one release `v<version>` with the Mac DMG and both Windows installers (#945).

The files are built once, on the dev -> main pull request, and published from there (#956): release-pr.yml and
release-build.yml build them without any key, release.yml finds them by git tree on `main`, signs those bytes
and publishes them. Tested by `scripts/test_publish_release.py` against a fake `gh`. Standard library only,
except `sign`, which needs `cryptography`.

Subcommands:

- `version`: the version of the next release, above every released one.
- `notes`: the gates of both changelogs, and the notes of each platform.
- `package`: the manifest of the built files: version, commit, tree, SHA-256.
- `find`: the files already built for this tree and version.
- `sign`: checks the built files against the manifest, signs both appcasts and writes the body.
- `publish`: draft with every file, public and latest in one edit, then the Windows feeds.
"""
from __future__ import annotations

import argparse
import base64
import email.utils
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import tested_tree as tt  # noqa: E402
import windows_release as wr  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]

# Fixed names, so `releases/latest/download/<name>` works for good: installed apps read `appcast.xml` and
# `appcast-windows.xml` there, and public pages link the installers. The DMG was `00-Beepbar.dmg` up to 4.1.0;
# installed Macs take its URL from the appcast, not from its name. `appcast-windows.xml` is also here so that
# a re-run can prove that the public release holds exactly the files this run signed (#823).
DMG = "BeepBar.dmg"
# A copy of the DMG under its old name: the notes of the releases up to 4.1.0, the website and links written by
# others point at `latest/download/00-Beepbar.dmg`. The feed, the README and new notes name only `DMG`; a later
# version may drop it.
DMG_ALIAS = "00-Beepbar.dmg"
MAC_ASSETS = (DMG, DMG_ALIAS, "appcast.xml", "ffmpeg-source.tar.gz")
WINDOWS_ASSETS = (*wr.STABLE_INSTALLERS.values(), wr.STABLE_FFMPEG_SOURCE, wr.FEED_ASSET)
ASSETS = (*MAC_ASSETS, *WINDOWS_ASSETS)
# What the pull request builds: every asset but the DMG's copy and the two appcasts, which hold signatures made
# on `main`.
BUILT = tuple(name for name in ASSETS if name not in (DMG_ALIAS, "appcast.xml", wr.FEED_ASSET))
MANIFEST = "manifest.json"
# What the WinSparkle update test can catch: the paths of this file, plus where the package versions
# (WinSparkle's) and this step live.
UPDATE_TEST_PATHS = ".github/update-test-paths.yml"
UPDATE_TEST_EXTRA = ("windows/app/Directory.Packages.props", "windows/app/BeepBar.App/BeepBar.App.csproj",
                     ".github/workflows/windows-build.yml")
# `v*` releases hold both apps since 4.1.0. `windows-v*` also counts: an earlier stable Windows tag may be left.
# `windows-dev-v*`, the feeds and the frozen `latest` release match neither.
RELEASE_TAG = re.compile(r"(?:windows-)?v(\d+\.\d+\.\d+)")
NO_WINDOWS_CHANGES = "No changes specific to Windows in this version."
IN_SHORT_LIMIT = 200


def released_versions(tags: list[str]) -> list[str]:
    return [match[1] for tag in tags if (match := RELEASE_TAG.fullmatch(tag))]


def require_above(version: str, tags: list[str]) -> None:
    """Sparkle and WinSparkle offer only a higher version."""
    highest = max(released_versions(tags), key=wr.numbers, default=None)
    if highest and wr.numbers(version) <= wr.numbers(highest):
        raise SystemExit(f"version {version} is not above the released {highest}")


def newest_section(changelog: str) -> tuple[str, str] | None:
    """Title and body of the first dated section: `## YYYY-MM-DD`, then anything, such as ` (4.1.1)`."""
    match = re.search(r"^## (\d{4}-\d{2}-\d{2}(?: [^\n]*)?)\n(.*?)(?=^## |\Z)", changelog, re.M | re.S)
    return (match[1], match[2].strip()) if match else None


def anchor(title: str) -> str:
    """The anchor GitHub gives a heading."""
    return re.sub(r"[^\w\- ]", "", title.lower()).replace(" ", "-")


def in_short(name: str, section: tuple[str, str]) -> str:
    """The one sentence of a section's `### In short`: all the release notes say about a platform (Tom,
    2026-12-29: the notes stay short and link the changelog, never the list of changes)."""
    title, body = section
    match = re.match(r"### In short\n(.*?)(?=^#|\n\s*\n|\Z)", body, re.M | re.S)
    sentence = " ".join(match[1].split()) if match else ""
    if not sentence or sentence.startswith("-"):
        raise SystemExit(f'{name}: the section {title} must start with "### In short" and one sentence, not a list')
    if len(sentence) > IN_SHORT_LIMIT:
        raise SystemExit(f'{name}: "### In short" of {title} is {len(sentence)} characters, over {IN_SHORT_LIMIT}')
    return sentence


def platform_notes(name: str, changelog: str, previous: str, repository: str) -> str | None:
    """The gate of a changelog (issue #210): the notes of its newest dated section, or None when that section
    is the last release's, so nothing new was dated since."""
    unreleased = re.search(r"^## Unreleased\n(.*?)(?=^## |\Z)", changelog, re.M | re.S)
    if unreleased and unreleased[1].strip():
        raise SystemExit(f'{name}: "## Unreleased" still has entries; move them under a dated heading')
    section = newest_section(changelog)
    if not section or section == newest_section(previous):
        return None
    # The link of an older release's notes must keep landing on its own section: a second release of one day
    # says its version in the heading, as GitHub gives the first of two equal headings the anchor of both.
    if len(re.findall(rf"^## {re.escape(section[0])}$", changelog, re.M)) > 1:
        raise SystemExit(f'{name}: two sections are headed "## {section[0]}"; add the version, as in "(4.1.1)"')
    return f"{in_short(name, section)} [Full changelog](https://github.com/{repository}/blob/main/{name}#{anchor(section[0])})."


def mac_notes(changelog: str, previous: str, repository: str) -> str:
    # Every release needs its own dated section: otherwise it would publish the last release's notes (#210).
    notes = platform_notes("CHANGELOG.md", changelog, previous, repository)
    if notes is None:
        raise SystemExit("CHANGELOG.md has no dated section newer than the last release's; add one")
    return notes + "\n"


def windows_notes(changelog: str, previous: str, repository: str) -> str:
    """As `mac_notes`, except that a version may have no Windows changes."""
    return (platform_notes("CHANGELOG-windows.md", changelog, previous, repository) or NO_WINDOWS_CHANGES) + "\n"


def release_body(repository: str, version: str, sha: str, mac: str, windows: str) -> str:
    latest = f"https://github.com/{repository}/releases/latest/download"
    assets = f"https://github.com/{repository}/releases/download/v{version}"
    installers = wr.STABLE_INSTALLERS
    return f"""## Download

- [**BeepBar for macOS**]({latest}/{DMG})
- [**BeepBar for Windows x64**]({latest}/{installers['x64']}) (most PCs)
- [**BeepBar for Windows Arm64**]({latest}/{installers['arm64']})

## What’s new in {version}

**macOS:** {mac.strip()}

**Windows:** {windows.strip()}

The apps are not code-signed: see [how to install](https://github.com/{repository}#install) for the first launch.

Found a problem? [Issues](https://github.com/{repository}/issues) and pull requests are welcome.

<sub>Built from commit [`{sha[:7]}`](https://github.com/{repository}/commit/{sha}). Includes [FFmpeg](https://ffmpeg.org/) under the LGPL 2.1 or later; corresponding source and build scripts: [macOS]({assets}/ffmpeg-source.tar.gz), [Windows]({assets}/{wr.STABLE_FFMPEG_SOURCE}).</sub>
"""


def git(*arguments: str) -> str:
    return subprocess.run(["git", *arguments], check=True, stdout=subprocess.PIPE, text=True).stdout


def in_history(commit: str, head: str = "HEAD") -> bool:
    return subprocess.run(["git", "merge-base", "--is-ancestor", commit, head], stderr=subprocess.DEVNULL).returncode == 0


def marketing_version(project: str) -> str:
    """MAJOR.MINOR of the Xcode project. Read from the file so that Linux, which has no xcodebuild, computes
    the same number as the Mac that builds (the build checks the app's version against it)."""
    found = set(re.findall(r"\bMARKETING_VERSION = ([^;]+);", project))
    if len(found) != 1:
        raise SystemExit(f"expected one MARKETING_VERSION in the Xcode project, found {sorted(found)}")
    return found.pop().strip().strip('"')


def next_version(base: str, tags: list[str], head_tags: list[str]) -> str:
    """The version after the last `v*` release (build-version.sh). Fails closed rather than publish a version
    twice: no previous tag (tags not fetched), this commit already released, or a number not above all."""
    released = [tag for tag in tags if re.fullmatch(r"v\d+\.\d+\.\d+", tag)]
    if not released:
        raise SystemExit("no previous v* release tag found")
    if taken := [tag for tag in head_tags if tag in released]:
        raise SystemExit(f"this commit is already released as {', '.join(taken)}")
    previous = max(released, key=lambda tag: wr.numbers(tag[1:]))
    result = subprocess.run(["sh", str(ROOT / "scripts/release/build-version.sh"), base, previous],
                            stdout=subprocess.PIPE, text=True)
    if result.returncode:
        raise SystemExit(result.returncode)
    version = result.stdout.strip()
    require_above(version, tags)
    return version


def current_version(head: str = "HEAD") -> str:
    project = read(str(ROOT / "Beepbar.xcodeproj/project.pbxproj"))
    return next_version(marketing_version(project), git("tag", "--list").split(), git("tag", "--points-at", head).split())


def previous_file(name: str) -> str:
    """`name` as the last release had it, or nothing."""
    tags = [tag for tag in git("tag", "--list", "v[0-9]*", "--sort=-v:refname").split()]
    if not tags:
        return ""
    result = subprocess.run(["git", "show", f"{tags[0]}:{name}"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return "" if result.returncode else result.stdout


def check_changelogs() -> None:
    """The `### In short` gate before the release pull request (script-tests.sh, so the dev gate too): a dated
    section that no release holds yet must have it. Entries under Unreleased are work in progress."""
    if not git("tag", "--list", "v[0-9]*").split():
        print("::warning::no release tags here: cannot tell which changelog sections are released")
        return
    for name in ("CHANGELOG.md", "CHANGELOG-windows.md"):
        section = newest_section(read(str(ROOT / name)))
        if section and section != newest_section(previous_file(name)):
            in_short(name, section)


def changelog_notes(repository: str) -> tuple[str, str]:
    """The notes of macOS and Windows; both changelog gates."""
    mac, windows = (notes(read(str(ROOT / name)), previous_file(name), repository)
                    for name, notes in (("CHANGELOG.md", mac_notes), ("CHANGELOG-windows.md", windows_notes)))
    return mac, windows


def path_pattern(glob: str) -> re.Pattern:
    """A GitHub path filter as a regular expression: `**` crosses folders, `*` does not."""
    parts = re.split(r"(\*\*/|\*\*|\*)", glob)
    return re.compile("".join({"**/": "(?:.*/)?", "**": ".*", "*": "[^/]*"}.get(part, re.escape(part)) for part in parts))


def update_test_paths(text: str) -> list[str]:
    paths = re.findall(r"^  - '([^']+)'$", text, re.M)
    if not paths:
        raise SystemExit(f"no paths in {UPDATE_TEST_PATHS}")
    return [*paths, *UPDATE_TEST_EXTRA]


def touches_updates(changed: list[str], globs: list[str]) -> bool:
    included = [path_pattern(glob) for glob in globs if not glob.startswith("!")]
    excluded = [path_pattern(glob[1:]) for glob in globs if glob.startswith("!")]
    return any(any(p.fullmatch(path) for p in included) and not any(p.fullmatch(path) for p in excluded)
               for path in changed)


def update_test_needed(run=git) -> bool:
    """Whether the Windows builds of a release must also update through WinSparkle (#956): something it can
    catch changed since the last release. No previous release, or any doubt, runs it."""
    try:
        tags = run("tag", "--list", "v[0-9]*", "--sort=-v:refname").split()
        if not tags:
            return True
        # Both names of a rename: without it, a file moved out of these paths would not show.
        changed = run("diff", "--name-only", "--no-renames", tags[0], "HEAD").splitlines()
        return touches_updates(changed, update_test_paths(read(str(ROOT / UPDATE_TEST_PATHS))))
    except (Exception, SystemExit) as error:
        print(f"::warning::cannot tell whether the updater changed ({error}): running the update test")
        return True


def artifact_name(tree: str, version: str) -> str:
    """By files and number: a release published since the build changes the number the files carry."""
    return f"build-{tree}-{version}"


def sha256(path: Path) -> str:
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def require_files(directory: Path, names: tuple[str, ...]) -> None:
    present = {path.name for path in directory.iterdir()}
    if present != set(names):
        raise SystemExit(f"{directory}: missing {sorted(set(names) - present)}, unexpected {sorted(present - set(names))}")
    if empty := [name for name in names if not (directory / name).stat().st_size]:
        raise SystemExit(f"{directory}: empty {empty}")


def package(directory: Path, version: str, commit: str, tree: str) -> None:
    require_files(directory, BUILT)
    manifest = {"version": version, "commit": commit, "tree": tree,
                "sha256": {name: sha256(directory / name) for name in BUILT}}
    (directory / MANIFEST).write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def check_package(directory: Path, version: str, tree: str, known_commit) -> dict:
    """The manifest of built files that may be released as `version` from `tree`."""
    require_files(directory, (*BUILT, MANIFEST))
    manifest = json.loads((directory / MANIFEST).read_text(encoding="utf-8"))
    if manifest["version"] != version:
        raise SystemExit(f"the files were built as {manifest['version']}, this release is {version}")
    if manifest["tree"] != tree:
        raise SystemExit("the files were built from other sources than this commit")
    if not known_commit(manifest["commit"]):
        raise SystemExit(f"the files were built from {manifest['commit']}, which is not in the history of this commit")
    if changed := [name for name in BUILT if manifest["sha256"].get(name) != sha256(directory / name)]:
        raise SystemExit(f"not the bytes the build recorded: {', '.join(changed)}")
    return manifest


def mac_appcast(repository: str, version: str, signature: str, length: int, pubdate: str) -> str:
    """The Sparkle feed installed Macs read. Never add `sparkle:releaseNotesLink`: the description links the
    changelog, which Sparkle renders as Markdown."""
    url = f"https://github.com/{repository}/releases/download/v{version}/{DMG}"
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>BeepBar</title>
    <item>
      <title>BeepBar {version}</title>
      <pubDate>{pubdate}</pubDate>
      <sparkle:version>{version}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown"><![CDATA[[View the changelog](https://github.com/{repository}/blob/main/CHANGELOG.md)]]></description>
      <enclosure url="{url}" sparkle:version="{version}" sparkle:edSignature="{signature}" length="{length}" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
"""


def sign(built: Path, assets: Path, repository: str, version: str, key_env: str | None) -> None:
    """Writes the assets of a release from checked built files: the same bytes, plus the two appcasts signed
    with the EdDSA key in `key_env` (an ephemeral one for a dry run). The apps are not signed again."""
    assets.mkdir(parents=True)
    for name in BUILT:
        shutil.copyfile(built / name, assets / name)
    shutil.copyfile(built / DMG, assets / DMG_ALIAS)
    if key_env:
        encoded = os.environ.get(key_env, "")
        if not encoded.strip():
            raise SystemExit(f"{key_env} is empty: set the repository secret (windows/release/README.md)")
    else:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        print("warning: signing with an ephemeral key; these appcasts must not be published", file=sys.stderr)
        encoded = base64.b64encode(Ed25519PrivateKey.generate().private_bytes_raw()).decode()
    key = wr.private_key(encoded)
    public = wr.public_base64(key)
    if key_env and public != wr.published_public_key(ROOT / "App/Info.plist"):
        raise SystemExit(f"{key_env} does not match SUPublicEDKey in App/Info.plist")
    dmg = assets / DMG
    signature = base64.b64encode(key.sign(dmg.read_bytes())).decode()
    wr.verify(public, dmg, signature)
    pubdate = email.utils.formatdate(usegmt=True).replace("GMT", "+0000")
    (assets / "appcast.xml").write_text(mac_appcast(repository, version, signature, dmg.stat().st_size, pubdate), encoding="utf-8")
    # The Windows feed goes through the same code as the test builds, with the same key.
    os.environ["BEEPBAR_SIGNING_KEY"] = encoded
    try:
        wr.main(["appcast", "--version", version, "--tag", f"v{version}", "--repository", repository,
                 "--output", str(assets / wr.FEED_ASSET), "--installer-arguments", "/passive",
                 *(["--key-env", "BEEPBAR_SIGNING_KEY"] if key_env else []),
                 *(a for arch, name in wr.STABLE_INSTALLERS.items() for a in ("--archive", f"{arch}={assets / name}"))])
    finally:
        del os.environ["BEEPBAR_SIGNING_KEY"]


def find(api, repository: str, tree: str, version: str, known_commit, required: bool) -> str:
    """The run of the release PR that holds this release's files, or "" to build them. On a push to `main`
    they are `required`: nothing is compiled there. An API error stops; it never counts as "not built"."""
    name = artifact_name(tree, version)
    try:
        run = tt.build_run(api, repository, name, known_commit)
    except Exception as error:
        raise SystemExit(f"::error::cannot ask GitHub for the built files ({type(error).__name__}: {error}). Re-run this job.")
    if not run and required:
        raise SystemExit(f"::error::no green release PR run holds {name}: the PR was merged without its files, they expired "
                         "after 30 days, or a release published since changed the version. To build and release this "
                         "commit: Actions > CI > Run workflow on main, with release ticked.")
    return run or ""


def check_assets(directory: Path) -> None:
    require_files(directory, ASSETS)


def github(*arguments: str) -> str:
    return subprocess.run(["gh", *arguments], check=True, stdout=subprocess.PIPE, text=True).stdout


def publish(gh, repository: str, version: str, sha: str, directory: Path, notes: Path) -> None:
    """Safe to run again at any point. Nothing is public until the one edit that also marks the release
    latest; a public release is never written to again; the old feeds only move up."""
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
        # A re-run after a failure past publication: only the old feeds are left, and only if the public
        # release holds exactly the files this run's appcasts sign (#823).
        print(f"::notice::{tag} is already public: only the old feeds are updated")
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

    # Windows apps from 4.1.1 read the feed of the latest release (#976). 4.1.0 and the test builds installed
    # before then read a feed release of their own: those move only now that the files are public, and are
    # never created, so deleting one retires it for good.
    exists = {r["tag_name"] for r in releases()}
    with tempfile.TemporaryDirectory() as tmp:
        current: dict[str, str | None] = {}
        for feed in (wr.OLD_FEED, wr.OLD_TEST_FEED):
            if feed not in exists:
                continue
            current[feed] = None
            if wr.FEED_ASSET in asset_names(feed):
                path = Path(tmp, f"{feed}.xml")
                gh("release", "download", feed, *repo, "--pattern", wr.FEED_ASSET, "--output", str(path))
                current[feed] = wr.feed_version(path)
    for feed in wr.feed_targets(version, current):
        gh("release", "upload", feed, *repo, "--clobber", str(directory / wr.FEED_ASSET))
    # Every Mac reads `releases/latest/download/appcast.xml`.
    if (now := latest()) != expected_latest:
        raise SystemExit(f"the latest release is {now}, expected {expected_latest}: mark the newest v* release as latest")


def read(path: str | None) -> str:
    return Path(path).read_text(encoding="utf-8") if path and Path(path).is_file() else ""


def output(**values: str) -> None:
    lines = "".join(f"{key}={value}\n" for key, value in values.items())
    print(lines, end="")
    if path := os.environ.get("GITHUB_OUTPUT"):
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(lines)


def run_version(args: argparse.Namespace) -> None:
    version = current_version()
    tree = tt.tree()
    output(version=version, tree=tree, commit=git("rev-parse", "HEAD").strip(), artifact=artifact_name(tree, version),
           update_test=json.dumps(update_test_needed()))


def run_notes(args: argparse.Namespace) -> None:
    try:
        mac, windows = changelog_notes(args.repository)
    except SystemExit:
        if not args.lenient:
            raise
        print("::warning::the changelogs are not ready for a release: placeholder notes")
        mac = windows = "Dry run: no release notes.\n"
    if args.out:
        out = Path(args.out)
        out.mkdir(parents=True, exist_ok=True)
        (out / "mac.md").write_text(mac, encoding="utf-8")
        (out / "windows.md").write_text(windows, encoding="utf-8")


def run_find(args: argparse.Namespace) -> None:
    # On a release PR the merge commit is built from nothing but the head: GitHub would merge other files.
    if args.head != "HEAD" and tt.tree() != git("rev-parse", f"{args.head}^{{tree}}").strip():
        raise SystemExit("::error::main has changes that dev lacks: merge main into dev first")
    version = current_version(args.head)
    tree = tt.tree()
    known = lambda commit: in_history(commit, args.head)
    output(version=version, artifact=artifact_name(tree, version),
           run=find(tt.github, args.repository, tree, version, known, args.required))


def run_sign(args: argparse.Namespace) -> None:
    built, release = Path(args.built), Path(args.release)
    manifest = check_package(built, args.version, tt.tree(), in_history)
    sign(built, release / "assets", args.repository, args.version, args.key_env)
    notes = Path(args.notes)
    (release / "body.md").write_text(release_body(args.repository, args.version, manifest["commit"],
                                                  (notes / "mac.md").read_text(encoding="utf-8"),
                                                  (notes / "windows.md").read_text(encoding="utf-8")), encoding="utf-8")
    check_assets(release / "assets")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    v = commands.add_parser("version", help="print the version, tree, commit and artifact name of the next release")
    v.set_defaults(run=run_version)
    n = commands.add_parser("notes", help="run the changelog gates and write the notes")
    n.add_argument("--repository", required=True)
    n.add_argument("--out", help="folder for mac.md and windows.md")
    n.add_argument("--lenient", action="store_true", help="dry run: placeholder notes instead of failing")
    n.set_defaults(run=run_notes)
    c = commands.add_parser("check-changelogs", help='fail on a new dated section without "### In short"')
    c.set_defaults(run=lambda a: check_changelogs())
    k = commands.add_parser("package", help="write the manifest of the built files")
    for name in ("directory", "version", "commit", "tree"):
        k.add_argument(f"--{name}", required=True)
    k.set_defaults(run=lambda a: package(Path(a.directory), a.version, a.commit, a.tree))
    f = commands.add_parser("find", help="find the run that built the files of this tree and version")
    f.add_argument("--repository", required=True)
    f.add_argument("--head", default="HEAD", help="the PR head, when HEAD is the PR's merge commit")
    f.add_argument("--required", action="store_true", help="fail instead of asking for a build")
    f.set_defaults(run=run_find)
    s = commands.add_parser("sign", help="check the built files, sign both appcasts, write the body")
    s.add_argument("--built", required=True)
    s.add_argument("--release", required=True, help="new folder for assets/ and body.md")
    s.add_argument("--notes", required=True)
    s.add_argument("--repository", required=True)
    s.add_argument("--version", required=True)
    s.add_argument("--key-env", help="environment variable holding the Sparkle private key; omit for a dry run")
    s.set_defaults(run=run_sign)
    p = commands.add_parser("publish", help="publish the release and move the Windows feeds")
    for name in ("repository", "version", "sha", "assets", "notes"):
        p.add_argument(f"--{name}", required=True)
    p.set_defaults(run=lambda a: publish(github, a.repository, a.version, a.sha, Path(a.assets), Path(a.notes)))
    args = parser.parse_args(argv)
    args.run(args)


if __name__ == "__main__":
    main()
