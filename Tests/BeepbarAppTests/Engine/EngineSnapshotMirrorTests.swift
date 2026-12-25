import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp

private func snapshot(_ generation: UInt64) -> EngineSnapshot {
    EngineSnapshot(
        generation: generation, language: .italian, settings: EngineSettings(),
        account: AccountSnapshot(state: .notConnected, feedback: nil, isAuthenticating: false, userID: nil, accountEpoch: 0),
        courses: CoursesSnapshot(), sync: SyncStatusSnapshot(), notifications: NotificationsSnapshot(),
        waitsCompleted: 0, lastRejection: nil, isShutDown: false
    )
}

private final class FakeSnapshotSource: EngineSnapshotSource, @unchecked Sendable {
    private let lock = NSLock()
    private var current: EngineSnapshot
    private var observer: (@Sendable (EngineEvent, UInt64) -> Void)?
    private var duringSubscription: EngineSnapshot?

    init(_ initial: EngineSnapshot, duringSubscription: EngineSnapshot? = nil) {
        current = initial
        self.duringSubscription = duringSubscription
    }

    var isObserved: Bool { lock.withLock { observer != nil } }

    func snapshot() -> EngineSnapshot { lock.withLock { current } }

    func setObserver(_ observer: (@Sendable (EngineEvent, UInt64) -> Void)?) {
        lock.withLock {
            self.observer = observer
            if observer != nil, let next = duringSubscription {
                current = next
                duringSubscription = nil
            }
        }
    }

    func publish(_ snapshot: EngineSnapshot, event: EngineEvent = .settings, eventGeneration: UInt64? = nil) {
        let callback = lock.withLock {
            current = snapshot
            return observer
        }
        callback?(event, eventGeneration ?? snapshot.generation)
    }
}

private final class ControlledMainQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [@MainActor @Sendable () -> Void] = []

    func enqueue(_ action: @escaping @MainActor @Sendable () -> Void) {
        lock.withLock { pending.append(action) }
    }

    var count: Int { lock.withLock { pending.count } }

    @MainActor func runFirst() {
        let action = lock.withLock { pending.removeFirst() }
        action()
    }

}

private final class EventProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(EngineEvent, UInt64, UInt64)] = []

    func record(_ event: EngineEvent, generation: UInt64, snapshot: EngineSnapshot) {
        lock.withLock { values.append((event, generation, snapshot.generation)) }
    }

    func events() -> [EngineEvent] { lock.withLock { values.map(\.0) } }
    func eventGenerations() -> [UInt64] { lock.withLock { values.map(\.1) } }
    func snapshotGenerations() -> [UInt64] { lock.withLock { values.map(\.2) } }
}

private struct EmptyCredentials: CredentialStore {
    func load() throws -> String? { nil }
    func save(_ token: String) throws {}
    func delete() throws {}
}

private struct OfflineNetwork: NetworkStatus {
    func current() async -> NetworkSnapshot { NetworkSnapshot(isReachable: false) }
    func changes() -> AsyncStream<NetworkSnapshot> { AsyncStream { $0.finish() } }
}

private struct NormalPower: PowerStatus { var isLowPower: Bool { false } }
private struct DiscardLog: EngineLog { func log(_ level: LogLevel, _ message: String) {} }

/// A lost refresh or event leaves a test waiting on a stream: the limit turns that hang into a failure.
@Suite(.timeLimit(.minutes(1)))
struct EngineSnapshotMirrorTests {
    @Test @MainActor func mirrorsARealEnginePublication() async {
        let platform = EnginePlatform(
            clock: SystemEngineClock(), settings: InMemorySettingsStore(), credentials: EmptyCredentials(),
            network: OfflineNetwork(), power: NormalPower(), log: DiscardLog()
        )
        let engine = BeepbarEngine(config: EngineConfig(language: .italian), platform: platform)
        let (snapshots, continuation) = AsyncStream<EngineSnapshot>.makeStream()
        let mirror = EngineSnapshotMirror(source: engine) { continuation.yield($0) }
        mirror.start()
        var iterator = snapshots.makeAsyncIterator()
        let initial = await iterator.next()
        #expect(initial?.language == .italian)
        #expect(engine.submit(.setLanguage("en")) == .ok)
        let changed = await iterator.next()
        #expect(changed?.language == .english)
        #expect((changed?.generation ?? 0) > (initial?.generation ?? 0))
        mirror.stop()
        engine.requestShutdown()
        continuation.finish()
    }

    @Test @MainActor func startsFromStatePublishedDuringSubscription() {
        let source = FakeSnapshotSource(snapshot(0), duringSubscription: snapshot(1))
        let queue = ControlledMainQueue()
        var delivered: [UInt64] = []
        let mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue) { delivered.append($0.generation) }

