#!/usr/bin/env python3
"""Tests for scripts/windows_release.py; run anywhere with `python3 scripts/test_windows_release.py`.

The dependency walk is tested on synthetic PE images, so it runs without Windows. The signing
tests need the `cryptography` package; without it they are reported as skipped, and the
Windows release workflow, which installs it, runs them all.
"""
import base64
import importlib.util
import json
import os
import re
import struct
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

sys.dont_write_bytecode = True  # keep the checkout clean for the pre-push gate
sys.path.insert(0, str(Path(__file__).resolve().parent))
import publish_release as pr  # noqa: E402
import windows_release as wr  # noqa: E402

HAS_CRYPTOGRAPHY = importlib.util.find_spec("cryptography") is not None
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def pe(machine: int, imports=(), delay=()) -> bytes:
    """A minimal PE32+ image: headers, then one section holding the import tables at RVA 0x1000."""
    section_rva, section_raw = 0x1000, 0x200
    body = bytearray()
    names = {}
    for dll in (*imports, *delay):
        names[dll] = section_rva + len(body)
        body += dll.encode() + b"\0"
    while len(body) % 4:
        body += b"\0"
    import_rva = section_rva + len(body)
    for dll in imports:
        body += struct.pack("<5I", 0, 0, 0, names[dll], 0)
    body += bytes(20)
    delay_rva = section_rva + len(body)
    for dll in delay:
        body += struct.pack("<8I", 1, names[dll], 0, 0, 0, 0, 0, 0)
    body += bytes(32)
    optional_size = 112 + 16 * 8
    header = bytearray(section_raw)
    header[0:2] = b"MZ"
    struct.pack_into("<I", header, 0x3C, 0x40)
    header[0x40:0x44] = b"PE\0\0"
    struct.pack_into("<HHIIIHH", header, 0x44, machine, 1, 0, 0, 0, optional_size, 0x2022)
    optional = 0x58
    struct.pack_into("<H", header, optional, 0x20B)
    struct.pack_into("<I", header, optional + 108, 16)
    directories = optional + 112
    if imports:
        struct.pack_into("<II", header, directories + 8, import_rva, 40)
    if delay:
        struct.pack_into("<II", header, directories + 13 * 8, delay_rva, 64)
    struct.pack_into("<8sIIII", header, optional + optional_size, b".idata", len(body), section_rva, len(body), section_raw)
    return bytes(header) + bytes(body)


