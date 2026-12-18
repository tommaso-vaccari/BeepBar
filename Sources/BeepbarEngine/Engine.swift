import BeepbarCore
import Foundation

// The engine's concurrency model is ARCHITECTURE §5.4: writes go through one actor fed by one
// stream, reads copy a published snapshot under a lock, events follow publication. Nothing in
// this file is process-global, so two engines in one process (parallel tests) never interfere.
// No UI framework may be imported here (scripts/check-engine-imports.sh).

/// Mirrors the C ABI 0.2 status codes (ARCHITECTURE §5.3). Append-only; an unknown negative code is
/// treated as `.internalError` by readers.
public enum EngineStatus: Int32, Sendable {
    case ok = 0
    case invalidArgument = -1
    case busy = -2
    case notSignedIn = -3
    case notFound = -4
    case state = -5
    case io = -6
    case unsupported = -7
    case internalError = -99
}

/// First slice of commands; later slices add cases.
public enum EngineCommand: Sendable, Equatable {
    /// `AppLanguage` raw value ("it", "en"); anything else is `.invalidArgument` at `submit`.
    case setLanguage(String)
    /// One batch of setting changes: validated by `EngineSettings.apply`, persisted through the
    /// platform settings store, one `.settings` event when at least one value changed.
    case updateSettings([SettingsChange])
    /// Holds the command queue until the engine clock reaches the deadline. Commands behind it
    /// wait, reads do not. It exists so the clock seam has an observable effect (the scheduler,
    /// #458, builds on it) and so tests can keep the actor suspended without real time.
    case wait(until: Date)
    /// Same as `requestShutdown()`, through the command path.
    case shutdown
}

/// What changed, never the payload: the reader takes `snapshot()` again (§5.5).
public enum EngineEvent: Sendable, Equatable {
    case settings
    case status
    case shutdownReady
}

public struct EngineConfig: Sendable {
    public var language: AppLanguage

    public init(language: AppLanguage = .italian) { self.language = language }
}

/// Every platform dependency enters the engine here (ARCHITECTURE §4).
public struct EnginePlatform: Sendable {
    public var clock: any EngineClock
    public var settings: any SettingsStore
    public var credentials: any CredentialStore
    public var network: any NetworkStatus
    public var power: any PowerStatus
    public var notifications: any NotificationSink
    public var log: any EngineLog

    public init(
        clock: any EngineClock, settings: any SettingsStore, credentials: any CredentialStore,
        network: any NetworkStatus, power: any PowerStatus, notifications: any NotificationSink,
        log: any EngineLog
    ) {
        self.clock = clock
        self.settings = settings
        self.credentials = credentials
        self.network = network
        self.power = power
        self.notifications = notifications
        self.log = log
    }
}

/// Immutable read model. Every executed command publishes exactly one, so `generation` counts the
/// commands the actor has run.
public struct EngineSnapshot: Sendable, Equatable {
    public internal(set) var generation: UInt64
    public internal(set) var language: AppLanguage
    public internal(set) var settings: EngineSettings
    public internal(set) var waitsCompleted: Int
    /// Why the actor refused the command that produced this snapshot (`submit` only validates
    /// against the previous snapshot, so it can say `.ok` and the actor still refuse); `nil` when
    /// it ran. Rejections are state, never silent.
    public internal(set) var lastRejection: EngineStatus?
    public internal(set) var isShutDown: Bool
}

/// Latest snapshot behind a lock held only for the copy, never while calling out. `NSLock`, not
/// `Synchronization.Mutex`: the macOS deployment target is 14 and `Mutex` needs 15.
final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: EngineSnapshot

    init(_ initial: EngineSnapshot) { current = initial }

    func read() -> EngineSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func publish(_ snapshot: EngineSnapshot) {
        lock.lock()
        current = snapshot
        lock.unlock()
    }
}

