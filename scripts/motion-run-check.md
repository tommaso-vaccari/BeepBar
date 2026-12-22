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
the reports or measurements are missing or invalid. It does not evaluate resize distance or completed
steps: the report's `runs` count confirms entered repetitions, not the resize distance or completion
of its 180 frame-driven steps. Those still require separate verification for #529. The checker does
not run or build the application.

Run the checker's synthetic tests with `PYTHONDONTWRITEBYTECODE=1 python3 -m unittest scripts/test_check_motion_runs.py`.
