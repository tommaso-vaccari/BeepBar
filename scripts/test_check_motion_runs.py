import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("check_motion_runs", Path(__file__).with_name("check-motion-runs.py"))
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class MotionRunChecks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.reports = []
        for number in range(1, 4):
            folder = self.root / f"run-{number}"
            folder.mkdir()
            report = {"valid": True, "scenario": "motion-session", "motion": [
                {"name": name, "budgetMilliseconds": 16.6667, "intervalP99Milliseconds": 25.0,
                 "frames": 100, "framesOver2": 0, "runs": 4 if name == "resize" else 8}
                for name in sorted(checker.PHASES)
            ]}
            self.reports.append(report)
            (folder / "harness-report.json").write_text(json.dumps(report))

    def write(self, index):
        (self.root / f"run-{index + 1}" / "harness-report.json").write_text(json.dumps(self.reports[index]))

    def test_all_runs_pass(self):
        self.assertEqual(checker.check(self.root, 3), [])

    def test_at_least_three_runs_are_required(self):
        self.assertIn("at least three runs", checker.check(self.root, 1)[0])
        self.assertIn("at least three runs", checker.check(self.root, 2)[0])
        result = subprocess.run([sys.executable, str(Path(checker.__file__)), str(self.root), "--runs", "1"],
                                capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("at least 3", result.stderr)

    def test_incomplete_or_invalid_repetitions_fail(self):
        for value in (None, 0, 7, True, 8.0):
            self.reports[0]["motion"][0]["runs"] = value
            self.write(0)
            self.assertTrue(any("run-1/" in error and "invalid metrics" in error for error in checker.check(self.root, 3)))
        resize = next(phase for phase in self.reports[1]["motion"] if phase["name"] == "resize")
        resize["runs"] = 3
        self.write(1)
        self.assertTrue(any("run-2/resize: invalid metrics" in error for error in checker.check(self.root, 3)))

    def test_one_run_fails_even_when_other_two_pass(self):
        self.reports[0]["motion"][0]["framesOver2"] = 1
        self.write(0)
        self.assertTrue(any("run-1/" in error and "frames >2x=1" in error for error in checker.check(self.root, 3)))

    def test_p99_over_budget(self):
        self.reports[2]["motion"][0]["intervalP99Milliseconds"] = 25.01
        self.write(2)
        self.assertTrue(any("run-3/" in error and "p99=" in error for error in checker.check(self.root, 3)))

    def test_missing_run_report_and_phase(self):
        (self.root / "run-1" / "harness-report.json").unlink()
        (self.root / "run-2" / "harness-report.json").unlink()
        (self.root / "run-2").rmdir()
        self.reports[2]["motion"].pop()
        self.write(2)
        errors = checker.check(self.root, 3)
        self.assertTrue(any("run-1: cannot read" in error for error in errors))
        self.assertTrue(any("missing run directory: run-2" in error for error in errors))
        self.assertTrue(any("run-3: missing phase" in error for error in errors))

    def test_invalid_nonfinite_duplicate_and_unexpected(self):
        self.reports[0]["motion"][0]["intervalP99Milliseconds"] = float("nan")
        self.reports[0]["motion"].append(self.reports[0]["motion"][1])
        self.reports[0]["motion"].append({"name": "bogus"})
        self.reports[1]["valid"] = False
        self.write(0)
        self.write(1)
        errors = checker.check(self.root, 3)
        for expected in ("invalid metrics", "duplicate phase", "unexpected phase", "invalid motion-session"):
            self.assertTrue(any(expected in error for error in errors), errors)


if __name__ == "__main__":
    unittest.main()
