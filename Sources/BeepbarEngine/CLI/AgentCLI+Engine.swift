import BeepbarCore
import Foundation

extension AgentCLI {
    /// The CLI of `engine`: its published state, its credential store and its clock. `database` is
    /// the sync database the engine's root services use; it is only read. `downloadsFolder` is
    /// where downloads go unless Settings says otherwise (`~/Downloads/BeepBar`), `logFile` the
    /// local action log. `confirmationsChanged` and `openPage` are for a host that can ask the user to
    /// confirm an enrolment (#602): it then reads `pendingEnrolment()`, and shows the pages of the site
    /// the user finishes on. Without both, or while `canConfirm` says no, `courses enrol` and
    /// `courses leave` are unavailable.
    public init(
        engine: BeepbarEngine, database: SyncDatabase?, downloadsFolder: URL, logFile: URL?,
        moodle: @escaping @Sendable (MoodleSite) -> any AgentCLIMoodle = { WeBeepAPIClient(policy: $0.serverPolicy) },
        downloader: @escaping @Sendable (MoodleSite) -> RemoteDownloader = { RemoteDownloader(policy: $0.serverPolicy) },
        confirmationsChanged: (@Sendable () -> Void)? = nil,
        openPage: (@Sendable (URL) async -> Bool)? = nil,
        canConfirm: @escaping @Sendable () -> Bool = { true },
        enrolment: @escaping @Sendable (MoodleSite) -> any AgentCLIEnrolment = { WeBeepAPIClient(policy: $0.serverPolicy) },
        player: AgentCLIPlayer? = nil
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
                var configured: AgentCLIRoot?
                if let id = snapshot.settings.rootID, let path = snapshot.settings.rootPath {
                    configured = AgentCLIRoot(id: id, path: path)
                }
                return AgentCLIContext(
                    language: snapshot.language,
                    isAllowed: settings.value(AgentCLI.allowedSettingsKey) == .bool(true),
                    siteID: MoodleSite.site(id: snapshot.settings.moodleSite).id,
                    account: snapshot.account.state, accountEpoch: snapshot.account.accountEpoch,
                    root: snapshot.root.state == .authorized ? configured : nil,
                    configuredRootPath: snapshot.settings.rootPath, isFolderUnverified: snapshot.root.state == .unverified,
                    readOnlyRoot: snapshot.root.readOnlyUserID != nil ? configured : nil)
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
            saveUsage: {
                settings.set(.data($0), for: AgentCLI.usageSettingsKey)
                // A store that writes late must not lose a reservation to a quit.
                settings.flush()
            },
            logFile: logFile,
            selectCourse: { [weak engine] id, enabled, epoch, apply in
                await engine?.agentSelectCourse(id, enabled: enabled, accountEpoch: epoch, apply: apply) ?? (.state, false)
            },
            settings: { [weak engine] in engine?.snapshot().settings ?? EngineSettings() },
            changeSetting: { [weak engine] change, epoch, apply in
                await engine?.agentChangeSetting(change, accountEpoch: epoch, apply: apply) ?? (.state, false)
            },
            sync: AgentCLISyncHost(
                state: { [weak engine] in engine?.agentSyncState() ?? AgentCLISyncState() },
                start: { [weak engine] course, epoch in
                    await engine?.agentStartSync(courseID: course, accountEpoch: epoch) ?? .refused(.notReady)
                },
                cancel: { [weak engine] id, epoch in
                    guard let engine else { throw AgentCLIError.notReady }
                    try await engine.agentCancelSync(id, accountEpoch: epoch)
                },
                ended: { [weak engine] id in await engine?.agentAwaitRun(id) }),
            conflicts: { root in
                guard let database else { return [] }
                var found: [AgentCLIConflict] = []
                let conflicts = try await database.conflicts(rootID: root.id)
                // A conflict has no course of its own: the file's baseline knows it. All of them in one read.
                let baselines = conflicts.isEmpty ? [:] : try await database.baselines(rootID: root.id)
                for conflict in conflicts {
                    let course = baselines[conflict.remoteID]?.courseID
                    found.append(AgentCLIConflict(
                        id: conflict.id, courseID: course, path: conflict.relativePath.value, detectedAt: conflict.detectedAt))
                }
                return found
            },
            keepBoth: { [weak engine] id, epoch, dryRun in
                guard let engine else { throw AgentCLIError.notReady }
                return try await engine.agentKeepBoth(id, accountEpoch: epoch, dryRun: dryRun)
            },
            enrolmentHost: confirmationsChanged.flatMap { changed in
                openPage.map { openPage in
                    AgentCLIEnrolmentHost(
                        api: enrolment,
                        sleep: { try await clock.sleep(until: $0) },
                        confirmationsChanged: changed,
                        enrolled: { [weak engine] in _ = engine?.submit(.refreshCourses) },
                        openPage: openPage, isAvailable: canConfirm)
                }
            },
            loadJoined: {
                guard case .data(let data)? = settings.value(AgentCLI.joinedSettingsKey) else { return nil }
                return data
            },
            saveJoined: {
                settings.set(.data($0), for: AgentCLI.joinedSettingsKey)
                settings.flush()
            },
            recordings: { [weak engine] in engine.map { let now = $0.snapshot(); return (now.courses, now.recordings) } },
            player: player,
            openReadOnlyFolder: { [weak engine] in await engine?.openReadOnlyRoot() },
            checkFolder: { [weak engine] epoch in try await engine?.agentCheckFolder(accountEpoch: epoch) }))
    }
}

extension BeepbarEngine {
    /// `courses enable|disable` for the agent CLI: the rules of the menu (`setCourseEnabled`), with
    /// an answer. `changed` says whether the selection differs from what was asked; with `apply`
    /// false nothing is written.
    func agentSelectCourse(_ id: Int64, enabled: Bool, accountEpoch: UInt64, apply: Bool) async -> (EngineStatus, changed: Bool) {
        guard !state.isShutDown, state.account.accountEpoch == accountEpoch, state.courses.freshness == .current else {
            return (.state, false)
        }
        guard let course = state.courses.courses.first(where: { $0.id == id }) else { return (.notFound, false) }
        guard course.isEnabled != enabled else { return (.ok, false) }
        if let refusal = selectionRefusal(id) { return (refusal, false) }
        guard apply else { return (.ok, true) }
        let outcome = setCourseEnabled(id, enabled: enabled)
        if let rejection = outcome.rejection { return (rejection, false) }
        publish([.courses] + outcome.extra, rejection: nil)
        await awaitScopeWrites()
        return (state.courses.renameErrors[id] == CourseMessages.saveSelectionFailed ? .io : .ok, true)
    }
}
