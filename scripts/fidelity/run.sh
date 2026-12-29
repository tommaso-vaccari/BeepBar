#!/bin/bash
# One command: reference -> app capture -> compare -> report.
# Usage: scripts/fidelity/run.sh [--run <name>] [--boards A,B] [--motions M1,M2] [--no-build] [--skip-reference]
set -u
D="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$D/../.." && pwd)"
RUN="$(date +%Y%m%d-%H%M)"; BOARDS=""; MOTIONS=""; BUILD=""; REFSKIP=0
while [ $# -gt 0 ]; do case "$1" in
  --run) RUN="$2"; shift 2;; --boards) BOARDS="$2"; shift 2;; --motions) MOTIONS="$2"; shift 2;;
  --no-build) BUILD="--no-build"; shift;; --skip-reference) REFSKIP=1; shift;; *) echo "unknown $1" >&2; exit 2;; esac; done
OUT="$ROOT/FidelityReports/$RUN"; mkdir -p "$OUT"
BARG=(); [ -n "$BOARDS" ] && BARG=(--boards "$BOARDS")
if [ "$REFSKIP" = 0 ] && [ -x "$D/render-reference.sh" ]; then
  "$D/render-reference.sh" --out "$OUT" ${BARG[@]+"${BARG[@]}"} || echo "reference render failed; boards without a render are skipped (standalone boards need origin/design at .design)" >&2
elif [ "$REFSKIP" = 0 ]; then echo "no render-reference.sh: nothing to compare against" >&2; fi
"$D/capture-app.sh" ${BARG[@]+"${BARG[@]}"} --out "$OUT" $BUILD || echo "some captures failed (see above)" >&2
if [ -n "$MOTIONS" ]; then "$D/capture-app-motion.sh" "$MOTIONS" --out "$OUT" --no-build; fi
MARG=(); [ -n "$MOTIONS" ] && MARG=(--motions "$MOTIONS")
"$D/compare" --run "$OUT" ${BARG[@]+"${BARG[@]}"} ${MARG[@]+"${MARG[@]}"}
echo "report: $OUT/report.html"
