// Production adapters for the engine's platform ports (#463 slice 1). The engine has only test fakes
// for these today. Each default is a stated placeholder until the host reports the real OS state
// (beepbar_host_* are E_UNSUPPORTED in slice 1). Nothing here decides sync policy.

import BeepbarCore
import BeepbarEngine
import Foundation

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

/// Placeholder: reachable and unmetered until beepbar_host_set_network exists (slice with host commands).
struct StaticNetworkStatus: NetworkStatus {
    var isReachable: Bool { true }
    var isMetered: Bool { false }

    /// Never yields: the value above never changes in this slice, so there is nothing to announce.
    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        continuation.finish()
        return stream
    }
}

/// Placeholder: not in low-power mode until beepbar_host_set_power exists.
struct StaticPowerStatus: PowerStatus {
    var isLowPower: Bool { false }
}

/// What an engine is built from, unleased. Tests pass fakes; `production` is the real one.
@_spi(Testing) public struct EngineEnvironment: Sendable {
    public var clock: any EngineClock
    public var log: any EngineLog
    public var network: any NetworkStatus
    public var power: any PowerStatus
    public var credentials: any CredentialStore
    public var settingsFile: any SettingsFile
    public var accountValidator: @Sendable (MoodleSite) -> any AccountValidator
    public var courseAPI: @Sendable (MoodleSite) -> any CourseListAPI
    public var courseListDirectory: @Sendable () throws -> URL
    public var courseScopes: any CourseScopeStore
    public var rootAccess: any RootAccess
    public var syncRunner: @Sendable (MoodleSite) -> any SyncRunner

    public init(
        clock: any EngineClock, log: any EngineLog, network: any NetworkStatus, power: any PowerStatus, credentials: any CredentialStore, settingsFile: any SettingsFile, accountValidator: @escaping @Sendable (MoodleSite) -> any AccountValidator, courseAPI: @escaping @Sendable (MoodleSite) -> any CourseListAPI, courseListDirectory: @escaping @Sendable () throws -> URL, courseScopes: any CourseScopeStore, rootAccess: any RootAccess, syncRunner: @escaping @Sendable (MoodleSite) -> any SyncRunner
    ) {
        self.clock = clock
        self.log = log
        self.network = network
        self.power = power
        self.credentials = credentials
        self.settingsFile = settingsFile
        self.accountValidator = accountValidator
        self.courseAPI = courseAPI
        self.courseListDirectory = courseListDirectory
        self.courseScopes = courseScopes
        self.rootAccess = rootAccess
        self.syncRunner = syncRunner
    }

    /// Portable, so every platform compiles it; only the credential store differs (DPAPI on Windows).
    /// Opens the sync database (`sync.sqlite` in `appData`) and nothing on the network.
    static func production(appData: URL, logs: URL, credentials: any CredentialStore) throws -> EngineEnvironment {
        let services = EngineRootServices(database: try SyncDatabase(url: appData.appendingPathComponent("sync.sqlite", isDirectory: false)))
        return EngineEnvironment(
            clock: SystemEngineClock(), log: EngineFileLog(directory: logs),
            network: StaticNetworkStatus(), power: StaticPowerStatus(),
            credentials: credentials, settingsFile: PrivateSettingsFile(directory: appData),
            accountValidator: { WeBeepAPIClient(policy: $0.serverPolicy) },
            courseAPI: { WeBeepAPIClient(policy: $0.serverPolicy) },
            courseListDirectory: { appData },
            courseScopes: services.scopes, rootAccess: IdentityRootAccess(),
            syncRunner: {
                services.runner(
                    apiClient: WeBeepAPIClient(policy: $0.serverPolicy), downloader: RemoteDownloader(policy: $0.serverPolicy))
            })
    }

    /// The engine's platform, with `lease` held by everything that writes the data directory.
    public func platform(leasedBy lease: EngineSlotLease) -> EnginePlatform {
        let runner = Leased(syncRunner, lease)
        let directory = courseListDirectory
        return EnginePlatform(
            clock: clock, settings: JSONSettingsStore(file: LeasedSettingsFile(settingsFile, lease), clock: clock, log: log),
            credentials: credentials, network: network, power: power, log: log,
            accountValidator: accountValidator, courseAPI: courseAPI,
            // The closure is a stored property of the store, so the lease lives as long as the store,
            // which every list read and write holds until it has finished.
            courseListCache: CourseListSnapshotStore { try withExtendedLifetime(lease) { try directory() } },
            courseScopes: LeasedCourseScopes(store: Leased(courseScopes, lease)),
            rootAccess: LeasedRootAccess(access: Leased(rootAccess, lease)),
            syncRunner: { LeasedSyncRunner(runner: Leased(runner.value($0), lease)) })
    }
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
