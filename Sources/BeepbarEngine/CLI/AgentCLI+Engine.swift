import BeepbarCore
import Foundation

extension AgentCLI {
    /// The CLI of `engine`: its published state, its credential store and its clock. `database` is
    /// the sync database the engine's root services use; it is only read. `downloadsFolder` is
    /// where downloads go unless Settings says otherwise (`~/Downloads/BeepBar`), `logFile` the
    /// local action log.
    public init(
        engine: BeepbarEngine, database: SyncDatabase?, downloadsFolder: URL, logFile: URL?,
        moodle: @escaping @Sendable (MoodleSite) -> any AgentCLIMoodle = { WeBeepAPIClient(policy: $0.serverPolicy) },
        downloader: @escaping @Sendable (MoodleSite) -> RemoteDownloader = { RemoteDownloader(policy: $0.serverPolicy) }
    ) {
        let settings = engine.platform.settings
        let credentials = engine.platform.credentials
        let clock = engine.platform.clock
        self.init(dependencies: AgentCLIDependencies(
            context: { [weak engine] in
                guard let snapshot = engine?.snapshot(), !snapshot.isShutDown else {
                    return AgentCLIContext(
                        language: .italian, isAllowed: false, siteID: "", account: .notConnected, accountEpoch: 0, root: nil)
                }
                var root: AgentCLIRoot?
                if snapshot.root.state == .authorized, let id = snapshot.settings.rootID, let path = snapshot.settings.rootPath {
                    root = AgentCLIRoot(id: id, path: path)
                }
                return AgentCLIContext(
                    language: snapshot.language,
                    isAllowed: settings.value(AgentCLI.allowedSettingsKey) == .bool(true),
                    siteID: MoodleSite.site(id: snapshot.settings.moodleSite).id,
                    account: snapshot.account.state, accountEpoch: snapshot.account.accountEpoch, root: root,
                    configuredRootPath: snapshot.settings.rootPath)
            },
            token: { try credentials.load() },
            now: { clock.now() },
            moodle: moodle,
            syncedFiles: { root in
                guard let database else { return [:] }
                return try await database.baselines(rootID: root.id)
            },
            registeredRoots: { try await database?.registeredRootPaths() ?? [] },
            tokenRejected: { [weak engine] epoch in _ = engine?.submit(.expireCredential(epoch: epoch)) },
            exportFolder: {
                guard case .string(let path)? = settings.value(AgentCLI.exportFolderSettingsKey), !path.isEmpty else {
                    return downloadsFolder
                }
                return URL(fileURLWithPath: path, isDirectory: true)
            },
            downloader: downloader,
            loadUsage: {
                guard case .data(let data)? = settings.value(AgentCLI.usageSettingsKey) else { return nil }
                return data
            },
            saveUsage: { settings.set(.data($0), for: AgentCLI.usageSettingsKey) },
            logFile: logFile))
    }
}
