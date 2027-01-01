import BeepbarCore
import BeepbarEngine
import Foundation

struct SavedCourseListRead { let snapshot: CourseListSnapshot? }

/// What the Terminal commands read of the app, and the one command they send.
@MainActor protocol TerminalHost: AnyObject {
    var accountState: AccountState { get }
    var hasStoredCredential: Bool { get }
    var courses: [RemoteCourseSummary] { get }
    var courseListFreshness: CourseListFreshness { get }
    var courseFolders: [Int64: String] { get }
    var enabledCourseIDs: Set<Int64> { get }
    var lastRunCourses: [RemoteCourseSummary] { get }
    var rootURL: URL? { get }
    var rootID: UUID? { get }
    var rootAuthorization: RootAuthorization { get }
    var selectedSite: MoodleSite { get }
    var syncState: AppSyncState { get }
    var dataSaverPause: DataSaverPause? { get }
    var activeOperationID: UUID? { get }
    var progressStore: SyncProgressStore { get }
    var automaticSyncEnabled: Bool { get }
    var lastSyncSummary: SyncCompletionSummary? { get }
    var conflicts: [ConflictRecord] { get }
    var remoteChanges: [RemoteChange] { get }
    var recoveryBlocked: Bool { get }
    var isLoadingCourses: Bool { get }
    var isFolderBusy: Bool { get }
    var menuQuitDrained: Bool { get }
    var database: SyncDatabase? { get }
    var lastRunEndGeneration: UInt64 { get }
    var engineHost: EngineHost { get }
    var recordingsIfCreated: RecordingsController? { get }
    var recordings: RecordingsController { get }
    func folder(for course: RemoteCourseSummary) -> String
    func waitForBootstrap() async
    func readSavedCourseList(site: MoodleSite, rootID: UUID) async -> SavedCourseListRead?
    func startTerminalSync()
}

/// Answers the Terminal commands of the running app. It keeps the runs of this app session, which
/// belong to one account and folder.
@MainActor final class TerminalService {
    unowned let host: any TerminalHost
    private var terminalRuns: [TerminalRun] = []
    private var terminalIdentityGeneration = 0

    init(host: any TerminalHost) {
        self.host = host
    }

    /// The account or the folder changed: its runs and any answer under way go.
    func forgetRuns() {
        terminalIdentityGeneration += 1
        terminalRuns.removeAll()
    }

    func record(_ run: TerminalRun) {
        terminalRuns.append(run)
        if terminalRuns.count > 32 { terminalRuns.removeFirst() }
    }

    /// The app is the only process allowed to observe or start an operation. Bootstrap and all
    /// admission checks run before the manual entry point claims the operation on the main actor.
    func response(_ arguments: [String]) async -> TerminalResponse {
        let owner = host
        defer { withExtendedLifetime(owner) {} }
        let command: TerminalCommand
        do {
            command = try TerminalCommand(arguments)
        } catch {
            // The original grammar keeps everything it accepts. Only forward forms owned by
            // the agent grammar so a refusal gives the usage for the right command (#838).
            if AgentCLI.isAgentOnly(arguments) { return await agentResponse(arguments) }
            var fields: [String: Any] = ["error": error.errorBody(language: .current)]
            if error.reason == .unknownCommand {
                fields["commands"] = TerminalCommand.syntax + AgentCLI.agentCommandSyntax
            }
            return TerminalOutput.success(fields, exitCode: 2)
        }
        if command.name == "capabilities" {
            let bundle = Bundle.main
            var fields: [String: Any] = [
                "version": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
                "build": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
                "commands": TerminalCommand.syntax, "agentCommands": AgentCLI.agentCommandSyntax,
                "agentAccess": host.engineHost.engine.snapshot().settings.agentAccess,
                "defaultLimit": 50, "maximumLimit": 200
            ]
            if let commit = bundle.object(forInfoDictionaryKey: "BeepBarCommit") as? String, !commit.isEmpty {
                fields["commit"] = commit
            }
            return TerminalOutput.success(fields)
        }
        await host.waitForBootstrap()
        if command.name == "status" { return TerminalOutput.success(terminalStatus()) }
        if command.name == "doctor" {
            var fields = terminalStatus()
            if let blocker = terminalSyncBlocker() {
                fields["ready"] = false
                fields["blocker"] = blocker.code
                fields["nextAction"] = blocker.message
            } else if host.isFolderBusy {
                // `sync` is left as it is: it reaches the start, which refuses with this same code.
                fields["ready"] = false
                fields["blocker"] = "unavailable"
                fields["nextAction"] = Self.notStarted
            } else {
                fields["ready"] = true
            }
            return TerminalOutput.success(fields)
        }
        if command.name == "sync" { return await terminalSync(wait: command.wait) }
        guard host.accountState == .connected, host.hasStoredCredential else {
            return TerminalOutput.error("sign_in_required", tr("Collega il tuo account in BeepBar per leggere i dati.", "Connect your account in BeepBar to read its data."))
        }
        if command.name == "runs" {
            let runs = terminalRuns.reversed().filter { command.id == nil || $0.id.uuidString == command.id }
            if command.id != nil, runs.isEmpty {
                return TerminalOutput.error("run_not_found", tr("Questa sincronizzazione non è nella cronologia disponibile per questo account e questa cartella.", "This run is outside the retained history for this account and folder."))
            }
            return TerminalOutput.page(runs.map(\.fields), command: command, fields: ["retention": "app_session"])
        }
        if command.name == "changes" {
            guard let anchor = terminalRuns.firstIndex(where: { $0.id.uuidString == command.id }) else {
                return TerminalOutput.error("run_not_found", tr("Questa sincronizzazione non è nella cronologia disponibile per questo account e questa cartella.", "This run is outside the retained history for this account and folder."))
            }
            let range = command.includeRun ? anchor..<(anchor + 1) : (anchor + 1)..<terminalRuns.count
            return TerminalRun.changes(Array(terminalRuns[range]), command: command)
        }
        let generation = terminalIdentityGeneration
        let response = await terminalCatalog(command)
        guard generation == terminalIdentityGeneration, host.accountState == .connected, host.hasStoredCredential else {
            return TerminalOutput.error("identity_changed", tr("L’account o la cartella dei materiali è cambiata. Riprova.", "The account or materials folder changed. Retry the query."))
        }
        return response
    }

