#!/usr/bin/env python3
"""Tests of the joint release (#945): `publish_release.py` against a fake GitHub, and the workflows that call
it. Standard library only; ci.yml runs it on every pull request."""
import contextlib
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import publish_release as pr  # noqa: E402
import tested_tree as tt  # noqa: E402
import windows_release as wr  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
REPO = "o/BeepBar"
# By its path: Windows would take the bash of WSL in System32 before the one of Git on PATH.
BASH = shutil.which("bash") or "bash"


def feed(version):
    item = {"arch": "x64", "signature": "s", "length": 1, "url": "u", "installer_arguments": None}
    return wr.appcast_xml(version, [item], REPO, "now").encode()


class FakeGitHub:
    """What `gh` would do to the releases. `writes` records what was public when each one happened."""

    def __init__(self):
        self.releases, self.latest, self.log, self.fail = {}, None, [], None
        self.next_id = 0

    def add(self, tag, draft=False, assets=None, latest=False):
        self.next_id += 1
        self.releases[self.next_id] = {"id": self.next_id, "tag_name": tag, "draft": draft, "assets": dict(assets or {})}
        if latest:
            self.latest = tag
        return self.releases[self.next_id]

    def find(self, tag, draft=None):
        return next((r for r in self.releases.values() if r["tag_name"] == tag and draft in (None, r["draft"])), None)

    def __call__(self, *args):
        option = lambda name: args[args.index(name) + 1]
        action = " ".join(args[:2])
        if self.fail and self.fail(args):
            raise subprocess.CalledProcessError(1, ["gh", *args])
        if action not in ("release view", "release download") and not (args[0] == "api" and "--paginate" in args):
            self.log.append(args)
        if args[0] == "api" and "--paginate" in args:
            return "".join(json.dumps({k: r[k] for k in ("id", "tag_name", "draft")}) + "\n" for r in self.releases.values())
        if args[:3] == ("api", "-X", "DELETE"):
            del self.releases[int(args[3].rsplit("/", 1)[1])]
        elif action == "release view":
            if option("--json") == "tagName":
                return f"{self.latest}\n"
            return "".join(f"{name}\n" for name in self.find(args[2])["assets"])
        elif action == "release download":
            assets = self.find(args[2], draft=False)["assets"]
            if "--output" in args:
                Path(option("--output")).write_bytes(assets[option("--pattern")])
            else:
                for name, data in assets.items():
                    Path(option("--dir"), name).write_bytes(data)
        elif action == "release create":
            assert "--latest=false" in args, args
            files = [Path(a) for a in args[3:] if Path(a).is_absolute() and Path(a).parent.name == "assets"]
            self.add(args[2], draft="--draft" in args, assets={p.name: p.read_bytes() for p in files})
        elif action == "release edit":
            self.find(args[2])["draft"] = False
            if "--latest" in args:
                self.latest = args[2]
        elif action == "release upload":
            path = Path(args[-1])
            self.find(args[2])["assets"][path.name] = path.read_bytes()
        else:
            raise AssertionError(args)
        return ""


