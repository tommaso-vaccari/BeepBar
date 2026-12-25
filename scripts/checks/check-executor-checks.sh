#!/bin/bash
# Fails when an AppKit callback that must have none got a runtime executor check, where the app
# crashed after the Mac woke from sleep (#30, #241, #431, #793). Reads the built app (macOS).
#
#   scripts/checks/check-executor-checks.sh <Beepbar binary>
#   scripts/checks/check-executor-checks.sh --update <Beepbar binary>   rewrite the list (toolchain change only)
#
# Two rules. Some functions must never have a check (listed below by name). And every `@objc` thunk
# of the app that has one today is in scripts/checks/executor-checks-allowlist.txt: a new one fails, so
# removing `nonisolated` from a callback is caught whatever its name (#793), and a listed one that is
# gone fails too, so the list only shrinks. Closures are not listed: their compiler names change with
# unrelated edits, so `ExecutorCheckGuardTests` pins where they are built. The names are those of the
# SwiftPM debug build, the one CI checks (`scripts/ci-local.sh build`).
# Limit: the hash that tells private declarations apart is stripped, so a new check in a private type
# with the same name and method as a listed one in another file is not seen.
#
# The source guard (`ExecutorCheckGuardTests`) sees what is written; this sees what was compiled.
set -euo pipefail
update=false
if [[ "${1:-}" == --update ]]; then update=true; shift; fi
if [[ $# != 1 || ! -f "$1" ]]; then
    echo "Usage: $0 [--update] <binary>" >&2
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
classes='RecordingPlayerWindow|LectureInlineHost|LectureFullscreenOverlay|TourMarkerView'
found=$(grep -E "^@objc $app\.($classes)\.|$app\.(LectureInlineEvents|PlayerVideoViews)\.|$app\.RecordingPlayerWindow\.\(?(isOverVideo|handlePointer|takeShortcut)|^@objc $app\.ConfigurationWindowController\.windowShouldClose|$app\.(KeyboardModality|ExceptionLog|MaterialsScrollMonitor)\.|AppKitSuper|onMainThread" <<< "$checked" \
    | grep -vE "^@objc $app\.($classes)\.init\(" || true)
if [[ -n "$found" ]]; then
    echo "Executor checks in AppKit callbacks (#30, #241, #793), see Sources/BeepbarApp/App/AppKitMainThread.swift:" >&2
    printf '%s\n' "$found" | sed 's/^/  /' >&2
    exit 1
fi
# `@objc` thunks with a check, without the module name and the hashes of private declarations.
# Initializers and deinit thunks are left out of both sides: every new NSView or NSWindow subclass
# inherits some, they run when our own main-actor code creates or releases the object, not as system
# callbacks, and listing them would make any new view fail while the list may only shrink (#793).
allowlist="$(dirname "$0")/executor-checks-allowlist.txt"
lifetime='\.(init\(|__deallocating_deinit|__isolated_deallocating_deinit|__ivar_destroyer)'
# A method the app adds to an AppKit class in an extension demangles as `(extension in <module>):`.
thunks=$(grep -E "^@objc ($app\.|\(extension in $app\):)" <<< "$checked" | grep -vE "$lifetime" \
    | sed -E "s/^@objc $app\./@objc /; s/^@objc \(extension in $app\):/@objc (extension) /; s/ in _[0-9A-F]{32}//g; s/:$//" | LC_ALL=C sort -u)
listed=$(grep -v '^#' "$allowlist" | grep -v '^$' | grep -vE "$lifetime" | LC_ALL=C sort -u || true)
if $update; then
    { grep '^#' "$allowlist"; printf '%s\n' "$thunks"; } > "$allowlist.new"
    mv "$allowlist.new" "$allowlist"
    echo "Rewrote $allowlist: review its diff, an added line is a new check."
    exit 0
fi
added=$(LC_ALL=C comm -23 <(printf '%s\n' "$thunks") <(printf '%s\n' "$listed"))
gone=$(LC_ALL=C comm -13 <(printf '%s\n' "$thunks") <(printf '%s\n' "$listed"))
# Many differences at once are not one edited method: the runner's toolchain names thunks otherwise.
toolchain_hint() {
    (( $(printf '%s\n%s\n' "$added" "$gone" | grep -c .) >= 8 )) || return 0
    echo "That many at once usually means the Swift toolchain changed. Regenerate the list and review its diff:" >&2
    echo '  swift build --build-tests && bash scripts/checks/check-executor-checks.sh --update "$(swift build --show-bin-path)/Beepbar"' >&2
}
if [[ -n "$added" ]]; then
    echo "New executor checks in @objc thunks (#30, #241, #793). Make the method nonisolated:" >&2
    printf '%s\n' "$added" | sed 's/^/  /' >&2
    toolchain_hint
    exit 1
fi
if [[ -n "$gone" ]]; then
    echo "These checks are gone: remove them from $allowlist:" >&2
    printf '%s\n' "$gone" | sed 's/^/  /' >&2
    toolchain_hint
    exit 1
fi
echo "No executor check in the guarded AppKit callbacks, and no new one in an @objc thunk."
