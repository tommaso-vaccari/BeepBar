# Checking motion benchmark runs

`motion-benchmark.py` judges every run with `check-motion-runs.py` and exits 1 when any single run
fails; its table shows medians, and no phase of a rejected report is marked as passing. The same check can be repeated on an existing report:

```sh
python3 scripts/check-motion-runs.py /absolute/path/to/motion-report --runs 3
```

It does not run or build the application. It needs at least three, and exactly the requested
`run-1` through `run-N` directories, each with a `harness-report.json` for `motion-session` holding
every phase (eight repetitions, four for resize, matching `--cycles 8`).

## What is measured

Each repetition waits for a display-link callback, runs the action, and records every callback
interval from there, so a stall caused by the action is inside the first intervals. It also records
the action-to-first-callback latency (a proxy, not the time a frame reached the screen) and the
longest main run-loop turn from the action on. The report keeps every interval per repetition.

A repetition waits for the first callback after the action, then lasts the animation's declared
length plus a 100 ms tail, then two more callbacks, so a long stall does not cut the animation off.
A callback whose timestamp did not advance is not an interval; it is counted and printed as
`duplicate timestamps`.

| phase | declared ms | source |
|---|---:|---|
| navigate.home, home2, home3 | 1010 | card histogram wipe, 0.405 s delay + 0.6 s |
| navigate.course | 700 | lesson rows, 0.18 s + 5 x 0.035 s + 0.34 s |
| navigate.watchlist, navigate.news | 630 | sixth staggered row, 0.11 s + 5 x 0.035 s + 0.34 s |
| sidebar.hide, sidebar.show | 500 | NavigationSplitView declares none; a fixed window |
| overlay.open / overlay.close | 340 / 220 | `OverlayKind.keys` |
| resize | all steps | every step animates |

The lengths come from the code, not from observing the screen: whether an animation really ended is
not measured. The check therefore computes p99 twice, over all frames and over the first interval
plus those that start within the declared length after it, and both must pass. A change to an animation length must change the
table in `UIPerformanceHarness.runMotionSession` and in the checker together.

The Watchlist has 24 synthetic bookmarks, News 12 synthetic files, and the router selects the
Recordings destination as the app does.

## Window size

Every phase runs at the app's default window size, and resize grows it by 260 x 140 pt, placed so
that it stays on the visible screen. A smaller screen keeps as much growth as fits and at least
130 x 70 pt, shrinking the window if needed, never below the app's 960 x 600 minimum. A visible area
under **1090 x 670 pt** is refused. So on a small screen (an M1 at 1440 x 900) the window can be
smaller than the default: the base size and growth are recorded (`motionResize`, `resizeGrowth`)
and must be equal in every run compared, so reports from different screen sizes are not comparable.

**Figures from this fixture are not comparable with the older ones quoted on #529** (different
metering windows, Watchlist content and first-interval rule; resize there ran a fixed 3.2 s).

## Frame budget

The budget is one frame of the display recorded in the run (mode refresh rate, or the maximum frames
per second when macOS reports 0); a report whose own budget differs by more than 0.5 ms is refused.
Per phase of every run:

- p99 interval at most 1.5 frames (25 ms at 60 Hz);
- no interval above 2 frames + 1 ms (34.33 ms at 60 Hz);
- **provisional until the owner decides**: an interval that rounds to 2 frames and is within that
  limit is one skipped frame, counted and printed as `single skips`. A single skip sits exactly on
  2 frames, where timestamp jitter would otherwise decide. `--strict-single-skip` fails any of them,
  on existing reports too.

## What makes a run invalid

- A missing, zero, negative, non-numeric or absurd value; a summary (frames, percentiles, maximum,
  counts, longest turn, wall time) that the raw intervals do not give; intervals that do not cover
  the repetition's duration (too few frames), or fewer than 180 for a resize.
- Battery power, Low Power Mode, Reduce Motion, thermal state serious or critical, or a condition
  that changes during the run.
- The same run twice (`runID` or `startedAt`), in one report or between baseline and candidate.
- Conditions that differ between runs: commit SHA, power source, thermal state, Low Power Mode,
  Reduce Motion, display maximum frames per second, mode refresh rate, mode pixel size, bookmark
  count, News row count, resize growth. The SHA comes from the `BeepbarSourceSHA` key `motion-benchmark.py` writes into the bundle
  it builds; a bundle without it fails.
- Resize (`motionResize`): not all 180 steps, a window that left the visible screen, a growth outside
  130 x 70 to 260 x 140 pt, a base under 960 x 600, a peak that is not the growth above the base, an end that is not one step (1/90 of that) above it, or sizes that
  differ between runs. A 15 s safety deadline ends a stalled repetition as incomplete. Durations are
  printed and never compared: the distance is fixed and the duration is a measurement.

`--against /absolute/path/to/baseline-report` applies the same validity rules and run count to every
baseline run (not the frame budget, which the baseline may miss) and requires the candidate to have
the baseline's conditions (except the SHA) and resize sizes.

## Baseline

Build from the commit that contains this harness. Its app sources equal 4.0.2 (`78b9289a`) outside
the DEBUG-only harness files; check with
`git diff --stat 78b9289a HEAD -- Sources Package.swift Package.resolved`, which must list only
`UIPerformanceHarness.swift` and `UIMotionMeter.swift`. Another revision has no motion scenario (or
an older one) until this harness is applied to it.

```sh
caffeinate -d -i python3 scripts/motion-benchmark.py --ref HEAD --runs 3 --cycles 8 \
    --out "$PWD/PerformanceReports/motion-4.0.2-baseline"
python3 scripts/check-motion-runs.py "$PWD/PerformanceReports/motion-4.0.2-baseline" --runs 3
```

Run the synthetic tests with
`PYTHONDONTWRITEBYTECODE=1 python3 -m unittest scripts/test_check_motion_runs.py`.
