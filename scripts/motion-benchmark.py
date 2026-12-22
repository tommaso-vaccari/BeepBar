#!/usr/bin/env python3
"""Measure the app's animations frame by frame on the isolated UI fixture, before/after a change.

Builds a committed ref (or takes --app, a fixture bundle built by profile-app.py or by this script),
runs the fixture's `motion-session` scenario and writes motion.json / motion.md. The scenario plays
page navigation, sidebar hide/show, the shortcuts sheet and a live window resize, and records per
phase: display-link frame intervals (p50/p95/p99/max, normalised to the display's frame budget),
frames over 1.5x and 2x budget, skipped frames and the longest main run-loop turn. Every run is
judged by scripts/check-motion-runs.py (validity and frame budget of the display); the exit status
is 1 when any single run fails, whatever the medians say.

  scripts/motion-benchmark.py --ref HEAD --runs 3
  scripts/motion-benchmark.py --app PerformanceReports/profile-builds/<sha>/BeepbarUIFixture.app
  scripts/motion-benchmark.py --hitches ...      # also record Instruments' Animation Hitches
  scripts/motion-benchmark.py --compare PerformanceReports/motion-A PerformanceReports/motion-B

Needs an unlocked GUI session with the display awake and, for comparable numbers, AC power and no
other build or test running (they steal CPU from the frames). It uses no screen recording, no
Accessibility and no computer control: the fixture drives its own window and the display link and
xctrace observe only the fixture process. Synthetic fixture data; never the installed app.
Output goes under the ignored PerformanceReports/.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
HITCH_TEMPLATE = "Animation Hitches"
METRICS = ["intervalP50Milliseconds", "intervalP95Milliseconds", "intervalP99Milliseconds", "intervalMaxMilliseconds",
           "framesOver1_5", "framesOver2", "singleSkips", "skippedFrames", "longestRunLoopTurnMilliseconds", "turnsOverBudget"]


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, HERE / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run_fixture(executable, destination, fixture_parent, cycles, hitches, time_limit):
    """One run of `motion-session`; returns (harness report dict, trace path or None, notes)."""
    destination.mkdir(parents=True, exist_ok=False)
    report = destination / "harness-report.json"
    environment = dict(os.environ, BEEPBAR_UI_FIXTURE_TEMP_ROOT=str(fixture_parent), BEEPBAR_UI_MOTION_CYCLES=str(cycles))
    target = [str(executable), "--scenario", "motion-session", "--report", str(report)]
    started = time.time()
    trace = None
    if hitches:
        trace = destination / "run.trace"
        command = ["xcrun", "xctrace", "record", "--template", HITCH_TEMPLATE, "--instrument", "os_signpost",
                   "--output", str(trace), "--time-limit", "%ds" % time_limit, "--target-stdout", str(destination / "stdout.log")]
        for key in ("BEEPBAR_UI_FIXTURE_TEMP_ROOT", "BEEPBAR_UI_MOTION_CYCLES"):
            command += ["--env", "%s=%s" % (key, environment[key])]
        result = subprocess.run(command + ["--launch", "--"] + target, capture_output=True, text=True, timeout=time_limit + 120)
        (destination / "xctrace.log").write_text(result.stdout + result.stderr)
    else:
        result = subprocess.run(target, env=environment, capture_output=True, text=True, timeout=time_limit + 60)
        (destination / "stdout.log").write_text(result.stdout + result.stderr)
    notes = {"elapsedSeconds": round(time.time() - started, 1), "exit": result.returncode}
    if not report.exists():
        raise RuntimeError("the fixture wrote no report; see %s" % destination)
    data = json.loads(report.read_text())
    if not data.get("valid") or not data.get("motion"):
        raise RuntimeError("fixture run invalid: %s" % data.get("error"))
    return data, trace, notes


def hitches_per_phase(trace, destination):
    """Instruments' hitches, attributed to the `ui.motion.*` signpost interval they start in."""
    prefix = destination / "trace-report"
    result = subprocess.run([sys.executable, str(HERE / "profile-trace.py"), str(trace), "--out", str(prefix), "--top", "5000"],
                            capture_output=True, text=True, timeout=3600)
    if result.returncode:
        raise RuntimeError("profile-trace failed: " + result.stderr[-1000:])
    report = json.loads(Path(str(prefix) + ".json").read_text())
    phases = {}
    for interval in report["signposts"]["intervals"]:
        name = interval.get("name", "")
        if not name.startswith("ui.motion."):
            continue
        entry = phases.setdefault(name[len("ui.motion."):], {"hitches": 0, "hitchMs": 0.0, "worstHitchMs": 0.0, "windowMs": 0.0})
        entry["windowMs"] += interval["durationMs"]
        for hitch in report["hitches"]["top"]:
            if interval["startMs"] <= hitch["startMs"] < interval["startMs"] + interval["durationMs"]:
                entry["hitches"] += 1
                entry["hitchMs"] += hitch["durationMs"]
                entry["worstHitchMs"] = max(entry["worstHitchMs"], hitch["durationMs"])
    for entry in phases.values():
        entry["hitchMsPerSecond"] = 1000 * entry["hitchMs"] / entry["windowMs"] if entry["windowMs"] else 0.0
    return phases, report["hitches"]


