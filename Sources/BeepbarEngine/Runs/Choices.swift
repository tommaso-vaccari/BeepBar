import BeepbarCore
import Foundation

// The pending-choices slice (#459): conflicts and remote changes waiting for the user, their
// resolution and the recovery retry, ported from `WeBeepAuthenticationController`
// (`reloadPendingChoices`, `loadPendingChoices`, both `resolve(...)`, `retryRecovery`,
// `recoverAndReload`, `refreshPendingModuleMoves`, `abandonPendingModuleMoves`). Everything here runs
// on the engine actor; Core is awaited by one task per command, which re-checks `choiceIsLive`
// (the command's serial and the account, root and site it started under) after every suspension.
// Choices belong to an account and a root: both retire them (`purgeChoices`).

public enum PendingChoiceKind: String, Sendable, Equatable {
    case conflict, remoteRemoved, remoteMoved, remoteReuploaded
}

/// One entry of `PENDING_CHOICES`. `options` are the raw values of `ConflictResolution` and
/// `RemoteChangeAction`; the `option` of `.resolveChoice` is an index into them.
public struct PendingChoice: Sendable, Equatable {
    public var id: String
    public var kind: PendingChoiceKind
    public var courseID: Int64?
    public var path: String
    public var detectedAt: Date
    public var isLocallyModified: Bool
    public var options: [String]
    /// The Moodle file the choice is about; with the two paths below, what `beepbar conflicts` prints,
    /// so the host does not read the database again for them (#918, step 2.1).
    public var remoteID: String
    /// `.conflict` only: where the downloaded copy waits.
    public var incomingPath: String?
    /// `.remoteMoved` and `.remoteReuploaded`: where Moodle now has the file.
    public var targetPath: String?

    public init(id: String, kind: PendingChoiceKind, courseID: Int64? = nil, path: String, detectedAt: Date, isLocallyModified: Bool = true, options: [String], remoteID: String = "", incomingPath: String? = nil, targetPath: String? = nil) {
        self.remoteID = remoteID; self.incomingPath = incomingPath; self.targetPath = targetPath
        self.id = id; self.kind = kind; self.courseID = courseID; self.path = path; self.detectedAt = detectedAt
        self.isLocallyModified = isLocallyModified; self.options = options
    }

    /// Ids come from the database identity of the conflict or the change, never from a position,
    /// so a choice keeps its id across reads (a change the next sync still finds keeps its row).
    public static func conflictID(_ id: UUID) -> String { "conflict-" + id.uuidString.lowercased() }
    public static func changeID(_ id: UUID) -> String { "change-" + id.uuidString.lowercased() }

    enum Target { case conflict(UUID), change(UUID) }

    var target: Target? {
        if id.hasPrefix("conflict-"), let uuid = UUID(uuidString: String(id.dropFirst(9))) { return .conflict(uuid) }
        if id.hasPrefix("change-"), let uuid = UUID(uuidString: String(id.dropFirst(7))) { return .change(uuid) }
        return nil
    }
}

/// The `PENDING_CHOICES` model's state, plus what the recovery commands show.
public struct ChoicesSnapshot: Sendable, Equatable {
    /// Conflicts and remote changes waiting for a choice, in `detectedAt` order.
    public internal(set) var items: [PendingChoice] = []
    /// The choice being resolved (4.0.x `resolvingConflictID` / `resolvingRemoteChangeID`).
    public internal(set) var resolvingID: String?
    /// A recovery retry or the abandoning of module moves is running (phase `.starting` meanwhile).
    public internal(set) var isRecovering = false
    /// Interrupted module moves recovery could not finish (4.0.x `hasPendingModuleMoves`): the host offers
    /// `.abandonPendingMoves` only while the folder is blocked and this is set.
    public internal(set) var hasPendingModuleMoves = false
    /// What the last resolution left to say (4.0.x `conflictChoiceFeedback`); cleared by the next one.
    public internal(set) var feedback: BilingualText?

    var isBusy: Bool { resolvingID != nil || isRecovering }
}

/// Engine-private bookkeeping of the slice; none of it is published.
struct ChoiceRuntime {
    /// Bumped by a choice command, a new sync run or retirement of the current identity.
    /// Reads started before that work must not publish after it completes.
    var serial: UInt64 = 0
    /// Retained until the worker returns, even if its account or root has been retired.
    var task: Task<Void, Never>?
    /// The read of the persisted choices, or of the saved result, that follows a run without a result. It refuses nothing: a
    /// newer run or choice makes it stale.
    var reload: Task<Void, Never>?
}

