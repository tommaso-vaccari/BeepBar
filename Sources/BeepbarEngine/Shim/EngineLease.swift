// The engine slot outlives `destroy` for as long as anything can still write the data directory (#463).
// Engine tasks capture the adapters they write through (settings, course scopes, root access, sync runner,
// saved course list), so each adapter holds the slot's lease: the slot frees when the last one is gone.

import BeepbarCore
import Foundation

/// Releases the slot when its last holder lets go. Holds nothing but the slot, so it cannot form a cycle.
package final class EngineSlotLease: Sendable {
    private let slot: EngineSlot

    package init(_ slot: EngineSlot) { self.slot = slot }

    deinit { slot.release() }
}

/// A resource and the lease. The resource is let go first, so its files are closed before the slot frees
/// (Swift destroys stored properties only after `deinit` returns, in no promised order).
package final class Leased<Value: Sendable>: @unchecked Sendable {
    /// One element until `deinit`; an array only so it can be emptied there.
    private var held: [Value]
    private let lease: EngineSlotLease

    package init(_ value: Value, _ lease: EngineSlotLease) {
        held = [value]
        self.lease = lease
    }

    var value: Value { held[0] }

    deinit { held.removeAll() }
}

/// The settings store writes through this, its last write included (its `deinit` runs before its
/// properties are released).
final class LeasedSettingsFile: SettingsFile {
    private let file: Leased<any SettingsFile>

    init(_ file: any SettingsFile, _ lease: EngineSlotLease) { self.file = Leased(file, lease) }

    func read() throws -> Data? { try file.value.read() }
    func replace(with data: Data) throws { try file.value.replace(with: data) }
    func moveAsideCorrupt() throws { try file.value.moveAsideCorrupt() }
    func removeSetAside() throws { try file.value.removeSetAside() }
}

struct LeasedCourseScopes: CourseScopeStore {
    let store: Leased<any CourseScopeStore>

    func adoptRoot(_ root: AccessibleRoot) async throws -> UUID { try await store.value.adoptRoot(root) }
    func recoverRoot(rootID: UUID, rootPath: String) async throws -> Bool {
        try await store.value.recoverRoot(rootID: rootID, rootPath: rootPath)
    }
    func scopes(rootID: UUID) async throws -> [SyncScope] { try await store.value.scopes(rootID: rootID) }
    func upsertScope(_ scope: SyncScope) async throws { try await store.value.upsertScope(scope) }
    func disableScopes(rootID: UUID) async throws { try await store.value.disableScopes(rootID: rootID) }
    func renameFolder(rootPath: String, rootID: UUID, courseID: Int64, from: String, to: String) async throws {
        try await store.value.renameFolder(rootPath: rootPath, rootID: rootID, courseID: courseID, from: from, to: to)
    }
    func hasPendingFolderRename(rootID: UUID) async -> Bool { await store.value.hasPendingFolderRename(rootID: rootID) }
    func hasPendingRecovery(rootID: UUID) async throws -> Bool { try await store.value.hasPendingRecovery(rootID: rootID) }
    func canonicalRoot(for root: AccessibleRoot) async throws -> AccessibleRoot { try await store.value.canonicalRoot(for: root) }
    func classifyRoot(_ root: AccessibleRoot, owner: SyncRootOwner?) async throws -> SyncRootAccess {
        try await store.value.classifyRoot(root, owner: owner)
    }
    func rootID(rootPath: String) async throws -> UUID? { try await store.value.rootID(rootPath: rootPath) }
    func rootOwner(rootID: UUID) async throws -> SyncRootOwner? { try await store.value.rootOwner(rootID: rootID) }
    func createOwnedRoot(
        _ root: AccessibleRoot, owner: SyncRootOwner, requireEmpty: Bool, stillValid: @Sendable () async -> Bool
    ) async throws -> UUID? {
        try await store.value.createOwnedRoot(root, owner: owner, requireEmpty: requireEmpty, stillValid: stillValid)
    }
    func bindRoot(id: UUID, owner: SyncRootOwner, stillValid: @Sendable () async -> Bool) async throws -> SyncRootAccess? {
        try await store.value.bindRoot(id: id, owner: owner, stillValid: stillValid)
    }
}

struct LeasedRootAccess: RootAccess {
    let access: Leased<any RootAccess>

    func resolve(pickedPath: String) async throws -> AccessibleRoot { try await access.value.resolve(pickedPath: pickedPath) }
}

