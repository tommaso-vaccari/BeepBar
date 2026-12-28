import BeepbarCore
import BeepbarEngine
import Foundation

/// Answers the course calls from a table keyed by token, and holds a token's course fetch until the
/// test releases it. `started` yields the token when its fetch begins, so a test awaits it.
final class FakeCourseAPI: CourseListAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: Result<[RemoteCourseSummary], any Error>] = [:]
    private var users: [String: Int] = [:]
    /// A held token's fetch waits on its gate; cancelling the fetch ends it like a cancelled request.
    private var gates: [String: RunGate] = [:]
    private var fetches = 0
    private var fetchedUsers: [String: Int] = [:]
    private var validations = 0
    let images = FakeCourseImages()
    let started: AsyncStream<String>
    private let startedContinuation: AsyncStream<String>.Continuation

    init() { (started, startedContinuation) = AsyncStream.makeStream(of: String.self) }

    var fetchCount: Int { lock.withLock { fetches } }
    var validateCount: Int { lock.withLock { validations } }
    /// The user id each token's course fetch was made with.
    func fetchedUserID(_ token: String) -> Int? { lock.withLock { fetchedUsers[token] } }

    func answer(_ token: String, userID: Int = 1, _ result: Result<[RemoteCourseSummary], any Error>, hold: Bool = false) {
        lock.withLock {
            answers[token] = result
            users[token] = userID
            if hold { gates[token] = RunGate() }
        }
    }

    func release(_ token: String) {
        lock.withLock { gates[token] }?.open()
    }

    /// The gate the fetches started so far wait on; a later `answer(hold: true)` gives the next ones another.
    func gate(_ token: String) -> RunGate? { lock.withLock { gates[token] } }

    func validateToken(_ token: String) async throws -> WeBeepSiteInfo {
        let user = lock.withLock { () -> Int? in validations += 1; return users[token] }
        guard let user else { throw WeBeepAPIError.invalidToken }
        return FakeAccountValidator.info(userID: user)
    }

    func fetchCourses(userID: Int, token: String) async throws -> [RemoteCourseSummary] {
        // As in `GatedCourseScopes.scopes`, the gate is chosen before the fetch is announced.
        let gate = lock.withLock { () -> RunGate? in
            fetches += 1
            fetchedUsers[token] = userID
            return gates[token]
        }
        startedContinuation.yield(token)
        if let gate { try await gate.wait() }
        guard let result = lock.withLock({ answers[token] }) else { throw WeBeepAPIError.invalidToken }
        return try result.get()
    }

    func fetchCourseImage(_ url: URL, token: String) async throws -> Data { try await images.fetch(url, token: token) }
}

/// Answers `fetchCourseImage` by address; an address without an answer fails.
final class FakeCourseImages: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [URL: Data] = [:]
    private var gates: [URL: RunGate] = [:]
    private var requests: [(url: URL, token: String)] = []
    private let started = AsyncStream.makeStream(of: Void.self)

    var asked: [(url: URL, token: String)] { lock.withLock { requests } }
    func answer(_ url: URL, _ data: Data) { lock.withLock { answers[url] = data } }
    /// Its fetch waits for the gate; cancelling it ends it like a cancelled request.
    func hold(_ url: URL) -> RunGate {
        let gate = RunGate()
        lock.withLock { gates[url] = gate }
        return gate
    }
    /// Returns when as many fetches as calls to this have started.
    func nextStart() async {
        var starts = started.stream.makeAsyncIterator()
        _ = await starts.next()
    }

    func fetch(_ url: URL, token: String) async throws -> Data {
        lock.withLock { requests.append((url, token)) }
        started.continuation.yield()
        if let gate = lock.withLock({ gates[url] }) { try await gate.wait() }
        guard let data = lock.withLock({ answers[url] }) else { throw WeBeepAPIError.transport(404) }
        return data
    }
}

/// `.resolve` returns the mapped root, else the picked path itself.
final class FakeRootAccess: RootAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: AccessibleRoot] = [:]
    private var picked: [String] = []
    private var held: Set<String> = []
    private var refused: [String: RootRefusal] = [:]
    private var released: Set<String> = []
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
    /// Holds `resolve` for `path` until `release(path)`.
    func hold(_ path: String) { lock.withLock { _ = held.insert(path) } }
    func release(_ path: String) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released.insert(path)
            return waiting.removeValue(forKey: path)
        }
        continuation?.resume()
    }
    var pickedPaths: [String] { lock.withLock { picked } }
    func map(_ path: String, to root: AccessibleRoot) { lock.withLock { map[path] = root } }
    func refuse(_ path: String, as refusal: RootRefusal) { lock.withLock { refused[path] = refusal } }
    func resolve(pickedPath: String) async throws -> AccessibleRoot {
        lock.withLock { picked.append(pickedPath) }
        if lock.withLock({ held.contains(pickedPath) }) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let already = lock.withLock { () -> Bool in
                    if released.contains(pickedPath) { return true }
                    waiting[pickedPath] = continuation
                    return false
                }
                if already { continuation.resume() }
            }
        }
        if let refusal = lock.withLock({ refused[pickedPath] }) { throw refusal }
        return lock.withLock { map[pickedPath] ?? AccessibleRoot(path: pickedPath) }
    }
}