def median_runs(runs):
    """Per phase, the median of each metric over the runs (a single run is its own median)."""
    names = [phase["name"] for phase in runs[0]["motion"]]
    combined = []
    for name in names:
        rows = [phase for run in runs for phase in run["motion"] if phase["name"] == name]
        entry = {"name": name, "runs": len(rows), "frames": int(statistics.median(r["frames"] for r in rows)),
                 "budgetMilliseconds": statistics.median(r["budgetMilliseconds"] for r in rows)}
        for metric in METRICS:
            entry[metric] = statistics.median(r[metric] for r in rows)
        combined.append(entry)
    return combined


def verdict(name, failed, rejected):
    """No phase of a rejected run can be called a pass."""
    return "invalid" if rejected else "NO" if name in failed else "yes"


def render(summary, meta, failed, errors, rejected):
    lines = ["# Motion benchmark", "",
             "Source `%s`, %d run(s), %s cycles. Machine: %s, macOS %s. Power: %s." % (
                 meta.get("sourceSHA", "?"), meta.get("runs", 0), meta.get("cycles", "?"), meta.get("model", "?"), meta.get("macOS", "?"), meta.get("power", "?")),
             "", "Medians over runs. Interval = display-link callback to callback; budget = one frame of this display "
             "(%.1f ms). A late frame is > 1.5x budget; turn = longest main run-loop wake-to-sleep. "
             "\"pass\": NO when some run misses the budget in that phase, invalid when the report is rejected." % summary[0]["budgetMilliseconds"], "",
             "| phase | frames | p50 ms | p95 ms | p99 ms | max ms | >1.5x | >2x | skipped | longest turn ms | hitch ms/s | pass |",
             "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|:--:|"]
    for phase in summary:
        hitch = phase.get("hitchMsPerSecond")
        lines.append("| %s | %d | %.1f | %.1f | %.1f | %.1f | %d | %d | %d | %.1f | %s |" % (
            phase["name"], phase["frames"], phase["intervalP50Milliseconds"], phase["intervalP95Milliseconds"], phase["intervalP99Milliseconds"],
            phase["intervalMaxMilliseconds"], phase["framesOver1_5"], phase["framesOver2"], phase["skippedFrames"],
            phase["longestRunLoopTurnMilliseconds"], "%.1f" % hitch if hitch is not None else "-") + " %s |" % verdict(phase["name"], failed, rejected))
    lines += ["", "Pass criterion (every phase of every run): p99 interval <= 1.5x budget and no frame > 2x budget plus 1 ms. " +
              ("All runs pass." if not errors else "FAILED:"), ""]
    lines += ["- " + error for error in errors]
    return "\n".join(lines) + "\n"


def compare(before, after):
    a = {p["name"]: p for p in json.loads((before / "motion.json").read_text())["phases"]}
    b = {p["name"]: p for p in json.loads((after / "motion.json").read_text())["phases"]}
    lines = ["# Motion comparison", "", "A = %s, B = %s. Negative delta = B better." % (before.name, after.name), "",
             "| phase | p95 A | p95 B | Δ | skipped A | skipped B | longest turn A | longest turn B |", "|---|---:|---:|---:|---:|---:|---:|---:|"]
    for name in a:
        if name not in b:
            continue
        x, y = a[name], b[name]
        lines.append("| %s | %.1f | %.1f | %+.1f | %d | %d | %.1f | %.1f |" % (
            name, x["intervalP95Milliseconds"], y["intervalP95Milliseconds"], y["intervalP95Milliseconds"] - x["intervalP95Milliseconds"],
            x["skippedFrames"], y["skippedFrames"], x["longestRunLoopTurnMilliseconds"], y["longestRunLoopTurnMilliseconds"]))
    return "\n".join(lines) + "\n"