class Publication(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.assets = Path(self.tmp.name, "assets")
        self.assets.mkdir()
        for name in pr.ASSETS:
            (self.assets / name).write_bytes(name.encode())
        (self.assets / wr.FEED_ASSET).write_bytes(feed("4.1.1"))
        self.notes = Path(self.tmp.name, "body.md")
        self.notes.write_text("notes")
        # As 4.1.0 left the repository: the Mac release latest, Windows beside it under the old names.
        self.gh = FakeGitHub()
        self.gh.add("v4.1.0", latest=True)
        self.gh.add("windows-v4.1.0")
        self.gh.add("windows-feed", assets={wr.FEED_ASSET: feed("4.1.0")})
        self.gh.add("windows-dev-feed", assets={wr.FEED_ASSET: feed("0.1.200")})

    def publish(self, version="4.1.1"):
        with contextlib.redirect_stdout(io.StringIO()):
            pr.publish(self.gh, REPO, version, "abc", self.assets, self.notes)

    def offered(self, name):
        return re.search(rb"<sparkle:version>([^<]+)<", self.gh.find(name)["assets"][wr.FEED_ASSET])[1].decode()

    def writes(self):
        return [" ".join(args[:3]) for args in self.gh.log]

    def test_one_release_is_drafted_completed_published_as_latest_and_only_then_feeds_move(self):
        self.publish()
        release = self.gh.find("v4.1.1")
        self.assertEqual(set(release["assets"]), set(pr.ASSETS))
        self.assertFalse(release["draft"])
        self.assertEqual(self.gh.latest, "v4.1.1")
        self.assertIsNone(self.gh.find("windows-v4.1.1"))
        self.assertEqual(self.writes(), ["release create v4.1.1", "release edit v4.1.1",
                                         "release upload windows-feed", "release upload windows-dev-feed"])
        create, edit = self.gh.log[0], self.gh.log[1]
        self.assertIn("--draft", create)
        self.assertEqual(create[create.index("--target") + 1], "abc")
        self.assertIn("--latest", edit)
        self.assertNotIn("--prerelease", edit)
        self.assertEqual((self.offered("windows-feed"), self.offered("windows-dev-feed")), ("4.1.1", "4.1.1"))

    def test_nothing_is_public_after_a_failure_before_the_last_edit_and_a_re_run_finishes(self):
        for step in ("create", "edit"):
            with self.subTest(step):
                self.gh.fail = lambda args: args[:2] == ("release", step)
                if step == "edit":
                    self.assertRaises(subprocess.CalledProcessError, self.publish)
                    self.assertTrue(self.gh.find("v4.1.1")["draft"])
                else:
                    self.assertRaises(subprocess.CalledProcessError, self.publish)
                    self.gh.add("v4.1.1", draft=True)  # what a half-done upload leaves
                self.assertIsNone(self.gh.find("v4.1.1", draft=False))
                self.assertEqual(self.gh.latest, "v4.1.0")
                self.assertEqual(self.offered("windows-feed"), "4.1.0")
        self.gh.fail = None
        self.publish()
        self.assertEqual([r["draft"] for r in self.gh.releases.values() if r["tag_name"] == "v4.1.1"], [False])

    def test_a_draft_that_lacks_a_file_is_not_published(self):
        upload = self.gh.add
        self.gh.add = lambda tag, draft=False, assets=None, latest=False: upload(tag, draft, dict(list(assets.items())[1:]), latest)
        self.assertRaisesRegex(SystemExit, "the draft v4.1.1 holds", self.publish)
        self.assertTrue(self.gh.find("v4.1.1")["draft"])

    def test_a_missing_or_extra_file_writes_nothing(self):
        (self.assets / "BeepBar-windows-arm64.msi").unlink()
        self.assertRaisesRegex(SystemExit, "arm64", self.publish)
        self.assertEqual(self.gh.log, [])

    def test_a_re_run_after_publication_only_finishes_the_feeds(self):
        self.gh.fail = lambda args: args[:3] == ("release", "upload", "windows-dev-feed")
        self.assertRaises(subprocess.CalledProcessError, self.publish)
        self.gh.fail, self.gh.log = None, []
        self.publish()
        self.assertEqual(self.writes(), ["release upload windows-dev-feed"])
        self.assertEqual(self.offered("windows-dev-feed"), "4.1.1")
        self.gh.log = []
        self.publish()
        self.assertEqual(self.gh.log, [])

    def test_a_public_release_of_other_files_is_never_written_to(self):
        # The same number from another commit: its appcasts would sign other bytes.
        self.publish()
        (self.assets / "BeepBar.dmg").write_bytes(b"rebuilt")
        self.gh.log = []
        self.assertRaisesRegex(SystemExit, "BeepBar.dmg", self.publish)
        self.assertEqual(self.gh.log, [])

    def test_refuses_a_version_that_is_not_above_the_old_and_new_tag_names(self):
        self.gh.add("windows-v4.2.0")
        self.assertRaisesRegex(SystemExit, "not above the released 4.2.0", self.publish)
        self.assertEqual(self.gh.log, [])

    def test_the_test_builds_feed_gets_one_last_stable_version(self):
        # As 4.1.0 left it (#976).
        self.gh.find("windows-dev-feed")["assets"][wr.FEED_ASSET] = feed("4.1.0")
        self.publish()
        self.assertEqual(self.offered("windows-dev-feed"), "4.1.1")
        self.gh.log = []
        (self.assets / wr.FEED_ASSET).write_bytes(feed("4.1.2"))
        self.publish("4.1.2")
        self.assertEqual((self.offered("windows-feed"), self.offered("windows-dev-feed")), ("4.1.2", "4.1.1"))
        self.assertNotIn("release upload windows-dev-feed", self.writes())

    def test_a_retired_feed_is_never_created_again(self):
        # #976: deleting a feed release ends it, for this run, its re-runs and every later release.
        for name in ("windows-feed", "windows-dev-feed"):
            del self.gh.releases[next(i for i, r in self.gh.releases.items() if r["tag_name"] == name)]
        self.publish()
        self.publish()
        self.assertEqual(self.writes(), ["release create v4.1.1", "release edit v4.1.1"])

    def test_a_feed_left_empty_by_an_interrupted_upload_is_filled(self):
        self.gh.find("windows-dev-feed")["assets"].clear()
        self.publish()
        self.assertEqual(self.offered("windows-dev-feed"), "4.1.1")

    def test_no_feed_moves_down(self):
        self.gh.find("windows-feed")["assets"][wr.FEED_ASSET] = feed("5.0.0")
        self.publish()
        self.assertEqual((self.offered("windows-feed"), self.offered("windows-dev-feed")), ("5.0.0", "4.1.1"))

    def test_fails_when_a_feed_takes_latest(self):
        gh = self.gh

        def steal(*args):
            out = gh(*args)
            if args[:2] == ("release", "upload"):
                gh.latest = args[2]
            return out
        with self.assertRaisesRegex(SystemExit, "the latest release is windows-dev-feed"), contextlib.redirect_stdout(io.StringIO()):
            pr.publish(steal, REPO, "4.1.1", "abc", self.assets, self.notes)


class Notes(unittest.TestCase):
    OLD = "# Changelog\n\n## Unreleased\n\n## 2026-12-29\n\n- Old.\n"

    def dated(self, section):
        return self.OLD.replace("## 2026-12-29", f"## 2027-01-10\n\n{section}\n\n## 2026-12-29")

    def test_the_notes_are_one_sentence_and_the_link(self):
        changelog = self.dated("### In short\n\nSign out keeps what\nyou watched.\n\n### Fixed\n\n- A detail.")
        for name, notes in (("CHANGELOG.md", pr.mac_notes), ("CHANGELOG-windows.md", pr.windows_notes)):
            self.assertEqual(notes(changelog, self.OLD, REPO), "Sign out keeps what you watched. "
                             f"[Full changelog](https://github.com/{REPO}/blob/main/{name}#2027-01-10).\n")

    def test_refuses_a_missing_long_or_listed_sentence(self):
        # Over the limit by one; the limit itself passes.
        pr.mac_notes(self.dated("### In short\n" + "a" * 200), self.OLD, REPO)
        for section in ("- A change.", "### In short\n\n### Fixed\n- A change.", "### In short\n- A change.",
                        "### In short\n" + "a" * 201):
            for notes in (pr.mac_notes, pr.windows_notes):
                with self.subTest(section=section[:40], notes=notes.__name__):
                    self.assertRaises(SystemExit, notes, self.dated(section), self.OLD, REPO)

    # #210: a release PR merged with its entries under Unreleased, or without a new section, would
    # publish the last release's notes.
    def test_refuses_entries_left_unreleased(self):
        changelog = self.dated("### In short\nNew.").replace("## Unreleased\n", "## Unreleased\n\n- Pending.\n")
        for notes in (pr.mac_notes, pr.windows_notes):
            self.assertRaises(SystemExit, notes, changelog, self.OLD, REPO)

    def test_a_second_release_of_one_day_says_its_version(self):
        old = "# Changelog\n\n## Unreleased\n\n## 2026-12-29\n\n- Old.\n"
        new = old.replace("## 2026-12-29", "## 2026-12-29 (4.1.1)\n\n### In short\nNew.\n\n## 2026-12-29")
        self.assertEqual(pr.mac_notes(new, old, REPO),
                         f"New. [Full changelog](https://github.com/{REPO}/blob/main/CHANGELOG.md#2026-12-29-411).\n")
        # Without it, the new section would take the anchor the older notes link.
        twice = old.replace("## 2026-12-29", "## 2026-12-29\n\n### In short\nNew.\n\n## 2026-12-29")
        self.assertRaisesRegex(SystemExit, "two sections", pr.mac_notes, twice, old, REPO)

    def test_the_dev_gate_asks_a_new_dated_section_for_its_sentence(self):
        old = "## Unreleased\n\n## 2026-12-29\n\n- Old.\n"

        def check(changelog, tags="v4.1.0"):
            with mock.patch.object(pr, "git", lambda *_: tags), mock.patch.object(pr, "previous_file", lambda _: old), \
                    mock.patch.object(pr, "read", lambda _: changelog), contextlib.redirect_stdout(io.StringIO()):
                pr.check_changelogs()
        check(old)  # released
        check(old.replace("## Unreleased\n", "## Unreleased\n\n- Pending.\n"))  # work in progress
        dated = old.replace("## 2026-12-29", "## 2026-12-29 (4.1.1)\n\n- New.\n\n## 2026-12-29")
        self.assertRaises(SystemExit, check, dated)
        check(dated, tags="")  # a clone without tags cannot tell

    def test_the_mac_needs_a_new_section_and_windows_may_have_no_changes(self):
        for changelog in (self.OLD, "# Changelog\n\n## Unreleased\n"):
            self.assertRaises(SystemExit, pr.mac_notes, changelog, self.OLD, REPO)
            self.assertEqual(pr.windows_notes(changelog, self.OLD, REPO), pr.NO_WINDOWS_CHANGES + "\n")

    def test_the_body_is_downloads_first_then_one_line_for_each_platform(self):
        body = pr.release_body(REPO, "4.1.1", "abcdef0123", "Mac news.\n", "Windows news.\n")
        self.assertTrue(body.startswith("## Download\n"))
        self.assertIn("\n**macOS:** Mac news.\n\n**Windows:** Windows news.\n", body)
        for name in ("BeepBar.dmg", *wr.STABLE_INSTALLERS.values()):
            self.assertIn(f"releases/latest/download/{name}", body)
        for name in ("ffmpeg-source.tar.gz", wr.STABLE_FFMPEG_SOURCE):
            self.assertIn(f"releases/download/v4.1.1/{name}", body)
        self.assertIn(f"/{REPO}#install)", body)
        self.assertIn("\n## Install\n", (ROOT / "README.md").read_text(encoding="utf-8"))
        # Tom wants every release to say it, as 4.1.0 did.
        self.assertIn(f"Found a problem? [Issues](https://github.com/{REPO}/issues) and pull requests are welcome.", body)


def workflow(name):
    return (ROOT / ".github/workflows" / name).read_text(encoding="utf-8")


def job(name, key):
    text = workflow(name).split(f"\n  {key}:\n", 1)[1]
    return re.split(r"\n(?:  #.*\n)*  [\w-]+:\n", text, maxsplit=1)[0]


def run_api(marker, path, expired=False, fork=False, jobs=(), **run):
    """What GitHub answers about one artifact and the run that uploaded it."""
    run = {"id": 7, "conclusion": "success", "event": "push", "head_branch": "dev", "path": path, "head_sha": "abc",
           "head_repository": {"full_name": "O/BeepBar"}, **run}
    artifact = {"name": marker, "expired": expired,
                "workflow_run": {"id": 7, "repository_id": 1, "head_repository_id": 2 if fork else 1}}

    def answer(request):
        if "/artifacts?name=" in request:
            return {"artifacts": [artifact] if request.split("name=")[1].split("&")[0] == marker else []}
        if "/jobs?" in request:
            return {"jobs": [{"name": name, "conclusion": conclusion} for name, conclusion in jobs]}
        return run
    return answer


def broken(request):
    raise subprocess.CalledProcessError(1, "gh")


class TestedTree(unittest.TestCase):
    """A release needs a green full gate on dev of the same files; anything else stops it."""

    TREE = "gate-aaaa"

    def api(self, marker=TREE, **run):
        return run_api(marker, **{"path": tt.GATE, **run})

    def test_the_same_tree_passed_green_releases(self):
        self.assertEqual(tt.require(self.api(), REPO, self.TREE), "7")
        self.assertEqual(tt.require(self.api(event="workflow_dispatch"), REPO, self.TREE), "7")

    def test_a_running_gate_counts_once_its_record_job_passed(self):
        # Its last job re-runs the release PR check while the run is still open (#956).
        passed = [("Windows Core / x64", "success"), (tt.RECORD_JOB, "success")]
        self.assertEqual(tt.require(self.api(conclusion=None, jobs=passed), REPO, self.TREE), "7")
        for jobs in ([], [(tt.RECORD_JOB, None)], [(tt.RECORD_JOB, "skipped")], [("Script tests", "success")]):
            self.assertRaises(SystemExit, tt.require, self.api(conclusion=None, jobs=jobs), REPO, self.TREE)
        self.assertIn(f"name: {tt.RECORD_JOB}\n", job("gate.yml", "record"))

    def test_anything_else_stops(self):
        cases = {"another tree": self.api(marker="gate-bbbb"), "red": self.api(conclusion="failure"),
                 "cancelled": self.api(conclusion="cancelled"), "running": self.api(conclusion=None),
                 "expired": self.api(expired=True), "fork": self.api(fork=True),
                 "fork run": self.api(head_repository={"full_name": "x/BeepBar"}),
                 "another branch": self.api(head_branch="feature/x"), "a pull request": self.api(event="pull_request"),
                 "another workflow": self.api(path=".github/workflows/other.yml"), "API error": broken,
                 "odd answer": lambda request: {}}
        for name, api in cases.items():
            with self.subTest(name):
                self.assertRaisesRegex(SystemExit, "Re-run this job|re-run this job", tt.require, api, REPO, self.TREE)

    def test_only_a_gate_that_passed_every_job_records_the_tree(self):
        record = job("gate.yml", "record")
        self.assertIn("needs: [mac-tests, mac-app, windows, windows-parity, scripts]", record)
        self.assertNotIn("always()", workflow("gate.yml"))
        self.assertNotIn("continue-on-error", workflow("gate.yml"))
        self.assertIn("if: github.ref == 'refs/heads/dev'", record)
        # Split in two machines, and nothing of `--release` left out.
        self.assertIn("run: bash scripts/ci-local.sh release tests\n", job("gate.yml", "mac-tests"))
        self.assertIn("run: bash scripts/ci-local.sh release app\n", job("gate.yml", "mac-app"))
        verify = (ROOT / "scripts/verify.sh").read_text(encoding="utf-8")
        self.assertIn('[[ "$part" == app ]] || run_tests\n[[ "$mode" == --release && "$part" != tests ]] || exit 0\n', verify)
        self.assertNotIn("actions/cache", "".join(line for line in job("release-build.yml", "mac").splitlines() if "FFmpeg" in line))
        self.assertNotIn("BeepBar-build/ffmpeg", workflow("release-build.yml"))
        # Called by the gate, every job runs whatever changed: a skipped job would still be green.
        for name in ("windows-gate.yml", "windows-core.yml", "windows-app.yml", "windows-parity.yml"):
            self.assertNotRegex(workflow(name), r"\n    if: ", name)
        windows = job("gate.yml", "windows")
        self.assertIn("arch: [x64, arm64]", windows)
        self.assertIn("uses: ./.github/workflows/windows-gate.yml", windows)
        self.assertIn("upload-app-core: true", job("windows-gate.yml", "core"))
        app = job("windows-gate.yml", "app")
        self.assertNotIn("needs:", app)
        self.assertIn("upload-app-tests: true", app)
        app_tests = job("windows-gate.yml", "app-tests")
        self.assertIn("needs: [core, app]", app_tests)
        self.assertIn("scripts/windows/test-ci-app.ps1", app_tests)
        self.assertIn("cryptography==", job("gate.yml", "scripts"))

    def test_the_gate_runs_every_check_that_pull_requests_no_longer_run(self):
        # A stale Windows string table reached `dev` twice (#894, #940): no condition may drop the gate run.
        checks = job("gate.yml", "scripts")
        self.assertIn("bash scripts/checks/script-tests.sh", checks)
        self.assertNotRegex(checks, r"\n    if: ")
        script = (ROOT / "scripts/checks/script-tests.sh").read_text(encoding="utf-8")
        for check in ("check-docs.py", "windows-strings.sh", "check-test-waits.sh", "test-check-warnings.sh"):
            self.assertIn(check, script)
        self.assertIn("check-executor-checks.sh", (ROOT / "scripts/verify.sh").read_text(encoding="utf-8"))

    def test_a_pull_request_into_dev_runs_nothing(self):
        # Only the release pull request into main may name the event (#954).
        triggered = [path.name for path in (ROOT / ".github/workflows").glob("*.yml")
                     if re.search(r"(?m)^  pull_request:", path.read_text(encoding="utf-8"))]
        self.assertEqual(triggered, ["release-pr.yml"])
        self.assertIn("    branches: [main]\n", workflow("release-pr.yml"))

    def test_the_pr_and_the_release_ask_for_the_gate_and_test_nothing(self):
        for name, key in (("release-pr.yml", "gate"), ("release.yml", "find")):
            self.assertIn("tested_tree.py require", job(name, key))
            self.assertIn("actions: read", job(name, key))
        for name in ("release-pr.yml", "release.yml", "release-build.yml", "windows-build.yml"):
            for tests in ("ci-local.", "swift test", "test.ps1", "verify.sh", "dotnet test"):
                self.assertNotIn(tests, workflow(name), name)


class BuiltFiles(unittest.TestCase):
    """The files of the release PR are published only if a trusted run built them from this tree (#956)."""

    NAME = "build-aaaa-4.1.1"

    def find(self, required=True, marker=NAME, known=lambda commit: commit == "abc", **run):
        api = run_api(marker, **{"path": tt.RELEASE_PR, "event": "pull_request", **run})
        return pr.find(api, REPO, "aaaa", "4.1.1", known, required)

    def test_a_green_release_pr_run_of_dev_is_reused(self):
        self.assertEqual(self.find(), "7")
        self.assertEqual(self.find(required=False), "7")

    def test_anything_else_is_not_published_and_the_pr_builds(self):
        cases = {"another tree": {"marker": "build-bbbb-4.1.1"}, "another version": {"marker": "build-aaaa-4.1.0"},
                 "red": {"conclusion": "failure"}, "cancelled": {"conclusion": "cancelled"}, "running": {"conclusion": None},
                 "expired": {"expired": True}, "fork": {"fork": True},
                 "fork's dev": {"head_repository": {"full_name": "x/BeepBar"}}, "another branch": {"head_branch": "feature/x"},
                 "a push": {"event": "push"}, "another workflow": {"path": ".github/workflows/ci.yml"},
                 "a commit that main will not have": {"head_sha": "def"}}
        for name, case in cases.items():
            with self.subTest(name):
                self.assertRaisesRegex(SystemExit, "no green release PR run holds build-aaaa-4.1.1", self.find, **case)
                self.assertEqual(self.find(required=False, **case), "")

    def test_an_api_error_never_counts_as_not_built(self):
        for required in (True, False):
            self.assertRaisesRegex(SystemExit, "Re-run this job", pr.find, broken, REPO, "aaaa", "4.1.1", lambda c: True, required)


class Package(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.built = Path(tmp.name)
        for name in pr.BUILT:
            (self.built / name).write_bytes(name.encode())

    def check(self, version="4.1.1", tree="aaaa", known=lambda commit: commit == "abc"):
        return pr.check_package(self.built, version, tree, known)

    def test_the_recorded_files_pass(self):
        pr.package(self.built, "4.1.1", "abc", "aaaa")
        self.assertEqual(self.check()["commit"], "abc")
        # Signatures are made on main, never on the pull request.
        self.assertEqual(set(pr.ASSETS) - set(pr.BUILT), {"appcast.xml", wr.FEED_ASSET})

    def test_refuses_another_version_tree_or_commit(self):
        pr.package(self.built, "4.1.1", "abc", "aaaa")
        self.assertRaisesRegex(SystemExit, "built as 4.1.1, this release is 4.1.2", self.check, version="4.1.2")
        self.assertRaisesRegex(SystemExit, "other sources", self.check, tree="bbbb")
        self.assertRaisesRegex(SystemExit, "not in the history", self.check, known=lambda commit: False)

    def test_refuses_other_bytes_a_missing_or_an_extra_file(self):
        pr.package(self.built, "4.1.1", "abc", "aaaa")
        dmg = self.built / "BeepBar.dmg"
        dmg.write_bytes(dmg.read_bytes().upper())  # same length
        self.assertRaisesRegex(SystemExit, "not the bytes the build recorded: BeepBar.dmg", self.check)
        dmg.unlink()
        self.assertRaisesRegex(SystemExit, "missing \\['BeepBar.dmg'\\]", self.check)
        self.assertRaisesRegex(SystemExit, "missing", pr.package, self.built, "4.1.1", "abc", "aaaa")
        dmg.write_bytes(b"BeepBar.dmg")
        (self.built / "extra").write_bytes(b"x")
        self.assertRaisesRegex(SystemExit, "unexpected \\['extra'\\]", self.check)


class NextVersion(unittest.TestCase):
    TAGS = ["v4.0.2", "v4.1.0", "windows-v4.1.0", "windows-dev-v0.1.200", "windows-feed", "latest"]

    def test_the_first_joint_version_is_above_both_platforms_of_4_1_0(self):
        self.assertEqual(pr.next_version("4.1", self.TAGS, []), "4.1.1")
        self.assertEqual(pr.next_version("4.2", self.TAGS, []), "4.2.0")

    def test_refuses_a_released_commit_missing_tags_and_a_taken_number(self):
        self.assertRaisesRegex(SystemExit, "already released as v4.1.0", pr.next_version, "4.1", self.TAGS, ["v4.1.0"])
        self.assertRaisesRegex(SystemExit, "no previous", pr.next_version, "4.1", ["latest"], [])
        self.assertRaisesRegex(SystemExit, "not above the released 4.3.0", pr.next_version, "4.1", [*self.TAGS, "windows-v4.3.0"], [])

    def test_the_version_comes_from_the_one_marketing_version_of_the_project(self):
        project = (ROOT / "Beepbar.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        self.assertRegex(pr.marketing_version(project), r"^\d+\.\d+$")
        self.assertRaises(SystemExit, pr.marketing_version, "MARKETING_VERSION = 4.1;\nMARKETING_VERSION = 4.2;\n")


@unittest.skipUnless(importlib.util.find_spec("cryptography"), "needs cryptography: the release dry run has it")
class Signing(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.built, self.assets = Path(tmp.name, "built"), Path(tmp.name, "release/assets")
        self.built.mkdir()
        for name in pr.BUILT:
            (self.built / name).write_bytes(name.encode())

    def test_the_appcasts_sign_the_built_bytes(self):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            pr.sign(self.built, self.assets, REPO, "4.1.1", None)
        pr.check_assets(self.assets)
        for name in pr.BUILT:
            self.assertEqual((self.assets / name).read_bytes(), name.encode())
        mac = (self.assets / "appcast.xml").read_text(encoding="utf-8")
        self.assertIn(f"https://github.com/{REPO}/releases/download/v4.1.1/BeepBar.dmg", mac)
        self.assertIn(f'length="{len("BeepBar.dmg")}"', mac)
        self.assertNotIn("releaseNotesLink", mac)
        self.assertEqual(wr.feed_version(self.assets / wr.FEED_ASSET), "4.1.1")

    def test_a_key_that_installed_apps_do_not_trust_is_refused(self):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        import base64
        os.environ["TEST_KEY"] = base64.b64encode(Ed25519PrivateKey.generate().private_bytes_raw()).decode()
        self.addCleanup(os.environ.pop, "TEST_KEY")
        self.assertRaisesRegex(SystemExit, "does not match SUPublicEDKey", pr.sign, self.built, self.assets, REPO, "4.1.1", "TEST_KEY")


class GateRerun(unittest.TestCase):
    """The script of the gate's last job, run against a fake `gh` (#956)."""

    def run_job(self, found, rerun_status=0):
        script = job("gate.yml", "release-pr").split("        run: |\n", 1)[1]
        script = "\n".join(line[10:] for line in script.splitlines())
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp, "log")
            gh = Path(tmp, "gh")
            gh.write_bytes((f'#!/bin/bash\necho "$*" >> "{log}"\n'
                          f'if [[ "$*" == *rerun* ]]; then exit {rerun_status}; fi\necho "{found}"\n').encode())  # LF on Windows too
            gh.chmod(0o755)
            result = subprocess.run([BASH, "-eo", "pipefail", "-c", script], capture_output=True, text=True,
                                    env={"PATH": os.pathsep.join([tmp, str(Path(BASH).parent), "/usr/bin", "/bin"]), "GITHUB_REPOSITORY": REPO, "GITHUB_SHA": "abc",
                                         "RETRY_SECONDS": "0"})
            calls = log.read_text().splitlines()
        self.assertEqual(result.returncode, 0, result.stderr)  # never turns the gate red
        return [call for call in calls if "rerun" in call], result.stdout

    def test_re_runs_only_a_finished_check_that_is_not_green(self):
        self.assertEqual(self.run_job("5 completed failure")[0], [f"api -X POST repos/{REPO}/actions/runs/5/rerun"])
        self.assertEqual(self.run_job("5 completed success")[0], [])
        self.assertEqual(self.run_job("")[0], [])

    def test_a_check_it_cannot_re_run_is_only_a_warning(self):
        for found, status in (("5 in_progress null", 0), ("5 completed failure", 1)):
            self.assertIn("::warning::", self.run_job(found, status)[1])

    def test_the_job_that_may_write_actions_runs_nothing_from_the_repository(self):
        rerun = job("gate.yml", "release-pr")
        self.assertIn("needs: [record]", rerun)
        for forbidden in ("uses:", "scripts/", "checkout"):
            self.assertNotIn(forbidden, rerun)
        writers = [path.name for path in (ROOT / ".github/workflows").glob("*.yml") if "actions: write" in path.read_text()]
        self.assertEqual(writers, ["gate.yml"])
        self.assertEqual(workflow("gate.yml").count("actions: write"), 2)  # the permission and its comment


class UpdateTest(unittest.TestCase):
    def needed(self, changed, tags="v4.1.0"):
        def git(*args):
            return tags if args[0] == "tag" else "\n".join(changed)
        with contextlib.redirect_stdout(io.StringIO()):
            return pr.update_test_needed(git)

    def test_runs_when_the_updater_or_the_installer_changed_since_the_last_release(self):
        for path in ("windows/app/BeepBar.App/Updates/Updater.cs", "windows/installer/update-helper/main.c",
                     "scripts/windows/build-msi.ps1", "scripts/windows_release.py", "scripts/build-ffmpeg.sh",
                     "windows/app/Directory.Packages.props"):
            self.assertTrue(self.needed(["Sources/x.swift", path]), path)

    def test_is_skipped_only_for_changes_it_cannot_catch(self):
        self.assertFalse(self.needed(["Sources/x.swift", "windows/installer/README.md", "scripts/build-ffmpeg/x/y"]))
        self.assertFalse(self.needed([]))

    def test_any_doubt_runs_it(self):
        self.assertTrue(self.needed([], tags=""))

        def git(*args):
            raise subprocess.CalledProcessError(1, "git")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertTrue(pr.update_test_needed(git))

    def test_it_runs_once_on_the_release_pr_on_both_architectures(self):
        self.assertIn("update_test: ${{ needs.version.outputs.update_test == 'true' }}", job("release-build.yml", "windows"))
        self.assertIn("if: inputs.update_test\n", job("windows-build.yml", "build"))
        self.assertNotIn("pull_request", workflow("windows-installer.yml").split("\njobs:")[0].split("\non:\n")[1])

    def test_the_paths_file_is_read(self):
        paths = pr.update_test_paths((ROOT / pr.UPDATE_TEST_PATHS).read_text(encoding="utf-8"))
        for glob in ("windows/installer/**", "scripts/windows/smoke-update.ps1", "!**/*.md", *pr.UPDATE_TEST_EXTRA):
            self.assertIn(glob, paths)


class Workflows(unittest.TestCase):
    def test_the_release_pr_builds_only_ready_dev_of_this_repository(self):
        gate = job("release-pr.yml", "gate")
        self.assertIn('if [ "$HEAD_REF" != dev ] || [ "$HEAD_REPO" != "$GITHUB_REPOSITORY" ]; then', gate)
        self.assertIn('if [ "$DRAFT" != false ]', gate)
        self.assertIn('--head "HEAD^2"', gate)
        self.assertNotIn("--required", gate)
        self.assertIn("types: [opened, synchronize, reopened, ready_for_review]", workflow("release-pr.yml"))
        build = job("release-pr.yml", "build")
        self.assertIn("needs: [changes, gate]", build)
        self.assertIn("needs.gate.outputs.run == ''", build)
        self.assertIn("ref: ${{ github.event.pull_request.head.sha }}", build)

    def test_the_required_check_fails_unless_the_files_exist(self):
        test = job("release-pr.yml", "test")
        self.assertIn("name: Test\n", test)
        self.assertIn("if: always()\n", test)
        script = test.split("        run: |\n", 1)[1]

        def passes(changes="success", gate="success", build="success", production="true", found=""):
            env = {"CHANGES": changes, "GATE": gate, "BUILD": build, "PRODUCTION": production, "FOUND": found}
            return subprocess.run([BASH, "-eo", "pipefail", "-c", script], env=env, capture_output=True).returncode == 0
        self.assertTrue(passes())
        self.assertTrue(passes(build="skipped", found="7"))
        self.assertTrue(passes(build="skipped", production="false"))
        for failing in ({"gate": "failure", "build": "skipped"}, {"gate": "cancelled"}, {"changes": "failure"},
                        {"build": "failure"}, {"build": "skipped"}, {"build": "cancelled"}):
            self.assertFalse(passes(**failing), failing)
        # No other job may report the required name.
        self.assertNotIn("name: Test\n", workflow("ci.yml"))

    def test_main_compiles_nothing_on_a_push(self):
        find = job("release.yml", "find")
        self.assertIn('EXTRA=(--required)\n          if [ "$MANUAL" = true ]; then EXTRA=(); fi', find)
        self.assertIn("if: github.event_name == 'workflow_dispatch' && needs.find.outputs.run == ''", job("release.yml", "build"))
        for name in ("release.yml",):
            for compiler in ("xcodebuild", "dotnet ", "swift build", "xcode-27", "windows-2022"):
                self.assertNotIn(compiler, workflow(name))

    def test_publishing_needs_the_signed_files(self):
        self.assertIn("needs: [version, mac, windows]", job("release-build.yml", "package"))
        self.assertIn("needs: [find, build]", job("release.yml", "sign"))
        # `build` is skipped on a push: without these conditions the implicit success() would skip publication.
        self.assertIn("needs.find.result == 'success'", job("release.yml", "sign"))
        self.assertIn("needs.sign.result == 'success'", job("release.yml", "publish"))
        for name in ("release.yml", "release-build.yml"):
            self.assertNotIn("always()", workflow(name))

    def test_only_main_releases_one_at_a_time(self):
        release = job("ci.yml", "release")
        self.assertIn("needs: [changes]", release)
        self.assertNotIn("always()", release)
        self.assertIn("github.ref == 'refs/heads/main' && (", release)
        # Without `inputs.release` the manual run releases nothing.
        self.assertIn("(github.event_name == 'workflow_dispatch' && inputs.release)", release)
        self.assertRegex(workflow("ci.yml"), r"(?s)\n      release:\n.*?type: boolean\n        default: false\n")
        self.assertIn("group: release\n      cancel-in-progress: false\n      queue: max\n", release)
        # The same list decides what the pull request builds and what a push releases.
        for name in ("ci.yml", "release-pr.yml"):
            self.assertIn("filters: .github/release-paths.yml", workflow(name))

    def test_the_key_stays_on_main(self):
        for name in ("release-pr.yml", "release-build.yml"):
            self.assertNotIn("secrets", workflow(name), name)
            self.assertNotIn("contents: write", workflow(name), name)
        self.assertNotIn("contents: write", workflow("windows-build.yml"))
        self.assertNotIn("real_key", workflow("release-build.yml"))
        self.assertIn("secrets.SPARKLE_PRIVATE_KEY", job("release.yml", "sign"))
        self.assertNotIn("SPARKLE_PRIVATE_KEY:", job("release.yml", "publish"))

    def test_the_collected_files_are_those_the_manifest_records(self):
        collected = job("release-build.yml", "mac").split("mkdir release-mac\n", 1)[1].split("\n", 1)[0]
        mac = {Path(word).name for word in collected.split()[1:-1]}
        self.assertEqual(mac, set(pr.BUILT) - set(pr.WINDOWS_ASSETS))


if __name__ == "__main__":
    unittest.main(verbosity=2)
