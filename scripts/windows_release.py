#!/usr/bin/env python3
"""Windows release tooling: stage the Core next to the app, sign the MSI, write the WinSparkle appcast.

Used by `.github/workflows/windows-build.yml` and `windows-release.yml`; tested by `scripts/test_windows_release.py`.

Subcommands:

- `stage` (Windows only): copies `BeepbarCore.dll` and every DLL it needs at run time into a published
  app folder, for the installer. Dependencies are found by reading the PE import tables, recursively. A DLL
  found in one of the given build/runtime folders is bundled; one that only Windows provides is left out;
  anything else fails the build rather than ship an app that cannot load on a clean machine. The MSVC
  runtime is copied app-local from the Visual Studio redist folder (Microsoft allows this for
  `vcruntime140*`/`msvcp140*`), never from `System32`, so the arm64 bundle cannot pick up an x64
  copy. Every bundled DLL must match the requested machine type.
- `appcast`: signs each archive with the Sparkle EdDSA key and writes `appcast-windows.xml`.
- `check-published`: a re-run finds its release already public and may only move the feeds (#823).
- `matrix`, `stable-names`, `dev-version`, `feed-url`, `feed-targets`, `prune`: the decisions of the two
  release channels (stable from `main`, test builds from `dev`), kept here so they are tested without GitHub.

Signing reuses the macOS Sparkle key (secret `SPARKLE_PRIVATE_KEY`, the base64 private key
exported by Sparkle's `generate_keys -x`). Before signing, the public key derived from it must
equal `SUPublicEDKey` in `App/Info.plist`: a wrong or rotated secret fails here instead of
publishing updates no installed app would accept. WinSparkle (0.9.0 and later) verifies the
same Ed25519 signature over the file's bytes as Sparkle, so the Windows shell embeds the same
public key. Without `--key-env`, an ephemeral key signs (dry runs and PR checks): the output is
complete and verifiable but must never be published, and the workflow only publishes with the
real key.
"""
from __future__ import annotations

import argparse
import base64
import email.utils
import filecmp
import json
import os
import plistlib
import re
import shutil
import struct
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

MACHINES = {"x64": 0x8664, "arm64": 0xAA64}
# Shipped app-local from the Visual Studio redist folder.
VC_RUNTIME = re.compile(r"^(vcruntime140(_\d+)?|msvcp140(_\w+)?|concrt140)\.dll$", re.I)
# Debug CRTs and Visual Studio-only runtimes: a build runner's System32 has them, a user's
# Windows does not, so an import of one must fail rather than be skipped as "part of Windows".
NOT_ON_CLEAN_WINDOWS = re.compile(r"^(vcruntime140(_\d+)?d|msvcp140(_\w+)?d|concrt140d|ucrtbased|vcomp140d?|vccorlib140d?)\.dll$", re.I)
# API sets are resolved by the Windows loader, never real files to ship.
API_SET = re.compile(r"^(api|ext)-ms-", re.I)
VERSION = re.compile(r"^\d+\.\d+\.\d+$")
# The two channels (#475, #440 D4). `dev` publishes test builds; its tags (`windows-dev-v*`) and its feed have
# their own prefix, so they never reach the stable feed or the `v*` lookup that numbers releases. Stable
# installers are assets of the release `v<version>`, beside the Mac DMG (#945).
FEEDS = {"stable": "windows-feed", "dev": "windows-dev-feed"}
FEED_ASSET = "appcast-windows.xml"
# Without the version, so that `releases/latest/download/<name>` works for good. The appcast still points
# to the versioned URL. The ffmpeg source is not the Mac's (other build script), which keeps its name.
STABLE_INSTALLERS = {arch: f"BeepBar-windows-{arch}.msi" for arch in MACHINES}
STABLE_FFMPEG_SOURCE = "ffmpeg-source-windows.tar.gz"
# The runner of each architecture, as in windows-installer.yml.
RUNNERS = {"x64": ("windows-2022", "amd64"), "arm64": ("windows-11-arm", "arm64")}
# Only tags this exact are ever deleted: not the feed, not a stable release, not a macOS one.
DEV_TAG = re.compile(r"windows-dev-v(0\.\d+\.\d+)")
KEPT_DEV_RELEASES = 5
# Windows 11 22H2, the app's TargetPlatformMinVersion. WinSparkle compares the build since 0.8.2.
MINIMUM_WINDOWS = "10.0.22621"


