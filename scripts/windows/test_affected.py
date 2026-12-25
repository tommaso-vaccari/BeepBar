"""Tests for affected.py and the Claude Code hooks. Run: python -m unittest scripts/windows/test_affected.py"""

import json
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "hooks"))

import affected  # noqa: E402
import post_edit  # noqa: E402


def commands(result, level=None):
    return [c.command for c in result.checks if level is None or c.level == level]


class FakeRepo:
    """A temp dir standing in for the repository root, with only the files a test needs."""

    def __init__(self, files=(), boards=None):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        for f in files:
            p = self.root / f
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text("")
        if boards is not None:
            p = self.root / "scripts/windows/parity-boards.json"
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(json.dumps({"boards": boards}))

    def close(self):
        self.tmp.cleanup()


class ClassifyTests(unittest.TestCase):
    def setUp(self):
        self.repo = FakeRepo(files=["Tests/BeepbarCoreTests/FileStoreTests.swift",
                                    "Tests/BeepbarCoreTests/WebexStreamTests.swift",
                                    "scripts/windows/test_parity.py"],
                             boards={"WinHome": {"page": "home"}, "WinHomeDark": {"page": "home"},
                                     "WinSettings": {"page": "settings"}})

    def tearDown(self):
        self.repo.close()

    def classify(self, *files):
        return affected.classify(list(files), root=self.repo.root)

    def test_docs_only_needs_nothing(self):
        r = self.classify("docs/windows/ui-harness-plan.md", "README.md")
        self.assertEqual(r.checks, [])
        self.assertEqual(r.areas, ["docs"])

    def test_data_safety_path_requires_full_suite_review_and_targeted_tests(self):
        r = self.classify("Sources/BeepbarCore/Filesystem/FileStore.swift")
        self.assertIn("core-data-safety", r.areas)
        self.assertIn("swift test --filter 'FileStoreTests'", commands(r, "commit"))
        self.assertIn("./scripts/ci-local.ps1 -Arch x64", commands(r, "pr"))
        self.assertTrue(any("independent review" in c for c in commands(r, "pr")))

    def test_plain_core_change_has_no_review_step(self):
        r = self.classify("Sources/BeepbarCore/Recordings/WebexStream.swift")
        self.assertEqual(r.areas, ["core"])
        self.assertIn("swift test --filter 'WebexStreamTests'", commands(r, "commit"))
        self.assertFalse(any("review" in c for c in commands(r)))

    def test_core_file_without_matching_test_is_reported(self):
        r = self.classify("Sources/BeepbarCore/Domain/Course.swift")
        self.assertIn("swift test --filter <touched suites>", commands(r, "commit"))
        self.assertTrue(any("by hand" in n for n in r.notes))

    def test_view_change_asks_for_parity_on_the_matching_boards(self):
        r = self.classify("windows/app/BeepBar.App/Views/HomePage.xaml")
        self.assertIn("app-view", r.areas)
        parity = [c for c in commands(r, "commit") if "parity.py" in c]
        self.assertEqual(len(parity), 1)
        self.assertTrue(parity[0].endswith("--boards WinHome,WinHomeDark"))
        self.assertNotIn("dotnet test windows/app/BeepBar.sln --filter <Area>", commands(r))

    def test_view_model_change_runs_app_tests_not_parity(self):
        r = self.classify("windows/app/BeepBar.App/ViewModels/HomeViewModel.cs")
        self.assertIn("app-logic", r.areas)
        self.assertIn("dotnet test windows/app/BeepBar.sln --filter <Area>", commands(r, "commit"))
        self.assertFalse(any("parity.py" in c for c in commands(r)))

    def test_generated_theme_is_checked_by_its_generator_and_not_linted(self):
        r = self.classify("windows/app/BeepBar.App/Theme/Tokens.xaml")
        self.assertEqual(commands(r), ["python scripts/windows/gen-tokens.py --check"])

    def test_changed_script_runs_its_own_unit_tests(self):
        r = self.classify("scripts/windows/parity.py")
        self.assertEqual(commands(r), ["python -m unittest scripts/windows/test_parity.py"])

    def test_engine_and_abi(self):
        r = self.classify("Sources/BeepbarEngine/Settings.swift", "Sources/BeepbarHeadless/include/beepbar.h")
        self.assertIn("bash scripts/checks/check-engine-imports.sh", commands(r, "commit"))
        self.assertTrue(any("headless-smoke" in c for c in commands(r, "commit")))
        self.assertTrue(any("windows-c-api.md" in n for n in r.notes))

    def test_unknown_paths_are_flagged_not_dropped(self):
        r = self.classify("weird/thing.bin")
        self.assertIn("other", r.areas)
        self.assertTrue(any("weird/thing.bin" in n for n in r.notes))

    def test_windows_separators_are_normalised(self):
        r = self.classify("windows\\app\\BeepBar.App\\Views\\SettingsPage.xaml")
        self.assertTrue(any(c.endswith("--boards WinSettings") for c in commands(r)))

    def test_render_summary_has_no_reasons(self):
        r = self.classify("Sources/BeepbarCore/Recordings/WebexStream.swift")
        text = affected.render(r, summary=True)
        self.assertIn("Before commit:", text)
        self.assertNotIn("#", text)


class PostEditTests(unittest.TestCase):
    def test_swift_target_from_path(self):
        # `swift` may be missing on the test machine; only assert when it is there.
        cmds = post_edit.commands_for("Sources/BeepbarEngine/Settings.swift", platform="darwin")
        if post_edit.shutil.which("swift"):
            self.assertEqual(cmds, [["swift", "build", "--target", "BeepbarEngine"]])

    def test_mac_only_target_is_skipped_on_windows(self):
        self.assertEqual(post_edit.commands_for("Sources/BeepbarApp/Views/Home.swift", platform="win32"), [])

    def test_generated_and_unrelated_files_build_nothing(self):
        self.assertEqual(post_edit.commands_for("windows/app/BeepBar.App/Theme/Tokens.xaml"), [])
        self.assertEqual(post_edit.commands_for("docs/windows/ui-harness-plan.md"), [])


if __name__ == "__main__":
    unittest.main()