class DependencyWalk(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.build, self.runtime, self.system, self.redist = (root / n for n in ("build", "runtime", "system", "redist"))
        for folder in (self.build, self.runtime, self.system, self.redist):
            folder.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, folder, name, machine=0x8664, imports=(), delay=()):
        (folder / name).write_bytes(pe(machine, imports, delay))

    def resolve(self, arch="x64"):
        return wr.resolve(self.build / "BeepbarCore.dll", [self.build, self.runtime], self.system, self.redist, arch)

    def test_parses_imports_and_delay_imports(self):
        machine, names = wr.pe_info(pe(0xAA64, ["a.dll", "B.DLL"], ["c.dll"]))
        self.assertEqual(machine, 0xAA64)
        self.assertEqual(names, ["a.dll", "B.DLL", "c.dll"])

    def test_bundles_the_transitive_runtime_and_skips_what_windows_provides(self):
        # Guards against a bundle that loads on the build machine but not on a clean one.
        self.write(self.build, "BeepbarCore.dll", imports=["swiftCore.dll", "KERNEL32.dll", "api-ms-win-crt-runtime-l1-1-0.dll", "sqlite3.dll"])
        self.write(self.runtime, "swiftCore.dll", imports=["VCRUNTIME140.dll", "kernel32.dll"], delay=["Foundation.dll"])
        self.write(self.runtime, "Foundation.dll", imports=["swiftCore.dll"])
        self.write(self.runtime, "sqlite3.dll")
        self.write(self.system, "kernel32.dll")
        self.write(self.system, "vcruntime140.dll")  # present in System32 but must come from the redist
        self.write(self.redist, "vcruntime140.dll")
        bundle = self.resolve()
        self.assertEqual(sorted(bundle), ["beepbarcore.dll", "foundation.dll", "sqlite3.dll", "swiftcore.dll", "vcruntime140.dll"])
        self.assertEqual(bundle["vcruntime140.dll"].parent, self.redist)

    def test_prefers_the_bundled_copy_over_system32(self):
        # A DLL found in both must be shipped: the user's System32 may not have it.
        self.write(self.build, "BeepbarCore.dll", imports=["sqlite3.dll"])
        self.write(self.runtime, "sqlite3.dll")
        self.write(self.system, "sqlite3.dll")
        self.assertEqual(self.resolve()["sqlite3.dll"].parent, self.runtime)

    def test_fails_on_debug_runtimes_even_when_system32_has_them(self):
        # The runner's System32 has the debug CRT; a user's Windows does not.
        for dll in ("ucrtbased.dll", "VCRUNTIME140D.dll", "msvcp140d.dll"):
            self.write(self.build, "BeepbarCore.dll", imports=[dll])
            self.write(self.system, dll.lower())
            with self.assertRaisesRegex(wr.PEError, "debug"):
                self.resolve()

    def test_fails_without_a_redist_folder(self):
        self.write(self.build, "BeepbarCore.dll", imports=["vcruntime140.dll"])
        with self.assertRaisesRegex(wr.PEError, "redist"):
            wr.resolve(self.build / "BeepbarCore.dll", [self.build], self.system, None, "x64")

    def test_fails_on_a_dependency_nobody_provides(self):
        self.write(self.build, "BeepbarCore.dll", imports=["missing.dll"])
        with self.assertRaisesRegex(wr.PEError, "missing.dll"):
            self.resolve()

    def test_fails_when_the_msvc_runtime_is_only_in_system32(self):
        self.write(self.build, "BeepbarCore.dll", imports=["msvcp140.dll"])
        self.write(self.system, "msvcp140.dll")
        with self.assertRaisesRegex(wr.PEError, "redist"):
            self.resolve()

    def test_fails_on_a_dll_of_another_architecture(self):
        # An x64 runtime DLL inside the arm64 bundle would fail to load on the user's machine.
        self.write(self.build, "BeepbarCore.dll", machine=0xAA64, imports=["swiftCore.dll"])
        self.write(self.runtime, "swiftCore.dll", machine=0x8664)
        with self.assertRaisesRegex(wr.PEError, "swiftCore.dll is machine 0x8664"):
            self.resolve("arm64")

    def test_rejects_non_pe_files(self):
        with self.assertRaises(wr.PEError):
            wr.pe_info(b"not a dll" * 10)


@unittest.skipUnless(HAS_CRYPTOGRAPHY, "cryptography is not installed")
class Stage(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.app, self.build, self.system, self.redist = (root / n for n in ("app", "build", "system", "redist"))
        for folder in (self.app, self.build, self.system, self.redist):
            folder.mkdir()
        self.write(self.build, "BeepbarCore.dll", imports=["swiftCore.dll"])
        self.write(self.build, "swiftCore.dll", imports=["KERNEL32.dll"])
        self.write(self.system, "KERNEL32.dll")
        for name in ("vcruntime140.dll", "msvcp140.dll"):
            self.write(self.redist, name)

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, folder, name, imports=(), machine=0x8664):
        (folder / name).write_bytes(pe(machine, imports))

    def stage(self):
        return wr.stage_runtime(self.app, self.build, [], self.system, self.redist, "x64")

    def test_adds_the_core_its_runtime_and_the_msvc_runtime_of_the_app(self):
        # Optional Windows DLLs of the app's own images are not followed; a managed image can be x86.
        self.write(self.app, "BeepBar.exe", imports=["vcruntime140.dll", "optional-on-some-windows.dll"])
        self.write(self.app, "Managed.dll", machine=0x14C)
        self.assertEqual(self.stage(), ["BeepbarCore.dll", "swiftCore.dll", "vcruntime140.dll"])

    def test_keeps_the_msvc_runtime_the_app_already_ships(self):
        self.write(self.app, "vcruntime140.dll", imports=["KERNEL32.dll"])
        self.write(self.app, "BeepBar.exe", imports=["vcruntime140.dll"])
        self.assertNotIn("vcruntime140.dll", self.stage())

    def test_fails_on_a_clash_with_a_different_dll(self):
        self.write(self.app, "swiftCore.dll")
        with self.assertRaisesRegex(wr.PEError, "different content"):
            self.stage()


