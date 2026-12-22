#!/usr/bin/env python3
"""Check every raw motion run (not medians): python3 scripts/check-motion-runs.py REPORT_DIR [--runs 3].

--against BASELINE_DIR also requires the same run conditions and resize geometry as that report
(the commit SHA may differ: it is what is being compared). Resize durations are printed, never
compared: the distance is fixed and the duration is a measurement."""
import argparse
import json
import math
from pathlib import Path
import re
import sys

PHASES = frozenset({
    "navigate.course", "navigate.home", "navigate.watchlist", "navigate.home2", "navigate.news", "navigate.home3",
    "sidebar.hide", "sidebar.show", "overlay.open", "overlay.close", "resize",
})


# The harness script: 90 display-link steps out and 90 back, growing the window by this much.
RESIZE_STEPS, RESIZE_REPETITIONS = 180, 4
RESIZE_GROW = {"width": 260, "height": 140}
CONDITIONS = {"powerSource": str, "thermalState": int, "lowPowerMode": bool, "reduceMotion": bool,
              "displayMaximumFramesPerSecond": int,
              "displayModeRefreshRate": (int, float), "displayPixelWidth": int, "displayPixelHeight": int}
SIZES = ("baseSize", "startSize", "peakSize", "endSize")


def finite_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def run_conditions(name, data, errors):
    """The run's (sourceSHA, conditions), or None after recording why they cannot be compared."""
    run = data.get("motionRun")
    if not isinstance(run, dict):
        errors.append(f"{name}: missing run conditions")
        return None
    sha = run.get("sourceSHA")
    if not isinstance(sha, str) or not re.fullmatch("[0-9a-f]{40}", sha):
        errors.append(f"{name}: missing or invalid sourceSHA")
        sha = None
    for side in ("start", "end"):
        values = run.get(side)
        if not isinstance(values, dict):
            errors.append(f"{name}: missing {side} conditions")
            return None
        for key, kind in CONDITIONS.items():
            value = values.get(key)
            if (not isinstance(value, kind) or (kind is not bool and isinstance(value, bool))
                    or (kind is not str and not finite_number(value) and kind is not bool)
                    or (key.startswith("display") and key != "displayModeRefreshRate" and value <= 0)):
                errors.append(f"{name}: missing or invalid {side} {key}")
                return None
    for key in CONDITIONS:
        if run["start"][key] != run["end"][key]:
            errors.append(f"{name}: {key} changed during the run: {run['start'][key]} -> {run['end'][key]}")
    return dict({key: run["start"][key] for key in CONDITIONS}, sourceSHA=sha)


def resize_geometry(name, data, errors):
    """The sizes of every resize repetition, or None after recording what is missing or incomplete."""
    repetitions = data.get("motionResize")
    if not isinstance(repetitions, list) or len(repetitions) != RESIZE_REPETITIONS:
        errors.append(f"{name}: expected {RESIZE_REPETITIONS} recorded resize repetitions")
        return None
    geometry = []
    for index, repetition in enumerate(repetitions, 1):
        label = f"{name}: resize repetition {index}"
        if not isinstance(repetition, dict):
            errors.append(f"{label}: invalid record")
            return None
        sizes = {key: repetition.get(key) for key in SIZES}
        for key, size in sizes.items():
            if not isinstance(size, dict) or not all(finite_number(size.get(axis)) and size[axis] > 0 for axis in RESIZE_GROW):
                errors.append(f"{label}: missing or invalid {key}")
                return None
        steps = repetition.get("completedSteps")
        if type(steps) is not int or steps != RESIZE_STEPS:
            errors.append(f"{label}: completed {steps} of {RESIZE_STEPS} steps")
        duration = repetition.get("durationMilliseconds")
        if not finite_number(duration) or duration <= 0:
            errors.append(f"{label}: missing or invalid durationMilliseconds")
        for axis, grow in RESIZE_GROW.items():
            base = sizes["baseSize"][axis]
            # The last step leaves 1/90 of the growth, and later repetitions start there.
            rest = grow / (RESIZE_STEPS / 2)
            for key, low, high in (("peakSize", grow, grow), ("startSize", 0, rest), ("endSize", rest, rest)):
                offset = sizes[key][axis] - base
                if not low - 1 <= offset <= high + 1:
                    errors.append(f"{label}: {key} {axis} is {offset:+.1f} pt from the base size, expected {high:+.1f}")
        geometry.append(sizes)
    return geometry


