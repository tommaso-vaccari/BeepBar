#!/bin/bash
# Type-checks the three Recordings probes against the current sources (macOS). Seconds, no network.
set -euo pipefail
cd "$(dirname "$0")/.."
# These compile the app's sources their own way, so they can warn where the SwiftPM build does not:
# the same zero-warnings rule applies (#431).
log=$(mktemp)
trap 'rm -f "$log"' EXIT
{
    bash scripts/recordings-synthetic.sh --typecheck
    bash scripts/playback-synthetic.sh --typecheck
    bash scripts/recman-probe.sh typecheck
} 2>&1 | tee "$log"
bash scripts/check-warnings.sh "$log"
