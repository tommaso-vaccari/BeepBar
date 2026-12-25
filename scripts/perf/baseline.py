"""The body of scripts/perf/perf-baseline.sh; see its header for the options and what they touch."""
import argparse
import datetime
import hashlib
import json
import os
import platform
import statistics
import subprocess
import sys
import tempfile
import time

SUBSYSTEM = "io.github.tvaccari.beepbar.performance"
BUNDLE_ID = "io.github.tvaccari.beepbar"
SAMPLE_SECONDS = 5
LOG_SUBSYSTEM = "io.github.tvaccari.beepbar"
# A trial launch must never update the app it measures.
LAUNCH_DEFAULTS = ["-SUEnableAutomaticChecks", "NO", "-SUAutomaticallyUpdate", "NO"]
# Counts BeepBar's ordinary windows on screen. Owner, layer and bounds need no permission.
WINDOW_COUNT_SWIFT = """
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
print(windows.filter { $0[kCGWindowOwnerPID as String] as? Int == pid && $0[kCGWindowLayer as String] as? Int == 0 }.count)
"""


def run(*command, **options):
    return subprocess.run(command, check=True, capture_output=True, text=True, **options).stdout.strip()


def pid_of(binary):
    found = subprocess.run(["pgrep", "-f", f"^{binary}"], capture_output=True, text=True).stdout.split()
    return int(found[0]) if found else None


def busy():
    pattern = "(swift-build|swift-test|swiftpm-testing-helper|xcodebuild)( |$)"
    return subprocess.run(["pgrep", "-f", pattern], capture_output=True).returncode == 0


def rss_mb(pid):
    return round(int(run("ps", "-o", "rss=", "-p", str(pid))) / 1024, 1)


def signposts(since):
    """BeepBar's signposts from `since`, oldest first: (name, type, id, datetime)."""
    output = run("/usr/bin/log", "show", "--signpost", "--style", "ndjson",
                 "--start", since.strftime("%Y-%m-%d %H:%M:%S%z"),
                 "--predicate", f'subsystem == "{SUBSYSTEM}" AND process == "Beepbar"')
    found = []
    for line in output.splitlines():
        try:
            entry = json.loads(line)
            stamp = datetime.datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z")
            found.append((entry["signpostName"], entry["signpostType"], entry["signpostID"], stamp))
        except (ValueError, KeyError):
            continue
    return sorted(found, key=lambda item: item[3])


def first(entries, name, kind, since):
    return next((e[3] for e in entries if e[0] == name and e[1] == kind and e[3] >= since), None)


def interval_ms(entries, name, since):
    """Length of the first `name` interval that begins after `since`."""
    begin = next((e for e in entries if e[0] == name and e[1] == "begin" and e[3] >= since), None)
    if begin is None:
        return None
    end = next((e for e in entries if e[0] == name and e[1] == "end" and e[2] == begin[2] and e[3] >= begin[3]), None)
    return None if end is None else millis(begin[3], end[3])


def millis(start, end):
    return None if end is None else round((end - start).total_seconds() * 1000)


def now():
    return datetime.datetime.now().astimezone()


