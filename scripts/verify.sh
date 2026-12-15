#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode=${1:---release}
if (( $# > 1 )) || [[ "$mode" != --development && "$mode" != --release ]]; then
    echo "Usage: $0 [--development|--release]" >&2
    exit 2
fi

xcodebuild -version
bash scripts/check-test-waits.sh
swift --version
# The GitHub runner (`xcode-27`) has the 27.0 SDK; local machines updated to Xcode 27.2 or 27.3 must still
# pass the same gate. Any other SDK fails, so a toolchain change is a deliberate edit here.
case "$(xcrun --sdk macosx --show-sdk-version)" in
    27.0|27.2|27.3) ;;
    *) echo "Unsupported macOS SDK $(xcrun --sdk macosx --show-sdk-version)" >&2; exit 1 ;;
esac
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
    python3 scripts/test_benchmark_compare.py
    python3 scripts/test_ui_benchmark.py
    python3 scripts/test_windows_release.py
    bash scripts/test-linux-core-tests.sh
    bash scripts/test-check-test-run-complete.sh
fi
# The exit status of `swift test` does not show a test process that ended early (it exits 0), so
# each log is checked too: every run that started must have printed its passing summary (#243).
# One run per test target: the folders under Tests/ that hold Swift sources. Folders of fixtures
# only (Tests/SyncOracle, the cross-platform oracle's scenarios and references, #256) are not
# targets and start no run; counting them made the gate expect a run that never comes.
test_log=$(mktemp)
trap 'rm -f "$test_log"' EXIT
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
serial_tests="$webview_tests|$player_tests"
# The macOS loopback metadata suite must measure CFNetwork's behavior without test-runner load.
# The gzip size-cap test times out in the parallel run and passes when run on its own.
metadata_socket_tests='^BeepbarCoreTests\.MetadataHTTPTests/'
swift test --skip "$serial_tests|$metadata_socket_tests" 2>&1 | tee "$test_log"
bash scripts/check-test-run-complete.sh "$test_log" "$test_targets"
swift test --no-parallel --filter "$metadata_socket_tests" 2>&1 | tee "$test_log"
bash scripts/check-test-run-complete.sh "$test_log" 1 3
swift test --no-parallel --filter "$serial_tests" 2>&1 | tee "$test_log"
bash scripts/check-test-run-complete.sh "$test_log" 1 192
[[ "$mode" == --release ]] || exit 0
python3 scripts/recordings-seen-isolated-tests.py
bash scripts/test-release-notes.sh
bash scripts/test-build-version.sh
xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release -clonedSourcePackagesDirPath build/SourcePackages build CODE_SIGNING_ALLOWED=NO
file build/Release/Beepbar.app/Contents/MacOS/Beepbar | grep -q 'arm64'
plutil -lint build/Release/Beepbar.app/Contents/Info.plist
test -f build/Release/Beepbar.app/Contents/Resources/Assets.car
test -d build/Release/Beepbar.app/Contents/Frameworks/Sparkle.framework
bash scripts/build-ffmpeg.sh --output build/FFmpeg
bash scripts/package-release-app.sh build/Release/Beepbar.app build/FFmpeg
