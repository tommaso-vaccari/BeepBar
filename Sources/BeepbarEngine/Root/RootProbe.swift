import BeepbarCore
import Foundation

/// Whether a folder answers at all, asked before anything touches it (#918 C3). On a dead network drive a
/// read or write never returns and cannot be interrupted: recovery or an adoption then holds the folder
/// "busy" until the restart, and every later choice waits behind it.
public enum RootProbe {
    /// False: the folder did not answer within `limit`. Whether it exists is for whoever opens it next.
    /// `touch` runs on a `Thread` of its own: a blocked system call cannot be cancelled and must not hold a
    /// thread of Swift Concurrency. Whoever comes first wins, and nobody hears a late answer. A `TaskGroup`
    /// would not do: it waits for the blocked call. The limit is a `DispatchWorkItem`, not the engine's
    /// clock, so tests that count the clock's waits see none from here.
    public static func answers(
        _ path: String, within limit: TimeInterval = 30,
        touch: @escaping @Sendable (String) -> Void = { _ = FileStore.directoryIdentity(atPath: $0) }
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let answer = FirstAnswer(continuation)
            answer.giveUp(after: limit)
            Thread {
                touch(path)
                answer.give(true)
            }.start()
        }
    }
}

/// Resumes its continuation once, and cancels the deadline that would have done it.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var deadline: DispatchWorkItem?

    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

    func giveUp(after limit: TimeInterval) {
        let work = DispatchWorkItem { [self] in give(false) }
        lock.withLock { deadline = work }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: work)
    }

    func give(_ value: Bool) {
        let (waiting, work) = lock.withLock {
            defer { continuation = nil; deadline = nil }
            return (continuation, deadline)
        }
        work?.cancel()
        waiting?.resume(returning: value)
    }
}