extension SyncCopy {
    static let conflictChanged = BilingualText(
        "Il file locale è cambiato nel frattempo: conflitto lasciato aperto.", "The local file changed in the meantime: the conflict was left open.")
    static let conflictFailed = BilingualText(
        "Impossibile completare la risoluzione del conflitto. Controlla il file e aggiorna prima di riprovare.",
        "Couldn't finish resolving this conflict. Check the file and refresh before retrying.")
    static let changeFailed = BilingualText(
        "Impossibile completare la scelta. Nessun file è stato sovrascritto o cancellato definitivamente.",
        "Couldn't carry out the choice. No file was overwritten or permanently deleted.")
}

extension BeepbarEngine {
    func choiceIsLive(_ serial: UInt64, _ stamp: CourseStamp) -> Bool { serial == choiceRuntime.serial && isCurrent(stamp) }

    /// Clears choices on sign-out, account replacement or a root change. The old worker
    /// keeps its slot until Core has returned and released the folder lease.
    func purgeChoices() {
        choiceRuntime.serial += 1
        state.choices = ChoicesSnapshot()
    }

    /// 4.0.x `pendingChoicesState`: a passive refresh changes only resting conflict states.
    static func phase(_ phase: EngineSyncState, conflicts count: Int) -> EngineSyncState? {
        guard count > 0 else { return nil }
        switch phase {
        case .synced(let summary): return .conflicts(count, summary)
        case .conflicts(_, let summary): return .conflicts(count, summary)
        case .readyUnchecked: return .conflicts(count, nil)
        default: return nil
        }
    }

    // MARK: Reloads

    /// A login purged the choices, but the folder's are still in the database. They are read once the
    /// old account's resolution and superseded run have returned: until then either can still change them.
    func restoreChoicesAfterLogin() async {
        await choiceRuntime.task?.value
        await runtime.retiredTask?.value
        // The purge also cleared the flag that offers `.abandonPendingMoves`; a blocked folder restores nothing.
        refreshModuleMoves()
        await restoreSyncResult()
    }

    /// A run that ended without a result may have recorded choices, and its start discarded any read in
    /// flight. A task of its own: a cancelled run's task would cancel the read too.
    func reloadChoicesAfterRun() {
        guard state.account.state != .notConnected, !state.courses.recoveryBlocked,
              let runner = platform.syncRunner?(courseSite), let rootID = authorizedRoot?.id else { return }
        let serial = choiceRuntime.serial
        let stamp = courseStamp
        intake.beginWork()
        choiceRuntime.reload = Task { [weak self, intake] in
            defer { intake.endWork() }
            let loaded: Result<PendingChoiceCounts, any Error>
            do { loaded = .success(try await runner.pendingChoices(rootID: rootID)) } catch { loaded = .failure(error) }
            await self?.finishReload(loaded, serial: serial, stamp: stamp)
        }
    }

    /// Reads the saved result in a task of its own, tracked as `reload`. The snapshot already says the
    /// work is over, so the slot that refuses commands (`task`) must be free: read inside it, a sync
    /// started at that moment was refused as busy.
    func restoreInBackground(_ restore: @escaping @Sendable (isolated BeepbarEngine) async -> Void) {
        intake.beginWork()
        choiceRuntime.reload = Task { [weak self, intake] in
            defer { intake.endWork() }
            if let self { await restore(self) }
        }
    }

    /// The run's failure stays on screen; only a resting state counts the conflicts, as in 4.0.x.
    private func finishReload(_ loaded: Result<PendingChoiceCounts, any Error>, serial: UInt64, stamp: CourseStamp) async {
        guard choiceIsLive(serial, stamp), !state.courses.recoveryBlocked else { return }
        guard case .success(let counts) = loaded else {
            platform.log.log(.error, "pending choices not read after a run without a result")
            return
        }
        let before = state
        state.choices.items = counts.choices
        if let next = Self.phase(state.sync.phase, conflicts: counts.conflicts) { state.sync.phase = next }
        if state.sync != before.sync {
            publish([.syncStatus], rejection: nil)
        } else if state.choices != before.choices {
            publish([.status], rejection: nil)
        }
        if counts.conflicts == 0, case .conflicts = state.sync.phase { await restoreSyncResult() }
    }

    // MARK: `conflicts resolve` (agent CLI, #603)

