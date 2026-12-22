// C ABI 0.2, engine lifecycle (#463 slice 1). Boundary rules: docs/windows-c-api.md, "0.2 engine contract".
// Implemented here: create, destroy, set_observer, request_shutdown, read (SETTINGS, ACCOUNT, COURSES, SYNC_STATUS), string_free.
// Commands are in EngineCommands.swift; the rest is in EngineUnsupported.swift and returns E_UNSUPPORTED.

#if os(Windows)
import ucrt
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import BeepbarCore
import BeepbarEngine
import Foundation

/// C signature of `beepbar_engine_observer_t`: (context, event id, generation).
public typealias EngineObserverCallback = @convention(c) (UnsafeMutableRawPointer?, Int32, UInt64) -> Void

// The `@_spi(Testing) public` declarations below are the seams of the engine shim tests: on Windows the tests link this
// module statically but import it as a DLL, so only dllexported (public) symbols avoid lld warning LNK4217.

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
}

/// Owns the C observer and enforces "no callback inside a call, none after set/destroy returns".
///
/// Two locks, same roles as in `HeadlessSync` (docs/windows-c-api.md, "Threading and reentrancy"):
/// - `observerLock` is held while the callback runs. `set` and `destroy` take it too, so once they
///   return no callback is running and none can start. Lock order: `observerLock`, then `tagLock`.
/// - `tagLock` guards `callbackThread`, the thread that is currently inside the callback. A `beepbar_*`
///   call from that thread is a reentrant call: it returns E_STATE before it touches `observerLock`,
///   so it cannot deadlock on the lock the callback already holds.
@_spi(Testing) public final class EngineObserverGate: @unchecked Sendable {
    private let observerLock = NSLock()
    private let tagLock = NSLock()
    private var callback: EngineObserverCallback?
    private var context: UnsafeMutableRawPointer?
    private var callbackThread: UInt64?

    /// Called on the engine's serial delivery context, one event at a time, in generation order.
    public func deliver(_ event: EngineEvent, _ generation: UInt64) {
        guard let code = Self.eventID(event) else { return }
        observerLock.lock()
        defer { observerLock.unlock() }
        guard let callback else { return }
        tag(currentThreadToken())
        callback(context, code, generation)
        tag(nil)
    }

    /// Replaces the observer; `nil` clears it. Returns only when no callback is running.
    /// The caller checks `isInsideCallback()` first: called from inside the callback, this would deadlock.
    func set(_ newCallback: EngineObserverCallback?, context newContext: UnsafeMutableRawPointer?) {
        observerLock.lock()
        defer { observerLock.unlock() }
        callback = newCallback
        context = newCallback == nil ? nil : newContext
    }

    /// True when the calling thread is inside the observer right now.
    func isInsideCallback() -> Bool {
        tagLock.lock()
        defer { tagLock.unlock() }
        return callbackThread == currentThreadToken()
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
        case .runEnded: return EngineEventID.runEnded
        case .shutdownReady: return EngineEventID.shutdownReady
        case .status: return nil
        }
    }
}

/// Thread identity for the reentrancy check.
@inline(__always)
func currentThreadToken() -> UInt64 {
#if os(Windows)
    UInt64(GetCurrentThreadId())
#elseif canImport(Darwin)
    UInt64(pthread_mach_thread_np(pthread_self()))
#else
    UInt64(pthread_self())
#endif
}

/// One engine behind one C handle. Retained with `Unmanaged` from create until destroy.
@_spi(Testing) public final class EngineHandle: @unchecked Sendable {
    public let engine: BeepbarEngine
    public let gate: EngineObserverGate
    /// Encodes once per snapshot generation (#461).
    let readModels = ReadModelCache()
    private let lock = NSLock()
    private var shutdownAccepted = false

    /// Set as soon as `request_shutdown` returns OK; the snapshot's `isShutDown` comes later.
    var isShuttingDown: Bool {
        lock.lock()
        defer { lock.unlock() }
        return shutdownAccepted
    }

    func markShuttingDown() {
        lock.lock()
        shutdownAccepted = true
        lock.unlock()
    }

    init(engine: BeepbarEngine, gate: EngineObserverGate) {
        self.engine = engine
        self.gate = gate
    }
}

/// One live engine per process. A second create returns NULL with E_BUSY (contract, owner decision 2026-12-18).
/// After destroy the slot stays claimed until nothing of the old engine can write (`EngineSlotLease`), so two
/// engines never write the same data directory.
@_spi(Testing) public final class EngineSlot: @unchecked Sendable {
    public static let shared = EngineSlot()

    public init() {}
    private let lock = NSLock()
    private var live = false
    private var waiters: [@Sendable () -> Void] = []

