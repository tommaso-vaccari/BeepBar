// Production adapters for the engine's platform ports (#463). The network and power state are what the
// host reports (`BeepbarEngine/Shim/HostSignals.swift`). Nothing here decides sync policy.

import BeepbarCore
import BeepbarEngine
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Wall clock. `sleep` honours cancellation through Task.sleep and returns at once for a past deadline.
struct SystemEngineClock: EngineClock {
    func now() -> Date { Date() }

    func sleep(until deadline: Date) async throws {
        // Capped: a far-future deadline would overflow the nanosecond conversion and trap.
        let seconds = min(deadline.timeIntervalSinceNow, 1_000_000_000)
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

extension EngineEnvironment {
    /// Portable, so every platform compiles it; only the credential store differs (DPAPI on Windows).
    /// Opens the sync database (`sync.sqlite` in `appData`) and nothing on the network.
    static func production(appData: URL, logs: URL, credentials: any CredentialStore, recordingsSession: RecmanSessionVault.Storage?) throws -> EngineEnvironment {
        let database = try SyncDatabase(url: appData.appendingPathComponent("sync.sqlite", isDirectory: false))
        let services = EngineRootServices(database: database)
        let log = EngineFileLog(directory: logs)
        var recordings: (@Sendable (HostedPages) -> RecordingsPlatform)?
        if let recordingsSession {
            recordings = { pages in
                RecordingsPlatform(
                    makeBrowser: { RecmanSession(makePage: { pages.makePage() }, transport: NoPlaybackTransport(), clock: SystemEngineClock(), log: log) },
                    session: recordingsSession, listings: RecordingsListingCache.fileStorage(directory: { appData }), historyDirectory: { appData })
            }
        }
        return EngineEnvironment(
            clock: SystemEngineClock(), log: log,
            network: HostNetworkStatus(), power: HostPowerStatus(),
            credentials: credentials, settingsFile: PrivateSettingsFile(directory: appData),
            accountValidator: { WeBeepAPIClient(policy: $0.serverPolicy) },
            courseAPI: { WeBeepAPIClient(policy: $0.serverPolicy) },
            courseListDirectory: { appData },
            courseScopes: services.scopes, rootAccess: IdentityRootAccess(),
            syncRunner: {
                services.runner(
                    apiClient: WeBeepAPIClient(policy: $0.serverPolicy), downloader: RemoteDownloader(policy: $0.serverPolicy))
            },
            materials: services.materials(), courseFolders: { services.folders(apiClient: WeBeepAPIClient(policy: $0.serverPolicy)) },
            database: database,
            recordings: recordings)
    }
}

/// Playback comes later (#488): until then nothing asks Webex for a stream.
private struct NoPlaybackTransport: WebexHTTPTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> WebexHTTPResponse { throw RecmanBrowserError.playbackUnavailable }
}

/// Appends `engine.log` in the configured log directory, one line per entry. A failed write is dropped
/// rather than stopping the engine. Rotation, size cap and redaction are not in slice 1.
final class EngineFileLog: EngineLog, @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("engine.log", isDirectory: false)
    }

    func log(_ level: LogLevel, _ message: String) {
        guard let data = "\(Date().timeIntervalSince1970) \(level) \(message)\n".data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
