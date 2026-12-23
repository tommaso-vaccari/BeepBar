import BeepbarCore
import Foundation

// «Cartelle dei moduli…» (#460), ported from the controller's module path methods and `ModuleDestinationsSheet`: the
// folder rules of a course's modules, a plan for a change, the move, and the removal of rules whose module is gone.
// Core journals the move; one that cannot finish blocks the folder until recovery, as an unfinished rename does.

public struct ModuleFoldersSnapshot: Sendable, Equatable {
    public let courseID: Int64
    public internal(set) var rows: [ModulePathRuleRow] = []
    public internal(set) var isLoading = true
    /// A plan is being made or carried out, or a rule removed.
    public internal(set) var isWorking = false
    /// What `.applyModuleFolder` carries out, named by its `id`.
    public internal(set) var plan: ModuleMovePreview?
    public internal(set) var problem: BilingualText?
}

extension EngineSnapshot {
    /// Why a change of the open sheet cannot start. `submit` answers it too: a refusal by the engine publishes nothing
    /// a host could wait for.
    func moduleChangeRefusal(where matches: (ModulePathRuleRow) -> Bool) -> EngineStatus? {
        guard let sheet = moduleFolders else { return .state }
        guard courses.courses.contains(where: { $0.id == sheet.courseID }) else { return .notFound }
        if let refusal = courseFilesRefusal { return refusal }
        guard !sheet.isLoading, !sheet.isWorking else { return .busy }
        return sheet.rows.contains(where: matches) ? nil : .notFound
    }
}

struct ModuleFoldersRuntime {
    var owner: FolderSheetOwner?
    var serial: UInt64 = 0
    /// The last request; each one awaits the one before it.
    var task: Task<Void, Never>?
    /// The task may be moving files: it is never cancelled.
    var isChanging = false
}

extension BeepbarEngine {
    private var moduleOwnerIsCurrent: Bool {
        guard !state.isShutDown, let owner = moduleFoldersRuntime.owner else { return false }
        return owner == folderSheetOwner(owner.courseID)
    }

    /// `.closeModuleFolders`, and the end of the account or the root. A change in progress finishes in Core.
    func closeModuleFolders() {
        if !moduleFoldersRuntime.isChanging { moduleFoldersRuntime.task?.cancel() }
        moduleFoldersRuntime.serial += 1
        moduleFoldersRuntime.owner = nil
        state.moduleFolders = nil
    }

    /// Shutdown: a change finishes in Core (its read of the course before the journal is bounded by the client's own
    /// timeout); the listing that would follow it is not read.
    func stopModuleFolders() async {
        moduleFoldersRuntime.serial += 1
        if !moduleFoldersRuntime.isChanging { moduleFoldersRuntime.task?.cancel() }
        await moduleFoldersRuntime.task?.value
    }

    // MARK: Commands

    /// `keeping`: why the sheet is read again from the start, when the student must know.
    func openModuleFolders(_ courseID: Int64, keeping: BilingualText? = nil) -> CourseOutcome {
        guard let store = platform.courseFolders?(courseSite) else { return .rejected(.unsupported) }
        if let refusal = state.courseFilesRefusal { return .rejected(refusal) }
        guard let owner = folderSheetOwner(courseID) else { return .rejected(.notFound) }
        closeModuleFolders()
        moduleFoldersRuntime.owner = owner
        state.moduleFolders = ModuleFoldersSnapshot(courseID: courseID)
        beginModuleWork { engine, serial in await engine.readModuleRules(store, owner, serial: serial, keeping: keeping) }
        return CourseOutcome()
    }

    /// `.previewModuleFolder`: `folder` is relative to the course; `nil` goes back to Moodle's layout.
    func previewModuleFolder(_ moduleID: Int64, folder: String?) -> CourseOutcome {
        beginModuleChange(where: { $0.isAvailable && $0.moduleID == moduleID }) { engine, store, owner, serial in
            let result: Result<ModuleMovePreview, any Error>
            do {
                result = .success(try await store.previewModule(
                    moduleID, rule: folder, courseID: owner.courseID, folder: owner.folder, token: engine.loadRunToken(),
                    rootID: owner.rootID, rootPath: owner.rootPath))
            } catch { result = .failure(error) }
            await engine.finishModulePlan(result, serial: serial)
        }
    }

    func applyModuleFolder(_ planID: UUID) -> CourseOutcome {
        guard let plan = state.moduleFolders?.plan, plan.id == planID else { return .rejected(.state) }
        return beginModuleChange(changesFiles: true, where: { _ in true }) { engine, store, owner, serial in
            await engine.changeModule(store, owner, serial: serial) { token in
                try await store.applyModule(plan, folder: owner.folder, token: token, rootPath: owner.rootPath)
            }
        }
    }

    /// Only for a rule whose module is no longer on Moodle; files stay where they are.
    func deleteModuleRule(_ moduleID: Int64) -> CourseOutcome {
        beginModuleChange(changesFiles: true, where: { !$0.isAvailable && $0.moduleID == moduleID }) { engine, store, owner, serial in
            await engine.changeModule(store, owner, serial: serial) { token in
                try await store.deleteModuleRule(moduleID, courseID: owner.courseID, token: token, rootID: owner.rootID, rootPath: owner.rootPath)
            }
        }
    }

    // MARK: Work

