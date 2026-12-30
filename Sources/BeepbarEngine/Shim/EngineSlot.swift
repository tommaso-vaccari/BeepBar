// Lifecycle state behind the C ABI (#463): the engine handle, the one-engine slot and the observer gate. The
// `@_cdecl` exports are in BeepbarHeadlessSwift. These types live in this statically linked module so the tests
// can reach them: that module is the DLL product's target, and using its internals from the tests linked with
// lld warning LNK4217.

import Foundation

/// The type of `beepbar_engine_observer_t`; the shim exports the same signature as `EngineObserverCallback`.
package typealias EngineObserverFunction = @convention(c) (UnsafeMutableRawPointer?, Int32, UInt64) -> Void

/// Event ids. Append-only; they match the header.
enum EngineEventID {
    static let syncStatus: Int32 = 1
    static let courses: Int32 = 2
    static let account: Int32 = 4
    static let settings: Int32 = 5
    static let notification: Int32 = 6
    static let pendingChoices: Int32 = 7
    static let runEnded: Int32 = 8
    static let shutdownReady: Int32 = 9
    static let recordings: Int32 = 10
    static let playerAsked: Int32 = 11
    static let courseImages: Int32 = 12
    static let studyTimer: Int32 = 13
    static let studyTimerAlert: Int32 = 14
}

/// Owns the C observer and enforces "no callback inside a call, none after set/destroy returns".
///
/// Two locks, same roles as in `HeadlessSync` (docs/windows-c-api.md, "Threading and reentrancy"):
/// - `observerLock` is held while the callback runs. `set` and `destroy` take it too, so once they
///   return no callback is running and none can start. Lock order: `observerLock`, then `tagLock`.
/// - `tagLock` guards `callbackThread`, the thread that is currently inside the callback. A `beepbar_*`
///   call from that thread is a reentrant call: it returns E_STATE before it touches `observerLock`,
///   so it cannot deadlock on the lock the callback already holds.
package final class EngineObserverGate: @unchecked Sendable {
    private let observerLock = NSLock()
    private let tagLock = NSLock()
    private var callback: EngineObserverFunction?
    private var context: UnsafeMutableRawPointer?
    private var callbackThread: UInt64?
    /// Of the last event delivered; `nil` after the last one of all. Guarded by `observerLock`.
    private var lastGeneration: UInt64? = 0
    /// Threads inside an agent CLI completion, which may run several at once.
    private var completionThreads: Set<UInt64> = []

    package init() {}

    /// Called on the engine's serial delivery context, one event at a time, in generation order.
    package func deliver(_ event: EngineEvent, _ generation: UInt64) {
        guard let code = Self.eventID(event) else { return }
        observerLock.lock()
        defer { observerLock.unlock() }
        lastGeneration = event == .shutdownReady ? nil : generation
        call(code, generation)
    }

    /// An agent's `recordings play` has started a lecture: the host brings its player to the front.
    /// Not an `EngineEvent`: nothing was published, so it carries the generation delivered last.
    package func askForPlayer() {
        observerLock.lock()
        defer { observerLock.unlock() }
        if let lastGeneration { call(EngineEventID.playerAsked, lastGeneration) }
    }

    /// Whether anybody would hear `askForPlayer`.
    package var hasObserver: Bool {
        observerLock.lock()
        defer { observerLock.unlock() }
        return callback != nil
    }

    /// With `observerLock` held.
    private func call(_ code: Int32, _ generation: UInt64) {
        guard let callback else { return }
        tag(currentThreadToken())
        callback(context, code, generation)
        tag(nil)
    }

    /// Replaces the observer; `nil` clears it. Returns only when no callback is running.
    /// The caller checks `isInsideCallback()` first: called from inside the callback, this would deadlock.
    package func set(_ newCallback: EngineObserverFunction?, context newContext: UnsafeMutableRawPointer?) {
        observerLock.lock()
        defer { observerLock.unlock() }
        callback = newCallback
        context = newCallback == nil ? nil : newContext
    }

    /// Runs an agent CLI completion: no lock held, and reentrant calls refused as from the observer.
    package func runCallback(_ body: () -> Void) {
        let thread = currentThreadToken()
        tagLock.lock()
        completionThreads.insert(thread)
        tagLock.unlock()
        body()
        tagLock.lock()
        completionThreads.remove(thread)
        tagLock.unlock()
    }

    /// True when the calling thread is inside the observer or an agent CLI completion right now.
    package func isInsideCallback() -> Bool {
        tagLock.lock()
        defer { tagLock.unlock() }
        let thread = currentThreadToken()
        return callbackThread == thread || completionThreads.contains(thread)
    }

    private func tag(_ thread: UInt64?) {
        tagLock.lock()
        callbackThread = thread
        tagLock.unlock()
    }

    /// `EngineEvent` to contract event id. `.status` is the generation-only marker the engine emits when
    /// a command changed nothing a kind covers; the contract has no event for it, so it is not delivered.
    /// Generations then have gaps, which the contract allows.
    static func eventID(_ event: EngineEvent) -> Int32? {
        switch event {
        case .syncStatus: return EngineEventID.syncStatus
        case .courses: return EngineEventID.courses
        case .account: return EngineEventID.account
        case .settings: return EngineEventID.settings
        case .notification: return EngineEventID.notification
        case .choices: return EngineEventID.pendingChoices
        case .recordings: return EngineEventID.recordings
        case .courseImages: return EngineEventID.courseImages
        case .studyTimer: return EngineEventID.studyTimer
        case .studyTimerAlert: return EngineEventID.studyTimerAlert
        case .runEnded: return EngineEventID.runEnded
        case .shutdownReady: return EngineEventID.shutdownReady
        case .status: return nil
        }
    }
}