    /// Keep-both behind the gates of `.resolveChoice`. It counts as a resolution while it runs, so
    /// no run, root change or other choice starts meanwhile, and the pending choices are read
    /// again when it ends. With `dryRun` nothing is taken or published.
    func agentKeepBoth(_ id: UUID, accountEpoch: UInt64, dryRun: Bool) async throws -> KeepBothResult {
        // It does not come through `submit`: a quit or a folder change already accepted there refuses it here.
        guard !state.isShutDown, !intake.isClosing, state.account.accountEpoch == accountEpoch else { throw AgentCLIError.stateChanged }
        guard !rootChange.isPending else { throw AgentCLIError.busy }
        guard !state.courses.recoveryBlocked else { throw AgentCLIError.notReady }
        guard !state.sync.isActive, choiceRuntime.task == nil, !courseRuntime.adoptingRoot,
              !state.courses.isLoading, state.courses.renamingCourseID == nil else { throw AgentCLIError.busy }
        guard let runner = platform.syncRunner?(courseSite), let (rootID, rootPath) = authorizedRoot,
              let owner = ownership.grant?.owner else { throw AgentCLIError.notReady }
        let stamp = courseStamp
        let work = Task { () -> Result<KeepBothResult, any Error> in
            do {
                return .success(try await self.limitedKeepBoth(
                    id, runner: runner, rootID: rootID, owner: owner, rootPath: rootPath, dryRun: dryRun, stamp: stamp))
            } catch { return .failure(error) }
        }
        if !dryRun {
            choiceRuntime.serial += 1
            let serial = choiceRuntime.serial
            state.choices.resolvingID = PendingChoice.conflictID(id)
            state.choices.feedback = nil
            intake.beginWork()
            let task = Task { [weak self, intake] in
                defer { intake.endWork() }
                _ = await work.value
                await self?.finishAgentResolution(serial: serial, stamp: stamp, runner: runner, rootID: rootID)
            }
            choiceRuntime.task = task
            publish([.status], rejection: nil)
            await task.value
        }
        switch await work.value {
        case .success(let result): return result
        case .failure(let error):
            switch error {
            case let refusal as AgentCLIError: throw refusal
            case is RootOperationGateError: throw AgentCLIError.busy
            case is SyncRunnerUnsupported: throw AgentCLIError.notReady
            case is CancellationError: throw AgentCLIError.cancelled
            default: throw AgentCLIError.conflictFailed
            }
        }
    }

    private func finishAgentResolution(serial: UInt64, stamp: CourseStamp, runner: any SyncRunner, rootID: UUID) async {
        defer { choiceRuntime.task = nil }
        await finishResolve(serial: serial, stamp: stamp, runner: runner, rootID: rootID, feedback: nil)
    }

    // MARK: `.resolveChoice`

    /// Refusals follow 4.0.x `resolve(...)`, which returns silently while a run or another resolution
    /// is going or recovery is blocked: here `.busy`, `.busy` and `.state`. A course list load refuses
    /// nothing, as in 4.0.x: a refresh can start during a choice too, and the load changes neither the
    /// account, the root nor the choice's records; its folder renames share the root's operation gate.
    /// While course folders change the refusal is said in `feedback`: the host already got `.ok`.
    func beginResolveChoice(_ id: String, option: Int) -> CourseOutcome {
        guard let runner = platform.syncRunner?(courseSite) else { return .rejected(.unsupported) }
        guard state.account.state != .notConnected else { return .rejected(.notSignedIn) }
        guard let choice = state.choices.items.first(where: { $0.id == id }), let target = choice.target else { return .rejected(.notFound) }
        guard choice.options.indices.contains(option) else { return .rejected(.invalidArgument) }
        guard !state.courses.recoveryBlocked else { return .rejected(.state) }
        guard !state.sync.isActive, choiceRuntime.task == nil else { return .rejected(.busy) }
        guard !courseRuntime.adoptingRoot, !isChangingCourseFolders else {
            state.choices.feedback = SyncCopy.folderBusy
            return .rejected(.busy)
        }
        guard let (rootID, rootPath) = authorizedRoot else { return .rejected(.state) }
        let chosen = choice.options[option]
        choiceRuntime.serial += 1
        let serial = choiceRuntime.serial
        let stamp = courseStamp
        state.choices.resolvingID = id
        state.choices.feedback = nil
        intake.beginWork()
        choiceRuntime.task = Task { [weak self, intake] in
            defer { intake.endWork() }
            await self?.runResolution(target, option: chosen, serial: serial, stamp: stamp, runner: runner, rootID: rootID, rootPath: rootPath)
        }
        return CourseOutcome()
    }

