#!/usr/bin/env python3
"""Profile the app's UI phases under Instruments on the isolated fixture and rank where time goes.

Builds a committed ref (or takes --app, a fixture bundle built by this script before), runs the
`profile-session` scenario of the isolated UI fixture under `xctrace` (Time Profiler + signposts
+ Hangs + Network Connections), runs scripts/profile-trace.py on each trace and writes one combined
ranking. Everything uses the synthetic fixture identity: no installed BeepBar, no real account,
no real data. Output goes under the ignored PerformanceReports/.

Scenarios (all are the fixture's `profile-session`, with different phase lengths):
  session   cold launch to Home, 10 Home <-> course round trips, Recordings listing arrival,
            scroll Recordings, What's New and Home, 10 s idle
  navigate  cold launch, 40 Home <-> course round trips, 2 s idle
  idle      cold launch, no navigation, 60 s idle

  scripts/profile-app.py --ref HEAD
  scripts/profile-app.py --app PerformanceReports/profile-builds/<sha>/BeepbarUIFixture.app --scenarios navigate
  scripts/profile-app.py --rank-only PerformanceReports/profile-<name>     # rebuild ranking.md from reports
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
IDENTITY = "beepbar-isolated-ui-fixture-v1"
SCENARIOS = {
    "session": {"BEEPBAR_UI_PROFILE_NAV_CYCLES": "10", "BEEPBAR_UI_PROFILE_IDLE_SECONDS": "10"},
    "navigate": {"BEEPBAR_UI_PROFILE_NAV_CYCLES": "40", "BEEPBAR_UI_PROFILE_IDLE_SECONDS": "2"},
    "interact": {"BEEPBAR_UI_PROFILE_NAV_CYCLES": "0", "BEEPBAR_UI_PROFILE_IDLE_SECONDS": "2", "BEEPBAR_UI_PROFILE_INTERACTIONS": "1"},
    "idle": {"BEEPBAR_UI_PROFILE_NAV_CYCLES": "0", "BEEPBAR_UI_PROFILE_IDLE_SECONDS": "60"},
}
INSTRUMENTS = ["--instrument", "os_signpost", "--instrument", "Hangs", "--instrument", "Hitches", "--instrument", "Network Connections"]
# The SwiftUI template also records swiftui-updates, which made a 2 minute run exceed 6 GB and minutes
# of saving. Time Profiler plus the instruments above answer the cost questions at a fraction of that.
DEFAULT_TEMPLATE = "Time Profiler"
# Harness and entry-point frames sit under every sample; they say nothing about the app.
HARNESS_SYMBOL = r"UIFixture|UIPerformanceMain|^main$|applicationDidFinishLaunching|^start$|ProfileSession"


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, HERE / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def ui_driver():
    return load("ui_benchmark", "ui-benchmark.py")


def build_fixture_app(repo, sha, destination, dependency_cache=None):
    """Compile `sha` in a temporary export and place the fixture bundle at `destination`."""
    driver = ui_driver()
    with tempfile.TemporaryDirectory(prefix="BeepbarProfileBuild-") as temporary:
        root = Path(temporary)
        source = root / "source"
        source.mkdir()
        driver.export_commit(repo, sha, source)
        scratch = root / "build"
        cache = Path(dependency_cache) if dependency_cache else repo / ".build"
        for name in ("artifacts", "checkouts", "repositories"):
            if (cache / name).is_dir():
                shutil.copytree(cache / name, scratch / name, symlinks=True)
        log = destination.parent / "build.log"
        build = ["swift", "build", "--disable-sandbox", "--scratch-path", str(scratch), "-c", "release",
                 "--arch", "arm64", "--product", "Beepbar", "-Xswiftc", "-DDEBUG", "-Xswiftc", "-DUI_PERFORMANCE_HARNESS"]
        driver.command(build, source, log, timeout=1800)
        binpath = Path(driver.command(["swift", "build", "--scratch-path", str(scratch), "-c", "release",
                                       "--arch", "arm64", "--show-bin-path"], source))
        executable = destination / "Contents" / "MacOS" / "beepbar-ui-fixture"
        executable.parent.mkdir(parents=True)
        shutil.copy2(binpath / "Beepbar", executable)
        if (binpath / "Sparkle.framework").exists():
            shutil.copytree(binpath / "Sparkle.framework", executable.parent / "Sparkle.framework", symlinks=True)
        with (destination / "Contents" / "Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": "io.github.tvaccari.beepbar.ui-fixture." + uuid.uuid4().hex,
                           "CFBundleExecutable": "beepbar-ui-fixture", "CFBundleName": "BeepBar UI Fixture",
                           "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "LSUIElement": False}, stream)
    return executable


def fixture_executable(app):
    executable = Path(app) / "Contents" / "MacOS" / "beepbar-ui-fixture"
    if not executable.is_file():
        raise RuntimeError("not a fixture bundle (no beepbar-ui-fixture): %s" % app)
    out = subprocess.run([str(executable), "--harness-identity"], capture_output=True, text=True, timeout=30)
    if out.stdout.strip() != IDENTITY:
        raise RuntimeError("refused: %s does not report the isolated fixture identity" % app)
    return executable


def record(executable, scenario, destination, fixture_parent, time_limit, template=DEFAULT_TEMPLATE,
           fixture_scenario="profile-session", environment=None):
    """One xctrace run of the fixture; returns (trace path, harness report dict or None, notes)."""
    destination.mkdir(parents=True, exist_ok=False)
    trace = destination / "run.trace"
    report = destination / "harness-report.json"
    environment = dict(SCENARIOS[scenario] if environment is None else environment, BEEPBAR_UI_FIXTURE_TEMP_ROOT=str(fixture_parent))
    command = ["xcrun", "xctrace", "record", "--template", template] + INSTRUMENTS + [
        "--output", str(trace), "--time-limit", "%ds" % time_limit, "--target-stdout", str(destination / "stdout.log")]
    for key, value in environment.items():
        command += ["--env", "%s=%s" % (key, value)]
    command += ["--launch", "--", str(executable), "--scenario", fixture_scenario, "--report", str(report)]
    started = time.time()
    result = subprocess.run(command, capture_output=True, text=True, timeout=time_limit + 120)
    (destination / "xctrace.log").write_text(result.stdout + result.stderr)
    notes = {"elapsedSeconds": round(time.time() - started, 1), "xctraceExit": result.returncode}
    data = json.loads(report.read_text()) if report.exists() else None
    if data is not None:
        notes["harnessValid"] = data.get("valid")
        notes["harnessError"] = data.get("error")
    if not trace.exists():
        raise RuntimeError("xctrace produced no trace; see %s" % (destination / "xctrace.log"))
    return trace, data, notes


def analyse(trace, prefix):
    result = subprocess.run([sys.executable, str(HERE / "profile-trace.py"), str(trace), "--out", str(prefix)],
                            capture_output=True, text=True, timeout=3600)
    if result.returncode:
        raise RuntimeError("profile-trace failed: " + result.stderr[-1000:])
    return json.loads(Path(str(prefix) + ".json").read_text())


# ---------------------------------------------------------------- ranking


def build_ranking(reports, top=10):
    """reports: {scenario: [report dict, ...]} -> combined ranking dict.

    Costs are summed over the runs of every scenario and divided by the number of runs, so the
    number is "per profile run"; each entry names the scenarios it appears in.
    """
    import re
    harness = re.compile(HARNESS_SYMBOL)
    symbols, phases, hangs, intervals = {}, {}, [], {}
    runs = sum(len(items) for items in reports.values()) or 1
    for scenario, items in reports.items():
        for report in items:
            for row in report["symbols"]["appInclusive"]:
                if harness.search(row["symbol"]):
                    continue
                entry = symbols.setdefault(row["symbol"], {"ms": 0.0, "scenarios": set()})
                entry["ms"] += row["ms"]
                entry["scenarios"].add(scenario)
            for name, phase in report["phases"].items():
                entry = phases.setdefault(name, {"mainThreadMs": 0.0, "wallMs": 0.0, "count": 0, "scenarios": set()})
                entry["mainThreadMs"] += phase["mainThreadMs"]
                entry["wallMs"] += phase["intervals"].get("totalMs", 0.0)
                entry["count"] += phase["intervals"].get("count", 0)
                entry["scenarios"].add(scenario)
            for hang in report["hangs"]["top"]:
                top_symbol = next((r for r in hang.get("attribution", {}).get("appInclusive", []) if not harness.search(r["symbol"])), None)
                hangs.append({"scenario": scenario, "startMs": hang["startMs"], "durationMs": hang["durationMs"],
                              "type": hang["type"], "topAppSymbol": top_symbol["symbol"] if top_symbol else None})
            for name, aggregate in report["signposts"]["aggregates"].items():
                if name.startswith("ui.profile."):
                    continue
                entry = intervals.setdefault(name, {"count": 0, "totalMs": 0.0, "maxMs": 0.0})
                entry["count"] += aggregate["count"]
                entry["totalMs"] += aggregate["totalMs"]
                entry["maxMs"] = max(entry["maxMs"], aggregate["maxMs"])
    hangs.sort(key=lambda hang: -hang["durationMs"])
    ranked_symbols = sorted(symbols.items(), key=lambda kv: -kv[1]["ms"])[:top * 2]
    ranked_phases = sorted(phases.items(), key=lambda kv: -kv[1]["mainThreadMs"])
    return {
        "runs": runs,
        "symbolsInclusive": [{"symbol": name, "msPerRun": data["ms"] / runs, "scenarios": sorted(data["scenarios"])} for name, data in ranked_symbols],
        "phases": [{"phase": name, "mainThreadMsPerRun": data["mainThreadMs"] / runs, "wallMsPerRun": data["wallMs"] / runs,
                    "intervals": data["count"], "scenarios": sorted(data["scenarios"])} for name, data in ranked_phases],
        "hangs": hangs[:top],
        "signposts": [{"name": name, **data} for name, data in sorted(intervals.items(), key=lambda kv: -kv[1]["totalMs"])],
        "hangTotals": {"count": sum(r["hangs"]["count"] for items in reports.values() for r in items),
                       "totalMs": sum(r["hangs"]["totalMs"] for items in reports.values() for r in items)},
    }


def render_ranking(ranking, meta):
    lines = ["# Where the time goes", "",
             "Source `%s`, %d run(s) across %s. Machine: %s. Power: %s." % (
                 meta.get("sourceSHA", "?"), ranking["runs"], ", ".join(meta.get("scenarios", [])), meta.get("model", "?"), meta.get("power", "?")),
             "", "Per-run numbers are main-thread CPU (Time Profiler samples) unless a column says wall.", "",
             "Hangs in total: %d, %.0f ms." % (ranking["hangTotals"]["count"], ranking["hangTotals"]["totalMs"]), "",
             "## Phases (main-thread CPU per run)", "",
             "| phase | main-thread CPU ms | wall ms | intervals |", "|---|---:|---:|---:|"]
    lines += ["| %s | %.0f | %.0f | %d |" % (p["phase"], p["mainThreadMsPerRun"], p["wallMsPerRun"], p["intervals"]) for p in ranking["phases"]]
    lines += ["", "## App symbols by inclusive main-thread time", "", "| # | symbol | ms per run | scenarios |", "|---:|---|---:|---|"]
    lines += ["| %d | %s | %.0f | %s |" % (i + 1, s["symbol"].replace("|", "\\|")[:110], s["msPerRun"], ", ".join(s["scenarios"]))
              for i, s in enumerate(ranking["symbolsInclusive"])]
    lines += ["", "## Longest hangs", "", "| scenario | start ms | duration ms | type | top app symbol |", "|---|---:|---:|---|---|"]
    lines += ["| %s | %.0f | %.0f | %s | %s |" % (h["scenario"], h["startMs"], h["durationMs"], h["type"], (h["topAppSymbol"] or "-")[:90]) for h in ranking["hangs"]]
    lines += ["", "## App signposts (all runs)", "", "| name | count | total ms | max ms |", "|---|---:|---:|---:|"]
    lines += ["| %s | %d | %.1f | %.1f |" % (s["name"], s["count"], s["totalMs"], s["maxMs"]) for s in ranking["signposts"]]
    return "\n".join(lines) + "\n"


def collect_reports(out):
    reports = {}
    for scenario in SCENARIOS:
        files = sorted((out / scenario).glob("run-*/report.json")) if (out / scenario).is_dir() else []
        if files:
            reports[scenario] = [json.loads(path.read_text()) for path in files]
    return reports


def write_ranking(out, meta):
    reports = collect_reports(out)
    ranking = build_ranking(reports)
    (out / "ranking.json").write_text(json.dumps(ranking, indent=2) + "\n")
    (out / "ranking.md").write_text(render_ranking(ranking, meta))
    return ranking


# ---------------------------------------------------------------- run


def preflight(driver, repo):
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise RuntimeError("requires macOS on Apple Silicon with Xcode Instruments")
    driver.require_unlocked_console(repo)
    try:
        return driver.power(repo)
    except RuntimeError:
        # Profiles are diagnostic, unlike the budgeted UI benchmark: run on battery, but say so.
        return "Battery Power (numbers are not comparable with AC runs)"


def run(args):
    driver = ui_driver()
    power = preflight(driver, REPO)
    if args.out.exists():
        raise RuntimeError("output directory exists: %s" % args.out)
    sha = driver.command(["git", "rev-parse", args.ref + "^{commit}"], REPO)
    args.out.mkdir(parents=True)
    meta = {"sourceSHA": sha if not args.app else "app:" + str(args.app), "scenarios": args.scenarios, "runs": args.runs,
            "power": power, "model": driver.command(["sysctl", "-n", "hw.model"], REPO),
            "macOS": driver.command(["sw_vers", "-productVersion"], REPO),
            "xctrace": driver.command(["xcrun", "xctrace", "version"], REPO), "runsDetail": []}
    if args.app:
        app = args.app.resolve()
    else:
        app = REPO / "PerformanceReports" / "profile-builds" / sha / "BeepbarUIFixture.app"
        if not app.exists():
            app.parent.mkdir(parents=True, exist_ok=True)
            print("building %s ..." % sha[:10], flush=True)
            build_fixture_app(REPO, sha, app, args.dependency_cache)
    executable = fixture_executable(app)
    meta["binarySHA256"] = hashlib.sha256(executable.read_bytes()).hexdigest()
    with tempfile.TemporaryDirectory(prefix="BeepbarProfileFixture-") as parent:
        for scenario in args.scenarios:
            for index in range(1, args.runs + 1):
                print("profiling %s run %d ..." % (scenario, index), flush=True)
                destination = args.out / scenario / ("run-%d" % index)
                trace, harness, notes = record(executable, scenario, destination, Path(parent), args.time_limit, args.template)
                report = analyse(trace, destination / "report")
                meta["runsDetail"].append(dict(notes, scenario=scenario, run=index))
                if notes.get("harnessError"):
                    print("  fixture reported: %s (trace still analysed)" % notes["harnessError"], file=sys.stderr)
                if not args.keep_traces:
                    shutil.rmtree(trace, ignore_errors=True)
    (args.out / "meta.json").write_text(json.dumps(meta, indent=2) + "\n")
    write_ranking(args.out, meta)
    print("wrote %s" % (args.out / "ranking.md"))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, help="new directory (default PerformanceReports/profile-<ref>-<time>)")
    parser.add_argument("--ref", default="HEAD", help="committed ref to build (default HEAD); uncommitted edits are not profiled")
    parser.add_argument("--app", type=Path, help="reuse a fixture bundle built earlier instead of building --ref")
    parser.add_argument("--scenarios", nargs="+", choices=sorted(SCENARIOS), default=["session"])
    parser.add_argument("--runs", type=int, default=1, help="traces per scenario (default 1)")
    parser.add_argument("--time-limit", type=int, default=300, help="seconds before xctrace stops a run (default 300)")
    parser.add_argument("--template", default=DEFAULT_TEMPLATE, help="Instruments template (default %(default)s; SwiftUI adds huge swiftui-updates data)")
    parser.add_argument("--keep-traces", action="store_true", help="keep the .trace bundles (large); reports are always kept")
    parser.add_argument("--dependency-cache", type=Path)
    parser.add_argument("--rank-only", type=Path, help="only rebuild ranking.md/json from the reports in this directory")
    args = parser.parse_args(argv)
    for name in ("out", "app", "rank_only", "dependency_cache"):
        if getattr(args, name):
            setattr(args, name, getattr(args, name).resolve())  # the fixture refuses relative report paths
    if args.runs < 1:
        parser.error("--runs must be positive")
    try:
        if args.rank_only:
            meta = json.loads((args.rank_only / "meta.json").read_text()) if (args.rank_only / "meta.json").exists() else {}
            write_ranking(args.rank_only, meta)
            print("wrote %s" % (args.rank_only / "ranking.md"))
            return 0
        if args.out is None:
            args.out = REPO / "PerformanceReports" / time.strftime("profile-%Y%m%d-%H%M%S")
        run(args)
    except (RuntimeError, OSError, subprocess.SubprocessError, ValueError) as error:
        print("profile-app failed: %s" % error, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