/// One engine behind one C handle. Retained with `Unmanaged` from create until destroy.
package final class EngineHandle: @unchecked Sendable {
    package let engine: BeepbarEngine
    package let gate: EngineObserverGate
    /// Encodes once per snapshot generation (#461).
    package let readModels = ReadModelCache()
    /// The agent CLI of this engine (#595). Idle until a command arrives.
    package let cli: AgentCLIBridge
    /// The host's browser for the recordings (#489). Nothing until the host has one.
    package let pages: HostedPages
    /// Where the host asks the user to confirm an enrolment (#602). Nothing until it can.
    package let enrolment: HostedEnrolment
    private let lock = NSLock()
    private var shutdownAccepted = false

    /// Set as soon as `request_shutdown` returns OK; the snapshot's `isShutDown` comes later.
    package var isShuttingDown: Bool {
        lock.lock()
        defer { lock.unlock() }
        return shutdownAccepted
    }

    package func markShuttingDown() {
        lock.lock()
        shutdownAccepted = true
        lock.unlock()
    }

    /// Where `beepbar_host_set_network` and `_power` write; nil when the engine reads another source.
    package let hostNetwork: HostNetworkStatus?
    package let hostPower: HostPowerStatus?

    package init(engine: BeepbarEngine, gate: EngineObserverGate, cli: AgentCLIBridge, pages: HostedPages = HostedPages(), enrolment: HostedEnrolment = HostedEnrolment(), hostNetwork: HostNetworkStatus? = nil, hostPower: HostPowerStatus? = nil) {
        self.engine = engine
        self.gate = gate
        self.cli = cli
        self.pages = pages
        self.enrolment = enrolment
        self.hostNetwork = hostNetwork
        self.hostPower = hostPower
    }
}

/// One live engine per process. A second create returns NULL with E_BUSY (contract, owner decision 2026-12-18).
/// After destroy the slot stays claimed until nothing of the old engine can write (`EngineSlotLease`), so two
/// engines never write the same data directory.
package final class EngineSlot: @unchecked Sendable {
    package static let shared = EngineSlot()

    package init() {}

    private let lock = NSLock()
    private var live = false
    private var waiters: [@Sendable () -> Void] = []

    package func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if live { return false }
        live = true
        return true
    }

    package func release() {
        lock.lock()
        live = false
        let ready = waiters
        waiters = []
        lock.unlock()
        for body in ready { body() }
    }

    /// Test seam: reads without claiming.
    package var isHeld: Bool {
        lock.lock()
        defer { lock.unlock() }
        return live
    }

    /// Test seam, not part of the ABI: runs `body` once the slot is free, at once when it already is.
    package func whenFree(_ body: @escaping @Sendable () -> Void) {
        lock.lock()
        if live {
            waiters.append(body)
            lock.unlock()
            return
        }
        lock.unlock()
        body()
    }
}

/// Returns the handle behind an opaque engine pointer, or nil for NULL.
package func engineHandle(_ pointer: UnsafeMutableRawPointer?) -> EngineHandle? {
    guard let pointer else { return nil }
    return Unmanaged<EngineHandle>.fromOpaque(pointer).takeUnretainedValue()
}