class Appcast(unittest.TestCase):
    def setUp(self):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.seed = os.urandom(32)
        self.key = Ed25519PrivateKey.from_private_bytes(self.seed)
        self.public = wr.public_base64(self.key)
        self.plist = self.root / "Info.plist"
        self.plist.write_bytes(f"""<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>SUPublicEDKey</key><string>{self.public}</string></dict></plist>""".encode())
        self.archives = {}
        for arch in ("x64", "arm64"):
            path = self.root / f"BeepbarCore-1.2.3-windows-{arch}.zip"
            path.write_bytes(os.urandom(4096))
            self.archives[arch] = path

    def tearDown(self):
        self.tmp.cleanup()

    def run_appcast(self, *extra, key=None):
        output = self.root / "appcast-windows.xml"
        env = dict(os.environ)
        if key is not None:
            os.environ["TEST_SPARKLE_KEY"] = key
        try:
            wr.main(["appcast", "--version", "1.2.3", "--tag", "windows-v1.2.3", "--repository", "owner/BeepBar",
                     "--info-plist", str(self.plist), "--output", str(output),
                     *[f"--archive={arch}={path}" for arch, path in self.archives.items()], *extra])
        finally:
            os.environ.clear()
            os.environ.update(env)
        return ET.parse(output).getroot()

    def test_signs_each_archive_with_the_published_key(self):
        root = self.run_appcast("--key-env", "TEST_SPARKLE_KEY", key=base64.b64encode(self.seed).decode())
        items = root.findall("channel/item")
        self.assertEqual(len(items), 2)
        for item in items:
            enclosure = item.find("enclosure")
            arch = enclosure.get(f"{SPARKLE}os").removeprefix("windows-")
            path = self.archives[arch]
            self.assertEqual(enclosure.get("url"), f"https://github.com/owner/BeepBar/releases/download/windows-v1.2.3/{path.name}")
            self.assertEqual(enclosure.get("length"), str(path.stat().st_size))
            self.assertEqual(item.findtext(f"{SPARKLE}version"), "1.2.3")
            self.assertEqual(item.findtext(f"{SPARKLE}minimumSystemVersion"), "10.0.22621")
            self.assertEqual(item.findtext(f"{SPARKLE}releaseNotesLink"), "https://github.com/owner/BeepBar/blob/main/CHANGELOG-windows.md")
            # What WinSparkle checks: an Ed25519 signature of the file's bytes by SUPublicEDKey.
            wr.verify(self.public, path, enclosure.get(f"{SPARKLE}edSignature"))

    def test_a_release_s_appcast_points_at_its_own_tag_never_at_latest(self):
        output = self.root / "stable.xml"
        archive = self.root / wr.STABLE_INSTALLERS["x64"]
        archive.write_bytes(b"installer")
        wr.main(["appcast", "--version", "4.1.1", "--tag", "v4.1.1", "--repository", "o/r", "--output", str(output), f"--archive=x64={archive}"])
        self.assertEqual(ET.parse(output).getroot().find("channel/item/enclosure").get("url"),
                         "https://github.com/o/r/releases/download/v4.1.1/BeepBar-windows-x64.msi")

    def test_a_signature_does_not_verify_another_file(self):
        root = self.run_appcast("--key-env", "TEST_SPARKLE_KEY", key=base64.b64encode(self.seed).decode())
        enclosure = root.find("channel/item/enclosure")
        other = self.archives["arm64"] if enclosure.get(f"{SPARKLE}os") == "windows-x64" else self.archives["x64"]
        from cryptography.exceptions import InvalidSignature
        with self.assertRaises(InvalidSignature):
            wr.verify(self.public, other, enclosure.get(f"{SPARKLE}edSignature"))

    def test_refuses_a_key_that_is_not_the_published_one(self):
        # A wrong or rotated secret would publish updates that no installed app accepts.
        with self.assertRaises(SystemExit) as raised:
            self.run_appcast("--key-env", "TEST_SPARKLE_KEY", key=base64.b64encode(os.urandom(32)).decode())
        self.assertIn("does not match SUPublicEDKey", str(raised.exception))

    def test_refuses_an_empty_or_legacy_secret(self):
        for value, message in (("", "is empty"), (base64.b64encode(os.urandom(96)).decode(), "legacy 96-byte")):
            with self.assertRaises(SystemExit) as raised:
                self.run_appcast("--key-env", "TEST_SPARKLE_KEY", key=value)
            self.assertIn(message, str(raised.exception))

    def test_ephemeral_key_still_produces_a_complete_feed(self):
        root = self.run_appcast()
        self.assertEqual(len(root.findall("channel/item/enclosure")), 2)

    def test_installer_arguments_are_escaped(self):
        root = self.run_appcast("--installer-arguments", '/SILENT "x" & y')
        self.assertEqual(root.find("channel/item/enclosure").get(f"{SPARKLE}installerArguments"), '/SILENT "x" & y')

    def test_rejects_a_malformed_version(self):
        with self.assertRaises(SystemExit):
            wr.main(["appcast", "--version", "1.2", "--tag", "t", "--repository", "o/r", "--output", str(self.root / "x"),
                     f"--archive=x64={self.archives['x64']}"])

    def test_matches_the_repository_public_key_format(self):
        # SUPublicEDKey is the raw 32-byte Ed25519 public key in base64, as derived here.
        published = wr.published_public_key(Path(__file__).resolve().parents[1] / "App/Info.plist")
        self.assertEqual(len(base64.b64decode(published)), 32)


