import AppKit
import ObjectiveC
import OSLog
import os

/// Names, in the unified log, the Objective-C exceptions that AppKit catches and then ignores (#793).
///
/// **Why.** An exception that unwinds through a main-actor job (`Task { @MainActor in … }`) leaves
/// the Swift runtime's record of the current executor pointing into a dead stack frame. AppKit keeps
/// the app running, but main-actor tasks and main-queue blocks no longer run, and the next executor
/// check crashes (#30, #241). Reproduced in isolation on macOS 27 (#793); not confirmed as the cause
/// of BeepBar's crashes. The crash report shows the check, never the throw: this records the throw.
///
/// **What it does not do.** It changes no behaviour: AppKit's own `reportException:` runs right
/// after. Nothing leaves the Mac and no file is written. The reason can hold paths or addresses, so
/// it is logged as private.
///
/// **Reading it:**
/// `log show --last 1d --predicate 'subsystem == "io.github.tvaccari.beepbar" AND category == "exceptions"'`
///
/// **Why replace the method.** `reportException:` is where AppKit reports what it swallows, in
/// event handlers, timers and main-actor tasks. `NSSetUncaughtExceptionHandler` never ran for
/// those, and an `NSApplication` subclass would change the launch path (probe on #793).
///
/// Nothing here may be main-actor isolated: it runs inside AppKit's exception handling, where an
/// executor check must not happen (`scripts/checks/check-executor-checks.sh`).
nonisolated enum ExceptionLog {
    typealias Report = @convention(c) (AnyObject, Selector, NSException) -> Void
    /// AppKit's implementation. Written once by `install`, on the main thread before the app runs,
    /// and only read afterwards (the tests swap it to see that it is still called).
    nonisolated(unsafe) static var original: Report?
    /// An exception raised again on every layout pass or event would symbolicate a stack and write
    /// persisted fault entries each time: only the first ones of a launch are recorded.
    static let limit = 20
    static let reported = OSAllocatedUnfairLock(initialState: 0)
    /// Where the entries go; tests replace it.
    nonisolated(unsafe) static var write: @Sendable (_ name: String, _ reason: String, _ stack: [String]) -> Void = { name, reason, stack in
        let log = Logger(subsystem: "io.github.tvaccari.beepbar", category: "exceptions")
        log.fault("Exception \(name, privacy: .public): \(reason, privacy: .private)")
        for part in stack { log.fault("Stack of \(name, privacy: .public): \(part, privacy: .public)") }
    }

    static func install() {
        let selector = #selector(NSApplication.reportException(_:))
        guard original == nil, let method = class_getInstanceMethod(NSApplication.self, selector) else { return }
        let report: Report = { application, selector, exception in
            ExceptionLog.record(exception)
            // Always, also above the limit: AppKit's behaviour must not change.
            ExceptionLog.original?(application, selector, exception)
        }
        // Read before the swap: the replacement must find it from its first call.
        original = unsafeBitCast(method_getImplementation(method), to: Report.self)
        method_setImplementation(method, unsafeBitCast(report, to: IMP.self))
    }

    private static func record(_ exception: NSException) {
        let number = reported.withLock { count in
            count = min(count + 1, limit + 2)
            return count
        }
        if number <= limit {
            write(exception.name.rawValue, exception.reason ?? "no reason", parts(of: exception.callStackSymbols))
        } else if number == limit + 1 {
            // In the name, which is the public field.
            write("limit of \(limit) reached, further exceptions are not logged", "", [])
        }
    }

    /// The first frames as "image symbol + offset", joined into pieces short enough for one log
    /// entry each: the unified log cuts a long dynamic string.
    static func parts(of symbols: [String], frames: Int = 30, limit: Int = 800) -> [String] {
        var parts: [String] = []
        for symbol in symbols.prefix(frames) {
            // "3   BeepBar   0x0000000100001330 $s7Beepbar… + 72": index and address say nothing.
            let fields = symbol.split(separator: " ", omittingEmptySubsequences: true)
            let frame = String((fields.count > 3 ? "\(fields[1]) \(fields.dropFirst(3).joined(separator: " "))" : symbol).prefix(limit))
            if let last = parts.last, last.utf8.count + frame.utf8.count + 3 <= limit {
                parts[parts.count - 1] = last + " | " + frame
            } else {
                parts.append(frame)
            }
        }
        return parts
    }
}
