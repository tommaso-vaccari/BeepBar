#!/usr/bin/env python3
"""Windows release tooling: package the Core DLL, sign it, write the WinSparkle appcast.

Used by `.github/workflows/windows-release.yml`; tested by `scripts/test_windows_release.py`.

Subcommands:

- `package` (Windows only): copies `BeepbarCore.dll`, its import library, the C header and every
  DLL it needs at run time into one zip, so a consumer runs with nothing installed but Windows.
  Dependencies are found by reading the PE import tables, recursively. A DLL found in one of the
  given build/runtime folders is bundled; one that only Windows provides is left out; anything
  else fails the build rather than ship a bundle that cannot load on a clean machine. The MSVC
  runtime is copied app-local from the Visual Studio redist folder (Microsoft allows this for
  `vcruntime140*`/`msvcp140*`), never from `System32`, so the arm64 bundle cannot pick up an x64
  copy. Every bundled DLL must match the requested machine type.
- `stage` (Windows only): copies the same DLLs into a published app folder, for the installer.
- `appcast`: signs each archive with the Sparkle EdDSA key and writes `appcast-windows.xml`.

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
import os
import plistlib
import re
import shutil
import struct
import sys
import zipfile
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
# Swift on Windows supports Windows 10 and later.
MINIMUM_WINDOWS = "10.0"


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


def package(args: argparse.Namespace) -> None:
    repo = Path(__file__).resolve().parents[1]
    build = Path(args.build_dir)
    dll = build / "BeepbarCore.dll"
    lib = build / "BeepbarCore.lib"
    for required in (dll, lib):
        if not required.is_file():
            raise SystemExit(f"missing {required}")
    redist = Path(args.vc_redist) if args.vc_redist else None
    bundle = resolve(dll, [build, *map(Path, args.search)], Path(args.system_dir), redist, args.arch)
    top = f"BeepbarCore-windows-{args.arch}"
    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(bundle.values(), key=lambda p: p.name.lower()):
            archive.write(path, f"{top}/bin/{path.name}")
        archive.write(lib, f"{top}/lib/BeepbarCore.lib")
        archive.write(repo / "Sources/BeepbarHeadless/include/BeepbarHeadless.h", f"{top}/include/BeepbarHeadless.h")
        archive.write(repo / "docs/windows-c-api.md", f"{top}/docs/windows-c-api.md")
        archive.write(repo / "LICENSE", f"{top}/LICENSE")
        archive.write(repo / "windows/release/THIRD_PARTY_NOTICES.txt", f"{top}/THIRD_PARTY_NOTICES.txt")
    print(f"{out}: {', '.join(sorted(p.name for p in bundle.values()))}")


def stage_runtime(app: Path, build: Path, search: list[Path], system: Path, redist: Path, arch: str) -> list[str]:
    """Copies next to the app everything `BeepbarCore.dll` needs, plus the MSVC runtime any other image
    in the folder imports, so the installed folder runs with nothing but Windows. Returns the names added."""
    # The Core: the same strict walk as `package`.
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


def appcast_xml(version: str, items: list[dict], repository: str, pubdate: str) -> str:
    """One <item> per architecture: WinSparkle keeps only items whose `sparkle:os` matches its
    own DLL's architecture and offers the highest compatible version, whatever the order."""
    # WinSparkle shows release notes as HTML and has no Markdown format, so the feed links to the
    # changelog page instead (the macOS feed keeps its Markdown description; see ci.yml).
    notes = f"https://github.com/{repository}/blob/main/CHANGELOG.md"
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
      <sparkle:minimumSystemVersion>{MINIMUM_WINDOWS}</sparkle:minimumSystemVersion>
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
    Path(args.output).write_text(appcast_xml(args.version, items, args.repository, pubdate), encoding="utf-8")
    print(f"{args.output}: {len(items)} item(s), public key {public}")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    p = commands.add_parser("package", help="bundle BeepbarCore.dll and its runtime into a zip")
    p.add_argument("--arch", choices=sorted(MACHINES), required=True)
    p.add_argument("--build-dir", required=True, help="the `swift build --show-bin-path` folder")
    p.add_argument("--search", action="append", default=[], help="folder with DLLs to bundle (repeatable)")
    p.add_argument("--vc-redist", help="the Microsoft.VC*.CRT folder for --arch")
    p.add_argument("--system-dir", default=os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32"))
    p.add_argument("--output", required=True)
    p.set_defaults(run=package)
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
    a.add_argument("--output", required=True)
    a.set_defaults(run=appcast)
    args = parser.parse_args(argv)
    args.run(args)


if __name__ == "__main__":
    main()
