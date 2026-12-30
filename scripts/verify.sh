#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Usage: verify.sh [--development|--release] [--part all|tests|app] [--pass all|parallel|serial] [--skip-build]
#   --part        with --release: only the tests, or only the Release app and its packaging; gate.yml runs
#                 the two on separate machines (#945). `all`, the default, is the whole gate.
#   --pass        run one of the test passes (CI shards them over parallel jobs); `all` is the default
#   --skip-build  `swift test --skip-build`: reuse the .build restored by an earlier CI job
mode=--release
part=all
pass=all
skip_build=()
while (( $# )); do
    case "$1" in
        --development|--release) mode=$1 ;;
        --part) shift; part=${1:-}; [[ "$part" == all || "$part" == tests || "$part" == app ]] || { echo "Unknown part: $part" >&2; exit 2; } ;;
        --pass) shift; pass=${1:-}; [[ "$pass" == all || "$pass" == parallel || "$pass" == serial ]] || { echo "Unknown pass: $pass" >&2; exit 2; } ;;
        --skip-build) skip_build=(--skip-build) ;;
        *) echo "Usage: $0 [--development|--release] [--part all|tests|app] [--pass all|parallel|serial] [--skip-build]" >&2; exit 2 ;;
    esac
    shift
done
if [[ "$mode" == --release && ( "$pass" != all || ${#skip_build[@]} -gt 0 ) ]]; then
    echo "--release always runs every pass and builds" >&2
    exit 2
fi

if [[ "$part" != all && "$mode" != --release ]]; then
    echo "--part splits --release only" >&2
    exit 2
fi

bash scripts/checks/check-toolchain.sh
test_log=$(mktemp)
executor_dir=$(mktemp -d)
executor_pid=
# A test pass that fails ends the script with the executor check still running: stop it with us. Its whole
# process group (`set -m` where it starts): killing only its shell leaves otool and the rest of its pipeline
# running as orphans.
trap '[[ -z "$executor_pid" ]] || kill -- "-$executor_pid" 2>/dev/null || true; rm -rf "$test_log" "$executor_dir"' EXIT

# Its status is the script's: `set -e` ends the gate here when the check failed.
finish_executor_check() {
    [[ -n "$executor_pid" ]] || return 0
    local status=0
    wait "$executor_pid" || status=$?
    executor_pid=
    cat "$executor_dir/log"
    return "$status"
}

# Left unindented: everything up to the closing brace is `--part tests`.
run_tests() {
bash scripts/checks/check-test-waits.sh
bash scripts/checks/check-engine-imports.sh
swift --version
# The root lockfile is the macOS resolution and must pin the Sparkle the Xcode project ships
# (#360 review): a Linux or newer-Sparkle lockfile makes every macOS build rewrite it.
python3 - <<'PY'
import json, sys
def sparkle(path):
    pins = json.load(open(path))["pins"]
    return {p["identity"]: p["state"].get("version") for p in pins}.get("sparkle")
root = sparkle("Package.resolved")
xcode = sparkle("Beepbar.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
if root is None or root != xcode:
    sys.exit(f"Package.resolved pins Sparkle {root}, the Xcode project {xcode}: commit the macOS resolution")
PY
if [[ "$mode" == --release ]]; then
    python3 scripts/perf/test_benchmark_compare.py
    python3 scripts/perf/test_ui_benchmark.py
    python3 scripts/test_windows_release.py
    bash scripts/checks/test-check-test-run-complete.sh
fi
# The exit status of `swift test` does not show a test process that ended early (it exits 0), so
# each log is checked too: every run that started must have printed its passing summary (#243).
# One run per test target: the folders under Tests/ that hold Swift sources. Folders of fixtures
# only (Tests/SyncOracle, the cross-platform oracle's scenarios and references, #256) are not
# targets and start no run; counting them made the gate expect a run that never comes.
test_targets=$(find Tests -mindepth 2 -name '*.swift' | cut -d/ -f2 | sort -u | wc -l | tr -d ' ')
# Suites that drive a real WKWebView load the main thread
# so heavily that, in one parallel queue of ~1000 tests, time-sensitive tests (theirs and other
# suites') failed now and then; `.serialized` only orders tests inside one suite, so it cannot
# isolate them. They run alone, one at a time, in the second pass.
# Each regex feeds the parallel pass's `--skip` and its own serial pass's `--filter`, so no test can
# fall between them. It matches the Swift Testing id, "Target.Suite/test()" followed on this
# toolchain by "/File.swift:line:column": name a suite whose tests are only web-view tests as
# "Suite/", or single tests as "Suite/(testA|testB)\(\)(/|$)" (a bare "\(\)$" never matches,
# because of the location suffix). Adding a suite or test that creates a web view (a WKWebView,
# `RecmanWebSession.open`, `LoginWindowController`...)? Add it here and raise the minimum. Only the
# targets with a matching test start a run in the second pass, hence its minimum of one run: a
# pattern that matches nothing starts none and fails there. A pattern that loses one suite (a
# typo, a rename) would still be green, with that suite back in the parallel pass unnoticed, so
# the second pass also states a minimum number of tests (the check's third argument): the exact
# number that runs today, so losing even one test fails. New tests pass it; lower it deliberately
# when a web-view test is removed.
webview_tests='^BeepbarAppTests\.(RecmanScriptsTests|RecmanWebSessionTests|RecmanWebSessionScriptTests|WebexSignInWebViewTests)/|^BeepbarAppTests\.WebexStreamResolverTests/(sessionRecoversFromThePlayerWithoutLoadingRecman|rejectedPlayerFindsAReplacementInTheArchive|rejectedPlayerRemainsAvailableWhenArchiveFails)\(\)(/|$)|^BeepbarAppTests\.WebBeepLoginSessionHandoverTests/(theLoginWindowUsesTheWebViewWithEditingShortcuts|aWindowClosedWhileTheCookiesAreReadCompletesTheLogin)\(\)(/|$)'
# The suites that play a real clip through AVFoundation/AVKit (`TestMedia`, `AVKitLoader`) are
# load-sensitive for another reason: an item's readiness and the player view's first frame arrive
# only through the main run loop, and the parallel pass keeps it busy for tens of seconds at a time
# with the hosted-UI suites (SwiftUI shells, `makeKeyAndOrderFront` waiting on the Dock). A sample
# of the stalled test process (`sample`) showed the main thread inside
# `ProbeHostedUI.OnboardingWindowTests` while these suites' wall-clock waits (10-20 s) expired, on
# plain `origin/dev` too; every test of a stalled moment finished together ~38 s late. They pass
# alone, so they run in the serial pass with the web-view suites.
player_tests='^BeepbarAppTests\.(RecordingNowPlayingTests|RecordingPlayerControllerTests|PlayerZoomControllerTests|RecordingPlayerMVPTests|RecordingStreamRecoveryPlayerTests|LecturePlayerRenderedTests)/'
hosted_tests='^BeepbarAppTests\.(RecordingsListingCacheControllerTests/identityChangesDeleteTheCache|ProbeHostedUI[./]|LectureInlineChromeTests/|ComponentCSSParityTests/(quickLookOpenDispatchesTheCallersAction|alertButtonsFillTheDialog)|NewUIStyleTests/hiddenRowActionsStayAccessible|NewsModelTests/rendered|RecordingsControllerTests/retryingFailedNextOpensTheSelectedLecture)'
serial_tests="$webview_tests|$player_tests|$hosted_tests"
# The macOS loopback metadata suite must measure CFNetwork's behavior without test-runner load.
# The gzip size-cap test times out in the parallel run and passes when run on its own.
metadata_socket_tests='^BeepbarCoreTests\.MetadataHTTPTests/'
# bash 3.2 (macOS) rejects an empty array under `set -u`, hence the `+` expansion.
sb=${skip_build[@]+"${skip_build[@]}"}
# Nobody reads the index store on a CI runner, and writing it lengthens the gate's debug build. Kept for
# local runs, where editors use it. Debug info stays: crash traces need it.
index=${CI:+--disable-index-store}
if [[ "$pass" == all || "$pass" == parallel ]]; then
    swift test $sb $index --skip "$serial_tests|$metadata_socket_tests" 2>&1 | tee "$test_log"
    bash scripts/checks/check-test-run-complete.sh "$test_log" "$test_targets"
    bash scripts/checks/check-warnings.sh "$test_log"
    cp "$(swift build --show-bin-path)/Beepbar" "$executor_dir/Beepbar"
fi
if [[ "$pass" == all || "$pass" == serial ]]; then
    swift test $sb $index --no-parallel --filter "$metadata_socket_tests" 2>&1 | tee "$test_log"
    bash scripts/checks/check-test-run-complete.sh "$test_log" 1 3
    bash scripts/checks/check-warnings.sh "$test_log"
fi
# An AppKit callback that got an executor check (#30, #241), on the debug app the tests built. It disassembles
# the whole binary, over 30 s that nothing else needs to wait for (#960), so it runs beside the serial pass, on
# a copy because a later `swift test` may link the app again, and niced so the timed tests keep the cores.
# Not beside the metadata suite above, which measures the network without load.
if [[ -f "$executor_dir/Beepbar" ]]; then
    set -m # job control: the job gets a process group of its own, which the EXIT trap stops as one
    nice -n 10 bash scripts/checks/check-executor-checks.sh "$executor_dir/Beepbar" > "$executor_dir/log" 2>&1 &
    executor_pid=$!
    set +m
fi
if [[ "$pass" == all || "$pass" == serial ]]; then
    swift test $sb $index --no-parallel --filter "$serial_tests" 2>&1 | tee "$test_log"
    bash scripts/checks/check-test-run-complete.sh "$test_log" 1 308
fi
finish_executor_check
}
[[ "$part" == app ]] || run_tests
[[ "$mode" == --release && "$part" != tests ]] || exit 0
bash scripts/probes/check-probes.sh
bash scripts/release/test-build-version.sh
commit=$(git rev-parse --short=8 HEAD)
# ARCHS on the command line reaches the package targets too; the project sets arm64 on the app target only,
# so CSQLite, Core and Engine were also built for x86_64, which is never shipped.
bash scripts/release/resolve-packages.sh build/SourcePackages
xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release -clonedSourcePackagesDirPath build/SourcePackages build \
    CODE_SIGNING_ALLOWED=NO ARCHS=arm64 "BEEPBAR_COMMIT=$commit" 2>&1 | tee "$test_log"
bash scripts/checks/check-warnings.sh "$test_log"
file build/Release/Beepbar.app/Contents/MacOS/Beepbar | grep -q 'arm64'
plutil -lint build/Release/Beepbar.app/Contents/Info.plist
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :BeepBarCommit' build/Release/Beepbar.app/Contents/Info.plist)" != "$commit" ]]; then
    echo "Release app is missing the build commit $commit" >&2
    exit 1
fi
test -f build/Release/Beepbar.app/Contents/Resources/Assets.car
test -d build/Release/Beepbar.app/Contents/Frameworks/Sparkle.framework
bash scripts/build-ffmpeg.sh --output build/FFmpeg
bash scripts/release/package-release-app.sh build/Release/Beepbar.app build/FFmpeg
