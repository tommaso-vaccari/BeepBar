#!/bin/sh
# Fails when Sources/BeepbarEngine imports a UI or platform-media framework (ARCHITECTURE §4: the
# engine is headless; the UI lives in each front end). `import WinSDK` (in any form) is allowed
# only in files under Sources/BeepbarEngine/Platform/Windows/, and only after an `#if os(Windows)`
# line that is still open. POSIX sh and awk: runs on macOS, Linux CI and Git Bash.
#
# Recognised: an import at the start of a statement (line start or after `;`), with any mix of
# attributes (`@testable`, `@_exported`, `@_spi(X)`) and access levels (`public`, `package`, ...) in
# front, and the `import struct X.Y` forms. Comments (`//`) and string literals, single- and
# multi-line, are ignored.
# Known limits, both false positives (the safe direction): the text of a `/* ... */` block comment is
# scanned like code, and only an exact `#if os(Windows)` opens the WinSDK branch (`#if !os(Windows)`
# ... `#else` does not). Reword the comment or the condition.
cd "$(dirname "$0")/../.." || exit 2
dir=Sources/BeepbarEngine
if [ ! -d "$dir" ]; then
    echo "check-engine-imports: $dir not found (run from a full checkout)." >&2
    exit 2
fi
# One awk over every file (`find ... {} +`): no word-splitting of paths, so spaces are safe.
if find "$dir" -name '*.swift' -exec awk '
function fail(msg) { print FILENAME ":" FNR ": " msg > "/dev/stderr"; bad = 1 }
FNR == 1 { inTriple = 0; depth = 0 }
{
    line = $0
    sub(/\r$/, "", line)
    # Multi-line strings. Swift opens one with `"""` (or `#"""`) ending the code of a line and closes
    # it with a line whose text starts with `"""`; their lines are skipped. A `"""` in a comment or
    # ending a one-line raw string (`#"""#`) is no delimiter, so it cannot hide the rest of the file.
    if (inTriple) { if (line ~ /^[ \t]*"""/) inTriple = 0; next }
    code = line
    sub(/\/\/.*/, "", code)
    if (code ~ /"""[ \t]*$/) { inTriple = 1; line = code; sub(/#*"""[ \t]*$/, "", line) }
    gsub(/"([^"\\]|\\.)*"/, "\"\"", line)
    sub(/\/\/.*/, "", line)

    # Conditional-compilation stack: is an enclosing branch exactly `#if os(Windows)`?
    if (line ~ /^[ \t]*#if[ \t]/) { depth++; win[depth] = (line ~ /^[ \t]*#if[ \t]+os\(Windows\)[ \t]*$/) }
    else if (line ~ /^[ \t]*#(else|elseif)([ \t]|$)/) { if (depth > 0) win[depth] = 0 }
    else if (line ~ /^[ \t]*#endif/) { if (depth > 0) depth-- }

    stmt = "(^|;)[ \t]*"
    prefix = "((@[A-Za-z_][A-Za-z_0-9]*(\\([^)]*\\))?|public|package|internal|fileprivate|private)[ \t]+)*"
    kind = "((typealias|struct|class|enum|protocol|func|var|let|actor)[ \t]+)?"
    head = stmt prefix "import[ \t]+" kind
    if (line ~ (head "(AppKit|Cocoa|UIKit|SwiftUI|WebKit|AVFoundation|AVKit|UserNotifications|Sparkle|CoreGraphics|QuartzCore)([^A-Za-z0-9_]|$)"))
        fail("UI framework import: " $0)
    if (line ~ (head "WinSDK([^A-Za-z0-9_]|$)")) {
        if (index(FILENAME, "Sources/BeepbarEngine/Platform/Windows/") != 1)
            fail("import WinSDK is allowed only under Sources/BeepbarEngine/Platform/Windows/: " $0)
        else {
            open = 0
            for (i = 1; i <= depth; i++) if (win[i]) open = 1
            if (!open) fail("import WinSDK must come after an open #if os(Windows): " $0)
        }
    }
}
END { exit bad }
' {} +; then
    echo "Engine imports are clean."
else
    echo "check-engine-imports: Sources/BeepbarEngine must stay headless." >&2
    exit 1
fi
