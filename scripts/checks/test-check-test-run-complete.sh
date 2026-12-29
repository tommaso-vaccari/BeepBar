#!/bin/bash
# Checks scripts/checks/check-test-run-complete.sh against the shapes a `swift test` log can take. Guards
# against the gate going green on a test process that ended early with status 0 (issue #243).
set -u
script="$(dirname "$0")/check-test-run-complete.sh"
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
failures=0

# $1: expected exit status, $2: what the case stands for, $3: minimum runs and $4: minimum tests
# (both optional); the log comes on stdin.
expect() {
    cat > "$dir/log"
    bash "$script" "$dir/log" ${3:-} ${4:-} >/dev/null 2>&1; local got=$?
    if [ "$got" -ne "$1" ]; then
        echo "FAIL: $2 -> exit $got, expected $1"; failures=$((failures + 1))
    fi
}

expect 0 "every run finished" <<'EOF'
◇ Test run started.
✔ Test run with 690 tests in 64 suites passed after 16.038 seconds.
◇ Test run started.
✔ Test run with 1 test in 1 suite passed after 0.100 seconds.
EOF
# The failure this guards against: the last process stops mid-run and prints nothing more.
expect 1 "a run that ended early" <<'EOF'
◇ Test run started.
✔ Test run with 690 tests in 64 suites passed after 16.038 seconds.
◇ Test run started.
◇ Test aFailedPictureKeepsTheTitleAndCourse() started.
EOF
expect 1 "a run that failed" <<'EOF'
◇ Test run started.
✘ Test run with 963 tests in 65 suites failed after 53.510 seconds with 1 issue.
EOF
expect 1 "no run at all" <<'EOF'
Build complete!
EOF
# A process that ended before its run started leaves fewer runs than there are test targets.
expect 1 "fewer runs than test targets" 3 <<'EOF'
◇ Test run started.
✔ Test run with 690 tests in 64 suites passed after 16.038 seconds.
◇ Test run started.
✔ Test run with 31 tests in 4 suites passed after 1.923 seconds.
EOF
expect 0 "a target without suites" <<'EOF'
◇ Test run started.
✔ Test run with 0 tests passed after 0.001 seconds.
EOF
# The serial web-view pass (#267) states a minimum number of tests: runs that all "passed" with 0
# tests must not satisfy it.
expect 1 "a filter that matched no test" 2 1 <<'EOF'
◇ Test run started.
✔ Test run with 0 tests passed after 0.001 seconds.
◇ Test run started.
✔ Test run with 0 tests passed after 0.001 seconds.
EOF
expect 0 "a filter that matched enough tests" 2 60 <<'EOF'
◇ Test run started.
✔ Test run with 0 tests passed after 0.001 seconds.
◇ Test run started.
✔ Test run with 66 tests in 4 suites passed after 9.000 seconds.
EOF
# "1 test" (singular) counts as one: a pattern requiring "tests" would read 0 and fail.
expect 0 "a single test counted" 1 1 <<'EOF'
◇ Test run started.
✔ Test run with 1 test in 1 suite passed after 0.100 seconds.
EOF
expect 1 "tests summed over runs fall short" 2 5 <<'EOF'
◇ Test run started.
✔ Test run with 2 tests in 1 suite passed after 0.100 seconds.
◇ Test run started.
✔ Test run with 1 test in 1 suite passed after 0.100 seconds.
EOF
# The minimum is met only by the sum: taking the largest run, or the last, would read 3 and fail.
expect 0 "tests summed over runs reach the minimum" 2 5 <<'EOF'
◇ Test run started.
✔ Test run with 2 tests in 1 suite passed after 0.100 seconds.
◇ Test run started.
✔ Test run with 3 tests in 1 suite passed after 0.100 seconds.
EOF
if bash "$script" "$dir/missing" >/dev/null 2>&1; then
    echo "FAIL: a missing log should fail"; failures=$((failures + 1))
fi

[ "$failures" -eq 0 ] || exit 1
echo "check-test-run-complete: ok"
