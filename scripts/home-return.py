#!/usr/bin/env python3
"""Time the return to Home, split by cause (#529), on the isolated UI fixture.

Builds a committed ref like scripts/profile-app.py, then runs the fixture's `home-return`
scenario: several rounds of arriving on Home, each variant leaving one part of the page out, with
the main thread's longest busy stretch, its total busy time and the time spent building the Home
model per arrival. Synthetic account and files only; no installed BeepBar is touched. Keep the
screen awake and run nothing else meanwhile.

  scripts/home-return.py                      # HEAD, 6 courses of 60 lessons, 8 rounds (~2 min after the build)
  scripts/home-return.py --courses 8 --lessons 300
  scripts/home-return.py --trace              # also one Time Profiler run of the scenario (slow to analyse)
  scripts/home-return.py --app PerformanceReports/home-return-<sha>/BeepbarUIFixture.app

`ms per arrival` rows are totals divided by the arrivals; `Nx` is how often it ran per arrival.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parent


def profile_app():
    spec = importlib.util.spec_from_file_location("profile_app", HERE / "profile-app.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ref", default="HEAD", help="committed ref to build; uncommitted edits are not measured")
    parser.add_argument("--app", type=Path, help="reuse a fixture bundle built earlier")
    parser.add_argument("--courses", type=int, default=6, help="synced courses (default %(default)s)")
    parser.add_argument("--lessons", type=int, default=60, help="lessons per course (default %(default)s)")
    parser.add_argument("--rounds", type=int, default=8, help="arrivals per variant (default %(default)s)")
    parser.add_argument("--trace", action="store_true", help="also record one Time Profiler run and analyse it")
    parser.add_argument("--dependency-cache", type=Path, help="a .build directory to copy packages from")
    args = parser.parse_args()

    driver = profile_app()
    sha = subprocess.run(["git", "-C", str(REPO), "rev-parse", "--verify", args.ref + "^{commit}"],
                         check=True, capture_output=True, text=True).stdout.strip()
    out = REPO / "PerformanceReports" / ("home-return-%s-%s" % (sha[:8], time.strftime("%Y%m%d-%H%M%S")))
    out.mkdir(parents=True)
    if args.app:
        executable = driver.fixture_executable(args.app)
    else:
        app = out / "BeepbarUIFixture.app"
        driver.build_fixture_app(REPO, sha, app, args.dependency_cache)
        executable = driver.fixture_executable(app)
    settings = {"BEEPBAR_UI_HOME_COURSES": str(args.courses), "BEEPBAR_UI_HOME_LESSONS": str(args.lessons),
                "BEEPBAR_UI_HOME_ROUNDS": str(args.rounds)}
    with tempfile.TemporaryDirectory(prefix="BeepbarHomeReturn-") as parent:
        report = out / "report.json"
        result = subprocess.run([str(executable), "--scenario", "home-return", "--report", str(report)],
                                env=dict(os.environ, BEEPBAR_UI_FIXTURE_TEMP_ROOT=parent, **settings),
                                capture_output=True, text=True, timeout=600)
        (out / "stderr.log").write_text(result.stderr)
        print(result.stdout, end="")
        data = json.loads(report.read_text()) if report.exists() else None
        if result.returncode or not data or not data.get("valid"):
            print("home-return failed: %s" % ((data or {}).get("error") or result.stderr[-2000:]), file=sys.stderr)
            return 1
        if args.trace:
            trace, _, notes = driver.record(executable, "home-return", out / "trace", Path(parent), 300,
                                            fixture_scenario="home-return", environment=settings)
            phases = driver.analyse(trace, out / "trace" / "report")["phases"]
            print(json.dumps(phases.get("ui.profile.homeReturnBlock", notes), indent=2))
    print("Reports: %s" % out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