    private func runResolution(
        _ target: PendingChoice.Target, option: String, serial: UInt64, stamp: CourseStamp,
        runner: any SyncRunner, rootID: UUID, rootPath: String
    ) async {
        defer { choiceRuntime.task = nil }
        guard choiceIsLive(serial, stamp) else { return }
        // Only the option selected by the user reaches Core.
        let feedback = await Self.carryOut(target, option: option, runner: runner, rootID: rootID, rootPath: rootPath)
        await finishResolve(serial: serial, stamp: stamp, runner: runner, rootID: rootID, feedback: feedback)
    }

    /// What the choice leaves to say; `nil` when it is done and needs no words (4.0.x sets `status` only).
    private nonisolated static func carryOut(
        _ target: PendingChoice.Target, option: String, runner: any SyncRunner, rootID: UUID, rootPath: String
    ) async -> BilingualText? {
        switch target {
        case .conflict(let id):
            guard let resolution = ConflictResolution(rawValue: option) else { return SyncCopy.conflictFailed }
            do {
                let installed = try await runner.resolveConflict(id: id, resolution: resolution, rootPath: rootPath)
                return installed ? nil : SyncCopy.conflictChanged
            } catch {
                return SyncCopy.conflictFailed
            }
        case .change(let id):
            guard let action = RemoteChangeAction(rawValue: option) else { return SyncCopy.changeFailed }
            do {
                let outcome = try await runner.resolveChange(id: id, action: action, rootID: rootID, rootPath: rootPath)
                switch outcome {
                case .done, .gone: return nil
                default: return SyncCopy.remoteChangeFeedback(outcome, action: action)
                }
            } catch let error as RemoteMoveRecoveryError {
                return SyncCopy.unreadableMoveMessage(error.path)
            } catch {
                return SyncCopy.changeFailed
            }
        }
    }

    private func finishResolve(serial: UInt64, stamp: CourseStamp, runner: any SyncRunner, rootID: UUID, feedback: BilingualText?) async {
        guard choiceIsLive(serial, stamp) else {
            platform.log.log(.info, "stale choice resolution discarded")
            return
        }
        // Both lists are read again, as 4.0.x `refreshConflicts` does after every resolution.
        let loaded: Result<PendingChoiceCounts, any Error>
        do { loaded = .success(try await runner.pendingChoices(rootID: rootID)) } catch { loaded = .failure(error) }
        guard choiceIsLive(serial, stamp), state.settings.rootID == rootID else {
            platform.log.log(.info, "stale choice resolution discarded")
            return
        }
        state.choices.resolvingID = nil
        state.choices.feedback = feedback
        var restore = false
        switch loaded {
        case .success(let counts):
            state.choices.items = counts.choices
            if let next = Self.phase(state.sync.phase, conflicts: counts.conflicts) {
                state.sync.phase = next
            } else if counts.conflicts == 0 {
                // `.readyUnchecked` too: a resolution accepted while the saved result was still being
                // read discards that read, and nothing else would put the last result back.
                switch state.sync.phase {
                case .conflicts, .readyUnchecked: restore = true
                default: break
                }
            }
        case .failure:
            state.sync.phase = .failed(.local(SyncCopy.pendingChoicesUnreadable))
        }
        publish([.syncStatus], rejection: nil)
        if restore { restoreInBackground { await $0.restoreSyncResult() } }
    }

    // MARK: `.retryRecovery`, `.abandonPendingMoves`

    func beginRecovery(abandoning: Bool) -> CourseOutcome {
        guard let runner = platform.syncRunner?(courseSite) else { return .rejected(.unsupported) }
        if !abandoning, rootAuthorization.isUnavailable { return beginOpeningRoot() }
        guard state.courses.recoveryBlocked, !abandoning || state.choices.hasPendingModuleMoves else { return .rejected(.state) }
        guard !state.sync.isActive, !state.courses.isLoading, state.courses.renamingCourseID == nil, !courseRuntime.adoptingRoot,
              choiceRuntime.task == nil else { return .rejected(.busy) }
        guard let (rootID, rootPath) = authorizedRoot else { return .rejected(.state) }
        choiceRuntime.serial += 1
        let serial = choiceRuntime.serial
        let stamp = courseStamp
        state.choices.isRecovering = true
        state.choices.feedback = nil
        intake.beginWork()
        choiceRuntime.task = Task { [weak self, intake] in
            defer { intake.endWork() }
            await self?.runRecovery(serial: serial, stamp: stamp, runner: runner, rootID: rootID, rootPath: rootPath, abandoning: abandoning)
        }
        // The idle phase shows `.starting` while it runs, and no event comes with a derived phase.
        return CourseOutcome(extra: [.syncStatus])
    }

