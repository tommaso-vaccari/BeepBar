# BeepBar benchmarks

Run on Apple Silicon with the CI toolchain, AC power and a stable thermal state. Use Release arm64 for timing, synthetic fixtures and the same machine and conditions for both refs. For the standard report use five measured samples after one warm-up and report median and p95. Preserve the report and its commit IDs. A failed scenario or trace cannot support a comparison.

The normal app build shares the installed app's data. The commands below use isolated fixtures, except the passive `measure-idle.sh` observation of the installed app with its windows closed.

## Core

```sh
scripts/perf/benchmark.sh --help
scripts/perf/benchmark.sh                                     # standard baseline
scripts/perf/benchmark.sh unchanged --files 15000
scripts/perf/benchmark.sh large-update --size-mb 512 --runs 5
scripts/perf/benchmark.sh cancel --fraction 0.5 --rate-mbps 100
scripts/perf/benchmark.sh startup --files 15000 --phase first   # later measures an already repaired DB
scripts/perf/benchmark.sh recordings-listing --courses 8 --rows 500
scripts/perf/measure-idle.sh                                    # 30 minutes, passive
```

The Core harness measures local work against an in-memory upstream. Listing numbers measure the controller-independent listing logic and request counts. Network throughput and UI latency require their own measurements. The passive idle report samples sockets, so network bytes are a lower bound. Keep outputs under ignored `PerformanceReports/`.

For profiles, record the Release benchmark binary in Instruments with `PerformanceTrace` signposts (subsystem `io.github.tvaccari.beepbar.performance`). [Counter definitions and scenario checks][reference] are available with the historical notes.

## Reproducible ref comparisons (single agent command)

```sh
scripts/perf/benchmark.sh compare --main origin/main --base-dev origin/dev \
  --candidate HEAD --out PerformanceReports/my-change --runs 5 --warmup 1
```

Use the actual PR base SHA if it differs from `origin/dev`. The driver freezes each ref and builds it in its own temporary directory using cached, resolved dependencies. The output directory must be new.

Incompatible native harnesses fail the comparison. If the scenario can be reproduced with a common harness, choose a committed `--harness-ref` and inspect the recorded patches, effective identities and scenario coverage. Older harnesses may leave counters unmeasured. Use `--saved-folder-overrides` only for the historical fixture that needs matched folder overrides. Report any adjustment with the result.

## Play to first frame

```sh
scripts/probes/playback-synthetic.sh --runs 9 --delays 0,80,200     # Webex lookup and AVPlayer start against a loopback stand-in
```

Needs ffmpeg for the clip and no account. It uses the app's own Webex resolver and transport, and AVPlayer with the clip served over loopback, adding `--delays` milliseconds to every answer to model a round trip. It reports the median and p95 of the Webex lookup (player link plus stream API, and the stream API alone) and of AVPlayer from item creation to a moving picture at a resume point (`fromStart`, `current` seek once ready, `preSeek` seek with the item). The Recman archive phase needs the real Polimi site and is only visible in the `play: timing` log line. The "stream API alone" row is what a Play costs when `WebexPlaybackPageMemory` already knows the playback page; the first row is a first lookup. Loopback has no TLS, so the saving of the shared Webex connection is not visible there. Record the power source: on battery the numbers are not comparable.

The warm browser (`BrowserWarmPolicy`) saves WebKit's start, the Polimi single sign-on and the archive entry, which only the real Polimi site has, so the loopback fixture cannot time it. Read it live from two Plays in the same build, one after a signal (BeepBar brought to the front, `play: session warm`) and one after the browser closed (`play: session cold`): the difference between their `play: timing` browser-open to player-link phases is the saving. Use a throwaway account, never the installed app's.

## Isolated UI and launch measurements

On Apple Silicon, use an unlocked GUI session, Xcode with Instruments Time Profiler, AC power, Low Power Mode off and a stable thermal state. Commit the candidate and use a new output directory.