class FeedMinimum(unittest.TestCase):
    """Needs no key: a refusal comes before any signing."""

    def minimum(self, *arguments):
        return ET.fromstring(wr.appcast_xml("1.2.3", [{"arch": "x64", "signature": "s", "length": 1, "url": "u", "installer_arguments": None}],
                                            "o/r", "now", *arguments)).findtext(f"channel/item/{SPARKLE}minimumSystemVersion")

    def test_is_the_app_s_own_unless_lowered(self):
        project = Path(__file__).resolve().parents[1] / "windows/app/BeepBar.App/BeepBar.App.csproj"
        app = ET.parse(project).getroot().findtext(".//TargetPlatformMinVersion")
        self.assertEqual(f"{self.minimum()}.0", app)
        self.assertEqual(self.minimum("10.0"), "10.0")

    def refusal(self, *extra):
        with self.assertRaises(SystemExit) as raised:
            wr.main(["appcast", "--version", "1.2.3", "--tag", "t", "--repository", "o/r", "--output", "unused", "--archive=x64=unused", *extra])
        return str(raised.exception)

    def test_cannot_be_lowered_in_a_feed_of_github_releases(self):
        self.assertIn("needs --download-base", self.refusal("--minimum-windows", "10.0"))

    def test_must_be_a_version(self):
        # WinSparkle reads anything else as no minimum at all.
        for value in ("", "eleven", "10.", "10.0.22621\n"):
            self.assertIn("invalid Windows version", self.refusal("--download-base", "http://localhost", "--minimum-windows", value))


ROOT = Path(__file__).resolve().parents[1]