/// Wraps a `CourseScopeStore`, records the order of its calls, can hold the first `scopes` read or
/// the first `upsertScope` until released, and can fail reads.
final class GatedCourseScopes: CourseScopeStore, @unchecked Sendable {
    struct Injected: Error {}
    private let inner: any CourseScopeStore
    private let lock = NSLock()
    private var holdScopes = false
    private var recoveryGate: PlainGate?
    private var recoveryFails = false
    private var recoveryUnresolved = false
    private var ownerGate: PlainGate?
    private var nextScopesGate: PlainGate?
    private var adopted: (@Sendable () async -> Void)?
    private var holdUpserts = 0
    private var renameGate: PlainGate?
    private var disableGate: PlainGate?
    private var failingDisable = false
    private var failScopes: (any Error)?
    private var failOwnership = false
    private var ownerWrite: (@Sendable () async -> Void)?
    private var events: [String] = []
    private var scopesWaiter: CheckedContinuation<Void, Never>?
    private var upsertWaiters: [CheckedContinuation<Void, Never>] = []
    private var scopesReleased = false
    private var upsertReleases = 0
    let started: AsyncStream<String>
    private let startedContinuation: AsyncStream<String>.Continuation

    init(_ inner: any CourseScopeStore) {
        self.inner = inner
        (started, startedContinuation) = AsyncStream.makeStream(of: String.self)
    }

    func canonicalRoot(for root: AccessibleRoot) async throws -> AccessibleRoot { try await inner.canonicalRoot(for: root) }
    func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess {
        if lock.withLock({ failOwnership }) { throw Injected() }
        return try await inner.classifyRoot(root, owner: owner)
    }
    /// The database cannot answer who a folder belongs to, for as long as `failing`.
    func failOwnershipReads(_ failing: Bool) { lock.withLock { failOwnership = failing } }
    func rootID(rootPath: String) async throws -> UUID? { try await inner.rootID(rootPath: rootPath) }
    func rootOwner(rootID: UUID) async throws -> SyncRootOwner? {
        if lock.withLock({ failOwnership }) { throw Injected() }
        if let gate = lock.withLock({ ownerGate }) {
            startedContinuation.yield("owner")
            await gate.wait()
        }
        return try await inner.rootOwner(rootID: rootID)
    }
    func createOwnedRoot(
        _ root: AccessibleRoot, owner: SyncRootOwner, requireEmpty: Bool, stillValid: @Sendable () async -> Bool
    ) async throws -> UUID? {
        await takeOwnerWriteHook()?()
        return try await inner.createOwnedRoot(root, owner: owner, requireEmpty: requireEmpty, stillValid: stillValid)
    }
    func bindRoot(id: UUID, owner: SyncRootOwner, stillValid: @Sendable () async -> Bool) async throws -> SyncRootAccess? {
        await takeOwnerWriteHook()?()
        return try await inner.bindRoot(id: id, owner: owner, stillValid: stillValid)
    }

    /// "scopes", "upsert:<id>:<enabled>" and "upsert-done:<id>" in call order.
    var log: [String] { lock.withLock { events } }
    func holdScopeReads() { lock.withLock { holdScopes = true } }
    /// Holds every owner read until the gate opens.
    func holdOwnerReads(_ gate: PlainGate) { lock.withLock { ownerGate = gate } }
    /// Holds only the next read until the gate opens.
    func holdNextScopeRead(_ gate: PlainGate) { lock.withLock { nextScopesGate = gate } }
    func failScopeReads(with error: (any Error)? = Injected()) { lock.withLock { failScopes = error } }
    /// Holds the next `count` upserts until `releaseUpsert`.
    func holdNextUpserts(_ count: Int) { lock.withLock { holdUpserts = count } }

    /// Holds the next rename, before the store does it, until `gate` opens.
    func holdNextRename(_ gate: PlainGate) { lock.withLock { renameGate = gate } }