def differences(label, reference_label, reference, other, errors, ignored=()):
    """Records every condition or resize size that keeps two runs from being comparable."""
    (conditions, geometry), (other_conditions, other_geometry) = reference, other
    if conditions is not None and other_conditions is not None:
        for key, value in conditions.items():
            if key not in ignored and other_conditions[key] != value:
                errors.append(f"{label}: {key} {other_conditions[key]} differs from {reference_label} {value}")
    if geometry is not None and other_geometry is not None:
        for index, (a, b) in enumerate(zip(geometry, other_geometry), 1):
            for key in SIZES:
                if any(abs(a[key][axis] - b[key][axis]) > 0.5 for axis in RESIZE_GROW):
                    errors.append(f"{label}: resize repetition {index} {key} differs from {reference_label}")


def check(root, runs, against=None):
    errors, evidence = [], {}
    if type(runs) is not int or runs < 3:
        return ["at least three runs are required for #529"]
    if not root.is_dir():
        return [f"not a report directory: {root}"]
    expected_dirs = {f"run-{number}" for number in range(1, runs + 1)}
    actual_dirs = {path.name for path in root.glob("run-*") if path.is_dir()}
    for name in sorted(expected_dirs - actual_dirs):
        errors.append(f"missing run directory: {name}")
    for name in sorted(actual_dirs - expected_dirs):
        errors.append(f"unexpected run directory: {name}")
    for name in sorted(expected_dirs & actual_dirs):
        path = root / name / "harness-report.json"
        try:
            data = json.loads(path.read_text())
        except (OSError, ValueError) as error:
            errors.append(f"{name}: cannot read valid JSON: {error}")
            continue
        if not isinstance(data, dict) or data.get("valid") is not True or data.get("scenario") != "motion-session":
            errors.append(f"{name}: invalid motion-session report")
            continue
        evidence[name] = (run_conditions(name, data, errors), resize_geometry(name, data, errors))
        phases = data.get("motion")
        if not isinstance(phases, list):
            errors.append(f"{name}: missing motion phases")
            continue
        seen = set()
        for phase in phases:
            if not isinstance(phase, dict) or not isinstance(phase.get("name"), str):
                errors.append(f"{name}: invalid phase")
                continue
            phase_name = phase["name"]
            if phase_name in seen:
                errors.append(f"{name}: duplicate phase {phase_name}")
                continue
            seen.add(phase_name)
            budget, p99 = phase.get("budgetMilliseconds"), phase.get("intervalP99Milliseconds")
            frames, over = phase.get("frames"), phase.get("framesOver2")
            repetitions = phase.get("runs")
            expected_repetitions = 4 if phase_name == "resize" else 8
            if (not finite_number(budget) or budget <= 0 or not finite_number(p99) or p99 < 0
                    or type(frames) is not int or frames <= 0 or type(over) is not int or not 0 <= over <= frames
                    or type(repetitions) is not int or repetitions != expected_repetitions):
                errors.append(f"{name}/{phase_name}: invalid metrics")
            elif p99 > 1.5 * budget or over != 0:
                errors.append(f"{name}/{phase_name}: p99={p99} ms, budget={budget} ms, frames >2x={over}")
        for phase_name in sorted(PHASES - seen):
            errors.append(f"{name}: missing phase {phase_name}")
        for phase_name in sorted(seen - PHASES):
            errors.append(f"{name}: unexpected phase {phase_name}")
    if evidence:
        first = min(evidence)
        for name in sorted(evidence):
            if name != first:
                differences(name, first, evidence[first], evidence[name], errors)
        if against is not None:
            # Only what makes the two reports comparable: the baseline may miss the frame budget.
            try:
                data = json.loads((against / "run-1" / "harness-report.json").read_text())
                if not isinstance(data, dict):
                    raise ValueError("not an object")
            except (OSError, ValueError) as error:
                errors.append(f"baseline: cannot read run-1: {error}")
            else:
                baseline = (run_conditions("baseline", data, errors), resize_geometry("baseline", data, errors))
                differences(first, "baseline", baseline, evidence[first], errors, ignored=("sourceSHA",))
    return errors


def resize_durations(root, runs):
    """One line per readable run; a missing or invalid record is reported by check()."""
    lines = []
    for number in range(1, runs + 1):
        try:
            data = json.loads((root / f"run-{number}" / "harness-report.json").read_text())
            values = [repetition["durationMilliseconds"] for repetition in data["motionResize"]]
            lines.append(f"run-{number}: resize durations ms: " + ", ".join(f"{value:.0f}" for value in values))
        except (OSError, ValueError, KeyError, TypeError):
            continue
    return lines


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report_dir", type=Path)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--against", type=Path, help="another report directory these runs will be compared with")
    args = parser.parse_args()
    if args.runs < 3:
        parser.error("--runs must be at least 3 for #529")
    errors = check(args.report_dir, args.runs, args.against)
    for line in resize_durations(args.report_dir, args.runs):
        print(line)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"PASS: {args.runs} runs, {len(PHASES)} phases per run")
    return 0


if __name__ == "__main__":
    sys.exit(main())
