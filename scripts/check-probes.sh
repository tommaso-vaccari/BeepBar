#!/bin/bash
# Type-checks the three Recordings probes against the current sources (macOS). Seconds, no network.
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/recordings-synthetic.sh --typecheck
bash scripts/playback-synthetic.sh --typecheck
bash scripts/recman-probe.sh typecheck
