import BeepbarEngine
import Foundation

final class FakeSettingsStore: SettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: SettingValue] = [:]
    private var log: [String] = []

    /// Keys written, in order.
    var writes: [String] { lock.withLock { log } }

    func value(_ key: String) -> SettingValue? { lock.withLock { values[key] } }

    func set(_ value: SettingValue?, for key: String) {
        lock.withLock {
            values[key] = value
            log.append(key)
        }
    }
}

final class FakeCredentialStore: CredentialStore, @unchecked Sendable {
    struct Injected: Error {}
    private let lock = NSLock()
    private var token: String?
    private var loadCount = 0
    private var saveCount = 0
    private var deleteCount = 0
    private var failSave = false
    private var failDelete = false
    private var loadFailure: CredentialStoreError?

    init(token: String? = nil) { self.token = token }

    var stored: String? { lock.withLock { token } }
    var loads: Int { lock.withLock { loadCount } }
    var saves: Int { lock.withLock { saveCount } }
    var deletes: Int { lock.withLock { deleteCount } }
    func failNextSaves(_ fail: Bool) { lock.withLock { failSave = fail } }
    func failDeletes(_ fail: Bool) { lock.withLock { failDelete = fail } }
    /// Makes `load` throw `failure` (nil: works again).
    func failLoads(with failure: CredentialStoreError?) { lock.withLock { loadFailure = failure } }

    func load() throws -> String? {
        try lock.withLock {
            loadCount += 1
            if let loadFailure { throw loadFailure }
            return token
        }
    }
    func save(_ token: String) throws {
        try lock.withLock {
            saveCount += 1
            if failSave { throw Injected() }
            self.token = token
        }
    }
    func delete() throws {
        try lock.withLock {
            deleteCount += 1
            if failDelete { throw Injected() }
            token = nil
        }
    }
}

final class FakeNetworkStatus: NetworkStatus, @unchecked Sendable {
    private let lock = NSLock()
    private var reachable = true
    private var metered = false
    private var continuations: [AsyncStream<Void>.Continuation] = []

    var isReachable: Bool { lock.withLock { reachable } }
    var isMetered: Bool { lock.withLock { metered } }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        lock.withLock { continuations.append(continuation) }
        return stream
    }

    func update(reachable: Bool, metered: Bool) {
        let targets = lock.withLock { () -> [AsyncStream<Void>.Continuation] in
            self.reachable = reachable
            self.metered = metered
            return continuations
        }
        targets.forEach { $0.yield() }
    }
}

struct FakePowerStatus: PowerStatus {
    var isLowPower = false
}

final class FakeNotificationSink: NotificationSink, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [EngineNotification] = []

    var delivered: [EngineNotification] { lock.withLock { items } }
    func deliver(_ n: EngineNotification) { lock.withLock { items.append(n) } }
}

final class FakeEngineLog: EngineLog, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(LogLevel, String)] = []
    /// Yields every message as it is logged, so a test can await one instead of sleeping.
    let messages: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation

    init() { (messages, continuation) = AsyncStream.makeStream(of: String.self) }

    var entries: [(LogLevel, String)] { lock.withLock { items } }
    func log(_ level: LogLevel, _ message: String) {
        lock.withLock { items.append((level, message)) }
        continuation.yield(message)
    }
}

/// One fresh set of fakes per test: no shared state, so tests run in parallel.
struct FakePlatform {
    let clock: FakeClock
    let settings = FakeSettingsStore()
    let credentials: FakeCredentialStore
    let validator = FakeAccountValidator()
    let network = FakeNetworkStatus()
    let notifications = FakeNotificationSink()
    let log = FakeEngineLog()

    init(now: Date = Date(timeIntervalSinceReferenceDate: 0), token: String? = nil) {
        clock = FakeClock(now: now)
        credentials = FakeCredentialStore(token: token)
    }

    var platform: EnginePlatform { platform(settings: settings) }

    /// The same fakes with another settings store (e.g. a `JSONSettingsStore` over a fake file).
    func platform(settings: any SettingsStore) -> EnginePlatform {
        EnginePlatform(
            clock: clock, settings: settings, credentials: credentials, network: network,
            power: FakePowerStatus(), notifications: notifications, log: log, accountValidator: { [validator] site in
                validator.record(site)
                return validator
            })
    }
}

/// A `SettingsFile` in memory that counts what the store does to it. `written` yields once per
/// successful `replace`, so a test awaits a coalesced write instead of sleeping.
final class CountingSettingsFile: SettingsFile, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var reads = 0
    private var replaces = 0
    private var asides = 0
    let written: AsyncStream<Void>
    private let writtenContinuation: AsyncStream<Void>.Continuation

    init(_ data: Data? = nil) {
        self.data = data
        (written, writtenContinuation) = AsyncStream.makeStream(of: Void.self)
    }

    var contents: Data? { lock.withLock { data } }
    var readCount: Int { lock.withLock { reads } }
    var replaceCount: Int { lock.withLock { replaces } }
    var moveAsideCount: Int { lock.withLock { asides } }

    func read() throws -> Data? { lock.withLock { reads += 1; return data } }

    func replace(with data: Data) throws {
        lock.withLock { self.data = data; replaces += 1 }
        writtenContinuation.yield()
    }

    func moveAsideCorrupt() throws { lock.withLock { asides += 1; data = nil } }
}

/// Fails the first `failures` calls to `replace` without touching the wrapped file, as a disk that
/// refuses the write would; later calls go through.
final class FailingSettingsFile: SettingsFile, @unchecked Sendable {
    struct Injected: Error {}
    private let inner: any SettingsFile
    private let lock = NSLock()
    private var remaining: Int
    private var attempts = 0

    private let failReads: Bool
    private let failMoveAside: Bool

    init(wrapping inner: any SettingsFile, failures: Int, failReads: Bool = false, failMoveAside: Bool = false) {
        self.failMoveAside = failMoveAside
        self.failReads = failReads
        self.inner = inner
        remaining = failures
    }

    var attemptCount: Int { lock.withLock { attempts } }

    func read() throws -> Data? {
        if failReads { throw Injected() }
        return try inner.read()
    }

    func replace(with data: Data) throws {
        let fail = lock.withLock { () -> Bool in
            attempts += 1
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
        if fail { throw Injected() }
        try inner.replace(with: data)
    }

    func moveAsideCorrupt() throws {
        if failMoveAside { throw Injected() }
        try inner.moveAsideCorrupt()
    }
}