    /// The engine parses, gates ("Allow agents") and answers these itself (#601).
    private func agentResponse(_ arguments: [String]) async -> TerminalResponse {
        // A quit under way has already stopped the engine, which would answer as if agents were off.
        guard !host.menuQuitDrained else {
            return TerminalOutput.error("shutting_down", tr("Attendi la chiusura di BeepBar e riprova.", "Wait for BeepBar to quit and retry."))
        }
        await host.waitForBootstrap()
        host.engineHost.agentPlayer = agentPlayer
        guard let cli = await host.engineHost.agentCLI() else {
            return TerminalOutput.error("database_unavailable", tr("Riapri BeepBar per riprovare a preparare lo stato locale.", "Reopen BeepBar to retry preparing local storage."))
        }
        let response = await cli.execute(arguments)
        return TerminalResponse(exitCode: response.exitCode, json: response.json)
    }

    /// The engine plays; creating the controller is what draws its playback, then the window comes forward.
    private var agentPlayer: AgentCLIPlayer {
        host.engineHost.engine.agentPlayer { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // The controller must know of the lecture the engine just started.
                await self.host.engineHost.settle()
                self.host.engineHost.applyCurrent()
                self.host.recordings.showAgentPlayback()
            }
        }
    }

    private static var notStarted: String { tr("BeepBar non ha potuto avviare la sincronizzazione.", "BeepBar could not start a sync.") }

    private func terminalSync(wait: Bool) async -> TerminalResponse {
        if let blocker = terminalSyncBlocker() {
            if blocker.code == "already_running", let activeOperationID = host.activeOperationID {
                return TerminalOutput.success(["outcome": "already_running", "runId": activeOperationID.uuidString], exitCode: 1)
            }
            return TerminalOutput.error(blocker.code, blocker.message)
        }
        let floor = host.lastRunEndGeneration
        host.startTerminalSync()
        await host.engineHost.settle()
        let started = host.engineHost.engine.snapshot()
        let sync = started.sync
        guard let operationID = sync.activeOperationID
                ?? sync.recentRuns.last(where: { $0.generation > floor && $0.trigger == .manual })?.operationID else {
            return TerminalOutput.error("unavailable", Self.notStarted)
        }
        if !wait { return TerminalOutput.success(["outcome": "started", "runId": operationID.uuidString]) }
        await host.engineHost.finishRun(operationID)
        // By ID alone (#823): the run itself may open the folder, which forgets older runs and changes
        // the identity this command started under. A new account or folder empties the list, and a
        // superseded run records nothing, so an entry with this ID is this run's own result.
        // The history is of one folder, so a run on a folder that never got an ID is not in it: the
        // engine still has how it ended (#855).
        let recorded = terminalRuns.first { $0.id == operationID }
        let ended = host.engineHost.engine.snapshot()
        let end = Self.runEnd(operationID, in: ended, startedIn: started)
        if end?.outcome == .unconfigured, let refusal = Self.folderRefusal(ended.root.state) {
            return TerminalOutput.success(["error": ["code": refusal.code, "message": refusal.message],
                                           "runId": operationID.uuidString], exitCode: 1)
        }
        let run = recorded
            ?? end.map { TerminalRun(id: operationID, end: SyncRuns.materialsEnd($0.outcome), summary: $0.summary, pendingChoiceCount: $0.pendingChoiceCount) }
            ?? TerminalRun(id: operationID, end: .superseded, summary: nil)
        return TerminalOutput.success(run.fields, exitCode: run.exitCode)
    }

    /// How the run ended, unless the account or the folder it started under is no longer the one here.
    /// By path: a folder can get its ID during the run.
    static func runEnd(_ id: UUID, in ended: EngineSnapshot, startedIn started: EngineSnapshot) -> RunEnd? {
        guard ended.account.accountEpoch == started.account.accountEpoch,
              ended.settings.rootPath == started.settings.rootPath else { return nil }
        return ended.sync.recentRuns.last { $0.operationID == id }
    }

    /// Why no sync can use the folder; nil for one that a sync can at least try to open.
    private static func folderRefusal(_ authorization: RootAuthorization) -> (code: String, message: String)? {
        let chooseFolder = BilingualText("Scegli una cartella dei materiali in BeepBar.", "Choose a materials folder in BeepBar.")
        guard authorization != .noRoot else { return ("folder_required", chooseFolder.text) }
        guard authorization.mayBeUsable else {
            return ("folder_not_authorized", authorization.ownershipMessage?.text ?? chooseFolder.text)
        }
        return nil
    }

    private func terminalSyncBlocker() -> (code: String, message: String)? {
        guard !host.menuQuitDrained else { return ("shutting_down", tr("Attendi la chiusura di BeepBar e riprova.", "Wait for BeepBar to quit and retry.")) }
        guard host.accountState != .expired else { return ("sign_in_expired", tr("Accedi di nuovo in BeepBar.", "Sign in again in BeepBar.")) }
        guard host.accountState == .connected, host.hasStoredCredential else { return ("sign_in_required", tr("Collega il tuo account in BeepBar.", "Connect your account in BeepBar.")) }
        guard !host.recoveryBlocked else { return ("recovery_required", tr("Apri BeepBar per riprovare il recupero locale.", "Open BeepBar to retry local recovery.")) }
        // Match engine admission (#838). An unverified folder may not have an ID yet, and
        // the app hides the URL of an unreachable folder that the engine can still retry.
        if let refusal = Self.folderRefusal(host.rootAuthorization) { return refusal }
        guard host.database != nil else { return ("database_unavailable", tr("Riapri BeepBar per riprovare a preparare lo stato locale.", "Reopen BeepBar to retry preparing local storage.")) }
        guard host.activeOperationID == nil else { return ("already_running", tr("Attendi il termine della sincronizzazione in corso.", "Wait for the active sync.")) }
        guard !host.isLoadingCourses else { return ("courses_loading", tr("Attendi che BeepBar finisca di caricare i corsi.", "Wait for BeepBar to finish loading courses.")) }
        guard !host.enabledCourseIDs.isEmpty,
              host.courseListFreshness != .current || host.courses.contains(where: { host.enabledCourseIDs.contains($0.id) }) else {
            return ("no_selected_courses", tr("Attiva un corso in BeepBar.", "Enable a course in BeepBar."))
        }
        return nil
    }

    private func terminalStatus() -> [String: Any] {
        let state: String
        switch host.syncState {
        case .starting: state = "starting"
        case .loginRequired: state = "signed_out"
        case .needsFolder: state = "folder_required"
        case .readyUnchecked: state = "idle"
        case .checking: state = "checking"
        case .syncing: state = "syncing"
        case .cancelling: state = "cancelling"
        case .synced: state = "idle"
        case .conflicts: state = "conflicts"
        case .partial: state = "partial"
        case .failed: state = "failed"
        case .recoveryBlocked: state = "recovery_required"
        }
        var fields: [String: Any] = ["state": host.dataSaverPause == nil ? state : "paused", "message": host.syncState.detail,
                                      "account": host.accountState == .connected ? "connected" : host.accountState == .expired ? "expired" : "signed_out",
                                      // Whether a folder was chosen: the app hides the URL of one that is
                                      // unreachable, and `folderState` says what is wrong with it (#854).
                                      "folderConfigured": host.rootAuthorization != .noRoot,
                                      "folderState": host.rootAuthorization.terminalState,
                                      "automaticSyncEnabled": host.automaticSyncEnabled]
        if let pause = host.dataSaverPause { fields["pauseReason"] = TerminalRun.pauseReason(pause) }
        if let activeOperationID = host.activeOperationID {
            fields["activeRunId"] = activeOperationID.uuidString
            if state != "syncing", state != "cancelling" { fields["state"] = "checking" }
        }
        if host.syncState == .syncing || host.syncState == .cancelling {
            let progress = host.progressStore.progress
            fields["progress"] = ["completed": progress.completed, "total": progress.total,
                                  "installed": progress.installed, "conflicts": progress.conflicts, "failures": progress.failures]
        }
        if case .failed(let failure) = host.syncState {
            fields["failureReason"] = switch failure {
            case .authenticationExpired: "sign_in_expired"
            case .connectivity: "offline"
            case .serviceUnavailable: "service_unavailable"
            case .incompatibleResponse: "incompatible_response"
            case .credentialUnavailable: "credential_unavailable"
            case .partialSync: "partial_sync"
            case .local: "local_failure"
            }
        }
        if host.accountState == .connected {
            if let run = terminalRuns.last { fields["lastRun"] = run.fields }
            else if let summary = host.lastSyncSummary {
                fields["lastRun"] = ["finishedAt": TerminalOutput.date(summary.completedAt),
                                     "outcome": summary.failures > 0 || summary.conflicts > 0 ? "completed_with_issues" : "completed",
                                     "counts": TerminalRun.counts(summary)] as [String: Any]
            }
            fields["pendingChoiceCount"] = host.conflicts.count + host.remoteChanges.count
        }
        return fields
    }

    func terminalPendingChoices() async throws -> (conflicts: [ConflictRecord], changes: [RemoteChange]) {
        guard host.accountState == .connected, host.hasStoredCredential, !host.recoveryBlocked else { throw SyncDatabaseError.open }
        let generation = terminalIdentityGeneration
        // The engine says whose folder this is, not `rootID`, which follows the settings and outlives
        // a change of account (#918 R01). Asked again after the read, which may span that change.
        guard let database = host.database, let rootID = host.rootID,
              await host.engineHost.engine.listableRootID() == rootID else { throw SyncDatabaseError.open }
        let result = try await PendingChoiceRecords.read(database, rootID: rootID)
        guard await host.engineHost.engine.listableRootID() == rootID,
              generation == terminalIdentityGeneration, host.accountState == .connected,
              host.hasStoredCredential, !host.recoveryBlocked else { throw SyncDatabaseError.open }
        return result
    }

    func terminalCourseSnapshot() async -> (courses: [RemoteCourseSummary], freshness: CourseListFreshness, folders: [Int64: String]) {
        let unavailable: ([RemoteCourseSummary], CourseListFreshness, [Int64: String]) = ([], .unknown, [:])
        guard host.accountState == .connected, host.hasStoredCredential else { return unavailable }
        if host.courseListFreshness != .unknown { return (host.courses, host.courseListFreshness, host.courseFolders) }
        if !host.lastRunCourses.isEmpty { return (host.lastRunCourses, .current, host.courseFolders) }
        guard let rootID = host.rootID, let database = host.database else { return unavailable }
        let generation = terminalIdentityGeneration
        let site = host.selectedSite
        guard let read = await host.readSavedCourseList(site: site, rootID: rootID) else { return unavailable }
        let snapshot = read.snapshot
        // Saved folder names are the folder owner's, not those of whoever is signed in (#918 R01).
        // The course list above is this account's own, so it is still answered.
        let listable = await host.engineHost.engine.listableRootID() == rootID
        let scopes = listable ? try? await database.scopes(rootID: rootID) : []
        guard terminalIdentityGeneration == generation, host.selectedSite == site, host.rootID == rootID,
              host.accountState == .connected, host.hasStoredCredential else { return unavailable }
        if host.courseListFreshness != .unknown { return (host.courses, host.courseListFreshness, host.courseFolders) }
        if !host.lastRunCourses.isEmpty { return (host.lastRunCourses, .current, host.courseFolders) }
        guard let snapshot, let scopes else { return unavailable }
        let savedFolders = Dictionary(scopes.filter { !$0.localFolder.isEmpty }.map { ($0.courseID, $0.localFolder) },
                                      uniquingKeysWith: { first, _ in first })
        let folders = CourseFolders.defaultFolders(for: snapshot.summaries, saved: savedFolders).merging(savedFolders) { _, saved in saved }
        return (snapshot.summaries, .saved(snapshot.savedAt), folders)
    }
}

private extension RootAuthorization {
    /// Stable CLI values independent of Swift case names and localized folder messages (#838).
    var terminalState: String {
        switch self {
        case .noRoot: "no_root"
        case .unverified: "unverified"
        case .authorized: "authorized"
        case .needsConfirmation: "needs_confirmation"
        case .differentOwner: "different_owner"
        case .conflictingEvidence: "conflicting_evidence"
        case .unusable: "unusable"
        case .unavailable: "unavailable"
        }
    }
}
