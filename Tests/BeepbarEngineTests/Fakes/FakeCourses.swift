import BeepbarCore
import BeepbarEngine
import Foundation

/// Answers the course calls from a table keyed by token, and holds a token's course fetch until the
/// test releases it. `started` yields the token when its fetch begins, so a test awaits it.
final class FakeCourseAPI: CourseListAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: Result<[RemoteCourseSummary], any Error>] = [:]
    private var users: [String: Int] = [:]
    private var held: Set<String> = []
    private var released: Set<String> = []
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
    private var fetches = 0
    private var validations = 0
    let started: AsyncStream<String>
    private let startedContinuation: AsyncStream<String>.Continuation

    init() { (started, startedContinuation) = AsyncStream.makeStream(of: String.self) }

    var fetchCount: Int { lock.withLock { fetches } }
    var validateCount: Int { lock.withLock { validations } }

    func answer(_ token: String, userID: Int = 1, _ result: Result<[RemoteCourseSummary], any Error>, hold: Bool = false) {
        lock.withLock {
            answers[token] = result
            users[token] = userID
            if hold { held.insert(token) }
        }
    }

    func release(_ token: String) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released.insert(token)
            return waiting.removeValue(forKey: token)
        }
        continuation?.resume()
    }

    func validateToken(_ token: String) async throws -> WeBeepSiteInfo {
        let user = lock.withLock { () -> Int? in validations += 1; return users[token] }
        guard let user else { throw WeBeepAPIError.invalidToken }
        return FakeAccountValidator.info(userID: user)
    }

    func fetchCourses(userID: Int, token: String) async throws -> [RemoteCourseSummary] {
        lock.withLock { fetches += 1 }
        startedContinuation.yield(token)
        if lock.withLock({ held.contains(token) }) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let already = lock.withLock { () -> Bool in
                    if released.contains(token) { return true }
                    waiting[token] = continuation
                    return false
                }
                if already { continuation.resume() }
            }
        }
        guard let result = lock.withLock({ answers[token] }) else { throw WeBeepAPIError.invalidToken }
        return try result.get()
    }
}

/// `.resolve` returns the mapped root, else the picked path itself.
final class FakeRootAccess: RootAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: AccessibleRoot] = [:]
    private var picked: [String] = []
    var pickedPaths: [String] { lock.withLock { picked } }
    func map(_ path: String, to root: AccessibleRoot) { lock.withLock { map[path] = root } }
    func resolve(pickedPath: String) async throws -> AccessibleRoot {
        lock.withLock { picked.append(pickedPath); return map[pickedPath] ?? AccessibleRoot(path: pickedPath) }
    }
}

/// Wraps a `CourseScopeStore`, records the order of its calls, can hold the first `scopes` read or
/// the first `upsertScope` until released, and can fail reads.
final class GatedCourseScopes: CourseScopeStore, @unchecked Sendable {
    struct Injected: Error {}
    private let inner: any CourseScopeStore
    private let lock = NSLock()
    private var holdScopes = false
    private var holdUpserts = 0
    private var failScopes = false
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

    /// "scopes", "upsert:<id>:<enabled>" and "upsert-done:<id>" in call order.
    var log: [String] { lock.withLock { events } }
    func holdScopeReads() { lock.withLock { holdScopes = true } }
    func failScopeReads() { lock.withLock { failScopes = true } }
    /// Holds the next `count` upserts until `releaseUpsert`.
    func holdNextUpserts(_ count: Int) { lock.withLock { holdUpserts = count } }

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

    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID { try await inner.adoptRoot(root) }

    func scopes(rootID: UUID) async throws -> [SyncScope] {
        let (hold, fail) = lock.withLock { () -> (Bool, Bool) in events.append("scopes"); return (holdScopes, failScopes) }
        startedContinuation.yield("scopes")
        if fail { throw Injected() }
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
        try await inner.renameFolder(rootPath: rootPath, rootID: rootID, courseID: courseID, from: from, to: to)
    }

    func hasPendingFolderRename(rootID: UUID) async -> Bool { await inner.hasPendingFolderRename(rootID: rootID) }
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
