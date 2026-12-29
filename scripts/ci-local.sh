#!/bin/bash
# Runs the macOS CI jobs' steps on this machine, with the same commands and flags the workflows
# use (.github/workflows/ci.yml calls this script, so there is one definition).
#
#   scripts/ci-local.sh fast         changed-target subset, for the pre-push hook (default)
#   scripts/ci-local.sh full         everything `Test (dev)` runs: build + parallel + serial passes
#   scripts/ci-local.sh build        toolchain check + `swift build --build-tests` + warnings check (job `Build tests`)
#   scripts/ci-local.sh test parallel|serial [--skip-build]   one shard of `Test (dev)`
#   scripts/ci-local.sh release      the macOS part of the full gate of dev: scripts/verify.sh --release
#   scripts/ci-local.sh release tests|app   one of the two jobs gate.yml splits it into
#
# See docs/ci.md. Do not add new checks here only: put them in verify.sh or the workflow calls it.
set -euo pipefail
cd "$(dirname "$0")/.."

cmd=${1:-fast}
shift || true

# Compiles everything; any compiler warning fails.
build_tests() {
    build_log=$(mktemp)
    trap 'rm -f "$build_log"' EXIT
    swift build --build-tests 2>&1 | tee "$build_log"
    bash scripts/checks/check-warnings.sh "$build_log"
}

case "$cmd" in
    build)
        bash scripts/checks/check-toolchain.sh
        bash scripts/checks/test-check-warnings.sh
        build_tests
        bash scripts/checks/check-executor-checks.sh "$(swift build --show-bin-path)/Beepbar"
        ;;
    test)
        pass=${1:-}
        shift || true
        [[ "$pass" == parallel || "$pass" == serial ]] || { echo "Usage: $0 test parallel|serial [--skip-build]" >&2; exit 2; }
        bash scripts/verify.sh --development --pass "$pass" "$@"
        ;;
    full)
        bash scripts/verify.sh --development
        ;;
    release)
        part=${1:-all}
        bash scripts/verify.sh --release --part "$part"
        ;;
    fast)
        # Which part of the tree did this branch change against dev (or main)?
        base=origin/dev
        git rev-parse --verify -q "$base" >/dev/null || base=origin/main
        git rev-parse --verify -q "$base" >/dev/null || { echo "No origin/dev to compare with: running the full pass" >&2; exec bash "$0" full; }
        changed=$(git diff --name-only "$(git merge-base "$base" HEAD)" HEAD; git diff --name-only; git ls-files --others --exclude-standard)
        if ! grep -qE '^(Sources|App|Tests|Beepbar\.xcodeproj|Package\.swift|Package\.resolved|scripts/)' <<<"$changed"; then
            echo "ci-local fast: no macOS-relevant file changed, nothing to run."
            exit 0
        fi
        bash scripts/checks/check-toolchain.sh
        bash scripts/checks/check-test-waits.sh
        build_tests
        # Core is pure logic and runs in parallel without a hosted UI: the quick signal. The App
        # suites (AppKit, web views, player) are what `full` is for.
        swift test --skip-build --filter 'BeepbarCoreTests\.' --skip '^BeepbarCoreTests\.MetadataHTTPTests/'
        echo "ci-local fast: OK. Run 'scripts/ci-local.sh full' for the whole Test (dev) job."
        ;;
    *)
        echo "Usage: $0 fast|full|build|test <pass>|release" >&2
        exit 2
        ;;
esac