    func releaseScopeReads() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            scopesReleased = true
            defer { scopesWaiter = nil }
            return scopesWaiter
        }
        waiter?.resume()
    }

    func releaseUpsert() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if upsertWaiters.isEmpty { upsertReleases += 1; return nil }
            return upsertWaiters.removeFirst()
        }
        waiter?.resume()
    }

    /// Runs once, after the engine decided to record an owner and before the store does.
    func beforeOwnerWrite(_ hook: @escaping @Sendable () async -> Void) { lock.withLock { ownerWrite = hook } }
    private func takeOwnerWriteHook() -> (@Sendable () async -> Void)? {
        lock.withLock {
            defer { ownerWrite = nil }
            return ownerWrite
        }
    }

    /// Runs once the folder is registered, before the engine hears of it.
    func afterAdopting(_ hook: @escaping @Sendable () async -> Void) { lock.withLock { adopted = hook } }
    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID {
        let id = try await inner.adoptRoot(root)
        await lock.withLock { adopted }?()
        return id
    }

    func recoverRoot(rootID: UUID, rootPath: String) async throws -> Bool {
        lock.withLock { events.append("recover") }
        startedContinuation.yield("recover")
        await lock.withLock { recoveryGate }?.wait()
        if lock.withLock({ recoveryFails }) { throw Injected() }
        if lock.withLock({ recoveryUnresolved }) { return false }
        return try await inner.recoverRoot(rootID: rootID, rootPath: rootPath)
    }
    /// Holds every recovery until the gate opens.
    func holdRecovery(_ gate: PlainGate) { lock.withLock { recoveryGate = gate } }
    func failRecovery(_ failing: Bool) { lock.withLock { recoveryFails = failing } }
    /// Recovery runs and leaves work it cannot finish: the folder opens blocked.
    func leaveRecoveryUnresolved() { lock.withLock { recoveryUnresolved = true } }

    func scopes(rootID: UUID) async throws -> [SyncScope] {
        // The read takes its gate before it is announced: a test that hears of it may hold the next one
        // at once, and would otherwise replace the gate of this one.
        let (hold, fail, gate) = lock.withLock { () -> (Bool, (any Error)?, PlainGate?) in
            events.append("scopes")
            guard failScopes == nil else { return (holdScopes, failScopes, nil) }
            defer { nextScopesGate = nil }
            return (holdScopes, nil, nextScopesGate)
        }
        startedContinuation.yield("scopes")
        if let fail { throw fail }
        await gate?.wait()
        if hold {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let already = lock.withLock { () -> Bool in
                    if scopesReleased { return true }
                    scopesWaiter = continuation
                    return false
                }
                if already { continuation.resume() }
            }
        }
        return try await inner.scopes(rootID: rootID)
    }

    /// Holds `disableScopes` until the gate opens; `failingDisable` makes it throw.
    func holdNextDisable(_ gate: PlainGate) { lock.withLock { disableGate = gate } }
    func failNextDisable() { lock.withLock { failingDisable = true } }
    func disableScopes(rootID: UUID) async throws {
        let (gate, fail) = lock.withLock { () -> (PlainGate?, Bool) in
            events.append("disable")
            defer { disableGate = nil; failingDisable = false }
            return (disableGate, failingDisable)
        }
        startedContinuation.yield("disable")
        await gate?.wait()
        if fail { throw Injected() }
        try await inner.disableScopes(rootID: rootID)
    }

    func upsertScope(_ scope: SyncScope) async throws {
        let hold = lock.withLock { () -> Bool in
            events.append("upsert:\(scope.courseID):\(scope.enabled)")
            if holdUpserts > 0 { holdUpserts -= 1; return true }
            return false
        }
        startedContinuation.yield("upsert:\(scope.courseID)")
        if hold {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let already = lock.withLock { () -> Bool in
                    if upsertReleases > 0 { upsertReleases -= 1; return true }
                    upsertWaiters.append(continuation)
                    return false
                }
                if already { continuation.resume() }
            }
        }
        try await inner.upsertScope(scope)
        lock.withLock { events.append("upsert-done:\(scope.courseID)") }
    }

    func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws {
        let gate = lock.withLock { () -> PlainGate? in
            events.append("rename")
            defer { renameGate = nil }
            return renameGate
        }
        startedContinuation.yield("rename")
        await gate?.wait()
        try await inner.renameFolder(rootPath: rootPath, rootID: rootID, courseID: courseID, from: from, to: to)
    }

    func hasPendingFolderRename(rootID: UUID) async -> Bool { await inner.hasPendingFolderRename(rootID: rootID) }
    func hasPendingRecovery(rootID: UUID) async throws -> Bool { try await inner.hasPendingRecovery(rootID: rootID) }
}

extension FakePlatform {
    /// The fakes plus the course seams.
    func coursePlatform(
        api: FakeCourseAPI, cache: CourseListSnapshotStore?, scopes: (any CourseScopeStore)?, rootAccess: (any RootAccess)? = nil
    ) -> EnginePlatform {
        var platform = platform
        platform.courseAPI = { _ in api }
        platform.courseListCache = cache
        platform.courseScopes = scopes
        platform.rootAccess = rootAccess
        return platform
    }
}

func remoteCourse(_ id: Int64, _ name: String) -> RemoteCourseSummary {
    RemoteCourseSummary(id: id, shortName: String(id), displayName: name, isVisible: true, startDate: nil, endDate: nil)
}

/// Every course list a publish carried, in order (collected from the engine's event tap).
final class PublishedCourses: @unchecked Sendable {
    private let lock = NSLock()
    private var lists: [[Int64]] = []
    func add(_ ids: [Int64]) { lock.withLock { lists.append(ids) } }
    var all: [[Int64]] { lock.withLock { lists } }
}