class PEError(Exception):
    pass


def pe_info(data: bytes) -> tuple[int, list[str]]:
    """Returns the machine type and the DLL names imported (normal and delay-load) by a PE image."""
    if data[:2] != b"MZ" or len(data) < 0x40:
        raise PEError("not a PE image")
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe:pe + 4] != b"PE\0\0":
        raise PEError("missing PE signature")
    machine, sections, _, _, _, optional_size, _ = struct.unpack_from("<HHIIIHH", data, pe + 4)
    optional = pe + 24
    magic = struct.unpack_from("<H", data, optional)[0]
    directories = optional + {0x10B: 96, 0x20B: 112}.get(magic, -1)
    if directories < optional:
        raise PEError(f"unknown optional header magic {magic:#x}")
    count = struct.unpack_from("<I", data, directories - 4)[0]
    table = optional + optional_size
    spans = [struct.unpack_from("<IIII", data, table + 40 * i + 8) for i in range(sections)]

    def offset(rva: int) -> int:
        for virtual_size, address, raw_size, raw in spans:
            if address <= rva < address + max(virtual_size, raw_size):
                return raw + rva - address
        raise PEError(f"RVA {rva:#x} outside every section")

    def name(rva: int) -> str:
        start = offset(rva)
        return data[start:data.index(b"\0", start)].decode("ascii")

    def directory(index: int) -> int:
        if index >= count:
            return 0
        return struct.unpack_from("<I", data, directories + 8 * index)[0]

    names = []
    if rva := directory(1):  # IMAGE_DIRECTORY_ENTRY_IMPORT, 20-byte descriptors
        at = offset(rva)
        while any(struct.unpack_from("<5I", data, at)):
            names.append(name(struct.unpack_from("<I", data, at + 12)[0]))
            at += 20
    if rva := directory(13):  # IMAGE_DIRECTORY_ENTRY_DELAY_IMPORT, 32-byte descriptors
        at = offset(rva)
        while any(struct.unpack_from("<8I", data, at)):
            if not struct.unpack_from("<I", data, at)[0] & 1:
                # Pre-VC7 descriptors hold VAs, not RVAs; no current linker emits them.
                raise PEError("old-style (VA-based) delay-import descriptor")
            names.append(name(struct.unpack_from("<I", data, at + 4)[0]))
            at += 32
    return machine, names


def find(name: str, folders: list[Path]) -> Path | None:
    """Case-insensitive lookup, as the Windows loader does."""
    for folder in folders:
        if folder.is_dir():
            for entry in folder.iterdir():
                if entry.name.lower() == name.lower() and entry.is_file():
                    return entry
    return None


def resolve(root: Path, search: list[Path], system: Path, redist: Path | None, arch: str) -> dict[str, Path]:
    """Every DLL `root` needs that Windows does not provide, keyed by lowercase name (root included)."""
    expected = MACHINES[arch]
    bundle: dict[str, Path] = {}
    pending = [root]
    while pending:
        image = pending.pop()
        machine, imports = pe_info(image.read_bytes())
        if machine != expected:
            raise PEError(f"{image.name} is machine {machine:#x}, expected {arch} ({expected:#x})")
        bundle[image.name.lower()] = image
        for dll in imports:
            key = dll.lower()
            if key in bundle or API_SET.match(dll):
                continue
            if NOT_ON_CLEAN_WINDOWS.match(dll):
                raise PEError(f"{dll} (needed by {image.name}) is a debug or Visual Studio-only runtime")
            if VC_RUNTIME.match(dll):
                found = find(dll, [redist] if redist else [])
                if not found:
                    raise PEError(f"{dll} (needed by {image.name}) not found in the MSVC redist folder {redist}")
            elif not (found := find(dll, search)):
                if find(dll, [system]):
                    continue
                raise PEError(f"{dll} (needed by {image.name}) is neither bundled nor part of Windows")
            pending.append(found)
            bundle[key] = found  # placeholder until visited; the visit re-checks the machine
    return bundle


