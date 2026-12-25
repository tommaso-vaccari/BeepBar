#!/bin/bash
# Fails when an AppKit callback that must have none got a runtime executor check, where the app
# crashed after the Mac woke from sleep (#30, #241, #431, #793). Reads the built app (macOS).
#
#   scripts/check-executor-checks.sh <Beepbar binary>
#
# The source guard (`ExecutorCheckGuardTests`) sees what is written; this sees what was compiled.
set -euo pipefail
if [[ $# != 1 || ! -f "$1" ]]; then
    echo "Usage: $0 <binary>" >&2
    exit 2
fi
# Every function that calls into the executor check, by its demangled name.
checked=$(xcrun otool -tvV "$1" | awk '/^[^ \t0-9].*:$/ { f = $0 }
    /swift_task_isCurrentExecutor|checkExpectedExecutor|reportUnexpectedExecutor|checkIsolated/ { print f }' | xcrun swift-demangle | LC_ALL=C sort -u)
# The module is `BeepbarApp` in the SwiftPM build and `Beepbar` in the Xcode one.
app='Beepbar(App)?'
# The inherited initializers of an AppKit subclass have one, at creation, on the main actor. Finding
# them proves the list is being read right.
if ! grep -qE "^@objc $app\.RecordingPlayerWindow\.init" <<< "$checked"; then
    echo "$0: no check found where one is expected: the scan of $1 is broken" >&2
    exit 1
fi
classes='RecordingPlayerWindow|LectureInlineHost|LectureFullscreenOverlay'
found=$(grep -E "^@objc $app\.($classes)\.|$app\.(LectureInlineEvents|PlayerVideoViews)\.|$app\.RecordingPlayerWindow\.\(?(isOverVideo|handlePointer|takeShortcut)|^@objc $app\.ConfigurationWindowController\.windowShouldClose|$app\.(KeyboardModality|ExceptionLog)\.|AppKitSuper|onMainThread" <<< "$checked" \
    | grep -vE "^@objc $app\.($classes)\.init\(" || true)
if [[ -n "$found" ]]; then
    echo "Executor checks in AppKit callbacks (#30, #241, #793), see Sources/BeepbarApp/AppKitMainThread.swift:" >&2
    printf '%s\n' "$found" | sed 's/^/  /' >&2
    exit 1
fi
echo "No executor check in the guarded AppKit callbacks."
