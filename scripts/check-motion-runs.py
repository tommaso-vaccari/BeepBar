#!/usr/bin/env python3
"""Check every raw motion run (not medians): python3 scripts/check-motion-runs.py REPORT_DIR [--runs 3].

Every run must be valid (complete, self-consistent, measured on AC power with Low Power Mode and
Reduce Motion off) and meet the frame budget of the display it was measured on.

--against BASELINE_DIR applies the same validity rules and run count to every baseline run (not
the frame budget, which the baseline may miss) and requires the same run conditions and resize
geometry (the commit SHA may differ: it is what is being compared).

--strict-single-skip also fails any single skipped frame; it needs no new measurement."""
import argparse
import json
import math
from pathlib import Path
import re
import sys

# Phase: declared animation length in ms, 0 for resize (every step animates). The harness
# (UIPerformanceHarness.runMotionSession) holds the same lengths; a report that differs is refused.
PHASES = {
    "navigate.course": 700, "navigate.home": 1010, "navigate.watchlist": 630, "navigate.home2": 1010,
    "navigate.news": 630, "navigate.home3": 1010, "sidebar.hide": 500, "sidebar.show": 500,
    "overlay.open": 340, "overlay.close": 220, "resize": 0,
}
CYCLES = 8
# The harness script: 90 display-link steps out and 90 back, growing the window by up to 260 x 140 pt
# (UIFixtureResizePlan: less on a small screen, never under half, the window never under the app's
# minimum size). The growth is recorded and must be the same in every run compared.
RESIZE_STEPS = 180
RESIZE_GROW = {"width": 260, "height": 140}
MINIMUM_GROW = {"width": 130, "height": 70}
MINIMUM_WINDOW = {"width": 960, "height": 600}
CONDITIONS = {"powerSource": str, "thermalState": int, "lowPowerMode": bool, "reduceMotion": bool,
              "displayMaximumFramesPerSecond": int,
              "displayModeRefreshRate": (int, float), "displayPixelWidth": int, "displayPixelHeight": int}
SIZES = ("baseSize", "startSize", "peakSize", "endSize")
# Same value as UIMotionMeter.skipToleranceMilliseconds: a single skipped frame sits on two budgets
# and timestamp jitter must not decide it. Longer than 2 budgets plus this fails.
SKIP_TOLERANCE_MS = 1.0
# The measured budget (the link's frame duration) may differ this much from 1000 / refresh rate.
BUDGET_TOLERANCE_MS = 0.5
# No quantity in a report comes near this. Bounding also keeps huge JSON integers out of floats.
LARGEST = 10 ** 12


def finite_number(value):
    # The comparisons are false for NaN and never convert a huge integer to float.
    return isinstance(value, (int, float)) and not isinstance(value, bool) and -LARGEST <= value <= LARGEST


def positive(value):
    return finite_number(value) and value > 0


def percentile(ordered, fraction):
    """Nearest rank, as UIMotionMeter.percentile."""
    return ordered[min(len(ordered) - 1, max(0, math.ceil(len(ordered) * fraction) - 1))]


def multiple(interval, budget):
    return math.floor(interval / budget + 0.5)


def display_budget(conditions):
    """One frame of the display in ms. Mode refresh is 0 on some built-in panels."""
    rate = conditions["displayModeRefreshRate"] or conditions["displayMaximumFramesPerSecond"]
    return 1000 / rate


class Run:
    """One inspected report: why it is invalid, where it misses the budget, what to compare."""

    def __init__(self, name):
        self.name = name
        self.invalid = []
        self.over_budget = []
        self.failed_phases = set()
        self.conditions = None
        self.growth = None
        self.geometry = None
        self.run_id = None
        self.started_at = None
        self.lines = []

    def reject(self, message):
        self.invalid.append(f"{self.name}: {message}")