def stage_runtime(app: Path, build: Path, search: list[Path], system: Path, redist: Path, arch: str) -> list[str]:
    """Copies next to the app everything `BeepbarCore.dll` needs, plus the MSVC runtime any other image
    in the folder imports, so the installed folder runs with nothing but Windows. Returns the names added."""
    # The Core: every import must be bundled or part of Windows.
    wanted = resolve(build / "BeepbarCore.dll", [build, *search], system, redist, arch)
    # The app's own images (.NET, Windows App SDK) load optional Windows DLLs, so only their MSVC runtime
    # imports are followed: the loader would otherwise find those in a build runner's System32 and nowhere else.
    images = [p for p in app.rglob("*") if p.suffix.lower() in (".dll", ".exe") and p.is_file()]
    pending = list(images)
    while pending:
        image = pending.pop()
        for dll in pe_info(image.read_bytes())[1]:
            if NOT_ON_CLEAN_WINDOWS.match(dll):
                raise PEError(f"{dll} (needed by {image.name}) is a debug or Visual Studio-only runtime")
            if not VC_RUNTIME.match(dll) or dll.lower() in wanted or find(dll, [app]):
                continue
            if not (found := find(dll, [redist])):
                raise PEError(f"{dll} (needed by {image.name}) not found in the MSVC redist folder {redist}")
            wanted[dll.lower()] = found
            pending.append(found)
    added = []
    for path in sorted(wanted.values(), key=lambda p: p.name.lower()):
        if existing := find(path.name, [app]):
            # The app already ships the MSVC runtime: keep its copy. Any other clash would silently pick one.
            if not VC_RUNTIME.match(path.name) and existing.read_bytes() != path.read_bytes():
                raise PEError(f"{path.name} exists in {app} with different content")
            continue
        shutil.copyfile(path, app / path.name)
        added.append(path.name)
    return added


def stage(args: argparse.Namespace) -> None:
    added = stage_runtime(Path(args.app_dir), Path(args.build_dir), list(map(Path, args.search)),
                          Path(args.system_dir), Path(args.vc_redist), args.arch)
    print(f"{args.app_dir}: added {', '.join(added)}")


def private_key(encoded: str):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    raw = base64.b64decode(encoded.strip(), validate=True)
    if len(raw) == 96:
        # Sparkle 1.x keys store the expanded secret, which only Sparkle's own sign_update accepts.
        raise SystemExit("SPARKLE_PRIVATE_KEY is a legacy 96-byte Sparkle key; see windows/release/README.md")
    if len(raw) != 32:
        raise SystemExit(f"SPARKLE_PRIVATE_KEY decodes to {len(raw)} bytes, expected a 32-byte Ed25519 seed")
    return Ed25519PrivateKey.from_private_bytes(raw)


def public_base64(key) -> str:
    from cryptography.hazmat.primitives import serialization
    raw = key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    return base64.b64encode(raw).decode()


def published_public_key(plist: Path) -> str:
    with plist.open("rb") as handle:
        return plistlib.load(handle)["SUPublicEDKey"]


def verify(public: str, path: Path, signature: str) -> None:
    """Raises unless `signature` is a valid Ed25519 signature of the file by `public`."""
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    Ed25519PublicKey.from_public_bytes(base64.b64decode(public)).verify(base64.b64decode(signature), path.read_bytes())


