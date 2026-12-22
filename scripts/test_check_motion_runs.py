import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import uuid

spec = importlib.util.spec_from_file_location("check_motion_runs", Path(__file__).with_name("check-motion-runs.py"))
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)

FRAME = 1000 / 60


def motion_run(sha="a" * 40, rate=60):
    conditions = {"powerSource": "AC Power", "thermalState": 0, "lowPowerMode": False, "reduceMotion": False,
                  "displayMaximumFramesPerSecond": rate, "displayModeRefreshRate": float(rate),
                  "displayPixelWidth": 2560, "displayPixelHeight": 1664}
    return {"sourceSHA": sha, "runID": str(uuid.uuid4()), "startedAt": 1_800_000_000 + uuid.uuid4().int % 10**8 / 1000,
            "watchlistBookmarks": 24, "newsRows": 12, "resizeGrowth": {"width": 260, "height": 140}, "start": dict(conditions), "end": dict(conditions)}


def resize():
    def size(dw, dh):
        return {"width": 1000 + dw, "height": 700 + dh}
    return [{"completedSteps": 180, "durationMilliseconds": 3000.0 + index, "baseSize": size(0, 0),
             "startSize": size(0, 0) if index == 0 else size(3, 2),
             "peakSize": size(260, 140), "endSize": size(3, 2), "onScreen": True} for index in range(4)]


def repetition(intervals):
    return {"intervalsMilliseconds": intervals, "actionToCallbackProxyMilliseconds": 12.0,
            "longestRunLoopTurnMilliseconds": 5.0, "meteredMilliseconds": sum(intervals), "duplicateTimestamps": 0}