def run_conditions(result, data):
    """Records the run identity and conditions, or why they make the run unusable."""
    run = data.get("motionRun")
    if not isinstance(run, dict):
        result.reject("missing run conditions")
        return
    sha = run.get("sourceSHA")
    if not isinstance(sha, str) or not re.fullmatch("[0-9a-f]{40}", sha):
        result.reject("missing or invalid sourceSHA")
        sha = None
    identifier = run.get("runID")
    if isinstance(identifier, str) and re.fullmatch("[0-9A-Fa-f-]{36}", identifier):
        result.run_id = identifier.upper()
    else:
        result.reject("missing or invalid runID")
    if positive(run.get("startedAt")):
        result.started_at = run["startedAt"]
    else:
        result.reject("missing or invalid startedAt")
    counts = {key: run.get(key) for key in ("watchlistBookmarks", "newsRows")}
    for key, value in counts.items():
        if type(value) is not int or not 0 < value <= LARGEST:
            result.reject(f"missing or invalid {key}")
    growth = run.get("resizeGrowth")
    if isinstance(growth, dict) and all(finite_number(growth.get(axis)) and MINIMUM_GROW[axis] <= growth[axis] <= RESIZE_GROW[axis]
                                        for axis in RESIZE_GROW):
        result.growth = {axis: growth[axis] for axis in RESIZE_GROW}
    else:
        result.reject("missing or invalid resizeGrowth (at least 130 x 70 pt, at most 260 x 140)")
    for side in ("start", "end"):
        values = run.get(side)
        if not isinstance(values, dict):
            result.reject(f"missing {side} conditions")
            return
        for key, kind in CONDITIONS.items():
            value = values.get(key)
            if kind is str:
                good = isinstance(value, str)
            elif kind is bool:
                good = isinstance(value, bool)
            elif key == "thermalState":
                good = type(value) is int and 0 <= value <= 3
            elif key == "displayModeRefreshRate":
                good = finite_number(value) and (value == 0 or value >= 1)
            else:
                good = type(value) is int and 0 < value <= LARGEST
            if not good:
                result.reject(f"missing or invalid {side} {key}")
                return
        if values["reduceMotion"]:
            result.reject(f"Reduce Motion is on ({side})")
        if values["lowPowerMode"]:
            result.reject(f"Low Power Mode is on ({side})")
        if values["thermalState"] >= 2:
            result.reject(f"thermal state is serious or worse ({side}: {values['thermalState']})")
        if values["powerSource"] != "AC Power":
            result.reject(f"not on AC power ({side}: {values['powerSource']})")
    for key in CONDITIONS:
        if run["start"][key] != run["end"][key]:
            result.reject(f"{key} changed during the run: {run['start'][key]} -> {run['end'][key]}")
    result.conditions = dict({key: run["start"][key] for key in CONDITIONS},
                             sourceSHA=sha, resizeGrowth=result.growth, **counts)


def resize_geometry(result, data, repetitions_expected):
    """Records the sizes of every resize repetition, or what is missing or incomplete."""
    repetitions = data.get("motionResize")
    if not isinstance(repetitions, list) or len(repetitions) != repetitions_expected:
        result.reject(f"expected {repetitions_expected} recorded resize repetitions")
        return
    geometry = []
    for index, repetition in enumerate(repetitions, 1):
        label = f"resize repetition {index}"
        if not isinstance(repetition, dict):
            result.reject(f"{label}: invalid record")
            return
        sizes = {key: repetition.get(key) for key in SIZES}
        for key, size in sizes.items():
            if not isinstance(size, dict) or not all(positive(size.get(axis)) for axis in RESIZE_GROW):
                result.reject(f"{label}: missing or invalid {key}")
                return
        steps = repetition.get("completedSteps")
        if type(steps) is not int or steps != RESIZE_STEPS:
            result.reject(f"{label}: completed {steps} of {RESIZE_STEPS} steps")
        if not positive(repetition.get("durationMilliseconds")):
            result.reject(f"{label}: missing or invalid durationMilliseconds")
        if repetition.get("onScreen") is not True:
            result.reject(f"{label}: the window was not fully on screen")
        for axis, minimum in MINIMUM_WINDOW.items():
            if sizes["baseSize"][axis] < minimum:
                result.reject(f"{label}: base {axis} {sizes['baseSize'][axis]} pt is under the app's minimum {minimum}")
        for axis, grow in (result.growth or {}).items():
            base = sizes["baseSize"][axis]
            # The last step leaves 1/90 of the growth, and later repetitions start there.
            rest = grow / (RESIZE_STEPS / 2)
            for key, low, high in (("peakSize", grow, grow), ("startSize", 0, rest), ("endSize", rest, rest)):
                offset = sizes[key][axis] - base
                if not low - 1 <= offset <= high + 1:
                    result.reject(f"{label}: {key} {axis} is {offset:+.1f} pt from the base size, expected {high:+.1f}")
        geometry.append(sizes)
    result.geometry = geometry


