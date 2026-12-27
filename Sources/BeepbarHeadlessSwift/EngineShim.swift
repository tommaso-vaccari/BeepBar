// C ABI 0.2, engine lifecycle (#463 slice 1). Boundary rules: docs/windows-c-api.md, "0.2 engine contract".
// Implemented here: create, destroy, set_observer, request_shutdown, read, string_free.
// Commands are in EngineCommands.swift, EngineSettingsCommands.swift, EngineHostCommands.swift and
// EngineNotificationCommands.swift.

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

/// config_json, schemaVersion 1. The parsing is portable; only the engine construction is Windows-only.
struct EngineConfigDocument: Equatable {
    let appDataDir: String
    let logDir: String
    let language: AppLanguage
    /// Where the agent CLI puts its downloads; nil is `BeepBar` in the user's Downloads.
    var downloadsDir: String? = nil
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
    let downloadsDir: String?
}

extension EngineFactory {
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
              config.channel == "stable" || config.channel == "beta",
              config.downloadsDir.map(absolute) ?? true
        else { return .failure(EngineCreateError(.invalidArgument)) }
        // TODO(#463, later slice): `channel` is validated but not stored. EngineConfig has no channel field and
        // the coordinator decided not to invent one here; the consuming slice decides where it lives.
        return .success(EngineConfigDocument(
            appDataDir: config.appDataDir, logDir: config.logDir, language: language, downloadsDir: config.downloadsDir))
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
        let downloads = document.downloadsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? appURL)
                .appendingPathComponent("BeepBar", isDirectory: true)
        return make(
            language: document.language, slot: .shared, downloadsFolder: downloads,
            logFile: logURL.appendingPathComponent("agent.log", isDirectory: false)
        ) {
            // User-only from creation: later private-directory calls leave an existing folder as it is.
            try PrivateFile.ensureDirectory(appURL)
            try FileManager.default.createDirectory(at: logURL, withIntermediateDirectories: true)
            return try EngineEnvironment.production(appData: appURL, logs: logURL, credentials: DPAPICredentialStore(directory: appURL), recordingsSession: DPAPIRecordingsSession(directory: appURL).storage)
        }
#else
        // Not available in this build (contract E_UNSUPPORTED). Explicit, never a silent null.
        _ = document
        return .failure(EngineCreateError(.unsupported))
#endif
    }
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

/// The same for bytes, which can hold a NUL. At least one byte long, so that an empty one is not NULL.
func copyOutBuffer(_ data: Data) -> UnsafeMutableRawPointer? {
    guard let raw = malloc(max(data.count, 1)) else { return nil }
    data.copyBytes(to: UnsafeMutableRawBufferPointer(start: raw, count: data.count))
    return raw
}

/// Documents are capped at 8 MiB (contract, Memory). Larger output is E_INTERNAL. A file of COURSE takes about 255 bytes.
let engineDocumentCap = 8 << 20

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
/// cancelled, and does not wait for that work. Agent commands in flight are answered `cancelled`, and it
/// returns only after their callbacks have. From inside a callback it is a no-op.
@_cdecl("beepbar_engine_destroy")
public func beepbarEngineDestroy(_ engine: UnsafeMutableRawPointer?) {
    guard let engine, let handle = engineHandle(engine) else { return }
    if handle.gate.isInsideCallback() { return }
    handle.gate.set(nil, context: nil)
    handle.engine.requestShutdown()
    handle.pages.detach()
    handle.enrolment.detach()
    handle.cli.close(wait: true)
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
    if result == .ok {
        handle.markShuttingDown()
        handle.pages.detach()
        handle.enrolment.detach()
        handle.cli.close(wait: false)
    }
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
    guard let json = handle.readModels.read(readModel, arg: arg, snapshot: handle.engine.snapshot()) else {
        // Only COURSE builds nothing: no such course in the list.
        return (readModel == .course ? EngineStatus.notFound : EngineStatus.internalError).rawValue
    }
    guard json.utf8.count < engineDocumentCap,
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