struct LeasedMaterials: MaterialsStore {
    let store: Leased<any MaterialsStore>

    func listing(courseID: Int64, rootID: UUID, rootPath: String) async throws -> MaterialsListing {
        try await store.value.listing(courseID: courseID, rootID: rootID, rootPath: rootPath)
    }
    func perform(_ action: MaterialsAction, rootID: UUID, rootPath: String) async throws -> MaterialsUndo? {
        try await store.value.perform(action, rootID: rootID, rootPath: rootPath)
    }
}

struct LeasedCourseFolders: CourseFolderStore {
    let store: Leased<any CourseFolderStore>

    func contents(courseID: Int64, token: String) async throws -> RemoteCourseContents { try await store.value.contents(courseID: courseID, token: token) }
    func layout(courseID: Int64, rootID: UUID) async throws -> CourseLayout { try await store.value.layout(courseID: courseID, rootID: rootID) }
    func preview(
        _ layout: CourseLayout, courseID: Int64, folder: String, contents: RemoteCourseContents, moveEditedFiles: Bool,
        rootID: UUID, rootPath: String, check: @escaping Check
    ) async throws -> CourseLayoutPreview {
        try await store.value.preview(
            layout, courseID: courseID, folder: folder, contents: contents, moveEditedFiles: moveEditedFiles, rootID: rootID, rootPath: rootPath, check: check)
    }
    func apply(
        _ plan: CourseLayoutPreview, folder: String, token: String, rootPath: String,
        check: @escaping Check, admit: @escaping Check, progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws {
        try await store.value.apply(plan, folder: folder, token: token, rootPath: rootPath, check: check, admit: admit, progress: progress)
    }
    func moduleRules(courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws -> [ModulePathRuleRow] {
        try await store.value.moduleRules(courseID: courseID, token: token, rootID: rootID, rootPath: rootPath)
    }
    func previewModule(
        _ moduleID: Int64, rule: String?, courseID: Int64, folder: String, token: String, rootID: UUID, rootPath: String
    ) async throws -> ModuleMovePreview {
        try await store.value.previewModule(moduleID, rule: rule, courseID: courseID, folder: folder, token: token, rootID: rootID, rootPath: rootPath)
    }
    func applyModule(_ plan: ModuleMovePreview, folder: String, token: String, rootPath: String) async throws {
        try await store.value.applyModule(plan, folder: folder, token: token, rootPath: rootPath)
    }
    func deleteModuleRule(_ moduleID: Int64, courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws {
        try await store.value.deleteModuleRule(moduleID, courseID: courseID, token: token, rootID: rootID, rootPath: rootPath)
    }
    func hasPendingModuleMoves(rootID: UUID) async -> Bool { await store.value.hasPendingModuleMoves(rootID: rootID) }
}

struct LeasedSyncRunner: SyncRunner {
    let runner: Leased<any SyncRunner>

    func prepare() async throws { try await runner.value.prepare() }
    func synchronize(
        _ request: SyncRunRequest, links: @escaping LinkSink, progress: @escaping @Sendable (SyncProgress) async -> Void
    ) async throws -> SyncProgress {
        try await runner.value.synchronize(request, links: links, progress: progress)
    }
    func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts { try await runner.value.pendingChoices(rootID: rootID) }
    func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws {
        try await runner.value.acknowledgeExcludedUpdates(updates, rootID: rootID)
    }
    func resolveConflict(id: UUID, resolution: ConflictResolution, rootPath: String) async throws -> Bool {
        try await runner.value.resolveConflict(id: id, resolution: resolution, rootPath: rootPath)
    }
    func resolveChange(id: UUID, action: RemoteChangeAction, rootID: UUID, rootPath: String) async throws -> RemoteChangeOutcome {
        try await runner.value.resolveChange(id: id, action: action, rootID: rootID, rootPath: rootPath)
    }
    func keepBoth(conflictID: UUID, rootID: UUID, owner: SyncRootOwner, rootPath: String, dryRun: Bool) async throws -> KeepBothResult {
        try await runner.value.keepBoth(conflictID: conflictID, rootID: rootID, owner: owner, rootPath: rootPath, dryRun: dryRun)
    }
    func recover(rootID: UUID, rootPath: String) async throws -> [SyncScope] { try await runner.value.recover(rootID: rootID, rootPath: rootPath) }
    func hasPendingModuleMoves(rootID: UUID) async -> Bool { await runner.value.hasPendingModuleMoves(rootID: rootID) }
    func abandonPendingModuleMoves(rootID: UUID, rootPath: String) async throws {
        try await runner.value.abandonPendingModuleMoves(rootID: rootID, rootPath: rootPath)
    }
}

extension RecordingsPlatform {
    /// The stores keep these closures as long as they can write, and the closures keep the lease.
    fileprivate func leased(by lease: EngineSlotLease) -> RecordingsPlatform {
        var platform = self
        let (session, listings, directory) = (session, listings, historyDirectory)
        platform.session.save = { data, newSignIn in try withExtendedLifetime(lease) { try session.save(data, newSignIn) } }
        platform.session.delete = { try withExtendedLifetime(lease) { try session.delete() } }
        platform.listings.save = { data in try withExtendedLifetime(lease) { try listings.save(data) } }
        platform.listings.delete = { try withExtendedLifetime(lease) { try listings.delete() } }
        platform.historyDirectory = { try withExtendedLifetime(lease) { try directory() } }
        return platform
    }
}

/// What an engine is built from, unleased. Tests pass fakes; `production` is the real one.
package struct EngineEnvironment: Sendable {
    package var clock: any EngineClock
    package var log: any EngineLog
    package var network: any NetworkStatus
    package var power: any PowerStatus
    package var credentials: any CredentialStore
    package var settingsFile: any SettingsFile
    package var accountValidator: @Sendable (MoodleSite) -> any AccountValidator
    package var courseAPI: @Sendable (MoodleSite) -> any CourseListAPI
    package var courseListDirectory: @Sendable () throws -> URL
    package var courseScopes: any CourseScopeStore
    package var rootAccess: any RootAccess
    package var syncRunner: @Sendable (MoodleSite) -> any SyncRunner
    /// Shares the runner's gate; nil: the file commands are unsupported.
    package var materials: (any MaterialsStore)?
    /// Shares the runner's gate; nil: the organize commands are unsupported.
    package var courseFolders: (@Sendable (MoodleSite) -> any CourseFolderStore)?
    /// The sync database behind `courseScopes`, which the agent CLI reads and never writes.
    package var database: SyncDatabase?
    /// Over the host's browser; nil: the recordings are unsupported.
    package var recordings: (@Sendable (HostedPages) -> RecordingsPlatform)?
    /// The site as the agent CLI reads it, its files, and the one write it makes there.
    package var agentMoodle: @Sendable (MoodleSite) -> any AgentCLIMoodle = { WeBeepAPIClient(policy: $0.serverPolicy) }
    package var agentDownloader: @Sendable (MoodleSite) -> RemoteDownloader = { RemoteDownloader(policy: $0.serverPolicy) }
    package var agentEnrolment: @Sendable (MoodleSite) -> any AgentCLIEnrolment = { WeBeepAPIClient(policy: $0.serverPolicy) }

    package init(
        clock: any EngineClock, log: any EngineLog, network: any NetworkStatus, power: any PowerStatus, credentials: any CredentialStore, settingsFile: any SettingsFile, accountValidator: @escaping @Sendable (MoodleSite) -> any AccountValidator, courseAPI: @escaping @Sendable (MoodleSite) -> any CourseListAPI, courseListDirectory: @escaping @Sendable () throws -> URL, courseScopes: any CourseScopeStore, rootAccess: any RootAccess, syncRunner: @escaping @Sendable (MoodleSite) -> any SyncRunner,
        materials: (any MaterialsStore)? = nil, courseFolders: (@Sendable (MoodleSite) -> any CourseFolderStore)? = nil, database: SyncDatabase? = nil,
        recordings: (@Sendable (HostedPages) -> RecordingsPlatform)? = nil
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
        self.materials = materials
        self.courseFolders = courseFolders
        self.database = database
        self.recordings = recordings
    }

    /// The engine's platform, with `lease` held by everything that writes the data directory.
    package func platform(leasedBy lease: EngineSlotLease, pages: HostedPages = HostedPages()) -> EnginePlatform {
        let runner = Leased(syncRunner, lease)
        let directory = courseListDirectory
        var folders: (@Sendable (MoodleSite) -> any CourseFolderStore)?
        if let courseFolders { folders = { LeasedCourseFolders(store: Leased(courseFolders($0), lease)) } }
        return EnginePlatform(
            clock: clock, settings: JSONSettingsStore(file: LeasedSettingsFile(settingsFile, lease), clock: clock, log: log),
            credentials: credentials, network: network, power: power, log: log,
            accountValidator: accountValidator, courseAPI: courseAPI,
            // The closure is a stored property of the store, so the lease lives as long as the store,
            // which every list read and write holds until it has finished.
            courseListCache: CourseListSnapshotStore { try withExtendedLifetime(lease) { try directory() } },
            courseScopes: LeasedCourseScopes(store: Leased(courseScopes, lease)),
            rootAccess: LeasedRootAccess(access: Leased(rootAccess, lease)),
            syncRunner: { LeasedSyncRunner(runner: Leased(runner.value($0), lease)) },
            materials: materials.map { LeasedMaterials(store: Leased($0, lease)) },
            courseFolders: folders, recordings: recordings.map { $0(pages).leased(by: lease) })
    }
}

/// Why `create` returned NULL. `EngineStatus` is not an `Error`, so `Result` needs this wrapper.
package struct EngineCreateError: Error {
    package let status: EngineStatus
    package init(_ status: EngineStatus) { self.status = status }
}

/// Builds engines for the C ABI. Parsing `config_json` and the production environment are in the shim.
package enum EngineFactory {
    /// The engine's one observer under the C ABI: every event goes to the host's, and `.account`
    /// also says that the account may have changed.
    package static func forwarding(
        to gate: EngineObserverGate, accountChanged: @escaping @Sendable () -> Void
    ) -> @Sendable (EngineEvent, UInt64) -> Void {
        { event, generation in
            if event == .account { accountChanged() }
            gate.deliver(event, generation)
        }
    }

    /// The path as the user knows it: with backslashes on Windows, where `URL.path` has slashes.
    private static func shownPath(_ folder: URL) -> String {
#if os(Windows)
        folder.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? folder.path }.replacingOccurrences(of: "/", with: "\\")
#else
        folder.path
#endif
    }

    /// Claims `slot`, builds the environment and starts the engine. A failure releases the slot: the lease
    /// goes out of scope. `environment` throwing is a data directory or database that cannot be used (E_IO).
    package static func make(
        language: AppLanguage, slot: EngineSlot, downloadsFolder: URL? = nil, logFile: URL? = nil,
        environment: () throws -> EngineEnvironment
    ) -> Result<EngineHandle, EngineCreateError> {
        guard slot.claim() else { return .failure(EngineCreateError(.busy)) }
        let lease = EngineSlotLease(slot)
        guard let environment = try? environment() else { return .failure(EngineCreateError(.io)) }
        let pages = HostedPages()
        let downloads = downloadsFolder ?? FileManager.default.temporaryDirectory.appendingPathComponent("BeepBar", isDirectory: true)
        let config = EngineConfig(language: language, agentDownloadsDefault: shownPath(downloads))
        let engine = BeepbarEngine(config: config, platform: environment.platform(leasedBy: lease, pages: pages))
        let gate = EngineObserverGate()
        let enrolment = HostedEnrolment()
        let player = engine.agentPlayer { gate.askForPlayer() }
        // It holds the leased settings, so the slot stays claimed while a command still runs.
        let cli = AgentCLI(
            engine: engine, database: environment.database,
            downloadsFolder: downloads,
            logFile: logFile, moodle: environment.agentMoodle, downloader: environment.agentDownloader,
            confirmationsChanged: { enrolment.refresh() }, openPage: { await enrolment.openPage($0) },
            canConfirm: { enrolment.isAttached }, enrolment: environment.agentEnrolment,
            player: { id, at, accountEpoch in
                guard gate.hasObserver else { throw AgentCLIError.playerUnavailable }
                return try await player(id, at, accountEpoch)
            })
        enrolment.serve(cli)
        // Weak: the CLI holds the leased settings, which must not live as long as the engine's observer.
        let forward = forwarding(to: gate) { [weak cli] in Task { await cli?.accountChanged() } }
        engine.setObserver { event, generation in
            if event == .settings { enrolment.recheck() }
            forward(event, generation)
        }
        let bridge = AgentCLIBridge(cli: cli, gate: gate) { [weak engine] in engine?.snapshot().language ?? language }
        return .success(EngineHandle(
            engine: engine, gate: gate, cli: bridge, pages: pages, enrolment: enrolment,
            hostNetwork: environment.network as? HostNetworkStatus, hostPower: environment.power as? HostPowerStatus))
    }
}