def appcast_xml(version: str, items: list[dict], repository: str, pubdate: str, minimum_windows: str = MINIMUM_WINDOWS,
                notes: str | None = None) -> str:
    """One <item> per architecture: WinSparkle keeps only items whose `sparkle:os` matches its
    own DLL's architecture and offers the highest compatible version, whatever the order."""
    # WinSparkle shows release notes as HTML and has no Markdown format, so the feed links to the
    # changelog page instead (the macOS feed keeps its Markdown description; see ci.yml).
    notes = notes or f"https://github.com/{repository}/blob/main/CHANGELOG-windows.md"
    entries = []
    for item in items:
        arguments = ""
        if item.get("installer_arguments"):
            arguments = f" sparkle:installerArguments={quoteattr(item['installer_arguments'])}"
        entries.append(f"""    <item>
      <title>BeepBar {escape(version)} ({item['arch']})</title>
      <pubDate>{pubdate}</pubDate>
      <sparkle:version>{escape(version)}</sparkle:version>
      <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(minimum_windows)}</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>{escape(notes)}</sparkle:releaseNotesLink>
      <enclosure url={quoteattr(item['url'])} sparkle:os="windows-{item['arch']}" sparkle:version="{escape(version)}" sparkle:edSignature="{item['signature']}" length="{item['length']}" type="application/octet-stream"{arguments}/>
    </item>""")
    return ("""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>BeepBar for Windows</title>
""" + "\n".join(entries) + """
  </channel>
</rss>
""")


def appcast(args: argparse.Namespace) -> None:
    if not VERSION.match(args.version):
        raise SystemExit(f"invalid version {args.version!r}, expected MAJOR.MINOR.PATCH")
    if not re.fullmatch(r"\d+\.\d+(\.\d+)?", args.minimum_windows):
        raise SystemExit(f"invalid Windows version {args.minimum_windows!r}, expected MAJOR.MINOR[.BUILD]")
    if args.minimum_windows != MINIMUM_WINDOWS and not args.download_base:
        raise SystemExit("--minimum-windows needs --download-base: only a test feed may offer the update to an older Windows")
    if args.key_env:
        encoded = os.environ.get(args.key_env, "")
        if not encoded.strip():
            raise SystemExit(f"{args.key_env} is empty: set the repository secret (windows/release/README.md)")
        key = private_key(encoded)
        expected = published_public_key(Path(args.info_plist))
        if public_base64(key) != expected:
            raise SystemExit(f"{args.key_env} does not match SUPublicEDKey in {args.info_plist}")
    else:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        print("warning: signing with an ephemeral key; this appcast must not be published", file=sys.stderr)
        key = Ed25519PrivateKey.generate()
    public = public_base64(key)
    items = []
    for spec in args.archive:
        arch, _, file = spec.partition("=")
        if arch not in MACHINES or not file:
            raise SystemExit(f"--archive expects ARCH=PATH with ARCH in {sorted(MACHINES)}, got {spec!r}")
        path = Path(file)
        signature = base64.b64encode(key.sign(path.read_bytes())).decode()
        verify(public, path, signature)
        items.append({
            "arch": arch, "signature": signature, "length": path.stat().st_size,
            "url": f"{args.download_base or f'https://github.com/{args.repository}/releases/download/{args.tag}'}/{path.name}",
            "installer_arguments": args.installer_arguments,
        })
    if len({item["arch"] for item in items}) != len(items):
        raise SystemExit("one archive per architecture")
    pubdate = email.utils.formatdate(usegmt=True).replace("GMT", "+0000")
    Path(args.output).write_text(appcast_xml(args.version, items, args.repository, pubdate, args.minimum_windows, args.notes_url), encoding="utf-8")
    print(f"{args.output}: {len(items)} item(s), public key {public}")


def numbers(version: str) -> tuple[int, ...]:
    if not VERSION.match(version):
        raise SystemExit(f"invalid version {version!r}, expected MAJOR.MINOR.PATCH")
    return tuple(map(int, version.split(".")))


def dev_version(run_number: int) -> str:
    """0.<1 + run // 65536>.<run % 65536>: grows with every run of the workflow, fits the MSI limits
    (major and minor up to 255, build up to 65535; Windows Installer ignores a fourth field) and, with
    major 0, stays below every stable version, which must be 1.0.0 or higher (the workflow checks it).
    Minor starts at 1 so every build is above the 0.0.1 of the upgrade smoke test."""
    minor, patch = divmod(run_number, 65536)
    if run_number < 0 or minor + 1 > 255:
        raise SystemExit(f"run number {run_number} does not fit an MSI version")
    return f"0.{minor + 1}.{patch}"


