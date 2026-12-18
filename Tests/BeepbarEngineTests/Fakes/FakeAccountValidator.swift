import BeepbarCore
import BeepbarEngine
import Foundation

/// Answers `validateToken` from a table, and holds the tokens in `hold` until the test releases
/// them. `started` yields a token when its validation begins, so a test awaits it instead of sleeping.
final class FakeAccountValidator: AccountValidator, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: Result<WeBeepSiteInfo, any Error>] = [:]
    private var held: Set<String> = []
    private var released: Set<String> = []
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
    let started: AsyncStream<String>
    var calls: Int { lock.withLock { count } }
    private var count = 0
    private var usedSites: [String] = []
    /// The ids of the sites the engine asked a validator for, in order.
    var sites: [String] { lock.withLock { usedSites } }
    func record(_ site: MoodleSite) { lock.withLock { usedSites.append(site.id) } }
    private let startedContinuation: AsyncStream<String>.Continuation

    init() { (started, startedContinuation) = AsyncStream.makeStream(of: String.self) }

    static func info(userID: Int) -> WeBeepSiteInfo {
        WeBeepSiteInfo(userID: userID, siteURL: URL(string: "https://example.invalid")!, availableFunctions: [])
    }

    func answer(_ token: String, _ result: Result<WeBeepSiteInfo, any Error>, hold: Bool = false) {
        lock.withLock {
            answers[token] = result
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
        lock.withLock { count += 1 }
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
        let result = lock.withLock { answers[token] }
        return try (result ?? .failure(WeBeepAPIError.invalidToken)).get()
    }
}
