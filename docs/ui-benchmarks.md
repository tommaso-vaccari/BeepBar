# Isolated UI benchmarks

On Apple Silicon, use an unlocked GUI session, Xcode with Instruments Time Profiler, AC power, Low Power Mode off and a stable thermal state. Commit the candidate and use a new output directory.

```sh
scripts/perf/ui-benchmark.py --ref HEAD --out PerformanceReports/ui --runs 5 --warmup 1
scripts/perf/ui-benchmark.py --ref HEAD --out PerformanceReports/ui-focused \
  --scenarios courses-100 launch-warm activity-1000 recordings-1000 --runs 5 --warmup 1
```

The default also includes a 30-minute idle observation. The driver builds from the committed ref, uses a temporary app identity with synthetic data and keeps the reports and traces. Use `--help` for the full scenario list. Compare equivalent workloads and keep the power source and display conditions fixed.

Window key time and first useful SwiftUI content are separate. Content markers measure hierarchy readiness. For scrolling smoothness and main-thread stalls, inspect the Time Profiler traces. The fixture skips the production bootstrap, credentials and updater, so icon timings cover construction only. Failed scenarios or traces invalidate the comparison.

[Scenario details, interpretation and historical measurements](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/ui-benchmarks.md)
