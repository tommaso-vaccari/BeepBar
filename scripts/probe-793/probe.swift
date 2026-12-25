// Temporary CI probe for #793: which hook sees an exception that AppKit swallows. Not for merge.
import AppKit
import OSLog

@_silgen_name("swift_task_getCurrentExecutor") func currentExecutor() -> (UInt, UInt)
func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

typealias Report = @convention(c) (AnyObject, Selector, NSException) -> Void
typealias Preprocessor = @convention(c) (AnyObject) -> AnyObject
typealias SetPreprocessor = @convention(c) (Preprocessor) -> Preprocessor?
nonisolated(unsafe) var originalReport: Report?
nonisolated(unsafe) var previousPreprocessor: Preprocessor?
let log = Logger(subsystem: "probe793", category: "exceptions")

func record(_ hook: String, _ exception: NSException) {
    let stack = exception.callStackSymbols
    say("  HOOK \(hook): \(exception.name.rawValue) reason=\(exception.reason ?? "-") stack=\(stack.count) main=\(Thread.isMainThread)")
    log.fault("\(hook, privacy: .public) \(exception.name.rawValue, privacy: .public) reason=\(exception.reason ?? "-", privacy: .private) stack=\(stack.prefix(12).joined(separator: " | "), privacy: .public)")
}

func installHooks(_ which: String) {
    if which.contains("report") {
        let method = class_getInstanceMethod(NSApplication.self, NSSelectorFromString("reportException:"))!
        let replacement: Report = { object, selector, exception in
            record("reportException", exception)
            originalReport?(object, selector, exception)
        }
        originalReport = unsafeBitCast(method_setImplementation(method, unsafeBitCast(replacement, to: IMP.self)), to: Report.self)
    }
    if which.contains("uncaught") {
        NSSetUncaughtExceptionHandler { record("uncaughtHandler", $0) }
    }
    if which.contains("preprocessor") {
        let set = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_setExceptionPreprocessor")!, to: SetPreprocessor.self)
        previousPreprocessor = set { thrown in
            let result = previousPreprocessor?(thrown) ?? thrown
            if let exception = result as? NSException { record("preprocessor", exception) }
            return result
        }
    }
}

@MainActor final class Target: NSObject {
    @objc func raise() { NSException(name: .genericException, reason: "from perform /Users/x/file", userInfo: nil).raise() }
}
func raiseNow(_ place: String) {
    say("  raising in \(place)")
    NSException(name: .genericException, reason: "from \(place) /Users/x/file", userInfo: nil).raise()
}

@main struct Probe {
    static func main() {
        let scenario = CommandLine.arguments[1]
        installHooks(CommandLine.arguments[2])
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        say("  crashOnExceptions default: \(UserDefaults.standard.bool(forKey: "NSApplicationCrashOnExceptions"))")
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            if scenario == "event" { raiseNow("event monitor") }
            return event
        }
        _ = monitor
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
            switch scenario {
            case "job": Task { @MainActor in raiseNow("main-actor task") }
            case "timer": raiseNow("timer callback")
            case "mainasync": DispatchQueue.main.async { raiseNow("main queue block") }
            case "event":
                NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: false)
            default: break
            }
        }
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { _ in
            say("  alive; executor \(currentExecutor())")
            Task { @MainActor in say("  later main-actor task ran") }
        }
        Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { _ in say("  end"); exit(0) }
        app.run()
    }
}
