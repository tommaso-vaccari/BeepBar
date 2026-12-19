import BeepbarCore
import BeepbarEngine
import Foundation

/// A door a test holds shut until it opens it. `wait` returns when the door opens and throws
/// `CancellationError` when the waiting task is cancelled, so a run held here ends the way a real
/// transfer does when it is cancelled.
final class RunGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
    private var cancelledEarly: Set<Int> = []
    private var next = 0

    func open() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            isOpen = true
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        waiting.forEach { $0.resume() }
    }

    func wait() async throws {
        let id = lock.withLock { () -> Int in next += 1; return next }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Action { case resume, cancel, park }
                let action = lock.withLock { () -> Action in
                    if cancelledEarly.remove(id) != nil { return .cancel }
                    if isOpen { return .resume }
                    waiters[id] = continuation
                    return .park
                }
                switch action {
                case .resume: continuation.resume()
                case .cancel: continuation.resume(throwing: CancellationError())
                case .park: break
                }
            }
        } onCancel: {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                if let waiter = waiters.removeValue(forKey: id) { return waiter }
                cancelledEarly.insert(id)  // cancelled before the wait registered
                return nil
            }
            waiting?.resume(throwing: CancellationError())
        }
    }
}

/// The runs' seam, scripted by the test: what `synchronize` does is a closure, so a test can hold it,
/// report progress, fail it or return a result. `started` yields once per `synchronize` call.
final class FakeSyncRunner: SyncRunner, @unchecked Sendable {
    typealias Progress = @Sendable (SyncProgress) async -> Void
    typealias Script = @Sendable (SyncRunRequest, Progress) async throws -> SyncProgress

    struct Injected: Error {}

    private let lock = NSLock()
    private var script: Script = { _, _ in FakeSyncRunner.progress() }
    private var requestLog: [SyncRunRequest] = []
    private var prepareFailure: (any Error)?
    private var pending: Result<PendingChoiceCounts, any Error> = .success(PendingChoiceCounts(conflicts: 0, remoteChanges: 0))
    private var acknowledgements: [[ExcludedUpdate]] = []
    private var acknowledgeFailure: (any Error)?
    private var prepares = 0
    let started: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation

    init() { (started, startedContinuation) = AsyncStream.makeStream(of: Void.self) }

    var requests: [SyncRunRequest] { lock.withLock { requestLog } }
    var acknowledged: [[ExcludedUpdate]] { lock.withLock { acknowledgements } }
    var prepareCount: Int { lock.withLock { prepares } }

    func script(_ script: @escaping Script) { lock.withLock { self.script = script } }
    func failPrepare(with error: (any Error)?) { lock.withLock { prepareFailure = error } }
    func setPending(_ result: Result<PendingChoiceCounts, any Error>) { lock.withLock { pending = result } }
    func failAcknowledge(with error: (any Error)?) { lock.withLock { acknowledgeFailure = error } }

    /// A run's result: `added` new files, every other count as given.
    static func progress(
        added: Int = 0, updated: Int = 0, unchanged: Int = 0, conflicts: Int = 0, failures: Int = 0,
        perCourse: [CourseSyncCount] = [], excluded: [ExcludedUpdate] = []
    ) -> SyncProgress {
        SyncProgress(
            completed: added + updated, total: added + updated, added: added, updated: updated, preservedLocal: 0, unchanged: unchanged,
            conflicts: conflicts, failures: failures, perCourse: perCourse, excludedUpdates: excluded)
    }

    func prepare() async throws {
        let failure = lock.withLock { () -> (any Error)? in prepares += 1; return prepareFailure }
        if let failure { throw failure }
    }

    func synchronize(_ request: SyncRunRequest, progress: @escaping Progress) async throws -> SyncProgress {
        let script = lock.withLock { () -> Script in requestLog.append(request); return self.script }
        startedContinuation.yield()
        return try await script(request, progress)
    }

    func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts { try lock.withLock { pending }.get() }

    func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws {
        try lock.withLock {
            if let acknowledgeFailure { throw acknowledgeFailure }
            acknowledgements.append(updates)
        }
    }
}