class DevChannel(unittest.TestCase):
    def test_versions_grow_with_the_run_number_fit_the_msi_and_stay_below_stable(self):
        runs = [1, 2, 68, 65535, 65536, 65537, 254 * 65536 + 65535]
        versions = [wr.numbers(wr.dev_version(run)) for run in runs]
        self.assertEqual(versions, sorted(set(versions)))
        for major, minor, patch in versions:
            self.assertEqual(major, 0)
            self.assertTrue(1 <= minor <= 255 and patch <= 65535)
            self.assertGreater((major, minor, patch), (0, 0, 1))  # the upgrade smoke test's lower MSI
        with self.assertRaises(SystemExit):
            wr.dev_version(255 * 65536)

    def test_a_dev_publication_only_touches_the_dev_feed(self):
        self.assertEqual(wr.feed_targets("dev", "0.1.5", {}), ["windows-dev-feed"])
        self.assertEqual(wr.feed_targets("dev", "0.1.10", {"windows-dev-feed": "0.1.9", "windows-feed": "4.1.0"}), ["windows-dev-feed"])

    def test_a_stable_publication_also_reaches_the_testers(self):
        self.assertEqual(wr.feed_targets("stable", "4.1.0", {"windows-dev-feed": "0.1.90"}), ["windows-feed", "windows-dev-feed"])

    def test_no_feed_moves_down(self):
        # A dev build must not take the testers back off a stable release, nor a re-run of an old run.
        self.assertEqual(wr.feed_targets("dev", "0.1.91", {"windows-dev-feed": "4.1.0"}), [])
        self.assertEqual(wr.feed_targets("dev", "0.1.8", {"windows-dev-feed": "0.1.9"}), [])
        self.assertEqual(wr.feed_targets("stable", "4.1.0", {"windows-feed": "4.2.0", "windows-dev-feed": "4.1.0"}), [])

    def test_reads_the_version_a_feed_offers(self):
        with tempfile.TemporaryDirectory() as tmp:
            feed = Path(tmp) / "appcast-windows.xml"
            item = {"arch": "x64", "signature": "s", "length": 1, "url": "u", "installer_arguments": None}
            feed.write_text(wr.appcast_xml("0.1.12", [item], "o/r", "now", notes="https://example.test/n"), encoding="utf-8")
            self.assertEqual(wr.feed_version(feed), "0.1.12")
            self.assertIn("<sparkle:releaseNotesLink>https://example.test/n<", feed.read_text(encoding="utf-8"))

    def test_pruning_deletes_only_old_dev_releases(self):
        tags = ["v4.0.2", "windows-v4.1.0", "windows-feed", "windows-dev-feed", "latest", "windows-dev-v4.1.0",
                "windows-dev-v0.1.1-keep", *[f"windows-dev-v0.1.{n}" for n in (2, 3, 9, 10, 11, 12, 13)]]
        releases = [{"id": i, "tag_name": tag, "draft": False} for i, tag in enumerate(tags)]
        releases += [{"id": 100, "tag_name": "windows-dev-v0.1.4", "draft": True},
                     {"id": 101, "tag_name": "windows-dev-v0.1.14", "draft": True},
                     {"id": 102, "tag_name": "windows-v4.0.0", "draft": True}]
        self.assertEqual(sorted(r["tag_name"] for r in wr.prunable(releases, "0.1.13")),
                         ["windows-dev-v0.1.2", "windows-dev-v0.1.3", "windows-dev-v0.1.4"])

    def test_the_app_and_the_release_check_agree_on_the_feeds(self):
        repository = "tommaso-vaccari/BeepBar"
        project = (ROOT / "windows/app/BeepBar.App/BeepBar.App.csproj").read_text(encoding="utf-8")
        self.assertIn(f">{wr.feed_url(repository, 'stable')}<", project)
        check = (ROOT / "scripts/windows/check-release-app.ps1").read_text(encoding="utf-8")
        for name in wr.FEEDS.values():
            self.assertIn(f"'{name}'", check)

    def test_dev_tags_stay_out_of_the_release_lookups(self):
        self.assertIsNone(pr.RELEASE_TAG.fullmatch("windows-dev-v0.1.5"))
        self.assertIsNone(pr.RELEASE_TAG.fullmatch("windows-feed"))

    def test_dev_releases_are_never_tagged_on_the_dev_commit(self):
        # GITHUB_TOKEN may not tag a commit whose workflows differ from the default branch's (#475).
        text = (ROOT / ".github/workflows/windows-release.yml").read_text(encoding="utf-8")
        self.assertIn("          TARGET=main\n", text)
        self.assertEqual(re.findall(r'--target "\$(\w+)"', text), ["TARGET", "TARGET"])
        self.assertEqual(text.count("--target "), 2)

    def test_no_test_release_becomes_latest(self):
        text = (ROOT / ".github/workflows/windows-release.yml").read_text(encoding="utf-8")
        writes = re.findall(r"gh release (?:create|edit) (?:.*\\\n)*.*", text)
        self.assertEqual(len(writes), 3)
        for write in writes:
            self.assertIn("--latest=false", write)

    def test_a_public_release_must_hold_exactly_the_built_files(self):
        with tempfile.TemporaryDirectory() as directory:
            built, published = Path(directory, "dist"), Path(directory, "published")
            for folder in (built, published):
                folder.mkdir()
                (folder / "BeepBar.msi").write_bytes(b"installer")
                (folder / "appcast-windows.xml").write_bytes(b"feed")
            arguments = ["check-published", "--published", str(published), "--built", str(built)]
            wr.main(arguments)
            # Same length, other bytes: a rebuilt installer the appcast would sign differently.
            (published / "BeepBar.msi").write_bytes(b"INSTALLER")
            self.assertEqual(wr.published_differences(published, built), ["BeepBar.msi"])
            with self.assertRaises(SystemExit):
                wr.main(arguments)
            (published / "BeepBar.msi").unlink()
            self.assertEqual(wr.published_differences(published, built), ["BeepBar.msi"])

    def test_a_re_run_never_writes_to_a_public_release(self):
        text = (ROOT / ".github/workflows/windows-release.yml").read_text(encoding="utf-8")
        public = text.split("already public: only the feeds", 1)[1].split("\n          else\n", 1)[0]
        self.assertIn("check-published", public)
        for write in ("gh release create", "gh release upload", "gh release edit", "gh api -X"):
            self.assertNotIn(write, public)

    def test_every_release_artifact_can_be_uploaded_again(self):
        # Artifacts are immutable within a run: without `overwrite` a re-run stops at the upload (#823).
        for workflow in ("release-build.yml", "windows-build.yml", "windows-ffmpeg.yml"):
            text = (ROOT / ".github/workflows" / workflow).read_text(encoding="utf-8")
            steps = [step for step in re.split(r"\n(?=      - )", text) if "actions/upload-artifact@" in step]
            self.assertTrue(steps, workflow)
            for step in steps:
                self.assertIn("overwrite: true", step, f"{workflow}: {step}")

    def test_the_appcast_takes_no_artifact_but_the_msis(self):
        # On a re-run the run still holds the earlier `windows-release`, with MSIs of the same names (#823).
        text = (ROOT / ".github/workflows/windows-build.yml").read_text(encoding="utf-8")
        job = text.split("\n  appcast:\n", 1)[1]
        downloads = [re.findall(r"^ +(name|pattern|artifact-ids): (.+)$", step, re.M)
                     for step in re.split(r"\n(?=      - )", job) if "actions/download-artifact@" in step]
        self.assertEqual(downloads, [[("pattern", "windows-{x64,arm64}")], [("name", "ffmpeg-windows-x64")]])

    def test_a_push_to_dev_publishes_for_everything_the_installer_packages(self):
        text = (ROOT / ".github/workflows/windows-release.yml").read_text(encoding="utf-8")
        block = text[text.index("\n  push:"):text.index("\n  workflow_dispatch:")]
        paths = set(re.findall(r"^      - '([^']+)'$", block, re.M))
        # What goes into the package, on top of the installer's own files: a path missing from the trigger
        # ships no test build for a change testers need.
        packaged = {
            "windows/installer/**", "scripts/windows/build-msi.ps1", "scripts/windows/smoke-msi.ps1",
            "scripts/windows/msi-common.ps1", "scripts/windows/smoke-update.ps1", "scripts/windows_release.py",
            ".github/workflows/windows-installer.yml", ".github/workflows/windows-ffmpeg.yml",
            "scripts/build-ffmpeg.*", "windows/ffmpeg/**", "windows/app/**", "Package.swift", "Package.resolved",
            "Sources/BeepbarCore/**", "Sources/BeepbarEngine/**", "Sources/BeepbarHeadless/**",
            "Sources/BeepbarHeadlessSwift/**", "Sources/CSQLite/**", "Sources/CWinFilesystem/**",
            "Sources/CWinHTTP/**", "!**/*.md",
        }
        self.assertLessEqual(packaged, paths)