        mirror.start()
        #expect(delivered == [1])
        mirror.stop()
    }

    @Test @MainActor func keepsEventOrderWhileCoalescingSnapshots() {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        var delivered: [UInt64] = []
        let events = EventProbe()
        let mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue, onEvent: { _, event, generation, state in
            events.record(event, generation: generation, snapshot: state)
        }) {
            delivered.append($0.generation)
        }
        mirror.start()

        source.publish(snapshot(1), event: .runEnded)
        source.publish(snapshot(2), event: .shutdownReady, eventGeneration: 1)
        #expect(queue.count == 1)
        #expect(events.events() == [.runEnded, .shutdownReady])
        #expect(events.eventGenerations() == [1, 1])
        #expect(events.snapshotGenerations() == [1, 2])
        queue.runFirst()
        #expect(delivered == [0, 2])
        mirror.stop()
    }

    @Test @MainActor func ignoresQueuedCallbacksAfterStopAndRestart() {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        var delivered: [UInt64] = []
        let mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue) { delivered.append($0.generation) }
        mirror.start()
        source.publish(snapshot(1))
        mirror.stop()
        mirror.start()

        queue.runFirst()
        #expect(delivered == [0, 1])
        mirror.stop()
    }

    @Test @MainActor func schedulesAnotherRefreshWhenStateChangesDuringDelivery() {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        var delivered: [UInt64] = []
        let mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue) { state in
            delivered.append(state.generation)
            if state.generation == 1 { source.publish(snapshot(2)) }
        }
        mirror.start()
        source.publish(snapshot(1))

        queue.runFirst()
        #expect(queue.count == 1)
        queue.runFirst()
        #expect(delivered == [0, 1, 2])
        mirror.stop()
    }

    @Test @MainActor func aRefreshThatIsNotNewerIsNotApplied() {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        var delivered: [UInt64] = []
        let mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue) { delivered.append($0.generation) }
        mirror.start()
        source.publish(snapshot(2))
        queue.runFirst()

        source.publish(snapshot(2))
        queue.runFirst()
        #expect(delivered == [0, 2])
        source.publish(snapshot(1))
        queue.runFirst()
        #expect(delivered == [0, 2])
        source.publish(snapshot(3))
        queue.runFirst()
        #expect(delivered == [0, 2, 3])
        mirror.stop()
    }

    @Test @MainActor func boundsPendingUIWorkDuringAnEventBurst() {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        var delivered: [UInt64] = []
        let mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue) { delivered.append($0.generation) }
        mirror.start()
        for generation in 1...1_000 { source.publish(snapshot(UInt64(generation))) }

        #expect(queue.count == 1)
        queue.runFirst()
        #expect(delivered == [0, 1_000])
        mirror.stop()
    }

    @Test @MainActor func identifiesAnEventStillInFlightAfterRestart() async {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        let gate = DispatchSemaphore(value: 0)
        let (entered, enteredContinuation) = AsyncStream<UUID>.makeStream()
        let (finished, finishedContinuation) = AsyncStream<Void>.makeStream()
        let mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue, onEvent: { id, _, _, _ in
            enteredContinuation.yield(id)
            gate.wait()
            finishedContinuation.yield()
        }) { _ in }
        mirror.start()
        DispatchQueue.global().async { source.publish(snapshot(1), event: .shutdownReady) }
        var entries = entered.makeAsyncIterator()
        let oldID = await entries.next()
        mirror.stop()
        mirror.start()
        gate.signal()
        var completions = finished.makeAsyncIterator()
        _ = await completions.next()

        #expect(oldID != nil)
        if let oldID { #expect(!mirror.isCurrentObservation(oldID)) }
        gate.signal()
        source.publish(snapshot(2), event: .shutdownReady)
        let newID = await entries.next()
        #expect(newID != nil && newID != oldID)
        if let newID { #expect(mirror.isCurrentObservation(newID)) }
        mirror.stop()
    }

    @Test @MainActor func stopRemovesTheObserver() {
        let source = FakeSnapshotSource(snapshot(0))
        let mirror = EngineSnapshotMirror(source: source, enqueue: ControlledMainQueue().enqueue) { _ in }
        mirror.start()
        #expect(source.isObserved)

        mirror.stop()

        #expect(!source.isObserved)
    }

    @Test @MainActor func anEventInFlightAcrossStopSchedulesNoRefresh() {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        nonisolated(unsafe) var mirror: EngineSnapshotMirror?
        // Published from the main thread, so the event sink runs there, in the middle of the delivery.
        mirror = EngineSnapshotMirror(source: source, enqueue: queue.enqueue, onEvent: { _, _, _, _ in
            MainActor.assumeIsolated { mirror?.stop() }
        }) { _ in }
        mirror?.start()

        source.publish(snapshot(1))

        #expect(!source.isObserved)
        #expect(queue.count == 0)
    }

    @Test @MainActor func releaseWithoutStopDoesNotScheduleFurtherCallbacks() {
        let source = FakeSnapshotSource(snapshot(0))
        let queue = ControlledMainQueue()
        var mirror: EngineSnapshotMirror? = EngineSnapshotMirror(source: source, enqueue: queue.enqueue) { _ in }
        mirror?.start()
        mirror = nil

        source.publish(snapshot(1))
        #expect(queue.count == 0)
    }
}
