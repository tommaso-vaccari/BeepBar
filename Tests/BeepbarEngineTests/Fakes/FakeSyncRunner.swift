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

/// A door that cannot be interrupted: `wait` returns only when the door opens, cancelled or not. It
/// stands for a transfer or a read that does not stop at the first cancellation.
final class PlainGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }
}

/// The runs' seam, scripted by the test: what `synchronize` does is a closure, so a test can hold it,
/// report progress, fail it or return a result. `started` yields once per `synchronize` call.
final class FakeSyncRunner: SyncRunner, @unchecked Sendable {
    typealias Progress = @Sendable (SyncProgress) async -> Void
    private var foundLinks: [Int64: RemoteCourseLinks]?
    private var linksGate: PlainGate?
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
    private var pendingGate: PlainGate?
    private var acknowledgeGate: PlainGate?
    private var choiceList: [PendingChoice] = []
    private var resolutionLog: [Resolution] = []
    private var keepBothOutcome: KeepBothOutcome = .kept(copies: [])
    private var conflictResult: Result<Bool, any Error> = .success(true)
    private var changeResult: Result<RemoteChangeOutcome, any Error> = .success(.done(nil))
    private var resolveGate: PlainGate?
    private var recoverFailures: [any Error] = []
    private var recoverScopes: [SyncScope] = []
    private var recoveries = 0
    private var abandons = 0
    private var abandonFailure: (any Error)?
    private var moveFlag = false
    private var recoverGate: PlainGate?
    private let resolveHeldStream = AsyncStream<Void>.makeStream()
    private let recoverHeldStream = AsyncStream<Void>.makeStream()
    private let acknowledgeHeldStream = AsyncStream.makeStream(of: Void.self)
    private let pendingHeldStream = AsyncStream<Void>.makeStream()
    let started: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation

    init() { (started, startedContinuation) = AsyncStream.makeStream(of: Void.self) }

    var requests: [SyncRunRequest] { lock.withLock { requestLog } }
    var acknowledged: [[ExcludedUpdate]] { lock.withLock { acknowledgements } }
    var prepareCount: Int { lock.withLock { prepares } }

    /// What the engine asked Core to resolve, in order.
    enum Resolution: Equatable {
        case conflict(UUID, ConflictResolution)
        case change(UUID, RemoteChangeAction)
        case keepBoth(UUID, dryRun: Bool)
    }
    var resolutions: [Resolution] { lock.withLock { resolutionLog } }
    var recoverCount: Int { lock.withLock { recoveries } }
    var abandonCount: Int { lock.withLock { abandons } }

    /// The open choices, as a read returns them. A resolution that settles one removes it, as the database does.
    func setChoices(_ choices: [PendingChoice]) {
        lock.withLock {
            choiceList = choices
            pending = .success(Self.counts(choices))
        }
    }
    func setKeepBothOutcome(_ outcome: KeepBothOutcome) { lock.withLock { keepBothOutcome = outcome } }
    var currentChoices: [PendingChoice] { lock.withLock { choiceList } }
    func setConflictResult(_ result: Result<Bool, any Error>) { lock.withLock { conflictResult = result } }
    func setChangeResult(_ result: Result<RemoteChangeOutcome, any Error>) { lock.withLock { changeResult = result } }
    /// While set, a resolution waits on it before it does anything.
    func holdResolve(_ gate: PlainGate?) { lock.withLock { resolveGate = gate } }
    var resolveHeld: AsyncStream<Void> { resolveHeldStream.stream }
    /// The next recoveries fail with these errors, one each; afterwards they succeed with `scopes`.
    func failRecover(_ errors: [any Error]) { lock.withLock { recoverFailures = errors } }
    func setRecoveredScopes(_ scopes: [SyncScope]) { lock.withLock { recoverScopes = scopes } }
    func setPendingModuleMoves(_ value: Bool) { lock.withLock { moveFlag = value } }
    func failAbandon(with error: (any Error)?) { lock.withLock { abandonFailure = error } }
    func holdRecover(_ gate: PlainGate?) { lock.withLock { recoverGate = gate } }
    var recoverHeld: AsyncStream<Void> { recoverHeldStream.stream }

    static func counts(_ choices: [PendingChoice]) -> PendingChoiceCounts {
        let conflicts = choices.filter { $0.kind == .conflict }.count
        return PendingChoiceCounts(conflicts: conflicts, remoteChanges: choices.count - conflicts, choices: choices)
    }