class StableFiles(unittest.TestCase):
    """The names a joint release gives the Windows files (#945). Standard library only: ci.yml runs it."""

    def test_names_have_no_version_and_a_missing_file_renames_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            for name in ("BeepBar-4.1.1-windows-x64.msi", "ffmpeg-source.tar.gz"):
                (folder / name).write_bytes(name.encode())
            with self.assertRaisesRegex(SystemExit, "arm64"):
                wr.stable_names(folder, "4.1.1")
            self.assertTrue((folder / "BeepBar-4.1.1-windows-x64.msi").exists())
            (folder / "BeepBar-4.1.1-windows-arm64.msi").write_bytes(b"arm64")
            wr.main(["stable-names", "--dir", tmp, "--version", "4.1.1"])
            self.assertEqual(sorted(p.name for p in folder.iterdir()),
                             ["BeepBar-windows-arm64.msi", "BeepBar-windows-x64.msi", "ffmpeg-source-windows.tar.gz"])

    def test_the_matrix_of_a_release_and_of_a_test_build(self):
        release = json.loads(wr.build_matrix("stable", "stable"))["include"]
        self.assertEqual([(m["arch"], m["channel"], m["runner"]) for m in release],
                         [("x64", "stable", "windows-2022"), ("arm64", "stable", "windows-11-arm")])
        self.assertEqual([m["arch"] for m in json.loads(wr.build_matrix("dev", None))["include"]], ["x64"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