def phase_repetitions(result, label, phase, count, budget, active):
    """The raw repetitions of one phase if every value is usable and covers its duration."""
    repetitions = phase.get("repetitions")
    runs = phase.get("runs")
    if type(runs) is not int or runs != count or not isinstance(repetitions, list) or len(repetitions) != count:
        result.invalid.append(f"{label}: expected {count} repetitions")
        return None
    for index, repetition in enumerate(repetitions, 1):
        where = f"{label} repetition {index}"
        if not isinstance(repetition, dict):
            result.invalid.append(f"{where}: invalid record")
            return None
        for key in ("actionToCallbackProxyMilliseconds", "longestRunLoopTurnMilliseconds", "meteredMilliseconds"):
            if not positive(repetition.get(key)):
                result.invalid.append(f"{where}: missing or invalid {key}")
                return None
        skipped = repetition.get("duplicateTimestamps")
        if type(skipped) is not int or not 0 <= skipped <= LARGEST:
            result.invalid.append(f"{where}: missing or invalid duplicateTimestamps")
            return None
        intervals = repetition.get("intervalsMilliseconds")
        if not isinstance(intervals, list) or not intervals or not all(positive(value) for value in intervals):
            result.invalid.append(f"{where}: missing or invalid intervalsMilliseconds")
            return None
        total, metered = sum(intervals), repetition["meteredMilliseconds"]
        needed = max(active, metered - 3 * budget)
        # The declared length must have passed since the first callback after the action, however
        # long the action stalled.
        after_first = metered - repetition["actionToCallbackProxyMilliseconds"]
        if (total < needed - budget or after_first < active - budget
                or (active == 0 and len(intervals) + skipped < RESIZE_STEPS)):
            result.invalid.append(f"{where}: too few frames: {len(intervals)} intervals cover {total:.0f} ms "
                                  f"of {max(active, metered):.0f} ms, {after_first:.0f} ms after the first callback")
            return None
    return repetitions


