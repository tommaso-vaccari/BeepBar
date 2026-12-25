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

See [UI fixture](ui-benchmarks.md) for running window, list, Activity, recordings and idle scenarios. Use Instruments to evaluate main-thread cost and scrolling separately from first-content timing.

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
