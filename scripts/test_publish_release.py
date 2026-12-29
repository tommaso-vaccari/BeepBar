#!/usr/bin/env python3
"""Tests of the joint release (#945): `publish_release.py` against a fake GitHub, and the workflows that call
it. Standard library only; ci.yml runs it on every pull request."""
import contextlib
import io
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import publish_release as pr  # noqa: E402
import tested_tree as tt  # noqa: E402
import windows_release as wr  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
REPO = "o/BeepBar"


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
        (self.assets / "00-Beepbar.dmg").write_bytes(b"rebuilt")
        self.gh.log = []
        self.assertRaisesRegex(SystemExit, "00-Beepbar.dmg", self.publish)
        self.assertEqual(self.gh.log, [])

    def test_refuses_a_version_that_is_not_above_the_old_and_new_tag_names(self):
        self.gh.add("windows-v4.2.0")
        self.assertRaisesRegex(SystemExit, "not above the released 4.2.0", self.publish)
        self.assertEqual(self.gh.log, [])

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


class Versions(unittest.TestCase):
    def test_the_first_joint_version_is_above_both_platforms_of_4_1_0(self):
        tags = ["v4.0.2", "v4.1.0", "windows-v4.1.0", "windows-dev-v0.1.200", "windows-feed", "latest"]
        next_version = subprocess.run(["sh", str(ROOT / "scripts/release/build-version.sh"), "4.1", "v4.1.0"],
                                      capture_output=True, text=True, check=True).stdout.strip()
        self.assertEqual(next_version, "4.1.1")
        pr.require_above(next_version, tags)
        for taken in ("4.1.0", "4.0.9"):
            self.assertRaises(SystemExit, pr.require_above, taken, tags)


class Notes(unittest.TestCase):
    OLD = "# Windows\n\n## Unreleased\n\n## 2026-12-29\n\n- Old.\n"

    def notes(self, changelog):
        return pr.windows_notes(changelog, self.OLD, REPO)

    def test_a_new_section_is_the_notes(self):
        notes = self.notes(self.OLD.replace("## 2026-12-29", "## 2027-01-10\n\n- New.\n\n## 2026-12-29"))
        self.assertTrue(notes.startswith("- New.\n\n[Read the full changelog]"))
        self.assertIn("CHANGELOG-windows.md#2027-01-10", notes)
        self.assertNotIn("Old.", notes)

    def test_a_version_may_have_no_windows_changes(self):
        self.assertEqual(self.notes(self.OLD), pr.NO_WINDOWS_CHANGES + "\n")

    def test_refuses_entries_left_unreleased_or_an_empty_section(self):
        for changelog in (self.OLD.replace("## Unreleased\n", "## Unreleased\n\n- Pending.\n"),
                          self.OLD.replace("## 2026-12-29", "## 2027-01-10\n\n## 2026-12-29")):
            self.assertRaises(SystemExit, self.notes, changelog)

    def test_the_body_has_both_platforms_and_both_sources(self):
        body = pr.release_body(REPO, "4.1.1", "abc", "- Mac fix.", "- Windows fix.")
        self.assertLess(body.index("- Mac fix."), body.index("- Windows fix."))
        for name in ("00-Beepbar.dmg", *wr.STABLE_INSTALLERS.values()):
            self.assertIn(f"releases/latest/download/{name}", body)
        for name in ("ffmpeg-source.tar.gz", wr.STABLE_FFMPEG_SOURCE):
            self.assertIn(f"releases/download/v4.1.1/{name}", body)
        # Tom wants every release to close with it, as 4.1.0 did.
        self.assertTrue(body.endswith(f"\nFound a problem? [Issues](https://github.com/{REPO}/issues) and pull requests are welcome.\n"))


def workflow(name):
    return (ROOT / ".github/workflows" / name).read_text(encoding="utf-8")


def job(name, key):
    text = workflow(name).split(f"\n  {key}:\n", 1)[1]
    return re.split(r"\n  [\w-]+:\n", text, maxsplit=1)[0]