/// The single entry to the command stream. `yield` happens under the lock so that "closed" and the
/// stream's contents never disagree: every command accepted before `close()` is ahead of the
/// shutdown command, and `submit` after it reports `.state`.
final class CommandIntake: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<EngineCommand>.Continuation
    private var isClosed = false
    private var inFlight: Task<Void, Error>?
    /// Accepted and not yet run; what an engine released too early drops (see `BeepbarEngine`).
    private var pending = 0

    init(_ continuation: AsyncStream<EngineCommand>.Continuation) { self.continuation = continuation }

    func enqueue(_ command: EngineCommand) -> EngineStatus {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return .state }
        if case .terminated = continuation.yield(command) { return .state }
        pending += 1
        return .ok
    }

    func ran() {
        lock.lock()
        pending -= 1
        lock.unlock()
    }

    /// Stops new work, cancels the running wait and queues the shutdown command behind everything
    /// already accepted. `false` when it was already closed.
    func close() -> Bool {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return false
        }
        isClosed = true
        continuation.yield(.shutdown)
        pending += 1
        continuation.finish()
        let running = inFlight
        lock.unlock()
        // Outside the lock: a clock's cancellation handler may call back into the engine.
        running?.cancel()
        return true
    }

    func track(_ work: Task<Void, Error>?) {
        lock.lock()
        inFlight = work
        // `close()` may have run between the actor deciding to wait and the task being tracked.
        let late = isClosed ? work : nil
        lock.unlock()
        late?.cancel()
    }

    /// Ends the stream; returns how many accepted commands never ran.
    func finish() -> Int {
        lock.lock()
        defer { lock.unlock() }
        continuation.finish()
        return pending
    }
}

final class ObserverBox: @unchecked Sendable {
    typealias Callback = @Sendable (EngineEvent, UInt64) -> Void
    private let lock = NSLock()
    private var callback: Callback?

    func set(_ callback: Callback?) {
        lock.lock()
        self.callback = callback
        lock.unlock()
    }

    func get() -> Callback? {
        lock.lock()
        defer { lock.unlock() }
        return callback
    }
}

