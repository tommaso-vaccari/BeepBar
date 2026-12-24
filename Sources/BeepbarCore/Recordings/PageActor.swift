#if os(Windows)
import Dispatch

/// Where the hidden recordings page and everything that drives it run (#489).
///
/// On the Mac a page belongs to the main thread, so this is `MainActor`. On Windows the engine is a
/// DLL inside the app's process and nothing drains Swift's main queue there: a `@MainActor` job would
/// never run. The page's own thread belongs to the app, which only carries out commands, so the
/// engine keeps to a serial queue of its own.
@globalActor public actor PageActor {
    public static let shared = PageActor()

    private static let executor = PageExecutor()

    public nonisolated var unownedExecutor: UnownedSerialExecutor { Self.executor.asUnownedSerialExecutor() }

    /// Runs `work` in order with the actor's jobs and returns its answer, for a browser callback that
    /// must be answered before it returns. The actor never waits for the caller's thread, so this
    /// cannot deadlock; not to be called on the actor itself.
    public static func sync<T: Sendable>(_ work: @PageActor () throws -> T) rethrows -> T {
        try executor.queue.sync { try assumeIsolated(work) }
    }

    /// Runs `work` on the actor, after what was sent before it.
    public static func async(_ work: @escaping @PageActor @Sendable () -> Void) {
        executor.queue.async { assumeIsolated(work) }
    }

    /// The caller is already on the actor's queue.
    public static func assumeIsolated<T: Sendable>(_ work: @PageActor () throws -> T) rethrows -> T {
        dispatchPrecondition(condition: .onQueue(executor.queue))
        return try withoutActuallyEscaping(work) { work in
            // What `MainActor.assumeIsolated` does: the isolation is a promise just checked, not part of the value.
            try unsafeBitCast(work, to: (() throws -> T).self)()
        }
    }
}

private final class PageExecutor: SerialExecutor {
    let queue = DispatchQueue(label: "io.github.tvaccari.beepbar.page", qos: .userInitiated)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }

    func checkIsolated() { dispatchPrecondition(condition: .onQueue(queue)) }
}
#else
/// Where the hidden recordings page and everything that drives it run: the main thread, which a
/// `WKWebView` belongs to. Windows has an actor of its own (#489).
public typealias PageActor = MainActor
#endif