def run(args):
    profile = load("profile_app", "profile-app.py")
    driver = profile.ui_driver()
    power = profile.preflight(driver, REPO)
    if args.out.exists():
        raise RuntimeError("output directory exists: %s" % args.out)
    sha = driver.command(["git", "rev-parse", args.ref + "^{commit}"], REPO)
    args.out.mkdir(parents=True)
    if args.app:
        app = args.app.resolve()
    else:
        app = REPO / "PerformanceReports" / "profile-builds" / sha / "BeepbarUIFixture.app"
        if not app.exists():
            app.parent.mkdir(parents=True, exist_ok=True)
            print("building %s ..." % sha[:10], flush=True)
            profile.build_fixture_app(REPO, sha, app, args.dependency_cache)
    executable = profile.fixture_executable(app)
    meta = {"sourceSHA": sha if not args.app else "app:" + str(args.app), "runs": args.runs, "cycles": args.cycles, "power": power,
            "model": driver.command(["sysctl", "-n", "hw.model"], REPO), "macOS": driver.command(["sw_vers", "-productVersion"], REPO),
            "hitches": args.hitches, "runsDetail": []}
    runs, hitch_runs = [], []
    with tempfile.TemporaryDirectory(prefix="BeepbarMotionFixture-") as parent:
        for index in range(1, args.runs + 1):
            print("motion run %d/%d ..." % (index, args.runs), flush=True)
            destination = args.out / ("run-%d" % index)
            data, trace, notes = run_fixture(executable, destination, Path(parent), args.cycles, args.hitches, args.time_limit)
            runs.append(data)
            meta["runsDetail"].append(dict(notes, run=index, thermalState=data.get("thermalState"), lowPowerMode=data.get("lowPowerMode")))
            if trace:
                phases, totals = hitches_per_phase(trace, destination)
                hitch_runs.append(phases)
                (destination / "hitches.json").write_text(json.dumps({"phases": phases, "totals": totals}, indent=2) + "\n")
                if not args.keep_traces:
                    shutil.rmtree(trace, ignore_errors=True)
    summary = median_runs(runs)
    for phase in summary:
        rows = [h[phase["name"]] for h in hitch_runs if phase["name"] in h]
        if rows:
            phase["hitchMsPerSecond"] = statistics.median(r["hitchMsPerSecond"] for r in rows)
            phase["hitches"] = int(statistics.median(r["hitches"] for r in rows))
    checker = load("check_motion_runs", "check-motion-runs.py")
    errors, inspected = checker.evaluate(args.out, args.runs, strict=args.strict_single_skip, cycles=args.cycles, minimum_runs=1)
    failed = set().union(*(run.failed_phases for run in inspected))
    # Anything beyond a budget miss (an unusable or incomparable run) rejects the whole report.
    rejected = len(errors) > sum(len(run.over_budget) for run in inspected)
    meta["errors"] = errors
    (args.out / "motion.json").write_text(json.dumps({"meta": meta, "phases": summary}, indent=2) + "\n")
    (args.out / "motion.md").write_text(render(summary, meta, failed, errors, rejected))
    print("wrote %s" % (args.out / "motion.md"))
    print("all runs pass" if not errors else "FAILED:\n" + "\n".join(errors))
    return 1 if errors else 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, help="new directory (default PerformanceReports/motion-<time>)")
    parser.add_argument("--ref", default="HEAD", help="committed ref to build (default HEAD); uncommitted edits are not measured")
    parser.add_argument("--app", type=Path, help="reuse a fixture bundle instead of building --ref")
    parser.add_argument("--runs", type=int, default=3, help="runs; the report shows medians (default 3)")
    parser.add_argument("--cycles", type=int, default=8, help="repetitions of each scripted animation (default 8)")
    parser.add_argument("--hitches", action="store_true", help="record under xctrace (Animation Hitches) and add hitch ms/s per phase")
    parser.add_argument("--keep-traces", action="store_true")
    parser.add_argument("--strict-single-skip", action="store_true", help="also fail any single skipped frame")
    parser.add_argument("--time-limit", type=int, default=400, help="seconds before a run is stopped (default 400)")
    parser.add_argument("--dependency-cache", type=Path)
    parser.add_argument("--compare", nargs=2, type=Path, metavar=("BEFORE", "AFTER"), help="print a comparison of two output directories")
    args = parser.parse_args(argv)
    if args.compare:
        print(compare(*[path.resolve() for path in args.compare]))
        return 0
    for name in ("out", "app", "dependency_cache"):
        if getattr(args, name):
            setattr(args, name, getattr(args, name).resolve())  # the fixture refuses relative report paths
    if args.out is None:
        args.out = REPO / "PerformanceReports" / time.strftime("motion-%Y%m%d-%H%M%S")
    if args.runs < 1 or args.cycles < 1:
        parser.error("--runs and --cycles must be positive")
    try:
        return run(args)
    except (RuntimeError, OSError, subprocess.SubprocessError, ValueError) as error:
        print("motion-benchmark failed: %s" % error, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
