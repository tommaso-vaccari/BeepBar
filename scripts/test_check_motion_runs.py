import copy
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


def motion_run(sha="a" * 40):
    conditions = {"powerSource": "AC Power", "thermalState": 0, "lowPowerMode": False, "reduceMotion": False,
                  "displayMaximumFramesPerSecond": 60,
                  "displayModeRefreshRate": 60.0, "displayPixelWidth": 2560, "displayPixelHeight": 1664}
    return {"sourceSHA": sha, "start": dict(conditions), "end": dict(conditions)}


def resize():
    def size(dw, dh):
        return {"width": 1000 + dw, "height": 700 + dh}
    return [{"completedSteps": 180, "durationMilliseconds": 3000.0 + index, "baseSize": size(0, 0), "startSize": size(0, 0) if index == 0 else size(3, 2),
             "peakSize": size(260, 140), "endSize": size(3, 2)} for index in range(4)]


class MotionRunChecks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.reports = []
        for number in range(1, 4):
            folder = self.root / f"run-{number}"
            folder.mkdir()
            report = {"valid": True, "scenario": "motion-session", "motionRun": motion_run(), "motionResize": resize(), "motion": [
                {"name": name, "budgetMilliseconds": 16.6667, "intervalP99Milliseconds": 25.0,
                 "frames": 100, "framesOver2": 0, "runs": 4 if name == "resize" else 8}
                for name in sorted(checker.PHASES)
            ]}
            self.reports.append(report)
            (folder / "harness-report.json").write_text(json.dumps(report))

    def write(self, index):
        (self.root / f"run-{index + 1}" / "harness-report.json").write_text(json.dumps(self.reports[index]))

    def assert_error(self, expected):
        errors = checker.check(self.root, 3)
        self.assertTrue(any(expected in error for error in errors), errors)

    def assert_fails(self, mutate, expected, index=1):
        original = copy.deepcopy(self.reports[index])
        mutate(self.reports[index])
        self.write(index)
        self.assert_error(expected)
        self.reports[index] = original
        self.write(index)

    def test_resize_record_missing(self):
        self.assert_fails(lambda r: r.pop("motionResize"), "run-2: expected 4 recorded resize")
        self.assert_fails(lambda r: r["motionResize"].pop(), "run-2: expected 4 recorded resize")
        for key in checker.SIZES:
            self.assert_fails(lambda r: r["motionResize"][0].pop(key), f"missing or invalid {key}")

    def test_resize_incomplete_steps_or_distance(self):
        for steps in (None, 0, 179, 181, 180.0):
            self.assert_fails(lambda r: r["motionResize"][2].update(completedSteps=steps),
                              f"run-2: resize repetition 3: completed {steps} of 180 steps")
        self.assert_fails(lambda r: r["motionResize"][0]["peakSize"].update(width=1200), "peakSize width")
        self.assert_fails(lambda r: r["motionResize"][0]["endSize"].update(height=770), "endSize height")
        self.assert_fails(lambda r: r["motionResize"][1]["startSize"].update(width=1100), "startSize width")

    def test_resize_duration_is_recorded_but_never_compared(self):
        for repetition in self.reports[1]["motionResize"]:
            repetition["durationMilliseconds"] = 9000.0
        self.write(1)
        self.assertEqual(checker.check(self.root, 3), [])
        result = subprocess.run([sys.executable, str(Path(checker.__file__)), str(self.root)],
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("run-2: resize durations ms: 9000, 9000, 9000, 9000", result.stdout)
        for value in (None, 0, -1, float("nan")):
            self.assert_fails(lambda r: r["motionResize"][3].update(durationMilliseconds=value),
                              "run-2: resize repetition 4: missing or invalid durationMilliseconds")

    def test_resize_sizes_must_match_between_runs(self):
        def shifted(report):
            for repetition in report["motionResize"]:
                for key in checker.SIZES:
                    repetition[key]["width"] += 40
        self.assert_fails(shifted, "run-2: resize repetition 1 baseSize differs from run-1")

    def test_run_conditions_missing_or_invalid(self):
        self.assert_fails(lambda r: r.pop("motionRun"), "run-2: missing run conditions")
        self.assert_fails(lambda r: r["motionRun"].pop("end"), "missing end conditions")
        for sha in (None, "78b9289a"):
            self.assert_fails(lambda r: r["motionRun"].update(sourceSHA=sha), "invalid sourceSHA")
        for key in checker.CONDITIONS:
            self.assert_fails(lambda r: r["motionRun"]["start"].pop(key), f"missing or invalid start {key}")
        self.assert_fails(lambda r: r["motionRun"]["start"].update(displayMaximumFramesPerSecond=0), "invalid start")

    def test_run_conditions_must_match(self):
        changed = {"powerSource": "Battery Power", "thermalState": 1, "lowPowerMode": True, "reduceMotion": True,
                   "displayMaximumFramesPerSecond": 120,
                   "displayModeRefreshRate": 120.0, "displayPixelWidth": 3024, "displayPixelHeight": 1964}
        for key, value in changed.items():
            def both(report):
                report["motionRun"]["start"][key] = report["motionRun"]["end"][key] = value
            self.assert_fails(both, f"run-2: {key} {value} differs from run-1")
            self.assert_fails(lambda r: r["motionRun"]["end"].update({key: value}), f"{key} changed during the run")
        self.assert_fails(lambda r: r["motionRun"].update(sourceSHA="b" * 40), "run-2: sourceSHA")

    def test_against_a_baseline_ignores_only_the_sha_and_its_budget(self):
        with tempfile.TemporaryDirectory() as other:
            baseline = Path(other)
            (baseline / "run-1").mkdir()
            report = copy.deepcopy(self.reports[0])
            report["motionRun"]["sourceSHA"] = "b" * 40
            report["motion"][0]["framesOver2"] = 5
            path = baseline / "run-1" / "harness-report.json"
            path.write_text(json.dumps(report))
            self.assertEqual(checker.check(self.root, 3, baseline), [])
            report["motionRun"]["start"]["powerSource"] = report["motionRun"]["end"]["powerSource"] = "Battery Power"
            path.write_text(json.dumps(report))
            self.assertEqual(checker.check(self.root, 3, baseline),
                             ["run-1: powerSource AC Power differs from baseline Battery Power"])
            path.unlink()
            self.assertIn("baseline: cannot read", checker.check(self.root, 3, baseline)[0])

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
