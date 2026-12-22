# Checking motion benchmark runs

After running the isolated `motion-benchmark.py` fixture, validate the raw reports in addition to
its median summary:

```sh
python3 scripts/check-motion-runs.py /absolute/path/to/motion-report --runs 3
```

The checker requires at least three, and exactly the requested `run-1` through `run-N` directories,
each with a valid `harness-report.json` for `motion-session` and every expected phase. It requires
eight repetitions per phase and four for resize, matching `--cycles 8`. It fails if any individual
phase has p99 above 1.5 times its recorded frame budget or any frame above twice that budget, or if
the reports or measurements are missing or invalid. The checker does not run or build the application.

It also fails when the runs cannot be compared:

- Resize (`motionResize`): each repetition records the completed steps, its duration and the base,
  start, peak and end window sizes. All 180 steps must have run, the peak must be 260 x 140 pt above
  the base, the end must be one step (1/90 of that) above it, and every size must match between runs.
  A repetition ends at step 180 plus a fixed 100 ms tail, so the distance is fixed and the duration
  (first to last step, tail excluded) is measured. Durations are printed and never fail the check.
  The frame metrics cover the same steps and tail. A 15 s safety deadline ends a stalled repetition
  as incomplete.

  **Resize figures from this fixture are not directly comparable with the older ones quoted on
  #529**, which metered a fixed 3.2 s per repetition: slow runs covered less distance there, fast
  runs included idle frames, and the percentiles and late-frame counts have a different population.
- Conditions (`motionRun`): commit SHA, power source, thermal state, Low Power Mode, Reduce Motion, display maximum
  frames per second, mode refresh rate (0 on some built-in panels) and mode pixel size, read before
  the first and after the last phase. Each must be equal within a run and between runs. The SHA comes
  from the `BeepbarSourceSHA` key `motion-benchmark.py` writes into the bundle it builds; a bundle
  without it fails.

For a before/after comparison, `--against /absolute/path/to/baseline-report` additionally requires the
candidate to have the baseline's conditions (except the SHA) and resize sizes. It does not apply the
frame budget to the baseline. Frame-budget failures and comparability failures are separate lines;
either gives exit status 1.

Run the checker's synthetic tests with `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest scripts/test_check_motion_runs.py`.
