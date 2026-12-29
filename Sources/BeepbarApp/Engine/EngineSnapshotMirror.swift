import BeepbarEngine
import Foundation

/// A source has one observer, owned exclusively by the mirror while it is started.
protocol EngineSnapshotSource: AnyObject, Sendable {
    func snapshot() -> EngineSnapshot
    func setObserver(_ observer: (@Sendable (EngineEvent, UInt64) -> Void)?)
}

extension BeepbarEngine: EngineSnapshotSource {}

/// Delivers events on the engine's serial delivery task and mirrors latest state on the main actor.
@MainActor
final class EngineSnapshotMirror {
    typealias Enqueue = @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void

    private let source: any EngineSnapshotSource
    private let enqueue: Enqueue
    private let apply: @MainActor (EngineSnapshot) -> Void
    private let onEvent: @Sendable (UUID, EngineEvent, UInt64, EngineSnapshot) -> Void
    private var active = false
    private var observationID: UUID?
    private var lastGeneration: UInt64?
    private var relay: EngineEventRelay?

    init(
        source: any EngineSnapshotSource,
        enqueue: @escaping Enqueue = { action in Task { @MainActor in action() } },
        onEvent: @escaping @Sendable (UUID, EngineEvent, UInt64, EngineSnapshot) -> Void = { _, _, _, _ in },
        apply: @escaping @MainActor (EngineSnapshot) -> Void
    ) {
        self.source = source
        self.enqueue = enqueue
        self.onEvent = onEvent
        self.apply = apply
    }

    func start() {
        guard !active else { return }
        active = true
        let id = UUID()
        observationID = id
        lastGeneration = nil
        let onEvent = onEvent
        let relay = EngineEventRelay(enqueue: enqueue, onEvent: { event, generation, snapshot in
            onEvent(id, event, generation, snapshot)
        }) { [weak self] in
            self?.refresh(id: id)
        }
        self.relay = relay
        let source = source
        source.setObserver { [weak relay, weak source] event, generation in
            guard let relay, let source else { return }
            relay.receive(event, generation: generation, snapshot: source.snapshot())
        }
        // Subscribe first, then read: a publication during subscription cannot be missed.
        refresh(id: id)
    }

    func stop() {
        guard active else { return }
        active = false
        observationID = nil
        relay?.cancel()
        relay = nil
        source.setObserver(nil)
    }

    /// An observer callback already in flight may finish after stop and restart. Event consumers
    /// must check this token on the main actor immediately before an effect, and again after any await.
    func isCurrentObservation(_ id: UUID) -> Bool { active && observationID == id }

    private func refresh(id: UUID) {
        guard isCurrentObservation(id) else { return }
        let snapshot = source.snapshot()
        guard lastGeneration.map({ snapshot.generation > $0 }) ?? true else { return }
        lastGeneration = snapshot.generation
        apply(snapshot)
    }
}

/// Events stay on the engine's serial delivery task. UI refreshes are coalesced to at most one
/// pending main-actor task, so a busy UI cannot make an unbounded queue of snapshots.
/// The event sink must return promptly and tolerate an already in-flight callback after stop, as
/// with the engine observer itself. Its snapshot is the latest available, not a historical copy;
/// in particular, `recentRuns` has the engine's documented limit of 32 records.
private final class EngineEventRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let enqueue: EngineSnapshotMirror.Enqueue
    private let onEvent: @Sendable (EngineEvent, UInt64, EngineSnapshot) -> Void
    private let refresh: @MainActor @Sendable () -> Void
    private var scheduled = false
    private var active = true

    init(enqueue: @escaping EngineSnapshotMirror.Enqueue,
         onEvent: @escaping @Sendable (EngineEvent, UInt64, EngineSnapshot) -> Void,
         refresh: @escaping @MainActor @Sendable () -> Void) {
        self.enqueue = enqueue
        self.onEvent = onEvent
        self.refresh = refresh
    }

    func receive(_ event: EngineEvent, generation: UInt64, snapshot: EngineSnapshot) {
        lock.lock()
        guard active else { lock.unlock(); return }
        lock.unlock()
        onEvent(event, generation, snapshot)
        lock.lock()
        guard active else { lock.unlock(); return }
        let needsDrain = !scheduled
        scheduled = true
        lock.unlock()
        if needsDrain { enqueue { [weak self] in self?.drain() } }
    }

    func cancel() {
        lock.withLock {
            active = false
        }
    }

    @MainActor private func drain() {
        let shouldRefresh = lock.withLock {
            scheduled = false
            return active
        }
        if shouldRefresh { refresh() }
    }
}