def archive_entries(since):
    """Recman archive entries logged since `since`, oldest first: (milliseconds, outcome, started)."""
    output = run("/usr/bin/log", "show", "--style", "ndjson",
                 "--start", since.strftime("%Y-%m-%d %H:%M:%S%z"),
                 "--predicate", f'subsystem == "{LOG_SUBSYSTEM}" AND category == "recordings" AND process == "Beepbar"')
    found, begun = [], None
    for line in output.splitlines():
        try:
            entry = json.loads(line)
            stamp = datetime.datetime.strptime(entry["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z")
            message = entry["eventMessage"]
        except (ValueError, KeyError):
            continue
        if message.startswith("Archive entry started"):
            begun = stamp
        elif message.startswith("Archive entry ended") and begun is not None:
            found.append((millis(begun, stamp), message.rsplit("=", 1)[-1], begun))
            begun = None
    return found


def backup_user_data():
    """A copy of the data and preferences a trial build shares with the installed app."""
    target = os.path.expanduser(f"~/Beepbar-backup-{now():%Y-%m-%d-%H%M%S}-perf")
    os.makedirs(target)
    run("ditto", os.path.expanduser("~/Library/Application Support/Beepbar"), os.path.join(target, "Application Support"))
    run("defaults", "export", BUNDLE_ID, os.path.join(target, "preferences.plist"))
    print(f"backup: {target}", file=sys.stderr, flush=True)


def launch_timings(start, metrics, notes):
    """The launch that began at `start`, from its signposts and the archive entry's log lines."""
    entries = signposts(start)
    # The interval's end is the window closing, not appearing: only its beginning means anything here.
    window = first(entries, "ui.configurationWindow", "begin", start)
    metrics["launch_to_menu_bar_ms"] = millis(start, first(entries, "ui.iconReady", "event", start))
    metrics["launch_to_window_requested_ms"] = millis(start, window)
    metrics["launch_to_saved_courses_ms"] = millis(start, first(entries, "courses.restored", "event", start))
    metrics["launch_to_courses_ms"] = millis(start, first(entries, "courses.confirmed", "event", start))
    metrics["bootstrap_ms"] = interval_ms(entries, "bootstrap.total", start)
    metrics["launch_to_first_recordings_ms"] = millis(start, first(entries, "recordings.listed", "event", start))
    metrics["first_course_refresh_ms"] = interval_ms(entries, "courses.refresh", start)
    archive = archive_entries(start)
    if archive:
        duration, outcome, begun = archive[0]
        metrics["launch_to_first_archive_request_ms"] = millis(start, begun)
        metrics["first_archive_entry_ms"] = duration
        notes.append(f"first archive entry outcome: {outcome}")
    else:
        notes.append("no finished archive entry during the launch (Recordings off, or the page wasn't asked for)")
    if window is None:
        notes.append("no window signpost: the build predates --open-window, or the launch failed")


def full_sync(binary, metrics, notes):
    start = now()
    began = time.monotonic()
    result = subprocess.run([binary, "--cli", "sync", "--wait", "--json"], capture_output=True, text=True)
    elapsed = round(time.monotonic() - began, 1)
    if result.returncode not in (0, 3):  # 3: completed with conflicts or failures
        notes.append(f"sync exited {result.returncode}; not timed")
        metrics["full_sync_s"] = None
        return
    time.sleep(2)
    interval = interval_ms(signposts(start), "sync.run", start)
    metrics["full_sync_s"] = elapsed if interval is None else round(interval / 1000, 1)
    if interval is None:
        notes.append("full_sync_s is the CLI's wall clock: no sync.run signpost found")


def recordings_synthetic(metrics, notes):
    """Times the real archive scripts in a real WKWebView against a loopback fixture: the listing
    itself, without Polimi's sign-in or network, and from this checkout rather than the app."""
    output = run("scripts/probes/recordings-synthetic.sh", "--runs", "5")
    samples = [json.loads(line) for line in output.splitlines() if line.startswith("{")]
    for courses in sorted({s["courses"] for s in samples}):
        # Run 0 is the warm-up.
        measured = [s for s in samples if s["courses"] == courses and s["run"] > 0]
        metrics[f"synthetic_listing_{courses}_courses_ms"] = round(statistics.median(s["milliseconds"] for s in measured), 1)
        metrics[f"synthetic_listing_{courses}_courses_webkit_mb"] = round(max(s["peakWebKitRSSMiB"] for s in measured), 1)
    notes.append("synthetic_listing_*: built from the checkout's sources, loopback fixture")


def build_bench():
    """Built before anything is measured, so the compiler's heat is not in the idle window."""
    command = ["swift", "build", "-c", "release", "--arch", "arm64"]
    run(*command, "--product", "beepbar-bench")
    return os.path.join(run(*command, "--show-bin-path"), "beepbar-bench")


def onscreen_windows(pid):
    return int(run("swift", "-", str(pid), input=WINDOW_COUNT_SWIFT))


def idle(bench, pid, state, seconds, metrics, notes):
    with tempfile.TemporaryDirectory() as directory:
        report = os.path.join(directory, "idle.json")
        process = subprocess.Popen([bench, "idle", "--pid", str(pid), "--minutes", str(seconds / 60),
                                    "--interval-seconds", str(SAMPLE_SECONDS), "--json", report],
                                   stdout=subprocess.DEVNULL)
        rss = []
        while process.poll() is None:
            try:
                rss.append(rss_mb(pid))
            except subprocess.CalledProcessError:
                process.kill()
                sys.exit("BeepBar was quit during an idle window: start the pass again")
            time.sleep(SAMPLE_SECONDS)
        if process.returncode != 0:
            sys.exit("beepbar-bench idle failed: BeepBar quit during the window?")
        with open(report) as handle:
            observed = json.load(handle)
    samples = observed["samples"]
    cpu = [(b["usage"]["cpuNanoseconds"] - a["usage"]["cpuNanoseconds"]) / ((b["secondsFromStart"] - a["secondsFromStart"]) * 1e9) * 100
           for a, b in zip(samples, samples[1:]) if b["secondsFromStart"] - a["secondsFromStart"] >= 1]
    duration = observed["durationSeconds"]
    metrics[f"idle_{state}_cpu_percent"] = round(statistics.median(cpu), 3)
    metrics[f"idle_{state}_cpu_mean_percent"] = round(observed["total"]["cpuNanoseconds"] / (duration * 1e9) * 100, 3)
    metrics[f"idle_{state}_wakeups_per_s"] = round(observed["total"]["interruptWakeups"] / duration, 2)
    metrics[f"idle_{state}_rss_mb"] = round(statistics.median(rss), 1)
    metrics[f"idle_{state}_footprint_mb"] = round(statistics.median(s["usage"]["physFootprint"] for s in samples) / 1_048_576, 1)


SAMPLES = 3
SETTLE_BEFORE_SAMPLE, SAMPLE_WINDOW = 15, 20
# The app holds each state a little longer than it is sampled.
HOLD_SECONDS = SAMPLE_WINDOW + 15
INSTALLED_APP = "/Applications/Beepbar.app"


def running():
    return subprocess.run(["pgrep", "-x", "Beepbar"], capture_output=True).returncode == 0


def wait_for_state(path, state, binary):
    deadline = time.monotonic() + 150
    while time.monotonic() < deadline:
        with open(path) as handle:
            if f"perf-cycle state={state}" in handle.read():
                return pid_of(binary)
        time.sleep(1)
    sys.exit(f"BeepBar never announced the {state} state")


class Skewed(Exception):
    """A build or test run overlapped a launch: its numbers are thrown away."""


def wait_until_quit():
    deadline = time.monotonic() + 180
    while running():
        if time.monotonic() > deadline:
            sys.exit("BeepBar didn't quit at the end of the cycle")
        time.sleep(1)


def wait_until_quiet():
    """Waits out other builds and tests on this Mac, then a minute for their heat to pass."""
    deadline = time.monotonic() + 3600
    while busy():
        if time.monotonic() > deadline:
            sys.exit("builds or tests kept running for an hour")
        time.sleep(10)
        if not busy():
            time.sleep(60)


def one_launch(bench, app, binary, window, metrics, notes):
    """One fresh process: samples the states it announces, then waits for it to quit by itself."""
    os.makedirs("PerformanceReports", exist_ok=True)
    stamp = f"{now():%Y%m%d-%H%M%S}"
    stdout_path = os.path.abspath(f"PerformanceReports/perf-cycle-{stamp}.out")
    with open(f"PerformanceReports/recman-launch-{stamp}.log", "w") as trace:
        stream = subprocess.Popen(["/usr/bin/log", "stream", "--level", "debug", "--style", "compact", "--predicate",
                                   f'subsystem == "{LOG_SUBSYSTEM}" AND category == "recordings"'], stdout=trace)
        try:
            time.sleep(3)
            start = now()
            run("open", "--stdout", stdout_path, app, "--args", *(["--open-window"] if window else []),
                "--perf-cycle", f"{SETTLE_BEFORE_SAMPLE},{HOLD_SECONDS}", *LAUNCH_DEFAULTS)
            for state in ["open", "minimized"] if window else ["closed"]:
                pid = wait_for_state(stdout_path, state, binary)
                if (onscreen_windows(pid) > 0) != (state == "open"):
                    sys.exit(f"the window is not in the {state} state")
                loaded = busy()
                idle(bench, pid, state, SAMPLE_WINDOW, metrics, notes)
                if loaded or busy():
                    raise Skewed
            wait_until_quit()
            # One may have come and gone while the launch was still being timed.
            if busy():
                raise Skewed
        finally:
            stream.terminate()
            stream.wait()
    if window:
        launch_timings(start, metrics, notes)


def unattended(bench, app, binary, metrics, notes, samples):
    if running():
        sys.exit("quit BeepBar first: two copies would share its data")
    backup_user_data()
    keep_awake = subprocess.Popen(["caffeinate", "-dimsu"])
    try:
        for number in range(1, SAMPLES + 1):
            sample = {}
            for window in (True, False):
                for attempt in range(6):
                    wait_until_quiet()
                    measured, said = {}, []
                    try:
                        one_launch(bench, app, binary, window, measured, said)
                    except Skewed:
                        print("a build or test run overlapped this launch: redoing it", file=sys.stderr, flush=True)
                        wait_until_quit()
                        continue
                    break
                else:
                    sys.exit("six launches in a row overlapped a build or test run")
                sample.update(measured)
                notes.extend(said)
                time.sleep(5)
            samples.append(sample)
            print(f"sample {number}: {json.dumps(sample, sort_keys=True)}", file=sys.stderr, flush=True)
    finally:
        keep_awake.terminate()
        if not running() and os.path.exists(INSTALLED_APP):
            run("open", INSTALLED_APP)
    for key in sorted({k for sample in samples for k in sample}):
        values = [s[key] for s in samples if s.get(key) is not None]
        metrics[key] = round(statistics.median(values), 3) if values else None


def main():
    parser = argparse.ArgumentParser(prog="perf-baseline.sh")
    parser.add_argument("--state", choices=["open", "minimized", "closed", "all"], required=True)
    parser.add_argument("--sha")
    parser.add_argument("--app", default="/Applications/Beepbar.app")
    parser.add_argument("--idle-seconds", type=int, default=60)
    parser.add_argument("--rss-idle-minutes", type=float, default=0)
    parser.add_argument("--full-sync", action="store_true")
    parser.add_argument("--recordings-synthetic", action="store_true")
    parser.add_argument("--force", action="store_true")
    options = parser.parse_args()

    if busy() and not options.force and options.state != "all":
        sys.exit("a build or test run is going: its load would skew every number (--force to override)")
    binary = os.path.join(options.app, "Contents/MacOS/Beepbar")
    if not os.path.exists(binary):
        sys.exit(f"no app at {options.app}")
    sha = options.sha or run("git", "rev-parse", "--short", "HEAD")
    metrics, notes, samples = {}, [], []
    bench = build_bench()
    if not options.sha:
        notes.append("sha taken from the checkout, not from the measured build")

    if options.state == "all":
        unattended(bench, options.app, binary, metrics, notes, samples)
    else:
        pid = pid_of(binary)
        if pid is None:
            sys.exit("BeepBar isn't running from that path")
        metrics["rss_at_start_mb"] = rss_mb(pid)
        windows = onscreen_windows(pid)
        if (windows > 0) != (options.state == "open"):
            sys.exit(f"--state {options.state}, but BeepBar has {windows} window(s) on screen: fix the window or the flag")
        idle(bench, pid, options.state, options.idle_seconds, metrics, notes)
        if options.rss_idle_minutes > 0:
            time.sleep(options.rss_idle_minutes * 60)
            metrics[f"rss_after_idle_{options.state}_mb"] = rss_mb(pid)
    if options.full_sync:
        full_sync(binary, metrics, notes)
    if options.recordings_synthetic:
        recordings_synthetic(metrics, notes)

    os.makedirs("PerformanceReports/baseline", exist_ok=True)
    path = f"PerformanceReports/baseline/{sha}.json"
    result = {"metrics": {}, "notes": []}
    if os.path.exists(path):
        with open(path) as handle:
            result = json.load(handle)
    with open(binary, "rb") as handle:
        digest = hashlib.sha256(handle.read()).hexdigest()
    if result.get("binary_sha256") not in (None, digest):
        sys.exit(f"{path} holds numbers of another binary: remove it or pass another --sha")
    result.update(sha=sha, binary_sha256=digest, measured_at=now().isoformat(timespec="seconds"),
                  machine=run("sysctl", "-n", "machdep.cpu.brand_string"), macos=platform.mac_ver()[0])
    # A metric that couldn't be read this time doesn't erase an earlier number.
    if samples:
        result["samples"] = samples
    result["metrics"].update({k: v for k, v in metrics.items() if v is not None or k not in result["metrics"]})
    result["notes"] = sorted(set(result["notes"]) | set(notes))
    with open(path, "w") as handle:
        json.dump(result, handle, indent=2, sort_keys=True)
        handle.write("\n")
    print(json.dumps(result, indent=2, sort_keys=True))
    print(path, file=sys.stderr)


if __name__ == "__main__":
    main()