    private func beginModuleWork(_ work: @escaping @Sendable (BeepbarEngine, UInt64) async -> Void) {
        moduleFoldersRuntime.serial += 1
        let serial = moduleFoldersRuntime.serial
        let previous = moduleFoldersRuntime.task
        intake.beginWork()
        moduleFoldersRuntime.task = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await work(self, serial)
        }
    }

    private func beginModuleChange(
        changesFiles: Bool = false, where matches: (ModulePathRuleRow) -> Bool,
        _ work: @escaping @Sendable (BeepbarEngine, any CourseFolderStore, FolderSheetOwner, UInt64) async -> Void
    ) -> CourseOutcome {
        guard let store = platform.courseFolders?(courseSite) else { return .rejected(.unsupported) }
        if let refusal = state.moduleChangeRefusal(where: matches) { return .rejected(refusal) }
        guard let sheet = state.moduleFolders, let owner = moduleFoldersRuntime.owner else { return .rejected(.state) }
        // The course's folder was renamed under the sheet: its plan and rows are for the old one.
        guard moduleOwnerIsCurrent else {
            let outcome = openModuleFolders(sheet.courseID, keeping: sheet.plan == nil ? nil : ModulePathMigrationError.planChanged.bilingualMessage)
            if outcome.rejection != nil { closeModuleFolders() }
            return outcome
        }
        state.moduleFolders?.isWorking = true
        state.moduleFolders?.problem = nil
        moduleFoldersRuntime.isChanging = changesFiles
        beginModuleWork { engine, serial in await work(engine, store, owner, serial) }
        return CourseOutcome()
    }

    /// Whether an answer still belongs to the sheet. When only the course's folder changed under it, nobody else will
    /// end the sheet's wait: it is read again from the start, or closed when the course is gone.
    private func moduleAnswers(_ serial: UInt64, keeping: BilingualText? = nil) -> Bool {
        guard serial == moduleFoldersRuntime.serial, let sheet = state.moduleFolders, !state.isShutDown else {
            platform.log.log(.info, "stale module folders answer discarded")
            return false
        }
        if moduleOwnerIsCurrent { return true }
        if openModuleFolders(sheet.courseID, keeping: keeping).rejection != nil { closeModuleFolders() }
        publish([.status], rejection: nil)
        return false
    }

    /// `keeping`: the message of the change that has just failed, shown over the rows read again.
    private func readModuleRules(_ store: any CourseFolderStore, _ owner: FolderSheetOwner, serial: UInt64, keeping: BilingualText? = nil) async {
        guard moduleAnswers(serial, keeping: keeping) else { return }
        let result: Result<[ModulePathRuleRow], any Error>
        do {
            result = .success(try await store.moduleRules(
                courseID: owner.courseID, token: loadRunToken(), rootID: owner.rootID, rootPath: owner.rootPath))
        } catch { result = .failure(error) }
        guard moduleAnswers(serial, keeping: keeping) else { return }
        state.moduleFolders?.isLoading = false
        state.moduleFolders?.isWorking = false
        switch result {
        case .success(let rows):
            state.moduleFolders?.rows = rows
            state.moduleFolders?.problem = keeping
        case .failure(let error): state.moduleFolders?.problem = keeping ?? Self.moduleFoldersMessage(error)
        }
        publish([.status], rejection: nil)
    }

    private func finishModulePlan(_ result: Result<ModuleMovePreview, any Error>, serial: UInt64) {
        guard moduleAnswers(serial) else { return }
        state.moduleFolders?.isWorking = false
        switch result {
        case .success(let plan): state.moduleFolders?.plan = plan
        case .failure(let error):
            state.moduleFolders?.plan = nil
            state.moduleFolders?.problem = Self.moduleFoldersMessage(error)
        }
        publish([.status], rejection: nil)
    }

    private func changeModule(
        _ store: any CourseFolderStore, _ owner: FolderSheetOwner, serial: UInt64, _ change: @Sendable (String) async throws -> Void
    ) async {
        var problem: BilingualText?
        var isPending = false
        do { try await change(loadRunToken()) } catch {
            problem = Self.moduleFoldersMessage(error)
            isPending = await store.hasPendingModuleMoves(rootID: owner.rootID)
        }
        moduleFoldersRuntime.isChanging = false
        guard !state.isShutDown else { return }
        // About the folder, not the sheet: it holds even when the sheet, or the account, is gone.
        if state.settings.rootID == owner.rootID {
            filesMoved(owner.courseID)
            if isPending {
                state.courses.recoveryBlocked = true
                refreshModuleMoves()
            }
        }
        if serial == moduleFoldersRuntime.serial { state.moduleFolders?.plan = nil }
        publish([.status], rejection: nil)
        await readModuleRules(store, owner, serial: serial, keeping: problem)
    }

    /// 4.0.x `moduleFolderErrorMessage`.
    static func moduleFoldersMessage(_ error: any Error) -> BilingualText {
        switch error {
        case let error as ModulePathMigrationError: error.bilingualMessage
        case is RootOperationGateError: SyncCopy.folderBusy
        case let error as WeBeepAPIError:
            switch SyncServiceFailure(error) {
            case .authenticationExpired: AppFailure.authenticationExpired.bilingualDetail
            case .connectivity: BilingualText("Connessione assente. Riprova quando sei online.", "No connection. Try again when you're online.")
            case .serviceUnavailable: AppFailure.serviceUnavailable.bilingualDetail
            case .incompatibleResponse: AppFailure.incompatibleResponse.bilingualDetail
            }
        case is CredentialStoreError: AppFailure.credentialUnavailable.bilingualDetail
        case let error as RemoteMoveRecoveryError: SyncCopy.unreadableMoveMessage(error.path)
        case is PendingCourseFolderRenameError: CourseMessages.pendingRename
        case is FileStoreError: BilingualText("Impossibile accedere ai file del corso. Controlla la cartella e riprova.", "Couldn't access the course files. Check the folder and try again.")
        default: BilingualText("Operazione non riuscita. Riprova.", "Operation failed. Try again.")
        }
    }
}