class TestedTree(unittest.TestCase):
    """A release needs a green full gate on dev of the same files; anything else stops it."""

    TREE = "gate-aaaa"

    def api(self, marker=TREE, expired=False, fork=False, **run):
        run = {"id": 7, "conclusion": "success", "event": "push", "head_branch": "dev", "path": tt.GATE,
               "head_repository": {"full_name": "O/BeepBar"}, **run}
        artifact = {"name": marker, "expired": expired,
                    "workflow_run": {"id": 7, "repository_id": 1, "head_repository_id": 2 if fork else 1}}

        def answer(path):
            if "/artifacts?name=" in path:
                return {"artifacts": [artifact] if path.split("name=")[1].split("&")[0] == marker else []}
            return run
        return answer

    def test_the_same_tree_passed_green_releases(self):
        self.assertEqual(tt.require(self.api(), REPO, self.TREE), "7")
        self.assertEqual(tt.require(self.api(event="workflow_dispatch"), REPO, self.TREE), "7")

    def test_anything_else_stops(self):
        def broken(path):
            raise subprocess.CalledProcessError(1, "gh")
        cases = {"another tree": self.api(marker="gate-bbbb"), "red": self.api(conclusion="failure"),
                 "cancelled": self.api(conclusion="cancelled"), "running": self.api(conclusion=None),
                 "expired": self.api(expired=True), "fork": self.api(fork=True),
                 "fork run": self.api(head_repository={"full_name": "x/BeepBar"}),
                 "another branch": self.api(head_branch="feature/x"), "a pull request": self.api(event="pull_request"),
                 "another workflow": self.api(path=".github/workflows/other.yml"), "API error": broken,
                 "odd answer": lambda path: {}}
        for name, api in cases.items():
            with self.subTest(name):
                self.assertRaisesRegex(SystemExit, "Re-run this job|re-run this job", tt.require, api, REPO, self.TREE)

    def test_only_a_gate_that_passed_every_job_records_the_tree(self):
        record = job("gate.yml", "record")
        self.assertIn("needs: [mac-tests, mac-app, windows-core, windows-app, scripts]", record)
        self.assertNotIn("always()", workflow("gate.yml"))
        self.assertNotIn("continue-on-error", workflow("gate.yml"))
        self.assertIn("if: github.ref == 'refs/heads/dev'", record)
        # Split in two machines, and nothing of `--release` left out.
        self.assertIn("run: bash scripts/ci-local.sh release tests\n", job("gate.yml", "mac-tests"))
        self.assertIn("run: bash scripts/ci-local.sh release app\n", job("gate.yml", "mac-app"))
        verify = (ROOT / "scripts/verify.sh").read_text(encoding="utf-8")
        self.assertIn('[[ "$part" == app ]] || run_checks\n[[ "$part" == app || "$part" == checks ]] || run_tests\n'
                      '[[ "$mode" == --release && ( "$part" == all || "$part" == app ) ]] || exit 0\n', verify)
        self.assertNotIn("actions/cache", "".join(line for line in job("release-build.yml", "mac").splitlines() if "FFmpeg" in line))
        self.assertNotIn("BeepBar-build/ffmpeg", workflow("release-build.yml"))
        # Called by the gate, every test job runs whatever changed: a skipped job would still be green.
        for name, jobs in (("windows-core.yml", ("windows-core", "windows-core-arm64")),
                           ("windows-app.yml", ("windows-app", "windows-app-arm64"))):
            for key in jobs:
                self.assertRegex(job(name, key), r"\n    if: inputs\.gate \|\| ")

    def test_the_pr_and_the_release_ask_for_the_gate_and_test_nothing(self):
        for name, key in (("ci.yml", "test"), ("release.yml", "gate")):
            self.assertIn("tested_tree.py require", job(name, key))
            self.assertIn("actions: read", job(name, key))
        self.assertIn("name: Test\n", job("ci.yml", "test"))
        self.assertIn("needs: [gate]", job("release.yml", "build"))
        for name in ("release.yml", "release-build.yml", "windows-build.yml"):
            for tests in ("ci-local.", "swift test", "test.ps1", "verify.sh", "dotnet test"):
                self.assertNotIn(tests, workflow(name), name)