    public func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if live { return false }
        live = true
        return true
    }

    func release() {
        lock.lock()
        live = false
        let ready = waiters
        waiters = []
        lock.unlock()
        for body in ready { body() }
    }

    /// Test seam: reads without claiming.
    public var isHeld: Bool {
        lock.lock()
        defer { lock.unlock() }
        return live
    }

    /// Test seam, not part of the ABI: runs `body` once the slot is free, at once when it already is.
    public func whenFree(_ body: @escaping @Sendable () -> Void) {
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

/// config_json, schemaVersion 1. The parsing is portable; only the engine construction is Windows-only.
struct EngineConfigDocument: Equatable {
    let appDataDir: String
    let logDir: String
    let language: AppLanguage
}

private struct EngineConfigProbe: Decodable {
    let schemaVersion: Int
}

private struct EngineConfigV1: Decodable {
    let schemaVersion: Int
    let appDataDir: String
    let logDir: String
    let language: String
    let channel: String
}

/// Why `create` returned NULL. `EngineStatus` is not an `Error`, so `Result` needs this wrapper.
@_spi(Testing) public struct EngineCreateError: Error {
    public let status: EngineStatus
    init(_ status: EngineStatus) { self.status = status }
}

@_spi(Testing) public enum EngineFactory {
    /// Parses `config_json`. Malformed JSON, a missing key or a bad value is E_INVALID_ARGUMENT;
    /// a schemaVersion other than 1 is E_UNSUPPORTED. Nothing is opened here.
    static func parseConfig(_ json: String) -> Result<EngineConfigDocument, EngineCreateError> {
        guard let data = json.data(using: .utf8) else { return .failure(EngineCreateError(.invalidArgument)) }
        let decoder = JSONDecoder()
        guard let probe = try? decoder.decode(EngineConfigProbe.self, from: data) else {
            return .failure(EngineCreateError(.invalidArgument))
        }
        guard probe.schemaVersion == 1 else { return .failure(EngineCreateError(.unsupported)) }
        guard let config = try? decoder.decode(EngineConfigV1.self, from: data),
              absolute(config.appDataDir), absolute(config.logDir),
              let language = AppLanguage(rawValue: config.language),
              config.channel == "stable" || config.channel == "beta"
        else { return .failure(EngineCreateError(.invalidArgument)) }
        // TODO(#463, later slice): `channel` is validated but not stored. EngineConfig has no channel field and
        // the coordinator decided not to invent one here; the consuming slice decides where it lives.
        return .success(EngineConfigDocument(appDataDir: config.appDataDir, logDir: config.logDir, language: language))
    }

    /// Decodes a borrowed C string. NULL or malformed UTF-8 gives nil, which the caller maps to E_INVALID_ARGUMENT.
    static func string(fromC pointer: UnsafePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        return String(validatingCString: pointer)
    }

    static func create(_ config: UnsafePointer<CChar>?) -> Result<EngineHandle, EngineCreateError> {
        guard let text = string(fromC: config) else { return .failure(EngineCreateError(.invalidArgument)) }
        let document: EngineConfigDocument
        switch parseConfig(text) {
        case .failure(let error): return .failure(error)
        case .success(let parsed): document = parsed
        }
#if os(Windows)
        let appURL = URL(fileURLWithPath: document.appDataDir, isDirectory: true)
        let logURL = URL(fileURLWithPath: document.logDir, isDirectory: true)
        return make(language: document.language, slot: .shared) {
            // User-only from creation: later private-directory calls leave an existing folder as it is.
            try PrivateFile.ensureDirectory(appURL)
            try FileManager.default.createDirectory(at: logURL, withIntermediateDirectories: true)
            return try EngineEnvironment.production(appData: appURL, logs: logURL, credentials: DPAPICredentialStore(directory: appURL))
        }
#else
        // Not available in this build (contract E_UNSUPPORTED). Explicit, never a silent null.
        _ = document
        return .failure(EngineCreateError(.unsupported))
#endif
    }

    /// Claims `slot`, builds the environment and starts the engine. A failure releases the slot: the lease
    /// goes out of scope. `environment` throwing is a data directory or database that cannot be used (E_IO).
    public static func make(
        language: AppLanguage, slot: EngineSlot, environment: () throws -> EngineEnvironment
    ) -> Result<EngineHandle, EngineCreateError> {
        guard slot.claim() else { return .failure(EngineCreateError(.busy)) }
        let lease = EngineSlotLease(slot)
        guard let environment = try? environment() else { return .failure(EngineCreateError(.io)) }
        let engine = BeepbarEngine(config: EngineConfig(language: language), platform: environment.platform(leasedBy: lease))
        let gate = EngineObserverGate()
        engine.setObserver { event, generation in gate.deliver(event, generation) }
        return .success(EngineHandle(engine: engine, gate: gate))
    }
}

/// Returns the handle behind an opaque engine pointer, or nil for NULL.
@_spi(Testing) public func engineHandle(_ pointer: UnsafeMutableRawPointer?) -> EngineHandle? {
    guard let pointer else { return nil }
    return Unmanaged<EngineHandle>.fromOpaque(pointer).takeUnretainedValue()
}

/// Copies `text` into a buffer from the DLL's malloc, NUL-terminated. Released only by beepbar_string_free.
func copyOutBuffer(_ text: String) -> UnsafeMutablePointer<CChar>? {
    var text = text
    return text.withUTF8 { source -> UnsafeMutablePointer<CChar>? in
        guard let raw = malloc(source.count + 1) else { return nil }
        let bytes = raw.assumingMemoryBound(to: UInt8.self)
        if let base = source.baseAddress { bytes.initialize(from: base, count: source.count) }
        bytes[source.count] = 0
        return raw.assumingMemoryBound(to: CChar.self)
    }
}

/// Documents are capped at 1 MiB (contract, Memory). Larger output is E_INTERNAL.
let engineDocumentCap = 1 << 20

@_cdecl("beepbar_engine_create")
public func beepbarEngineCreate(_ config: UnsafePointer<CChar>?, _ status: UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer? {
    switch EngineFactory.create(config) {
    case .success(let handle):
        status?.pointee = EngineStatus.ok.rawValue
        return Unmanaged.passRetained(handle).toOpaque()
    case .failure(let error):
        status?.pointee = error.status.rawValue
        return nil
    }
}

/// Clears the observer first (waits only for an in-flight callback), requests shutdown so engine work is
/// cancelled, and does not wait for that work. From inside the observer it is a no-op.
@_cdecl("beepbar_engine_destroy")
public func beepbarEngineDestroy(_ engine: UnsafeMutableRawPointer?) {
    guard let engine, let handle = engineHandle(engine) else { return }
    if handle.gate.isInsideCallback() { return }
    handle.gate.set(nil, context: nil)
    handle.engine.requestShutdown()
    // The slot is not released here: `EngineSlotLease` does it once nothing can write any more.
    Unmanaged<EngineHandle>.fromOpaque(engine).release()
}

@_cdecl("beepbar_engine_set_observer")
public func beepbarEngineSetObserver(_ engine: UnsafeMutableRawPointer?, _ callback: EngineObserverCallback?, _ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() { return EngineStatus.state.rawValue }
    handle.gate.set(callback, context: context)
    return EngineStatus.ok.rawValue
}

/// Async: OK means accepted; SHUTDOWN_READY is the last event. A second call returns E_STATE.
@_cdecl("beepbar_engine_request_shutdown")
public func beepbarEngineRequestShutdown(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() { return EngineStatus.state.rawValue }
    let result = handle.engine.submit(.shutdown)
    if result == .ok { handle.markShuttingDown() }
    return result.rawValue
}

/// Never blocks. On OK, `*out` holds a new buffer that the caller releases with beepbar_string_free.
/// The checks run in the contract's order: NULL out or engine, unknown model, bad arg, then the model.
@_cdecl("beepbar_engine_read")
public func beepbarEngineRead(_ engine: UnsafeMutableRawPointer?, _ model: Int32, _ arg: Int64, _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    guard let out else { return EngineStatus.invalidArgument.rawValue }
    out.pointee = nil
    guard let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() { return EngineStatus.state.rawValue }
    guard let readModel = ReadModelID(rawValue: model) else { return EngineStatus.notFound.rawValue }
    let argumentValid = readModel == .course ? arg > 0 : arg == 0
    guard argumentValid else { return EngineStatus.invalidArgument.rawValue }
    // Other models are E_UNSUPPORTED until their slice lands.
    guard [ReadModelID.settings, .account, .courses, .syncStatus].contains(readModel) else { return EngineStatus.unsupported.rawValue }
    guard let json = handle.readModels.read(readModel, snapshot: handle.engine.snapshot()),
          json.utf8.count < engineDocumentCap,
          let buffer = copyOutBuffer(json)
    else { return EngineStatus.internalError.rawValue }
    out.pointee = buffer
    return EngineStatus.ok.rawValue
}

/// The only way to release a buffer the engine returned. NULL is a no-op. Callable from any thread at any time.
@_cdecl("beepbar_string_free")
public func beepbarStringFree(_ buffer: UnsafeMutableRawPointer?) {
    free(buffer)
}