    /// `.retryRecovery` on a folder that could not be opened: tries to open it again.
    private func beginOpeningRoot() -> CourseOutcome {
        guard !state.sync.isActive, !state.courses.isLoading, state.courses.renamingCourseID == nil, !courseRuntime.adoptingRoot,
              choiceRuntime.task == nil else { return .rejected(.busy) }
        choiceRuntime.serial += 1
        let serial = choiceRuntime.serial
        let stamp = courseStamp
        state.choices.isRecovering = true
        state.choices.feedback = nil
        intake.beginWork()
        choiceRuntime.task = Task { [weak self, intake] in
            defer { intake.endWork() }
            await self?.runOpeningRoot(serial: serial, stamp: stamp)
        }
        return CourseOutcome(extra: [.syncStatus])
    }

    private func runOpeningRoot(serial: UInt64, stamp: CourseStamp) async {
        defer { choiceRuntime.task = nil }
        let opened = await resolveOwnership()
        guard choiceIsLive(serial, stamp) else { return }
        state.choices.isRecovering = false
        publish([.courses, .syncStatus], rejection: nil)
        if opened { restoreInBackground { await $0.rootWasAuthorized() } }
    }

    private func runRecovery(serial: UInt64, stamp: CourseStamp, runner: any SyncRunner, rootID: UUID, rootPath: String, abandoning: Bool) async {
        defer { choiceRuntime.task = nil }
        // Drain captured old folder writes before recovery (#183): while blocked no new selection or rename starts.
        await awaitScopeWrites()
        guard choiceIsLive(serial, stamp) else { return }
        // No recovery starts once a quit was asked for.
        guard !intake.isClosing else {
            state.choices.isRecovering = false
            return
        }
        do {
            if abandoning {
                try await runner.abandonPendingModuleMoves(rootID: rootID, rootPath: rootPath)
                guard choiceIsLive(serial, stamp) else { return }
            }
            let scopes = try await runner.recover(rootID: rootID, rootPath: rootPath)
            guard choiceIsLive(serial, stamp) else { return }
            // The recovered folders are published before the block is lifted, so no run or preview can recreate an old one.
            courseRuntime.folders = Dictionary(scopes.map { ($0.courseID, $0.localFolder) }, uniquingKeysWith: { first, _ in first })
            state.courses.renameErrors = [:]
            rebuildCourseSnapshot()
            let moves = await runner.hasPendingModuleMoves(rootID: rootID)
            guard choiceIsLive(serial, stamp) else { return }
            state.choices.hasPendingModuleMoves = moves
            state.courses.recoveryBlocked = false
            state.choices.isRecovering = false
            refreshOpenMaterials()  // Recovery may have moved files, and none were read while blocked.
            publish([.courses, .syncStatus], rejection: nil)
            restoreInBackground { await $0.restoreSyncResult() }
        } catch {
            guard choiceIsLive(serial, stamp) else { return }
            let moves = await runner.hasPendingModuleMoves(rootID: rootID)
            guard choiceIsLive(serial, stamp) else { return }
            state.choices.hasPendingModuleMoves = moves
            state.choices.isRecovering = false
            publish([.syncStatus], rejection: nil)
        }
    }

    /// Reads whether module moves are pending once the folder became blocked (4.0.x `refreshPendingModuleMoves`).
    func refreshModuleMoves() {
        guard state.courses.recoveryBlocked, let runner = platform.syncRunner?(courseSite), let rootID = authorizedRoot?.id else { return }
        let serial = choiceRuntime.serial
        let stamp = courseStamp
        intake.beginWork()
        Task { [weak self, intake] in
            defer { intake.endWork() }
            let moves = await runner.hasPendingModuleMoves(rootID: rootID)
            await self?.finishModuleMoveRefresh(moves, serial: serial, stamp: stamp)
        }
    }

    private func finishModuleMoveRefresh(_ moves: Bool, serial: UInt64, stamp: CourseStamp) {
        guard choiceIsLive(serial, stamp), state.courses.recoveryBlocked,
              moves != state.choices.hasPendingModuleMoves else { return }
        state.choices.hasPendingModuleMoves = moves
        publish([.status], rejection: nil)
    }
}
