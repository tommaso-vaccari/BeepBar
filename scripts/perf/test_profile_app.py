#!/usr/bin/env python3
"""Offline tests for profile-app.py ranking and safety checks. No app, build or Instruments is launched."""
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("profile_app", Path(__file__).with_name("profile-app.py"))
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)


def symbol(name, ms):
    return {"symbol": name, "samples": int(ms), "ms": ms, "percentOfMainThread": 10.0}


def report(hang_symbol="HomeContent.fileMenu"):
    return {
        "symbols": {"appInclusive": [symbol("main", 900), symbol("UIFixtureDelegate.run()", 800),
                                     symbol("HomeContent.fileMenu", 300), symbol("HomeModel.build()", 100)]},
        "phases": {"ui.profile.navigateHome": {"mainThreadMs": 250.0, "intervals": {"count": 10, "totalMs": 5000.0}}},
        "hangs": {"count": 1, "totalMs": 700.0, "top": [{"startMs": 5.0, "durationMs": 700.0, "type": "Hang",
                  "attribution": {"appInclusive": [symbol("UIFixtureDelegate.run()", 600), symbol(hang_symbol, 500)]}}]},
        "signposts": {"aggregates": {"courses.refresh": {"count": 1, "totalMs": 20.0, "maxMs": 20.0},
                                     "ui.profile.navigateHome": {"count": 10, "totalMs": 5000.0, "maxMs": 600.0}}},
    }


class RankingTests(unittest.TestCase):
    def test_harness_frames_are_excluded_and_costs_are_per_run(self):
        ranking = tool.build_ranking({"session": [report(), report()], "navigate": [report()]})
        self.assertEqual(ranking["runs"], 3)
        names = [row["symbol"] for row in ranking["symbolsInclusive"]]
        self.assertEqual(names, ["HomeContent.fileMenu", "HomeModel.build()"])
        self.assertEqual(ranking["symbolsInclusive"][0]["msPerRun"], 300.0)
        self.assertEqual(ranking["symbolsInclusive"][0]["scenarios"], ["navigate", "session"])

    def test_phases_hangs_and_signposts(self):
        ranking = tool.build_ranking({"session": [report()]})
        self.assertEqual(ranking["phases"][0]["mainThreadMsPerRun"], 250.0)
        self.assertEqual(ranking["hangs"][0]["topAppSymbol"], "HomeContent.fileMenu")
        self.assertEqual(ranking["hangTotals"], {"count": 1, "totalMs": 700.0})
        self.assertEqual([s["name"] for s in ranking["signposts"]], ["courses.refresh"])  # phases are not duplicated

    def test_markdown_lists_the_sections(self):
        ranking = tool.build_ranking({"session": [report()]})
        text = tool.render_ranking(ranking, {"sourceSHA": "abc", "scenarios": ["session"]})
        for expected in ("# Where the time goes", "HomeContent.fileMenu", "ui.profile.navigateHome", "courses.refresh"):
            self.assertIn(expected, text)

    def test_rank_only_rebuilds_from_reports(self):
        with tempfile.TemporaryDirectory() as temporary:
            out = Path(temporary)
            (out / "session" / "run-1").mkdir(parents=True)
            (out / "session" / "run-1" / "report.json").write_text(json.dumps(report()))
            self.assertEqual(tool.main(["--rank-only", str(out)]), 0)
            self.assertIn("HomeContent.fileMenu", (out / "ranking.md").read_text())


class SafetyTests(unittest.TestCase):
    @unittest.skipIf(os.name == "nt", "the fake Mac app is a shell script")
    def test_bundle_without_fixture_identity_is_refused(self):
        with tempfile.TemporaryDirectory() as temporary:
            bundle = Path(temporary) / "X.app"
            executable = bundle / "Contents" / "MacOS" / "beepbar-ui-fixture"
            executable.parent.mkdir(parents=True)
            executable.write_text("#!/bin/sh\necho Beepbar\n")
            executable.chmod(0o755)
            with self.assertRaises(RuntimeError):
                tool.fixture_executable(bundle)
            executable.write_text("#!/bin/sh\necho beepbar-isolated-ui-fixture-v1\n")
            self.assertEqual(tool.fixture_executable(bundle), executable)

    def test_installed_app_is_not_a_fixture(self):
        with self.assertRaises(RuntimeError):
            tool.fixture_executable(Path("/Applications/Beepbar.app"))


if __name__ == "__main__":
    unittest.main()