/// Releasing the last reference drops the commands that have not run yet (no new events and no
/// new observer call; a call already in flight may still finish): a host that needs them to finish calls `requestShutdown()` and waits for
/// `.shutdownReady` first. The dropped count is logged as a warning on the platform log.
public actor BeepbarEngine {
    private let platform: EnginePlatform
    private let box: SnapshotBox
    private let intake: CommandIntake
    private let observer = ObserverBox()
    private let events: AsyncStream<DeliveredEvent>.Continuation
    /// Test seam (`@testable`): called synchronously at the point an event is queued, with the
    /// snapshot a reader would get right then. Always nil in production.
    private let eventTap: (@Sendable (EngineEvent, UInt64, EngineSnapshot) -> Void)?
    private var state: EngineSnapshot

    private struct DeliveredEvent: Sendable {
        var event: EngineEvent
        var generation: UInt64
    }

    /// Opens nothing on the network; starts the one consumer task and the one delivery task.
    public init(config: EngineConfig, platform: EnginePlatform) {
        self.init(config: config, platform: platform, eventTap: nil)
    }

    init(
        config: EngineConfig, platform: EnginePlatform,
        eventTap: (@Sendable (EngineEvent, UInt64, EngineSnapshot) -> Void)?
    ) {
        let settings = EngineSettings(reading: platform.settings)
        let initial = EngineSnapshot(
            generation: 0, language: settings.language ?? config.language, settings: settings, waitsCompleted: 0,
            lastRejection: nil, isShutDown: false)
        let (commands, commandContinuation) = AsyncStream.makeStream(of: EngineCommand.self)
        let (delivered, deliveredContinuation) = AsyncStream.makeStream(of: DeliveredEvent.self)
        self.platform = platform
        box = SnapshotBox(initial)
        intake = CommandIntake(commandContinuation)
        events = deliveredContinuation
        self.eventTap = eventTap
        state = initial

        // Delivery is its own task, never the actor and never under a lock: a slow observer delays
        // later events, not the engine. One consumer keeps events in generation order.
        let observer = observer
        Task.detached {
            for await item in delivered { observer.get()?(item.event, item.generation) }
        }
        // Weak: an engine nobody references any more ends both streams (`deinit`) instead of being
        // kept alive by its own consumer. The strong reference lasts one command.
        Task { [weak self] in
            for await command in commands {
                guard let engine = self else { return }
                await engine.execute(command)
            }
        }
    }

    deinit {
        // Clear first: events still buffered must not reach a callback that may outlive its owner.
        observer.set(nil)
        let dropped = intake.finish()
        events.finish()
        if dropped > 0 { platform.log.log(.warning, "engine released with \(dropped) commands not run") }
    }

    /// Validates synchronously (against arguments, and the last published state only) and appends to
    /// the single command stream; never touches the actor. `.ok` means accepted, not done: the
    /// actor re-checks and reports a refusal in `snapshot().lastRejection`.
    public nonisolated func submit(_ command: EngineCommand) -> EngineStatus {
        switch command {
        case .setLanguage(let code):
            guard AppLanguage(rawValue: code) != nil else { return .invalidArgument }
        case .updateSettings:
            break
        case .wait(let deadline):
            guard !deadline.timeIntervalSinceReferenceDate.isNaN else { return .invalidArgument }
        case .shutdown:
            return intake.close() ? .ok : .state
        }
        return intake.enqueue(command)
    }

    /// Lock, copy, return. Never awaits and never waits for running work.
    public nonisolated func snapshot() -> EngineSnapshot { box.read() }

    /// One observer per engine; `nil` clears it. Called on the engine's delivery task, after the
    /// snapshot for that generation is published, in generation order, one call at a time. A call
    /// already in flight may still finish after this returns.
    public nonisolated func setObserver(_ o: (@Sendable (EngineEvent, UInt64) -> Void)?) {
        observer.set(o)
    }

    /// Stops new work, cancels a running wait and ends with a `.shutdownReady` event. Idempotent.
    public nonisolated func requestShutdown() { _ = intake.close() }

    private func execute(_ command: EngineCommand) async {
        var event = EngineEvent.status
        var rejection: EngineStatus?
        switch command {
        case .setLanguage(let code):
            if let language = AppLanguage(rawValue: code) {
                if updateSettings([.language(language)]) { event = .settings }
            } else {
                rejection = .invalidArgument
            }
        case .updateSettings(let changes):
            if updateSettings(changes) { event = .settings }
        case .wait(let deadline):
            let clock = platform.clock
            let work = Task { try await clock.sleep(until: deadline) }
            intake.track(work)
            let result = await work.result
            intake.track(nil)
            switch result {
            case .success:
                state.waitsCompleted += 1
            case .failure(let error):
                // Cancelled by shutdown is the only expected way out.
                rejection = error is CancellationError ? .state : .internalError
            }
        case .shutdown:
            platform.settings.flush()
            state.isShutDown = true
            event = .shutdownReady
        }
        if let rejection { platform.log.log(.warning, "command \(command) rejected: \(rejection)") }
        publish(event, rejection: rejection)
        intake.ran()
        if case .shutdown = command { events.finish() }
    }

    /// Applies, persists the differences and mirrors the language into the snapshot. `true` when
    /// anything changed.
    private func updateSettings(_ changes: [SettingsChange]) -> Bool {
        let old = state.settings
        var new = old
        for change in changes { new.apply(change) }
        guard new != old else { return false }
        new.write(to: platform.settings, since: old)
        state.settings = new
        if let language = new.language { state.language = language }
        return true
    }

    /// mutate (done by the caller) -> build snapshot -> publish with generation + 1 -> queue the
    /// event. A reader woken by the event therefore sees at least that generation.
    private func publish(_ event: EngineEvent, rejection: EngineStatus?) {
        state.generation += 1
        state.lastRejection = rejection
        box.publish(state)
        queue(event)
    }

    /// The only place an event enters the delivery stream, right after `box.publish`.
    private func queue(_ event: EngineEvent) {
        eventTap?(event, state.generation, box.read())
        events.yield(DeliveredEvent(event: event, generation: state.generation))
    }
}
