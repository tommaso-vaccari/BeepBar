import BeepbarEngine
import Foundation

final class FakeSettingsStore: SettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: SettingValue] = [:]
    private var log: [String] = []
    private var listing = true
    private var successfulErasureWritesLeft: Int?
    private var saved: [String: SettingValue] = [:]

    func restoreLastErasureWrite() { lock.withLock { values = saved } }

    func blockErasureWrites(_ blocked: Bool, after successes: Int = 0) {
        lock.withLock { successfulErasureWritesLeft = blocked ? successes : nil }
    }

    /// What a process that dies now would find at the next launch: only what was confirmed.
    func committed(_ key: String) -> SettingValue? { lock.withLock { saved[key] } }

    private var copiesStuck = false
    private var copies = true
    /// A damaged copy of the settings is beside the file.
    var hasSetAside: Bool { lock.withLock { copies } }
    /// Another program holds the copy open.
    var setAsideIsStuck: Bool { get { lock.withLock { copiesStuck } } set { lock.withLock { copiesStuck = newValue } } }
    func eraseSetAside() -> Bool {
        lock.withLock {
            if !copiesStuck { copies = false }
            return !copiesStuck
        }
    }

    private var asked = 0
    /// How many times a write was asked to be confirmed.
    var commits: Int { lock.withLock { asked } }

    func commit() -> Bool {
        lock.withLock {
            asked += 1
            guard let left = successfulErasureWritesLeft else { saved = values; return true }
            guard left > 0 else { return false }
            saved = values
            successfulErasureWritesLeft = left - 1
            return true
        }
    }

    /// `false`: the store cannot list its keys.
    var listsKeys: Bool {
        get { lock.withLock { listing } }
        set { lock.withLock { listing = newValue } }
    }

    func keys(withPrefix prefix: String) -> [String]? {
        lock.withLock { listing ? values.keys.filter { $0.hasPrefix(prefix) } : nil }
    }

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
    /// What a `changes()` stream's consumer reads from: counts each request for the next value, and tells
    /// the fake when the stream is gone (consumer cancelled, finished or released).
    private final class Source: @unchecked Sendable {
        var iterator: AsyncStream<NetworkSnapshot>.Iterator
        let onPull: @Sendable () -> Void
        let onRelease: @Sendable () -> Void
        init(_ iterator: AsyncStream<NetworkSnapshot>.Iterator, onPull: @escaping @Sendable () -> Void, onRelease: @escaping @Sendable () -> Void) {
            self.iterator = iterator
            self.onPull = onPull
            self.onRelease = onRelease
        }
        deinit { onRelease() }
    }

    private struct Waiter {
        var condition: () -> Bool
        var continuation: CheckedContinuation<Void, Never>
    }

    private let lock = NSLock()
    private var reachable = true
    private var metered = false
    private var constraintOverride: NetworkConstraint?
    private var continuations: [Int: AsyncStream<NetworkSnapshot>.Continuation] = [:]
    private var nextID = 0
    private var subscriptions = 0
    private var pulls = 0
    private var waiters: [Int: Waiter] = [:]
    private var cancelledEarly: Set<Int> = []
    private var initialYields = 0
    private var endsAfterInitial = false
    private var pendingChange: (reachable: Bool, constraint: NetworkConstraint)?
    private var reads = 0
    private var heldRead: (gate: RunGate, ignoresCancellation: Bool)?

    /// Streams handed out by `changes()` that nobody has stopped listening to: an engine at rest holds none (B2).
    var watcherCount: Int { lock.withLock { continuations.count } }
    /// How many times `changes()` was called, however it ended.
    var subscriptionCount: Int { lock.withLock { subscriptions } }
    /// How many times a consumer asked a stream for its next value: it is one more than the number of
    /// values consumed so far, per stream, so a test can tell that a change was read.
    var pullCount: Int { lock.withLock { pulls } }

    /// Returns once exactly `count` streams are live, or the task is cancelled (the suite's time limit),
    /// so a regression fails instead of hanging.
    func waitForWatchers(_ count: Int) async { await wait { [unowned self] in continuations.count == count } }

    /// Returns once the consumers asked for the next value `count` times in all.
    func waitForPulls(_ count: Int) async { await wait { [unowned self] in pulls >= count } }

    private func wait(_ condition: @escaping () -> Bool) async {
        let id = lock.withLock { () -> Int in nextID += 1; return nextID }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let done = lock.withLock { () -> Bool in
                    if condition() { return true }
                    if cancelledEarly.remove(id) != nil { return true }
                    waiters[id] = Waiter(condition: condition, continuation: continuation)
                    return false
                }
                if done { continuation.resume() }
            }
        } onCancel: {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                if let waiter = waiters.removeValue(forKey: id) { return waiter.continuation }
                cancelledEarly.insert(id)  // cancelled before the wait registered
                return nil
            }
            waiting?.resume()
        }
    }

    // Caller holds the lock.
    private func takeSatisfied() -> [CheckedContinuation<Void, Never>] {
        let ids = waiters.filter { $0.value.condition() }.map(\.key)
        return ids.compactMap { waiters.removeValue(forKey: $0)?.continuation }
    }

    private func pulled() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            pulls += 1
            return takeSatisfied()
        }
        ready.forEach { $0.resume() }
    }

    private func released(_ id: Int) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            continuations[id] = nil
            return takeSatisfied()
        }
        ready.forEach { $0.resume() }
    }

    // Caller holds the lock.
    private var snapshot: NetworkSnapshot {
        NetworkSnapshot(isReachable: reachable, constraint: constraintOverride ?? (metered ? .metered : .none))
    }

    /// How many times `current()` was called.
    var currentCount: Int { lock.withLock { reads } }

    /// Returns once `current()` was called `count` times in all.
    func waitForReads(_ count: Int) async { await wait { [unowned self] in reads >= count } }

    /// The next `current()` waits for the returned gate. It answers when cancelled, unless
    /// `ignoringCancellation`: an adapter that only answers within its bound.
    func holdNextRead(ignoringCancellation: Bool = false) -> RunGate {
        let gate = RunGate()
        lock.withLock { heldRead = (gate, ignoringCancellation) }
        return gate
    }

    func current() async -> NetworkSnapshot {
        let (held, ready) = lock.withLock { () -> ((gate: RunGate, ignoresCancellation: Bool)?, [CheckedContinuation<Void, Never>]) in
            reads += 1
            let held = heldRead
            heldRead = nil
            return (held, takeSatisfied())
        }
        ready.forEach { $0.resume() }
        if let held {
            if held.ignoresCancellation {
                await Task { try? await held.gate.wait() }.value
            } else {
                try? await held.gate.wait()
            }
        }
        return lock.withLock { snapshot }
    }

    /// Makes the next `count` streams start with the current path, as `NWPathMonitor` does on every
    /// subscription. Bounded, so an engine that re-subscribes forever still lets the test end.
    func yieldCurrentPathOnSubscribe(times count: Int) { lock.withLock { initialYields = count } }

    /// A stream that reports the current path and then ends by itself, as a monitor that stopped.
    func endStreamsAfterInitialYield(_ ends: Bool) { lock.withLock { endsAfterInitial = ends } }

    /// Changes the path just as the next stream is subscribed: after the reader's last read, before it listens.
    func changeBeforeNextSubscribe(reachable: Bool, constraint: NetworkConstraint) {
        lock.withLock { pendingChange = (reachable, constraint) }
    }

    func changes() -> AsyncStream<NetworkSnapshot> {
        let (inner, continuation) = AsyncStream.makeStream(of: NetworkSnapshot.self)
        let (id, ready) = lock.withLock { () -> (Int, [CheckedContinuation<Void, Never>]) in
            nextID += 1
            subscriptions += 1
            continuations[nextID] = continuation
            if let change = pendingChange {
                pendingChange = nil
                reachable = change.reachable
                metered = change.constraint == .metered
                constraintOverride = change.constraint
            }
            if initialYields > 0 {
                initialYields -= 1
                continuation.yield(snapshot)
                if endsAfterInitial { continuation.finish() }
            }
            return (nextID, takeSatisfied())
        }
        ready.forEach { $0.resume() }
        let source = Source(inner.makeAsyncIterator(), onPull: { [weak self] in self?.pulled() }, onRelease: { [weak self] in self?.released(id) })
        return AsyncStream(unfolding: {
            source.onPull()
            return await source.iterator.next()
        }, onCancel: { [weak self] in
            continuation.finish()
            self?.released(id)
        })
    }

    /// The path changes and no stream hears of it yet: only `current()` shows it.
    func changeSilently(reachable: Bool, constraint: NetworkConstraint) {
        lock.withLock {
            self.reachable = reachable
            metered = constraint == .metered
            constraintOverride = constraint
        }
    }

    func update(reachable: Bool, constraint: NetworkConstraint) { update(reachable: reachable, metered: constraint == .metered, constraint: constraint) }

    func update(reachable: Bool, metered: Bool, constraint: NetworkConstraint? = nil) {
        let (targets, snapshot) = lock.withLock { () -> ([AsyncStream<NetworkSnapshot>.Continuation], NetworkSnapshot) in
            self.reachable = reachable
            self.metered = metered
            constraintOverride = constraint
            return (Array(continuations.values), self.snapshot)
        }
        targets.forEach { $0.yield(snapshot) }
    }
}