def inspect_phase(result, name, phase, count, strict):
    label = f"{result.name}/{name}"
    active = PHASES[name]
    expected = display_budget(result.conditions)
    budget = phase.get("budgetMilliseconds")
    if not positive(budget):
        result.invalid.append(f"{label}: missing or invalid budgetMilliseconds")
        return
    if abs(budget - expected) > BUDGET_TOLERANCE_MS:
        result.invalid.append(f"{label}: budget {budget:.3f} ms does not match the display ({expected:.3f} ms)")
    declared = phase.get("activeMilliseconds")
    if not finite_number(declared) or declared != active:
        result.invalid.append(f"{label}: activeMilliseconds must be {active}")
        return
    repetitions = phase_repetitions(result, label, phase, count, expected, active)
    if repetitions is None:
        return
    ordered = sorted(value for repetition in repetitions for value in repetition["intervalsMilliseconds"])
    longest = max(repetition["longestRunLoopTurnMilliseconds"] for repetition in repetitions)
    # The reported summary must be the one the raw data gives: counted with the reported budget,
    # as the harness counted it.
    limit = 2 * budget + SKIP_TOLERANCE_MS
    late = [value for value in ordered if value > 1.5 * budget]
    recomputed = {
        "frames": len(ordered), "framesOver1_5": len(late),
        "framesOver2": sum(value > limit for value in ordered),
        "singleSkips": sum(value <= limit and multiple(value, budget) == 2 for value in ordered),
        "skippedFrames": sum(max(0, multiple(value, budget) - 1) for value in late),
        "intervalP50Milliseconds": percentile(ordered, 0.5), "intervalP95Milliseconds": percentile(ordered, 0.95),
        "intervalP99Milliseconds": percentile(ordered, 0.99), "intervalMaxMilliseconds": ordered[-1],
        "longestRunLoopTurnMilliseconds": longest,
        "wallMilliseconds": sum(repetition["meteredMilliseconds"] for repetition in repetitions),
    }
    for key, value in recomputed.items():
        reported = phase.get(key)
        if not finite_number(reported) or abs(reported - value) > 0.01:
            result.invalid.append(f"{label}: {key} is {reported}, the raw data gives {value:g}")
    turns = phase.get("turnsOverBudget")
    if type(turns) is not int or turns < sum(r["longestRunLoopTurnMilliseconds"] > budget for r in repetitions) or turns > LARGEST:
        result.invalid.append(f"{label}: invalid turnsOverBudget")

    # The budget verdict uses the display's frame, never the reported one.
    limit = 2 * expected + SKIP_TOLERANCE_MS
    within = []
    for repetition in repetitions:
        # The first interval holds the action's stall; the declared length counts from its end.
        elapsed = 0.0
        for index, value in enumerate(repetition["intervalsMilliseconds"]):
            if active and elapsed >= active:
                break
            within.append(value)
            elapsed += value if index else 0
    within.sort()
    p99, active_p99 = percentile(ordered, 0.99), percentile(within, 0.99)
    over = sum(value > limit for value in ordered)
    single = sum(value <= limit and multiple(value, expected) == 2 for value in ordered)
    latency = sorted(r["actionToCallbackProxyMilliseconds"] for r in repetitions)
    result.lines.append(
        f"{label}: p99 {p99:.1f} ms (active {active_p99:.1f}), max {ordered[-1]:.1f} ms, frames >2x {over}, "
        f"single skips {single}, duplicate timestamps {sum(r['duplicateTimestamps'] for r in repetitions)}, longest turn {longest:.1f} ms, action-to-callback proxy median "
        f"{percentile(latency, 0.5):.1f} max {latency[-1]:.1f} ms")
    if max(p99, active_p99) > 1.5 * expected or over or (strict and single):
        result.failed_phases.add(name)
        result.over_budget.append(
            f"{label}: p99={p99:.2f} ms (active {active_p99:.2f}), budget={expected:.2f} ms, "
            f"frames >2x={over}, single skips={single}")