def stable_names(directory: Path, version: str) -> None:
    """Renames what the builds made to the names of a release; a missing file stops the build."""
    renames = {f"BeepBar-{version}-windows-{arch}.msi": name for arch, name in STABLE_INSTALLERS.items()}
    renames["ffmpeg-source.tar.gz"] = STABLE_FFMPEG_SOURCE
    if missing := [name for name in renames if not (directory / name).is_file()]:
        raise SystemExit(f"{directory}: no {', '.join(missing)}")
    for old, new in renames.items():
        (directory / old).rename(directory / new)


def build_matrix(channel: str, arm64_channel: str | None) -> str:
    """The `matrix` of windows-build.yml. `arm64_channel` is None for an x64-only build."""
    include = []
    for arch, built in (("x64", channel), ("arm64", arm64_channel)):
        if built:
            runner, swift_arch = RUNNERS[arch]
            include.append({"arch": arch, "runner": runner, "swift_arch": swift_arch, "channel": built})
    return json.dumps({"include": include}, separators=(",", ":"))


def feed_url(repository: str, channel: str) -> str:
    return f"https://github.com/{repository}/releases/download/{FEEDS[channel]}/{FEED_ASSET}"


def feed_version(appcast: Path) -> str:
    """The highest version a published feed offers."""
    versions = [element.text or "" for element in ET.parse(appcast).iter("{http://www.andymatuschak.org/xml-namespaces/sparkle}version")]
    if not versions:
        raise SystemExit(f"{appcast}: no sparkle:version")
    return max(versions, key=numbers)


def feed_targets(channel: str, version: str, current: dict[str, str]) -> list[str]:
    """The feeds a publication replaces. `current` maps a feed to the version it offers now, and lacks
    the feeds that do not exist yet. A stable release also replaces the dev feed, so test builds move to
    stable by themselves (the stable MSI reads the stable feed from then on). A feed only moves up: a
    dev build never hides a stable release from the testers, and a re-run of an old run changes nothing."""
    feeds = [FEEDS["stable"], FEEDS["dev"]] if channel == "stable" else [FEEDS["dev"]]
    return [feed for feed in feeds if feed not in current or numbers(version) > numbers(current[feed])]


def prunable(releases: list[dict], version: str, keep: int = KEPT_DEV_RELEASES) -> list[dict]:
    """Old dev releases to delete: published ones beyond the newest `keep`, and drafts left by failed
    publications older than `version`. Releases of any other prefix are never returned."""
    dev = [(numbers(match[1]), release) for release in releases if (match := DEV_TAG.fullmatch(release["tag_name"]))]
    published = sorted((item for item in dev if not item[1]["draft"]), key=lambda item: item[0], reverse=True)
    stale = [item for item in dev if item[1]["draft"] and item[0] < numbers(version)]
    return [release for _, release in published[keep:] + stale]


def published_differences(published: Path, built: Path) -> list[str]:
    """The files of `built` that a public release lacks or holds with other bytes. The appcast signs the
    built files: a feed may point at the release only when there are none."""
    return [path.name for path in sorted(built.iterdir())
            if not (published / path.name).is_file() or not filecmp.cmp(path, published / path.name, shallow=False)]


def check_published(args: argparse.Namespace) -> None:
    built = Path(args.built)
    if not (built / FEED_ASSET).is_file():
        raise SystemExit(f"{built}: no {FEED_ASSET}")
    if differences := published_differences(Path(args.published), built):
        raise SystemExit(f"the public release differs from this run's files: {', '.join(differences)}. "
                         "Its assets are never replaced: re-run the failed jobs of the run that published it, "
                         "or release a new version")


def rename_stable(args: argparse.Namespace) -> None:
    stable_names(Path(args.dir), args.version)


def print_matrix(args: argparse.Namespace) -> None:
    print(build_matrix(args.channel, args.arm64_channel))


def print_dev_version(args: argparse.Namespace) -> None:
    print(dev_version(args.run_number))


def print_feed_url(args: argparse.Namespace) -> None:
    print(feed_url(args.repository, args.channel))


