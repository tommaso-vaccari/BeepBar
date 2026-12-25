#!/bin/bash
# Measures the installed (or --app) BeepBar and writes PerformanceReports/baseline/<sha>.json:
#   scripts/perf/perf-baseline.sh --state open|minimized|closed|all [options]
#     --sha SHA             commit the measured build comes from (default: HEAD of this checkout)
#     --app PATH            default /Applications/Beepbar.app
#     --idle-seconds N      idle CPU and wakeups window (default 60)
#     --rss-idle-minutes N  also read memory again after N idle minutes (default 0 = skip; use 10)
#     --full-sync           run a real "Sync now" on the configured account and time it
#     --recordings-synthetic  also time the archive listing in a WKWebView against a loopback
#                           fixture (scripts/probes/recordings-synthetic.sh; this checkout's sources)
#     --force               measure even while a build or test run is going
#
# By default it only reads (proc_pid_rusage, ps, the unified log, the window list). It never closes or minimizes
# the window: that needs Accessibility. Put the window in the --state you name before running it.
# all = unattended, 3 samples (BeepBar must be quit): backs up the data, launches --app (a build with
# --perf-cycle) with and without its window, times each launch, samples the states, and reopens the
# installed app at the end.
# closed = menu bar only, no window. Idle CPU, RSS and footprint are medians of 5 s samples.
# --state all and --full-sync act on the real app and its data: run them on purpose.
# powermetrics is not used: it needs root, and rusage already gives the wakeups.
# Runs for the same sha are merged, so closed and minimized end up in one file.
set -euo pipefail
cd "$(dirname "$0")/../.."
exec /usr/bin/env python3 scripts/PerformanceReports/baseline.py "$@"