def inspect_run(name, path, cycles=CYCLES, strict=False):
    result = Run(name)
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError, RecursionError) as error:
        result.reject(f"cannot read valid JSON: {error}")
        return result
    if not isinstance(data, dict) or data.get("valid") is not True or data.get("scenario") != "motion-session":
        result.reject("invalid motion-session report")
        return result
    resize_repetitions = max(1, cycles // 2)
    run_conditions(result, data)
    resize_geometry(result, data, resize_repetitions)
    phases = data.get("motion")
    if not isinstance(phases, list):
        result.reject("missing motion phases")
        return result
    seen = set()
    for phase in phases:
        if not isinstance(phase, dict) or not isinstance(phase.get("name"), str):
            result.reject("invalid phase")
            continue
        phase_name = phase["name"]
        if phase_name in seen:
            result.reject(f"duplicate phase {phase_name}")
            continue
        seen.add(phase_name)
        if phase_name in PHASES and result.conditions is not None:
            inspect_phase(result, phase_name, phase, resize_repetitions if phase_name == "resize" else cycles, strict)
    for phase_name in sorted(PHASES.keys() - seen):
        result.reject(f"missing phase {phase_name}")
    for phase_name in sorted(seen - PHASES.keys()):
        result.reject(f"unexpected phase {phase_name}")
    return result


def differences(reference, other, errors, ignored=()):
    """Records every condition or resize size that keeps two runs from being comparable."""
    if reference.conditions is not None and other.conditions is not None:
        for key, value in reference.conditions.items():
            if key not in ignored and other.conditions[key] != value:
                errors.append(f"{other.name}: {key} {other.conditions[key]} differs from {reference.name} {value}")
    if reference.geometry is not None and other.geometry is not None:
        for index, (a, b) in enumerate(zip(reference.geometry, other.geometry), 1):
            for key in SIZES:
                if any(abs(a[key][axis] - b[key][axis]) > 0.5 for axis in RESIZE_GROW):
                    errors.append(f"{other.name}: resize repetition {index} {key} differs from {reference.name}")


def inspect_directory(root, runs, errors, prefix="", cycles=CYCLES, strict=False):
    if not root.is_dir():
        errors.append(f"{prefix}not a report directory: {root}")
        return []
    expected = {f"run-{number}" for number in range(1, runs + 1)}
    actual = {path.name for path in root.glob("run-*") if path.is_dir()}
    for name in sorted(expected - actual):
        errors.append(f"{prefix}missing run directory: {name}")
    for name in sorted(actual - expected):
        errors.append(f"{prefix}unexpected run directory: {name}")
    return [inspect_run(prefix + name, root / name / "harness-report.json", cycles, strict)
            for name in sorted(expected & actual, key=lambda name: int(name[4:]))]


def duplicates(inspected, errors):
    """The same run must not count twice, within a report or between baseline and candidate."""
    for attribute, label in (("run_id", "runID"), ("started_at", "startedAt")):
        seen = {}
        for run in inspected:
            value = getattr(run, attribute)
            if value is None:
                continue
            if value in seen:
                errors.append(f"{run.name}: duplicate run: same {label} as {seen[value]}")
            seen.setdefault(value, run.name)


def evaluate(root, runs, against=None, strict=False, cycles=CYCLES, minimum_runs=3):
    """(errors, inspected candidate runs)."""
    if type(runs) is not int or runs < minimum_runs:
        return [f"at least {'three' if minimum_runs == 3 else minimum_runs} runs are required for #529"], []
    if runs > 1000:
        return ["too many runs"], []
    errors = []
    inspected = inspect_directory(root, runs, errors, cycles=cycles, strict=strict)
    for run in inspected:
        errors += run.invalid + run.over_budget
    for run in inspected[1:]:
        differences(inspected[0], run, errors)
    baseline = []
    if against is not None:
        baseline = inspect_directory(against, runs, errors, prefix="baseline/", cycles=cycles)
        for run in baseline:
            errors += run.invalid  # only what makes it usable: the baseline may miss the budget
        for run in baseline[1:]:
            differences(baseline[0], run, errors)
        if inspected and baseline:
            differences(baseline[0], inspected[0], errors, ignored=("sourceSHA",))
    duplicates(inspected + baseline, errors)
    return errors, inspected


def check(root, runs, against=None, strict=False):
    return evaluate(root, runs, against, strict)[0]


def resize_durations(root, runs):
    """One line per readable run; a missing or invalid record is reported by check()."""
    lines = []
    for number in range(1, runs + 1):
        try:
            data = json.loads((root / f"run-{number}" / "harness-report.json").read_text())
            values = [repetition["durationMilliseconds"] for repetition in data["motionResize"]]
            if all(finite_number(value) for value in values):
                lines.append(f"run-{number}: resize durations ms: " + ", ".join(f"{value:.0f}" for value in values))
        except (OSError, ValueError, KeyError, TypeError, RecursionError):
            continue
    return lines


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("report_dir", type=Path)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--against", type=Path, help="another report directory these runs will be compared with")
    parser.add_argument("--strict-single-skip", action="store_true", help="fail any single skipped frame")
    args = parser.parse_args()
    if args.runs < 3:
        parser.error("--runs must be at least 3 for #529")
    errors, inspected = evaluate(args.report_dir, args.runs, args.against, args.strict_single_skip)
    for run in inspected:
        for line in run.lines:
            print(line)
    for line in resize_durations(args.report_dir, min(args.runs, 1000)):
        print(line)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"PASS: {args.runs} runs, {len(PHASES)} phases per run")
    return 0


if __name__ == "__main__":
    sys.exit(main())
