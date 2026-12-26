#!/bin/bash
# Compares two perf-baseline.sh results and flags metrics that got more than 15% worse:
#   scripts/perf/perf-compare.sh PerformanceReports/baseline/<old>.json PerformanceReports/baseline/<new>.json
# Exits 1 on a regression, 2 on bad input.
set -euo pipefail
exec /usr/bin/env python3 "$(dirname "$0")/compare.py" "$@"
