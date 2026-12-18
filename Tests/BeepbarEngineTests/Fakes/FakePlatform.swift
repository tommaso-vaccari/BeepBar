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
    private let lock = NSLock()
    private var token: String?

    func load() throws -> String? { lock.withLock { token } }
    func save(_ token: String) throws { lock.withLock { self.token = token } }
    func delete() throws { lock.withLock { token = nil } }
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

    var entries: [(LogLevel, String)] { lock.withLock { items } }
    func log(_ level: LogLevel, _ message: String) { lock.withLock { items.append((level, message)) } }
}

/// One fresh set of fakes per test: no shared state, so tests run in parallel.
struct FakePlatform {
    let clock: FakeClock
    let settings = FakeSettingsStore()
    let credentials = FakeCredentialStore()
    let network = FakeNetworkStatus()
    let notifications = FakeNotificationSink()
    let log = FakeEngineLog()

    init(now: Date = Date(timeIntervalSinceReferenceDate: 0)) { clock = FakeClock(now: now) }

    var platform: EnginePlatform {
        EnginePlatform(
            clock: clock, settings: settings, credentials: credentials, network: network,
            power: FakePowerStatus(), notifications: notifications, log: log)
    }
}