    /// The links the next runs find on the course pages.
    func setLinks(_ links: [Int64: RemoteCourseLinks]?) { lock.withLock { foundLinks = links } }
    /// The next runs hand their links over once `gate` opens.
    func holdLinks(_ gate: PlainGate?) { lock.withLock { linksGate = gate } }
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

    func synchronize(_ request: SyncRunRequest, links: @escaping LinkSink, progress: @escaping Progress) async throws -> SyncProgress {
        let (script, found) = lock.withLock { () -> (Script, [Int64: RemoteCourseLinks]?) in requestLog.append(request); return (self.script, foundLinks) }
        startedContinuation.yield()
        if let found {
            await lock.withLock({ linksGate })?.wait()
            await links(found)
        }
        return try await script(request, progress)
    }

    /// While set, `pendingChoices` captures the result before waiting to deliver it.
    func holdPendingChoices(_ gate: PlainGate?) { lock.withLock { pendingGate = gate } }
    /// Yields once per `pendingChoices` call that is held.
    var pendingHeld: AsyncStream<Void> { pendingHeldStream.stream }

    func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts {
        let (gate, result) = lock.withLock { (pendingGate, pending) }
        if let gate {
            pendingHeldStream.continuation.yield()
            await gate.wait()
        }
        return try result.get()
    }

    func keepBoth(conflictID: UUID, rootID: UUID, owner: SyncRootOwner, rootPath: String, dryRun: Bool) async throws -> KeepBothResult {
        if let gate = lock.withLock({ resolveGate }) {
            resolveHeldStream.continuation.yield()
            await gate.wait()
        }
        lock.withLock { resolutionLog.append(.keepBoth(conflictID, dryRun: dryRun)) }
        return KeepBothResult(outcome: lock.withLock { keepBothOutcome }, path: "a.pdf")
    }

    func resolveConflict(id: UUID, resolution: ConflictResolution, rootPath: String) async throws -> Bool {
        if let gate = lock.withLock({ resolveGate }) {
            resolveHeldStream.continuation.yield()
            await gate.wait()
        }
        return try lock.withLock {
            resolutionLog.append(.conflict(id, resolution))
            let settled = try conflictResult.get()
            if settled { removeChoice(PendingChoice.conflictID(id)) }
            return settled
        }
    }

    func resolveChange(id: UUID, action: RemoteChangeAction, rootID: UUID, rootPath: String) async throws -> RemoteChangeOutcome {
        if let gate = lock.withLock({ resolveGate }) {
            resolveHeldStream.continuation.yield()
            await gate.wait()
        }
        return try lock.withLock {
            resolutionLog.append(.change(id, action))
            let outcome = try changeResult.get()
            if case .done = outcome { removeChoice(PendingChoice.changeID(id)) }
            if case .gone = outcome { removeChoice(PendingChoice.changeID(id)) }
            return outcome
        }
    }

    /// Under the lock.
    private func removeChoice(_ id: String) {
        choiceList.removeAll { $0.id == id }
        pending = .success(Self.counts(choiceList))
    }

    func recover(rootID: UUID, rootPath: String) async throws -> [SyncScope] {
        if let gate = lock.withLock({ recoverGate }) {
            recoverHeldStream.continuation.yield()
            await gate.wait()
        }
        return try lock.withLock {
            recoveries += 1
            if !recoverFailures.isEmpty { throw recoverFailures.removeFirst() }
            return recoverScopes
        }
    }

    func hasPendingModuleMoves(rootID: UUID) async -> Bool { lock.withLock { moveFlag } }

    func abandonPendingModuleMoves(rootID: UUID, rootPath: String) async throws {
        try lock.withLock {
            abandons += 1
            if let abandonFailure { throw abandonFailure }
            moveFlag = false
        }
    }

    /// While set, `acknowledgeExcludedUpdates` waits on it before it records anything.
    func holdAcknowledge(_ gate: PlainGate?) { lock.withLock { acknowledgeGate = gate } }
    /// Yields once per `acknowledgeExcludedUpdates` call that is held.
    var acknowledgeHeld: AsyncStream<Void> { acknowledgeHeldStream.stream }

    func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws {
        if let gate = lock.withLock({ acknowledgeGate }) {
            acknowledgeHeldStream.continuation.yield()
            await gate.wait()
        }
        try lock.withLock {
            if let acknowledgeFailure { throw acknowledgeFailure }
            acknowledgements.append(updates)
        }
    }
}