final class FakePowerStatus: PowerStatus, @unchecked Sendable {
    private let lock = NSLock()
    private var lowPower = false
    var isLowPower: Bool { lock.withLock { lowPower } }
    func set(lowPower: Bool) { lock.withLock { self.lowPower = lowPower } }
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
    let power = FakePowerStatus()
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
            power: power, log: log, accountValidator: { [validator] site in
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
    private var removals = 0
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
    var removeSetAsideCount: Int { lock.withLock { removals } }
    func removeSetAside() throws { lock.withLock { removals += 1 } }
}

/// Fails the first `failures` calls to `replace` without touching the wrapped file, as a disk that
/// refuses the write would; later calls go through.
final class FailingSettingsFile: SettingsFile, @unchecked Sendable {
    struct Injected: Error {}
    private let inner: any SettingsFile
    private let lock = NSLock()
    private var remaining: Int
    private var attempts = 0

    private var removalsToFail: Int
    private let failReads: Bool
    private let failMoveAside: Bool

    init(wrapping inner: any SettingsFile, failures: Int, failReads: Bool = false, failMoveAside: Bool = false, removalFailures: Int = 0) {
        removalsToFail = removalFailures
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

    func removeSetAside() throws {
        let fail = lock.withLock { () -> Bool in
            guard removalsToFail > 0 else { return false }
            removalsToFail -= 1
            return true
        }
        if fail { throw Injected() }
        try inner.removeSetAside()
    }
}