```sh
scripts/perf/ui-benchmark.py --ref HEAD --out PerformanceReports/ui --runs 5 --warmup 1
scripts/perf/ui-benchmark.py --ref HEAD --out PerformanceReports/ui-focused \
  --scenarios courses-100 launch-warm activity-1000 recordings-1000 --runs 5 --warmup 1
```

The default also includes a 30-minute idle observation. The driver builds from the committed ref, uses a temporary app identity with synthetic data and keeps the reports and traces. Use `--help` for the full scenario list. Compare equivalent workloads and keep the power source and display conditions fixed.

Window key time and first useful SwiftUI content are separate. Content markers measure hierarchy readiness. For scrolling smoothness and main-thread stalls, inspect the Time Profiler traces. The fixture skips the production bootstrap, credentials and updater, so icon timings cover construction only. Failed scenarios or traces invalidate the comparison.

[Scenario details, interpretation and historical measurements](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/ui-benchmarks.md)

## App baseline on real data

Compare these numbers before and after a change (#349). The measurement runs the real app on real data and needs no Accessibility or screen recording permission. Use the same Mac on mains power, with no build or test running (the script refuses to start otherwise); leave it alone while it measures, and do not measure right after waking it.

It needs a Release build that contains `--perf-cycle`, with BeepBar closed. Take ffmpeg and the helpers from the installed app and sign ad hoc:

```sh
xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO
app=build/Release/Beepbar.app
ditto /Applications/Beepbar.app/Contents/Helpers $app/Contents/Helpers
ditto /Applications/Beepbar.app/Contents/Resources/FFmpeg $app/Contents/Resources/FFmpeg
codesign --force --deep --sign - $app/Contents/Frameworks/Sparkle.framework
codesign --force --sign - --identifier io.github.tvaccari.beepbar.ffmpeg $app/Contents/Helpers/ffmpeg
codesign --force --sign - --identifier io.github.tvaccari.beepbar $app
scripts/perf/perf-baseline.sh --state all --app "$PWD/$app" --sha <sha>
```

It takes about 9 minutes unattended: it backs up data and preferences in `~/Beepbar-backup-*-perf/`, takes 3 samples (each one launch with a window and one with the menu bar only), then reopens the installed app. The test build uses the real data and starts without automatic updates. Closing the window in this UI minimises it to the Dock, so the menu-bar-only state (`closed`) is a launch without a window. To measure one state of the installed app by hand: `scripts/perf/perf-baseline.sh --state open|minimized|closed --sha <sha>`.

Compare two results (exit 1 if anything is more than 15% worse):

```sh
scripts/perf/perf-compare.sh PerformanceReports/baseline/<old>.json PerformanceReports/baseline/<new>.json
```

| Key | Meaning |
|---|---|
| `launch_to_menu_bar_ms` | from `open` to the menu bar icon |
| `launch_to_window_requested_ms` | from `open` to the window request (needs `--open-window`); not the first frame |
| `launch_to_saved_courses_ms` | saved course list restored |
| `launch_to_first_recordings_ms` | first recordings listing received |
| `launch_to_courses_ms` | course list confirmed by Moodle |
| `launch_to_first_archive_request_ms` | start of the first RecMan archive entry |
| `first_archive_entry_ms` | duration of that entry (30 s limit; outcome in `notes`) |
| `idle_<state>_cpu_percent` | median of 5 s samples, percent of one core |
| `idle_<state>_rss_mb`, `_footprint_mb` | medians of the same samples |
| `idle_<state>_wakeups_per_s` | mean over the window |

RSS covers the BeepBar process only, not WebKit processes. Launch times are medians of 3 new processes; "cold" means a new process with a warm disk cache. A build without the newer signposts leaves their keys empty. Each launch saves the archive-entry debug trace in `PerformanceReports/` (ignored by git).

## Where the time goes: scripted Instruments profile

```sh
scripts/perf/profile-app.py --ref HEAD --scenarios session navigate idle     # build, record, analyse, rank
scripts/perf/profile-app.py --app PerformanceReports/profile-builds/<sha>/BeepbarUIFixture.app --scenarios navigate
scripts/perf/profile-trace.py PerformanceReports/<dir>/session/run-1/run.trace   # one trace -> .json and .md
scripts/perf/profile-app.py --rank-only PerformanceReports/<dir>                 # rebuild ranking.md
python3 scripts/perf/test_profile_trace.py && python3 scripts/perf/test_profile_app.py
```

`profile-app.py` builds the committed ref as the isolated UI fixture (synthetic account and data, never the installed app), runs its `profile-session` scenario under `xctrace` (Time Profiler, signposts, Hangs, Hitches, Network Connections; `--template SwiftUI` adds multi-GB SwiftUI data) and writes `ranking.md` and `ranking.json` plus one `report.md`/`report.json` per run. The scenario is cold launch to Home, Home and course round trips, the recordings listing arriving (300 synthetic recordings), scrolling Recordings, What's New and Home, then idle. Each phase is a `ui.profile.*` signpost interval, so CPU, hangs and symbols are attributed per phase. Use `--keep-traces` to retain the `.trace` bundles. The window needs an unlocked GUI session; a battery run is allowed but labelled not comparable.

`profile-trace.py` streams each table from `xctrace export` (bounded memory, `--max-mib` cap) and never exports `swiftui-updates`. It reports hangs and hitches with per-hang symbol attribution, main-thread busy per second, CPU per thread and process, app symbols (inclusive, innermost, leaf), the BeepBar signpost timeline with count, total, median and p95 per name, and a network table summary. Tracing is limited to the fixture process: WebKit helper processes are not recorded.

## Engine course list restore (Windows and macOS)

```sh
BEEPBAR_COURSE_RESTORE_BENCHMARK=1 swift test --filter EngineCoursesTests/restoringThirtyCoursesFromDiskTakesUnder20ms
```

Restores a saved list of 30 courses from disk (engine init until the list is published). It prints `COURSE-RESTORE-30` with the cold run, best and median of 5, and asserts both the cold run (a launch) and the best run are under the 20 ms budget (#456). Run it alone on a quiet machine.

## Engine sync runs (Windows and macOS)

```sh
BEEPBAR_RUN_BENCHMARK=1 swift test -c release -Xswiftc -DDEBUG --filter EngineRunsEndToEndTests
```

Budget (#440): throughput of a 500-file course within 1/1.5 of macOS on comparable hardware; no-change sync of 20 courses at most 500 ms CPU; progress events at most 10 per second. The engine runs over the real Core coordinator and a synthetic Moodle in memory (no network).

- `runThroughput` prints `RUN-B5-THROUGHPUT`: a first sync of 500 files of 64 KiB (31 MiB in total, not 1 GB: the synthetic Moodle holds every file in memory), with wall time, process CPU, files/s, MiB/s and the number of snapshot publishes. It asserts at most 10 publishes per second.
- `noChangeSyncOfTwentyCourses` prints `RUN-B5-NOCHANGE`: 20 courses of 25 files, median of 5 no-change syncs for wall time and process CPU.

The 10 events/s limit is also a normal fake-clock test (`EngineRunOutcomeTests/progressPublishesAtMostTenTimesASecond`). Run alone on a quiet machine. Process CPU on Windows has a granularity of about 15 ms (`GetProcessTimes`).

## Persisted Activity summary restore

```sh
BEEPBAR_RESTORE_BENCHMARK=1 swift test -c release --arch arm64 -Xswiftc -DDEBUG --filter EngineSummaryBenchmarks/benchmarkSummaryRestore
```

## Persisted Activity summary save

```sh
BEEPBAR_PERSIST_BENCHMARK=1 swift test -c release --arch arm64 -Xswiftc -DDEBUG --filter EngineSummaryBenchmarks/benchmarkSummaryPersist
```

For both Activity benchmarks, distinguish end-to-end latency from synchronous codec time.

## Directory traversal profile

```sh
BEEPBAR_TRAVERSAL_PROFILE=1 swift test -c release --arch arm64 -Xswiftc -DDEBUG --filter DirectoryTraversalProfileTests
```

Measures only `FileStore.existingRegularFiles` on synthetic layouts. Use `unchanged` for end-to-end Core comparisons.

## Enhanced audio (live filter)

```sh
BEEPBAR_MEASURE_AUDIO=1 swift test --filter LiveAudioMeasurements
```

Requires local FFmpeg and the system speech synthesizer. Report first segment, seek, replay, peak memory and cleanup. Set `BEEPBAR_MEASURE_AUDIO_SEGMENTS=all` for the whole synthetic lecture.

### Enhanced audio quality

```sh
BEEPBAR_MEASURE_AUDIO_QUALITY=1 swift test --filter AudioQualityMeasurements
```

Measures quality on synthetic speech. Use listening renders to assess seams and word endings. Keep any explicitly authorized real excerpts and renders private.

### Enhanced audio: keypoint leveler (round 2)

`KeypointLevelerMeasurements` uses the same opt-in environment variable as `AudioQualityMeasurements`. [Filter options, fixture inputs and round-by-round results][reference].

[reference]: https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/benchmarks.md

## Engine read models (B4)

```sh
BEEPBAR_READMODEL_BENCHMARK=1 swift test -c release -Xswiftc -DDEBUG --filter ReadModelCacheTests/largestModelEncodeBenchmark
```

(`-DDEBUG` makes a debug-only test helper compile in release.) Windows x64, release, 2026-12-19, quiet machine, indicative: median 1.002 ms, p95 1.055 ms, build alone 0.243 ms, for 114,488 bytes (budget B4: 2 ms). The unoptimized `swift test` is several times slower (6 to 8 ms) and is not the figure for B4.

Opt-in (the test is skipped without the variable, so the parallel suite has no timing check). It builds and encodes the largest model, `COURSE(id)` of a course with 500 files (about 114 KB of JSON), 20 warm-up runs and 101 samples, and prints the median and p95 of build plus encode, and the median of the build alone. Budget B4: 2 ms. The JSON is cached per generation (`ReadModelCache`), so this cost is paid once per change, not per read; the cache hit is a lock and a dictionary lookup. Numbers are indicative until the #467 harness exists.

`HOME` with every lesson of every card (#810), 6 courses of 60 lessons and 20 of 150, same variable and method, no budget assertion:

```sh
BEEPBAR_READMODEL_BENCHMARK=1 swift test -c release -Xswiftc -DDEBUG --filter ReadModelCacheTests/homeModelEncodeBenchmark
```

Apple Silicon Mac, release, 2026-12-26, medians: 0.79 ms for 130,549 bytes (6x60; 0.31 ms and 17,833 bytes without the lessons) and 5.6 ms for 1,060,470 bytes (20x150; 1.5 ms and 117,630 bytes without).

The Windows app parses the same two sizes (no window; `measure.ps1 -Engine` runs it too):

```powershell
$env:BEEPBAR_READMODEL_BENCHMARK = 1; dotnet test windows/app/BeepBar.Tests -p:Platform=x64 -c Release --filter ReadModelBenchmarkTests --logger 'console;verbosity=detailed'
```

AMD Ryzen AI 7 350, Release, 2026-12-27, medians: 2.3 ms (6x60) and 4.3 ms (20x150).

The same command prints what making the page of Home takes afterwards, in each layout (#858). It is done away from the UI thread at every change, and on it when Home opens. Same PC, Release, 2026-12-28, medians: 0.07 to 0.26 ms (7 courses of 80 lessons) and 0.23 to 1.30 ms (20 of 150; the semester is the slowest).

The first reading matters more, because it is on the UI thread before a page. The app reads the models with code that `gen-read-models.py` writes, not with the serializer, which compiles thousands of small methods when it meets each model and enum. In a precompiled program as the app is, same PC, the nine models of a start and a visit of each page took 180 ms with the serializer and take 15; `HOME` 6x60 alone 76 and 20 ms, its later readings 1 to 2 ms either way.