class Proofs(unittest.TestCase):
    """A gate job is skipped only for a PR job of this repository that passed on the same files (#959)."""

    NAME = "proof-windows-core-x64-tc-aaaa"

    def api(self, expired=False, fork=False, job="success", job_name="Windows Core x64", **run):
        run = {"id": 9, "event": "pull_request", "path": ".github/workflows/windows-core.yml", "conclusion": "failure",
               "head_repository": {"full_name": "O/BeepBar"}, **run}
        artifact = {"name": self.NAME, "expired": expired,
                    "workflow_run": {"id": 9, "repository_id": 1, "head_repository_id": 2 if fork else 1}}

        def answer(path):
            if "/artifacts?name=" in path:
                return {"artifacts": [artifact] if path.split("name=")[1].split("&")[0] == self.NAME else []}
            if "/jobs?" in path:
                return {"jobs": [{"name": job_name, "conclusion": job}]}
            return run
        return answer

    def proven(self, api, toolchain="tc", tree="aaaa"):
        return tt.proof_run(api, REPO, "windows-core-x64", toolchain, tree)

    def test_the_same_files_and_toolchain_passed(self):
        # The run failed in another job: the job that records is the one that counts.
        self.assertEqual(self.proven(self.api()), "9")

    def test_any_doubt_runs(self):
        def broken(path):
            raise subprocess.CalledProcessError(1, "gh")
        for name, run in {"another tree": self.proven(self.api(), tree="bbbb"),
                          "another toolchain": self.proven(self.api(), toolchain="new"),
                          "expired": self.proven(self.api(expired=True)), "fork": self.proven(self.api(fork=True)),
                          "fork run": self.proven(self.api(head_repository={"full_name": "x/BeepBar"})),
                          "not a pull request": self.proven(self.api(event="push")),
                          "another workflow": self.proven(self.api(path=".github/workflows/other.yml")),
                          "job failed": self.proven(self.api(job="failure")),
                          "job skipped": self.proven(self.api(job="skipped")),
                          "another job": self.proven(self.api(job_name="Windows Core arm64")),
                          "API error": self.proven(broken)}.items():
            with self.subTest(name):
                self.assertIsNone(run)

    def test_each_proof_names_a_job_that_records_it(self):
        for key, (path, name) in tt.PROOFS.items():
            text = (ROOT / path).read_text(encoding="utf-8")
            self.assertRegex(text, rf"\n    name: .*{re.escape(name)}")
            self.assertIn(f"proof-name {key} ", text)

    def test_the_gate_saves_the_key_that_prs_and_caches_yml_use(self):
        def keys(name):
            return set(re.findall(r"swiftbuild-v2-\S.*?hashFiles\('Package.swift', 'Package.resolved'\) }}", workflow(name)))
        for name in ("gate.yml", "caches.yml"):
            saved = {key.replace("steps.toolchain.outputs.fingerprint", "X") for key in keys(name)}
            self.assertEqual(saved, {"swiftbuild-v2-${{ X }}-${{ hashFiles('Package.swift', 'Package.resolved') }}"}, name)
        self.assertIn('prefix=swiftbuild-v2-${fingerprint}-', workflow("ci.yml"))


class Workflows(unittest.TestCase):
    def test_publishing_needs_both_builds(self):
        self.assertIn("needs: [version, mac, windows]", job("release-build.yml", "assemble"))
        self.assertIn("needs: [build]", job("release.yml", "publish"))
        self.assertIn("uses: ./.github/workflows/release-build.yml", job("release.yml", "build"))
        for name in ("release.yml", "release-build.yml"):
            self.assertNotIn("always()", workflow(name))

    def test_only_main_releases_after_the_gate_one_at_a_time(self):
        release = job("ci.yml", "release")
        self.assertIn("needs: [changes]", release)
        self.assertNotIn("always()", release)
        self.assertIn("github.ref == 'refs/heads/main' && (", release)
        # Without `inputs.release` the manual run releases nothing.
        self.assertIn("(github.event_name == 'workflow_dispatch' && inputs.release)", release)
        self.assertRegex(workflow("ci.yml"), r"(?s)\n      release:\n.*?type: boolean\n        default: false\n")
        self.assertIn("group: release\n      cancel-in-progress: false\n      queue: max\n", release)

    def test_the_version_job_refuses_a_released_commit(self):
        version = job("release-build.yml", "version")
        self.assertIn("git tag --points-at HEAD --list 'v[0-9]*'", version)
        self.assertIn("publish_release.py check-version", version)

    def test_a_dry_run_never_gets_the_real_key_nor_write_access(self):
        text = workflow("release-build.yml")
        self.assertNotIn("contents: write", text)
        uses = [line for line in text.splitlines() if "secrets.SPARKLE_PRIVATE_KEY" in line]
        self.assertEqual(len(uses), 2)
        for line in uses:
            self.assertIn("inputs.release && secrets.SPARKLE_PRIVATE_KEY || ''", line)
        self.assertIn("real_key: ${{ inputs.release || false }}", text)
        self.assertNotIn("contents: write", workflow("windows-build.yml"))

    def test_the_collected_files_are_the_assets_of_a_release(self):
        collected = job("release-build.yml", "mac").split("mkdir release-mac\n", 1)[1].split("\n", 1)[0]
        self.assertEqual({Path(word).name for word in collected.split()[1:-1]}, {*pr.MAC_ASSETS, "release-notes.md"})
        # The Mac feed keeps its name and points at the versioned release.
        self.assertIn("releases/download/v$FULL_VERSION/00-Beepbar.dmg", job("release-build.yml", "mac"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