def summarise(phase, budget=None):
    """The summary fields the harness derives from the raw data (kept independent of the checker)."""
    budget = budget or phase["budgetMilliseconds"]
    values = sorted(v for r in phase["repetitions"] for v in r["intervalsMilliseconds"])

    def rank(fraction):
        return values[-int(-len(values) * fraction // 1) - 1]
    late = [v for v in values if v > 1.5 * budget]
    phase.update({
        "runs": len(phase["repetitions"]), "frames": len(values), "budgetMilliseconds": budget,
        "intervalP50Milliseconds": rank(0.5), "intervalP95Milliseconds": rank(0.95),
        "intervalP99Milliseconds": rank(0.99), "intervalMaxMilliseconds": values[-1],
        "framesOver1_5": len(late), "framesOver2": sum(v > 2 * budget + 1 for v in values),
        "singleSkips": sum(v <= 2 * budget + 1 and int(v / budget + 0.5) == 2 for v in values),
        "skippedFrames": sum(max(0, int(v / budget + 0.5) - 1) for v in late),
        "longestRunLoopTurnMilliseconds": max(r["longestRunLoopTurnMilliseconds"] for r in phase["repetitions"]),
        "turnsOverBudget": sum(r["longestRunLoopTurnMilliseconds"] > budget for r in phase["repetitions"]),
        "wallMilliseconds": sum(r["meteredMilliseconds"] for r in phase["repetitions"]),
    })
    return phase


def motion_phase(name, frame=FRAME):
    active = checker.PHASES[name]
    count = 4 if name == "resize" else 8
    frames = 186 if name == "resize" else int((active + 100) / frame) + 2
    return summarise({"name": name, "activeMilliseconds": active, "budgetMilliseconds": frame,
                      "repetitions": [repetition([frame] * frames) for _ in range(count)]})


def report(sha="a" * 40):
    return {"valid": True, "scenario": "motion-session", "motionRun": motion_run(sha), "motionResize": resize(),
            "motion": [motion_phase(name) for name in sorted(checker.PHASES)]}


def phase_of(data, name):
    return next(phase for phase in data["motion"] if phase["name"] == name)


def set_intervals(data, name, changes, repetition_index=0, resummarise=True):
    """Replaces intervals of one repetition ({index: value}) and keeps the report self-consistent."""
    phase = phase_of(data, name)
    raw = phase["repetitions"][repetition_index]
    for index, value in changes.items():
        raw["intervalsMilliseconds"][index] = value
    raw["meteredMilliseconds"] = sum(raw["intervalsMilliseconds"])
    if resummarise:
        summarise(phase)


def set_conditions(key, value):
    def mutate(data):
        data["motionRun"]["start"][key] = data["motionRun"]["end"][key] = value
    return mutate


class MotionRunChecks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "candidate"
        self.reports = [report() for _ in range(3)]
        self.write_all(self.root, self.reports)

    def write_all(self, root, reports):
        for number, data in enumerate(reports, 1):
            (root / f"run-{number}").mkdir(parents=True, exist_ok=True)
            (root / f"run-{number}" / "harness-report.json").write_text(json.dumps(data))

    def write(self, index):
        self.write_all(self.root, self.reports)

    def baseline(self, mutate=None):
        root = Path(self.temporary.name) / "baseline"
        reports = [report("b" * 40) for _ in range(3)]
        if mutate:
            mutate(reports)
        self.write_all(root, reports)
        return root

    def assert_fails(self, mutate, expected, index=1, **kwargs):
        original = copy.deepcopy(self.reports[index])
        mutate(self.reports[index])
        self.write(index)
        errors = checker.check(self.root, 3, **kwargs)
        self.assertTrue(any(expected in error for error in errors), (expected, errors[:8]))
        self.reports[index] = original
        self.write(index)

    def test_all_runs_pass(self):
        self.assertEqual(checker.check(self.root, 3), [])
        self.assertEqual(checker.check(self.root, 3, self.baseline()), [])

    def test_latency_and_turn_are_required_and_printed(self):
        for key in ("actionToCallbackProxyMilliseconds", "longestRunLoopTurnMilliseconds", "meteredMilliseconds"):
            for value in (None, 0, -3, True, "1", 10**400):
                self.assert_fails(lambda r: phase_of(r, "navigate.home")["repetitions"][0].update({key: value}),
                                  f"missing or invalid {key}")
        result = subprocess.run([sys.executable, str(Path(checker.__file__)), str(self.root)],
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("action-to-callback proxy median 12.0 max 12.0 ms", result.stdout)
        self.assertIn("longest turn 5.0 ms", result.stdout)

    def test_stall_after_the_action_fails(self):
        self.assert_fails(lambda r: set_intervals(r, "overlay.open", {0: 1000.0}), "frames >2x=1")

    def test_budget_must_match_the_display(self):
        def looser(data):
            phase = phase_of(data, "navigate.news")
            summarise(phase, 2 * FRAME)
        self.assert_fails(looser, "budget 33.333 ms does not match the display (16.667 ms)")
        # A ProMotion display whose phase was throttled to 60 Hz: the looser budget is refused and
        # the verdict uses the 120 Hz frame anyway.
        def promotion(data):
            data["motionRun"] = motion_run(rate=120)
        self.assert_fails(promotion, "does not match the display (8.333 ms)")
        self.assert_fails(promotion, "p99=16.67 ms (active 16.67), budget=8.33 ms")
        for value in (None, 0, -1.0, 10**400):
            self.assert_fails(lambda r: phase_of(r, "resize").update(budgetMilliseconds=value),
                              "missing or invalid budgetMilliseconds")

    def test_refresh_rate_zero_uses_the_maximum(self):
        for data in self.reports:
            set_conditions("displayModeRefreshRate", 0)(data)
        self.write(0)
        self.assertEqual(checker.check(self.root, 3), [])

    def test_p99_limit_at_60_hz(self):
        def slow(value):
            def mutate(data):
                phase = phase_of(data, "overlay.close")
                for raw in phase["repetitions"]:
                    raw["intervalsMilliseconds"] = [value] * len(raw["intervalsMilliseconds"])
                    raw["meteredMilliseconds"] = sum(raw["intervalsMilliseconds"])
                summarise(phase)
            return mutate
        self.reports[1] = report()
        slow(24.9)(self.reports[1])
        self.write(1)
        self.assertEqual(checker.check(self.root, 3), [])
        self.assert_fails(slow(25.01), "p99=25.01")

    def test_single_skip_is_counted_and_only_strict_fails_it(self):
        for value in (2 * FRAME - 0.001, 2 * FRAME + 0.001, 2 * FRAME + 0.9):
            self.reports[1] = report()
            set_intervals(self.reports[1], "resize", {3: value})
            self.write(1)
            self.assertEqual(checker.check(self.root, 3), [], value)
            errors = checker.check(self.root, 3, strict=True)
            self.assertEqual(len(errors), 1, errors)
            self.assertIn("run-2/resize", errors[0])
            self.assertIn("single skips=1", errors[0])
        result = subprocess.run([sys.executable, str(Path(checker.__file__)), str(self.root), "--strict-single-skip"],
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 1)

    def test_beyond_two_budgets_and_tolerance_fails(self):
        self.assert_fails(lambda r: set_intervals(r, "resize", {3: 2 * FRAME + 1.01}), "frames >2x=1")

    def test_active_frames_are_not_diluted_by_the_tail(self):
        # Three late frames are under 1% of all 8 x 29 frames but over 1% of the 8 x 27 active ones.
        def mutate(data):
            for index in range(3):
                set_intervals(data, "overlay.open", {1: 30.0}, index)
            phase = phase_of(data, "overlay.open")
            for raw in phase["repetitions"]:
                raw["intervalsMilliseconds"] += [FRAME] * 20
                raw["meteredMilliseconds"] = sum(raw["intervalsMilliseconds"])
            summarise(phase)
        self.assert_fails(mutate, "p99=16.67 ms (active 30.00)")

    def test_duplicate_runs(self):
        def same(key):
            return lambda r: r["motionRun"].update({key: self.reports[0]["motionRun"][key]})
        self.assert_fails(same("runID"), "run-2: duplicate run: same runID as run-1")
        self.assert_fails(same("startedAt"), "run-2: duplicate run: same startedAt as run-1")
        for key, value in (("runID", None), ("runID", "x"), ("startedAt", 0), ("startedAt", 10**400),
                           ("watchlistBookmarks", 0), ("watchlistBookmarks", None), ("newsRows", 0), ("newsRows", None)):
            self.assert_fails(lambda r: r["motionRun"].update({key: value}), f"missing or invalid {key}")
        copied = self.baseline(lambda reports: reports.__setitem__(2, copy.deepcopy(self.reports[0])))
        errors = checker.check(self.root, 3, copied)
        self.assertTrue(any("duplicate run" in error and "baseline/run-3" in error for error in errors), errors)

    def test_too_few_frames_for_the_duration(self):
        def short(data):
            phase = phase_of(data, "navigate.home")
            phase["repetitions"][0] = repetition([FRAME] * 3)
            summarise(phase)
        self.assert_fails(short, "navigate.home repetition 1: too few frames")

        def uncovered(data):
            phase_of(data, "sidebar.hide")["repetitions"][0]["meteredMilliseconds"] += 500
            summarise(phase_of(data, "sidebar.hide"))
        self.assert_fails(uncovered, "sidebar.hide repetition 1: too few frames")

        def resize_steps(data):
            phase = phase_of(data, "resize")
            phase["repetitions"][0] = repetition([30.0] * 120)
            summarise(phase)
        self.assert_fails(resize_steps, "resize repetition 1: too few frames")

    def test_summary_must_match_the_raw_data(self):
        for key in ("frames", "framesOver1_5", "framesOver2", "singleSkips", "skippedFrames", "intervalP50Milliseconds",
                    "intervalP95Milliseconds", "intervalP99Milliseconds", "intervalMaxMilliseconds",
                    "longestRunLoopTurnMilliseconds", "wallMilliseconds"):
            self.assert_fails(lambda r: phase_of(r, "resize").update({key: phase_of(r, "resize")[key] + 1}),
                              f"run-2/resize: {key} is")
            self.assert_fails(lambda r: phase_of(r, "resize").pop(key), f"run-2/resize: {key} is None")
        # Faster raw data with a stale, worse summary, and the reverse, are both refused.
        self.assert_fails(lambda r: set_intervals(r, "resize", {0: 900.0}, resummarise=False), "raw data gives 900")
        self.assert_fails(lambda r: phase_of(r, "resize").update(turnsOverBudget=-1), "invalid turnsOverBudget")

    def test_zero_negative_or_non_numeric_intervals(self):
        for value in (0, -16.0, None, float("nan"), float("inf"), 10**400, "16"):
            self.assert_fails(lambda r: phase_of(r, "resize")["repetitions"][0]["intervalsMilliseconds"].__setitem__(0, value),
                              "missing or invalid intervalsMilliseconds")
        self.assert_fails(lambda r: phase_of(r, "resize")["repetitions"][0].update(intervalsMilliseconds=[]),
                          "missing or invalid intervalsMilliseconds")

    def test_unusable_conditions(self):
        for key, value, message in (("reduceMotion", True, "Reduce Motion is on"),
                                    ("lowPowerMode", True, "Low Power Mode is on"),
                                    ("thermalState", 2, "thermal state is serious or worse"),
                                    ("thermalState", 3, "thermal state is serious or worse"),
                                    ("thermalState", 4, "invalid start thermalState"),
                                    ("thermalState", -1, "invalid start thermalState"),
                                    ("thermalState", 10**400, "invalid start thermalState"),
                                    ("powerSource", "Battery Power", "not on AC power"),
                                    ("displayMaximumFramesPerSecond", 10**400, "invalid start"),
                                    ("displayModeRefreshRate", 10**400, "invalid start"),
                                    ("displayModeRefreshRate", -60, "invalid start"),
                                    ("displayPixelWidth", 0, "invalid start")):
            # In every run alike, so only the rule itself can reject it.
            original = copy.deepcopy(self.reports)
            for data in self.reports:
                set_conditions(key, value)(data)
            self.write(0)
            errors = checker.check(self.root, 3)
            self.assertTrue(any(message in error for error in errors), (key, value, errors[:5]))
            self.reports = original
            self.write(0)

    def test_run_conditions_missing_or_different(self):
        self.assert_fails(lambda r: r.pop("motionRun"), "run-2: missing run conditions")
        self.assert_fails(lambda r: r["motionRun"].pop("end"), "missing end conditions")
        for sha in (None, "78b9289a"):
            self.assert_fails(lambda r: r["motionRun"].update(sourceSHA=sha), "invalid sourceSHA")
        for key in checker.CONDITIONS:
            self.assert_fails(lambda r: r["motionRun"]["start"].pop(key), f"missing or invalid start {key}")
        for key, value in (("thermalState", 1), ("displayPixelWidth", 3024), ("displayPixelHeight", 1964)):
            self.assert_fails(set_conditions(key, value), f"run-2: {key} {value} differs from run-1")
            self.assert_fails(lambda r: r["motionRun"]["end"].update({key: value}), f"{key} changed during the run")
        self.assert_fails(lambda r: r["motionRun"].update(sourceSHA="b" * 40), "run-2: sourceSHA")
        self.assert_fails(lambda r: r["motionRun"].update(watchlistBookmarks=23), "watchlistBookmarks 23 differs")

    def test_growth_is_recorded_bounded_and_equal(self):
        def small(data, width=160, height=70):
            data["motionRun"]["resizeGrowth"] = {"width": width, "height": height}
            for index, item in enumerate(data["motionResize"]):
                base = item["baseSize"]
                rest = {"width": base["width"] + width / 90, "height": base["height"] + height / 90}
                item["peakSize"] = {"width": base["width"] + width, "height": base["height"] + height}
                item["endSize"] = rest
                item["startSize"] = rest if index else dict(base)
        for data in self.reports:
            small(data)
        self.write(0)
        self.assertEqual(checker.check(self.root, 3), [])
        errors = checker.check(self.root, 3, self.baseline())
        self.assertTrue(any("resizeGrowth" in error and "differs from baseline/run-1" in error for error in errors), errors)
        self.assert_fails(lambda r: small(r, 260, 140), "run-2: resizeGrowth")
        for growth in (None, {"width": 129, "height": 70}, {"width": 260, "height": 69}, {"width": 261, "height": 140},
                       {"width": 10**400, "height": 140}):
            self.assert_fails(lambda r: r["motionRun"].update(resizeGrowth=growth), "invalid resizeGrowth")
        self.assert_fails(lambda r: r["motionResize"][0]["baseSize"].update(height=599), "under the app's minimum")

    def test_metering_outlasts_a_long_stall(self):
        # The action stalled 900 ms and metering stopped 100 ms after it: truncated.
        def truncated(data):
            phase = phase_of(data, "navigate.home")
            phase["repetitions"][0] = repetition([900.0] + [FRAME] * 6)
            phase["repetitions"][0]["actionToCallbackProxyMilliseconds"] = 900.0
            summarise(phase)
        self.assert_fails(truncated, "navigate.home repetition 1: too few frames")

        # Metered in full, the report is valid, only over budget, and the frames after the stall
        # count as active ones.
        phase = phase_of(self.reports[1], "navigate.home")
        phase["repetitions"][0] = repetition([900.0] + [FRAME] * 68)
        phase["repetitions"][0]["actionToCallbackProxyMilliseconds"] = 900.0
        summarise(phase)
        self.write(1)
        errors = checker.check(self.root, 3)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("frames >2x=1", errors[0])

    def test_duplicate_timestamps_are_reported_not_rejected(self):
        phase_of(self.reports[1], "resize")["repetitions"][0]["duplicateTimestamps"] = 2
        self.write(1)
        self.assertEqual(checker.check(self.root, 3), [])
        result = subprocess.run([sys.executable, str(Path(checker.__file__)), str(self.root)],
                                capture_output=True, text=True, check=False)
        self.assertIn("duplicate timestamps 2", result.stdout)
        for value in (None, -1, 1.5, 10**400):
            self.assert_fails(lambda r: phase_of(r, "resize")["repetitions"][0].update(duplicateTimestamps=value),
                              "missing or invalid duplicateTimestamps")

    def test_resize_record(self):
        self.assert_fails(lambda r: r.pop("motionResize"), "run-2: expected 4 recorded resize")
        self.assert_fails(lambda r: r["motionResize"].pop(), "run-2: expected 4 recorded resize")
        for key in checker.SIZES:
            self.assert_fails(lambda r: r["motionResize"][0].pop(key), f"missing or invalid {key}")
        for steps in (None, 0, 179, 181, 180.0):
            self.assert_fails(lambda r: r["motionResize"][2].update(completedSteps=steps),
                              f"run-2: resize repetition 3: completed {steps} of 180 steps")
        self.assert_fails(lambda r: r["motionResize"][0]["peakSize"].update(width=1200), "peakSize width")
        self.assert_fails(lambda r: r["motionResize"][0]["endSize"].update(height=770), "endSize height")
        self.assert_fails(lambda r: r["motionResize"][1]["startSize"].update(width=1100), "startSize width")
        for value in (None, False):
            self.assert_fails(lambda r: r["motionResize"][3].update(onScreen=value), "not fully on screen")

        def shifted(data):
            for item in data["motionResize"]:
                for key in checker.SIZES:
                    item[key]["width"] += 40
        self.assert_fails(shifted, "run-2: resize repetition 1 baseSize differs from run-1")

    def test_resize_duration_is_recorded_but_never_compared(self):
        for item in self.reports[1]["motionResize"]:
            item["durationMilliseconds"] = 9000.0
        self.write(1)
        self.assertEqual(checker.check(self.root, 3), [])
        for value in (None, 0, -1, float("nan"), 10**400):
            self.assert_fails(lambda r: r["motionResize"][3].update(durationMilliseconds=value),
                              "run-2: resize repetition 4: missing or invalid durationMilliseconds")

    def test_huge_and_hostile_json_fail_cleanly(self):
        path = self.root / "run-2" / "harness-report.json"
        for text in ("1" * 10000, "[" * 200000, "[]", "{"):
            path.write_text(text)
            result = subprocess.run([sys.executable, str(Path(checker.__file__)), str(self.root)],
                                    capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 1)
            self.assertNotIn("Traceback", result.stderr)
        self.write(1)
        for key in ("frames", "runs", "activeMilliseconds", "intervalMaxMilliseconds"):
            self.assert_fails(lambda r: phase_of(r, "resize").update({key: 10**400}), "run-2/resize")

    def test_declared_length_and_repetitions(self):
        self.assert_fails(lambda r: phase_of(r, "navigate.home").update(activeMilliseconds=100),
                          "activeMilliseconds must be 1010")
        for value in (None, 0, 7, True, 8.0):
            self.assert_fails(lambda r: phase_of(r, "navigate.home").update(runs=value), "expected 8 repetitions")
        self.assert_fails(lambda r: phase_of(r, "resize")["repetitions"].pop(), "expected 4 repetitions")

    def test_against_applies_validity_and_run_count_to_every_baseline_run(self):
        def over_budget(reports):
            set_intervals(reports[2], "resize", {0: 400.0})
        self.assertEqual(checker.check(self.root, 3, self.baseline(over_budget)), [])
        for mutate, message in (
                (lambda reports: set_conditions("reduceMotion", True)(reports[2]), "baseline/run-3: Reduce Motion"),
                (lambda reports: reports[1]["motion"].pop(), "baseline/run-2: missing phase"),
                (lambda reports: reports[1]["motionResize"][0].update(onScreen=False), "baseline/run-2: resize"),
                (lambda reports: reports[2].update(motionRun=motion_run("c" * 40)), "baseline/run-3: sourceSHA"),
                (lambda reports: [set_conditions("displayPixelWidth", 3024)(r) for r in reports],
                 "run-1: displayPixelWidth 2560 differs from baseline/run-1")):
            errors = checker.check(self.root, 3, self.baseline(mutate))
            self.assertTrue(any(message in error for error in errors), (message, errors[:5]))
        short = self.baseline()
        (short / "run-3" / "harness-report.json").unlink()
        (short / "run-3").rmdir()
        self.assertIn("baseline/missing run directory: run-3", checker.check(self.root, 3, short))
        self.assertIn("baseline/not a report directory", checker.check(self.root, 3, short / "none")[0])

    def test_at_least_three_runs_are_required(self):
        self.assertIn("at least three runs", checker.check(self.root, 1)[0])
        self.assertIn("at least three runs", checker.check(self.root, 2)[0])
        result = subprocess.run([sys.executable, str(Path(checker.__file__)), str(self.root), "--runs", "1"],
                                capture_output=True, text=True, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("at least 3", result.stderr)

    def test_one_run_fails_even_when_other_two_pass(self):
        self.assert_fails(lambda r: set_intervals(r, "navigate.course", {0: 100.0}), "frames >2x=1", index=0)

    def test_missing_run_report_and_phase(self):
        (self.root / "run-1" / "harness-report.json").unlink()
        (self.root / "run-2" / "harness-report.json").unlink()
        (self.root / "run-2").rmdir()
        self.reports[2]["motion"].pop()
        (self.root / "run-3" / "harness-report.json").write_text(json.dumps(self.reports[2]))
        errors = checker.check(self.root, 3)
        self.assertTrue(any("run-1: cannot read" in error for error in errors))
        self.assertTrue(any("missing run directory: run-2" in error for error in errors))
        self.assertTrue(any("run-3: missing phase" in error for error in errors))

    def test_duplicate_unexpected_phase_and_invalid_report(self):
        self.reports[0]["motion"].append(self.reports[0]["motion"][1])
        self.reports[0]["motion"].append({"name": "bogus"})
        self.reports[1]["valid"] = False
        self.write(0)
        errors = checker.check(self.root, 3)
        for expected in ("duplicate phase", "unexpected phase", "invalid motion-session"):
            self.assertTrue(any(expected in error for error in errors), errors)


class MotionBenchmarkExit(unittest.TestCase):
    """motion-benchmark.py's verdict is per run, not over medians."""

    def setUp(self):
        spec = importlib.util.spec_from_file_location("motion_benchmark", Path(__file__).with_name("motion-benchmark.py"))
        self.benchmark = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.benchmark)

    def run_benchmark(self, reports):
        benchmark = self.benchmark
        with tempfile.TemporaryDirectory() as temporary:
            queue = list(reports)

            class Driver:
                def command(self, arguments, root):
                    return "a" * 40

            class Profile:
                def ui_driver(self):
                    return Driver()

                def preflight(self, driver, root):
                    return "AC"

                def fixture_executable(self, app):
                    return app

            def fixture(executable, destination, parent, cycles, hitches, time_limit):
                destination.mkdir()
                data = queue.pop(0)
                (destination / "harness-report.json").write_text(json.dumps(data))
                return data, None, {}

            real_load = benchmark.load
            benchmark.load = lambda name, filename: Profile() if name == "profile_app" else real_load(name, filename)
            benchmark.run_fixture = fixture
            out = Path(temporary) / "out"
            with contextlib.redirect_stdout(io.StringIO()):
                status = benchmark.main(["--app", temporary, "--out", str(out), "--runs", str(len(reports))])
            return status, (out / "motion.md").read_text()

    def test_one_failing_run_fails_the_benchmark(self):
        reports = [report() for _ in range(3)]
        status, text = self.run_benchmark(reports)
        self.assertEqual(status, 0, text)
        reports = [report() for _ in range(3)]
        set_intervals(reports[1], "resize", {0: 400.0})
        status, text = self.run_benchmark(reports)
        self.assertEqual(status, 1)
        self.assertIn("run-2/resize: p99=", text)
        self.assertRegex(text, r"\| resize \|.*\| NO \|")
        self.assertRegex(text, r"\| sidebar\.hide \|.*\| yes \|")

    def test_a_rejected_report_has_no_passing_phase(self):
        reports = [report() for _ in range(3)]
        set_conditions("reduceMotion", True)(reports[2])
        status, text = self.run_benchmark(reports)
        self.assertEqual(status, 1)
        self.assertNotIn("| yes |", text)
        self.assertRegex(text, r"\| resize \|.*\| invalid \|")


if __name__ == "__main__":
    unittest.main()