def print_feed_targets(args: argparse.Namespace) -> None:
    current = {}
    for spec in args.current:
        feed, _, file = spec.partition("=")
        current[feed] = feed_version(Path(file))
    for feed in feed_targets(args.channel, args.version, current):
        print(feed)


def print_prunable(args: argparse.Namespace) -> None:
    lines = Path(args.releases).read_text(encoding="utf-8").splitlines()
    for release in prunable([json.loads(line) for line in lines if line.strip()], args.version):
        print(release["id"], release["tag_name"], "draft" if release["draft"] else "published")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    s = commands.add_parser("stage", help="copy the Core and its runtime into a published app folder")
    s.add_argument("--arch", choices=sorted(MACHINES), required=True)
    s.add_argument("--app-dir", required=True, help="the `dotnet publish` folder")
    s.add_argument("--build-dir", required=True, help="the `swift build --show-bin-path` folder")
    s.add_argument("--search", action="append", default=[], help="folder with DLLs to bundle (repeatable)")
    s.add_argument("--vc-redist", required=True, help="the Microsoft.VC*.CRT folder for --arch")
    s.add_argument("--system-dir", default=os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32"))
    s.set_defaults(run=stage)
    a = commands.add_parser("appcast", help="sign archives and write the WinSparkle appcast")
    a.add_argument("--version", required=True)
    a.add_argument("--tag", required=True, help="release tag the archives are published under")
    a.add_argument("--repository", required=True, help="owner/name")
    a.add_argument("--archive", action="append", required=True, help="ARCH=PATH (repeatable)")
    a.add_argument("--key-env", help="environment variable holding the Sparkle private key; omit for an ephemeral key")
    a.add_argument("--info-plist", default=str(Path(__file__).resolve().parents[1] / "App/Info.plist"))
    a.add_argument("--installer-arguments", help="sparkle:installerArguments, once the enclosure is an installer")
    a.add_argument("--download-base", help="URL the archives are served from, for the update test's local feed")
    a.add_argument("--minimum-windows", default=MINIMUM_WINDOWS, help="lower only for the update test, whose runner is Windows Server 2022")
    a.add_argument("--notes-url", help="release notes page of the items; default: CHANGELOG-windows.md on main")
    a.add_argument("--output", required=True)
    a.set_defaults(run=appcast)
    c = commands.add_parser("check-published", help="fail unless a public release holds exactly the built files")
    c.add_argument("--published", required=True, help="folder with the release's downloaded assets")
    c.add_argument("--built", required=True, help="folder with this run's files")
    c.set_defaults(run=check_published)
    n = commands.add_parser("stable-names", help="rename the built files to the names of a release")
    n.add_argument("--dir", required=True)
    n.add_argument("--version", required=True)
    n.set_defaults(run=rename_stable)
    m = commands.add_parser("matrix", help="print the build matrix")
    m.add_argument("--channel", choices=sorted(FEEDS), required=True)
    m.add_argument("--arm64-channel", choices=sorted(FEEDS), help="omit to build x64 only")
    m.set_defaults(run=print_matrix)
    v = commands.add_parser("dev-version", help="print the version of a dev build")
    v.add_argument("--run-number", type=int, required=True)
    v.set_defaults(run=print_dev_version)
    u = commands.add_parser("feed-url", help="print the feed a channel's app reads")
    u.add_argument("--repository", required=True)
    u.add_argument("--channel", choices=sorted(FEEDS), required=True)
    u.set_defaults(run=print_feed_url)
    t = commands.add_parser("feed-targets", help="print the feeds a publication replaces")
    t.add_argument("--channel", choices=sorted(FEEDS), required=True)
    t.add_argument("--version", required=True)
    t.add_argument("--current", action="append", default=[], help="FEED=PATH of an existing feed (repeatable)")
    t.set_defaults(run=print_feed_targets)
    r = commands.add_parser("prune", help="print the old dev releases to delete: id, tag, state")
    r.add_argument("--releases", required=True, help="one JSON object per line: id, tag_name, draft")
    r.add_argument("--version", required=True, help="the version just published")
    r.set_defaults(run=print_prunable)
    args = parser.parse_args(argv)
    args.run(args)


if __name__ == "__main__":
    main()
