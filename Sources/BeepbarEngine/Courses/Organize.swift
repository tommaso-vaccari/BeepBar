import BeepbarCore
import Foundation

// «Organizza le cartelle…» (#460), ported from the controller's organize section and `CourseOrganizeFlow`: choose
// a layout, see the plan, move the files. Core plans, journals and moves (`CourseLayoutOrganizer`); the engine owns
// the sheet's state and who may act on it:
// - nothing moves before `.applyOrganize`, and only the plan the sheet shows, named by its id, is applied;
// - every answer belongs to the account, site, root and course folder the sheet was opened for;
// - a newer request cancels the older one, whose late answer is dropped;
// - from the last check before the journal until Core has returned, the account and the folder cannot change
//   (`isCommitted`), and the move is not cancelled.

public enum OrganizeStep: Sendable, Equatable {
    case choose, preview, moving, done
}

public struct OrganizeSnapshot: Sendable, Equatable {
    public let courseID: Int64
    /// The course's folder when the sheet was opened: the plan's paths start with it.
    public let folder: String
    public internal(set) var step = OrganizeStep.choose
    /// The layout on disk.
    public internal(set) var current = CourseLayout.webeep
    /// The suggested choice, then the one the plan is for.
    public internal(set) var target = CourseLayout.module
    /// «Sposta anche i file con le tue note».
    public internal(set) var moveEditedFiles = true
    /// The course's sections that have files.
    public internal(set) var moduleNames: [String] = []
    public internal(set) var plan: CourseLayoutPreview?
    /// Names `plan`, and is never used again for another one.
    public internal(set) var planID: UInt64 = 0
    /// The course was read from Moodle: without it a preview is refused, and the sheet can only be opened again.
    public internal(set) var canPlan = false
    public internal(set) var isLoading = true
    public internal(set) var problem: BilingualText?
    /// Files moved so far, out of the plan's.
    public internal(set) var movedFiles = 0
    /// The layout before the last move, for its «Annulla»: a new preview, confirmed like any other.
    public internal(set) var previous: CourseLayout?
    /// The move is journaled: signing in or out and changing the folder are `.busy` until it ends.
    public internal(set) var isCommitted = false
}

// MARK: Core

/// The folders of the courses in Core: layouts, and the rules of single modules (ModuleFolders.swift). One per site.
public protocol CourseFolderStore: Sendable {
    /// Throws unless the sheet still belongs to the account, folder and course on screen.
    typealias Check = @Sendable () async throws -> Void

    func contents(courseID: Int64, token: String) async throws -> RemoteCourseContents
    func layout(courseID: Int64, rootID: UUID) async throws -> CourseLayout
    func preview(
        _ layout: CourseLayout, courseID: Int64, folder: String, contents: RemoteCourseContents, moveEditedFiles: Bool,
        rootID: UUID, rootPath: String, check: @escaping Check) async throws -> CourseLayoutPreview
    /// `admit` is the last check, right before the journal is written: once it returns the move is not refused.
    func apply(
        _ plan: CourseLayoutPreview, folder: String, token: String, rootPath: String,
        check: @escaping Check, admit: @escaping Check, progress: @escaping @Sendable (Int, Int) -> Void) async throws

    func moduleRules(courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws -> [ModulePathRuleRow]
    /// `rule`: the module's folder; `nil` goes back to Moodle's layout.
    func previewModule(
        _ moduleID: Int64, rule: String?, courseID: Int64, folder: String, token: String, rootID: UUID, rootPath: String) async throws -> ModuleMovePreview
    func applyModule(_ plan: ModuleMovePreview, folder: String, token: String, rootPath: String) async throws
    func deleteModuleRule(_ moduleID: Int64, courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws
    func hasPendingModuleMoves(rootID: UUID) async -> Bool
}

/// Made by `EngineRootServices.folders`, so it shares the root's one gate with the runs.
public struct CoreCourseFolderStore: CourseFolderStore {
    let lazyDatabase: LazySyncDatabase
    let gate: RootOperationGate
    let apiClient: WeBeepAPIClient
    let fileStore: FileStore?

    private func store(_ rootPath: String) throws -> FileStore { try fileStore ?? FileStore(root: URL(fileURLWithPath: rootPath)) }
    private func organizer(_ rootID: UUID, _ rootPath: String) async throws -> CourseLayoutOrganizer {
        CourseLayoutOrganizer(rootID: rootID, database: try await lazyDatabase.database(), fileStore: try store(rootPath), gate: gate, apiClient: apiClient)
    }
    private func migrator(_ rootID: UUID, _ rootPath: String) async throws -> ModulePathMigrator {
        ModulePathMigrator(rootID: rootID, database: try await lazyDatabase.database(), fileStore: try store(rootPath), gate: gate, apiClient: apiClient)
    }

    public func contents(courseID: Int64, token: String) async throws -> RemoteCourseContents {
        try await apiClient.fetchContents(courseID: courseID, token: token)
    }

    /// A course without a record yet follows Moodle, as Core's default.
    public func layout(courseID: Int64, rootID: UUID) async throws -> CourseLayout {
        try await lazyDatabase.database().scope(rootID: rootID, courseID: courseID)?.layout ?? .webeep
    }

    public func preview(
        _ layout: CourseLayout, courseID: Int64, folder: String, contents: RemoteCourseContents, moveEditedFiles: Bool,
        rootID: UUID, rootPath: String, check: @escaping Check
    ) async throws -> CourseLayoutPreview {
        try await organizer(rootID, rootPath).preview(
            courseID: courseID, courseFolder: folder, to: layout, contents: contents, moveEditedFiles: moveEditedFiles, validate: check)
    }

    public func apply(
        _ plan: CourseLayoutPreview, folder: String, token: String, rootPath: String,
        check: @escaping Check, admit: @escaping Check, progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws {
        let database = try await lazyDatabase.database()
        try await organizer(plan.rootID, rootPath).apply(plan, courseFolder: folder, token: token, validate: check, journal: { move in
            try await admit()
            try await database.beginLayoutMove(move)
        }, progress: progress)
    }

    public func moduleRules(courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws -> [ModulePathRuleRow] {
        try await migrator(rootID, rootPath).ruleRows(courseID: courseID, contents: contents(courseID: courseID, token: token))
    }

    public func previewModule(
        _ moduleID: Int64, rule: String?, courseID: Int64, folder: String, token: String, rootID: UUID, rootPath: String
    ) async throws -> ModuleMovePreview {
        try await migrator(rootID, rootPath).preview(
            courseID: courseID, moduleID: moduleID, courseFolder: folder, action: rule == nil ? .remove : .set, folder: rule,
            contents: contents(courseID: courseID, token: token))
    }

    public func applyModule(_ plan: ModuleMovePreview, folder: String, token: String, rootPath: String) async throws {
        try await migrator(plan.rootID, rootPath).apply(plan, courseFolder: folder, token: token)
    }

    public func deleteModuleRule(_ moduleID: Int64, courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws {
        try await migrator(rootID, rootPath).deleteUnavailableRule(courseID: courseID, moduleID: moduleID, token: token)
    }

    public func hasPendingModuleMoves(rootID: UUID) async -> Bool { (try? await lazyDatabase.database().hasPendingModuleMoves(rootID: rootID)) ?? false }
}

// MARK: Engine

/// What a folder sheet was opened for (4.0.x `OrganizeIdentity`). A new sign-in to the same account is another one.
struct FolderSheetOwner: Equatable {
    var stamp: CourseStamp
    var courseID: Int64
    var folder: String
    var rootID: UUID
    var rootPath: String
}

/// Engine-private bookkeeping of the sheet; none of it is published.
struct OrganizeRuntime {
    var owner: FolderSheetOwner?
    /// Bumped by every request: an answer under an older value is dropped.
    var serial: UInt64 = 0
    /// The last request; each one awaits the one before it.
    var task: Task<Void, Never>?
    var lastPlanID: UInt64 = 0
    var contents: RemoteCourseContents?
    /// Set once the plan proved stale: a failed refresh must not let the next preview use the old contents.
    var needsFreshContents = false
    /// The stored token was lost while files were moving: the account is forgotten when the move ends.
    var accountLost = false
}

extension EngineSnapshot {
    /// A layout move is journaled: the account and the folder it belongs to cannot change (#344).
    public var isMovingFolders: Bool { organize?.isCommitted == true }
}

extension BeepbarEngine {
    /// `nil` when the course or the folder is gone.
    func folderSheetOwner(_ courseID: Int64) -> FolderSheetOwner? {
        guard let course = state.courses.courses.first(where: { $0.id == courseID }),
              let (rootID, rootPath) = authorizedRoot else { return nil }
        return FolderSheetOwner(stamp: courseStamp, courseID: courseID, folder: course.folder, rootID: rootID, rootPath: rootPath)
    }

    private var organizeOwnerIsCurrent: Bool {
        guard !state.isShutDown, let owner = organizeRuntime.owner else { return false }
        return owner == folderSheetOwner(owner.courseID)
    }

    /// The stored token cannot be read: the account goes, but never under a move already journaled (#344).
    func loseAccount() {
        if state.isMovingFolders { organizeRuntime.accountLost = true } else { resetAccount() }
    }

    /// The account or the root changed. Never called while a move is committed.
    func retireOrganize() {
        guard state.organize != nil else { return }
        organizeRuntime.task?.cancel()
        organizeRuntime.serial += 1
        if state.account.state == .notConnected { closeOrganizeSheet() } else { rejectOrganize() }
    }

    private func closeOrganizeSheet() {
        state.organize = nil
        organizeRuntime.contents = nil
        organizeRuntime.owner = nil
    }

    /// 4.0.x `reject`: what the sheet shows is no longer true; it can only be closed or opened again.
    private func rejectOrganize() {
        organizeRuntime.contents = nil
        state.organize?.canPlan = false
        state.organize?.isLoading = false
        state.organize?.plan = nil
        state.organize?.moduleNames = []
        if state.organize?.step == .moving { state.organize?.step = .preview }
        state.organize?.problem = OrganizeCopy.stale
    }

    /// Shutdown: a move that is journaled finishes, anything else stops before touching the disk.
    func stopOrganize() async {
        if !state.isMovingFolders { organizeRuntime.task?.cancel() }
        await organizeRuntime.task?.value
    }

    // MARK: Commands

    /// `.openOrganize`. `restore` goes straight to the preview of Moodle's layout, when the course has another one.
    func openOrganize(_ courseID: Int64, restore: Bool) -> CourseOutcome {
        guard let store = platform.courseFolders?(courseSite) else { return .rejected(.unsupported) }
        if let refusal = state.courseFilesRefusal { return .rejected(refusal) }
        guard state.organize?.step != .moving else { return .rejected(.busy) }
        guard let owner = folderSheetOwner(courseID) else { return .rejected(.notFound) }
        organizeRuntime.owner = owner
        organizeRuntime.contents = nil
        organizeRuntime.needsFreshContents = false
        state.organize = OrganizeSnapshot(courseID: courseID, folder: owner.folder)
        beginOrganize { engine, serial in await engine.runOrganizeOpen(store, owner, restore: restore, serial: serial) }
        return CourseOutcome()
    }

    /// `.previewOrganize`: «Continua», the switch for edited files, and «Annulla» of the last move.
    func previewOrganize(_ layout: CourseLayout, moveEditedFiles: Bool) -> CourseOutcome {
        guard let store = platform.courseFolders?(courseSite) else { return .rejected(.unsupported) }
        guard let sheet = state.organize, let owner = organizeRuntime.owner else { return .rejected(.state) }
        guard sheet.step != .moving else { return .rejected(.busy) }
        guard organizeRuntime.contents != nil, layout != sheet.current else { return .rejected(.state) }
        guard organizeOwnerIsCurrent else {
            organizeRuntime.task?.cancel()
            organizeRuntime.serial += 1
            rejectOrganize()
            return CourseOutcome()
        }
        state.organize?.step = .preview
        state.organize?.target = layout
        state.organize?.moveEditedFiles = moveEditedFiles
        state.organize?.previous = nil
        state.organize?.problem = nil
        beginOrganize { engine, serial in await engine.runOrganizePreview(store, owner, serial: serial) }
        return CourseOutcome()
    }

    /// `.backOrganize`: from the preview to the choice.
    func backOrganize() -> CourseOutcome {
        guard state.organize?.step == .preview else { return .rejected(state.organize?.step == .moving ? .busy : .state) }
        organizeRuntime.task?.cancel()
        organizeRuntime.serial += 1
        state.organize?.step = .choose
        state.organize?.isLoading = false
        state.organize?.plan = nil
        // A stale sheet stays stale: it has no contents to choose from any more.
        if organizeRuntime.contents != nil { state.organize?.problem = nil }
        return CourseOutcome()
    }

    func closeOrganize() -> CourseOutcome {
        guard state.organize?.step != .moving else { return .rejected(.busy) }
        organizeRuntime.task?.cancel()
        organizeRuntime.serial += 1
        closeOrganizeSheet()
        return CourseOutcome()
    }

    /// `.applyOrganize`: the only place files move, for the plan the student confirmed.
    func applyOrganize(planID: UInt64) -> CourseOutcome {
        guard let store = platform.courseFolders?(courseSite) else { return .rejected(.unsupported) }
        guard let sheet = state.organize, let owner = organizeRuntime.owner else { return .rejected(.state) }
        guard sheet.step != .moving else { return .rejected(.busy) }
        guard sheet.step == .preview, !sheet.isLoading, let plan = sheet.plan, sheet.planID == planID else { return .rejected(.state) }
        guard organizeOwnerIsCurrent else {
            rejectOrganize()
            return CourseOutcome()
        }
        state.organize?.step = .moving
        state.organize?.problem = nil
        state.organize?.movedFiles = 0
        beginOrganize(keepingPlan: true) { engine, serial in await engine.runOrganizeApply(store, owner, plan, serial: serial) }
        return CourseOutcome()
    }

    // MARK: Work

    private func beginOrganize(keepingPlan: Bool = false, _ work: @escaping @Sendable (BeepbarEngine, UInt64) async -> Void) {
        let previous = organizeRuntime.task
        previous?.cancel()
        organizeRuntime.serial += 1
        let serial = organizeRuntime.serial
        state.organize?.isLoading = true
        if !keepingPlan { state.organize?.plan = nil }
        intake.beginWork()
        organizeRuntime.task = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await work(self, serial)
        }
    }

    /// Rechecked by Core after every suspension and under the folder's gate.
    private func checkOrganize(_ serial: UInt64) throws {
        try Task.checkCancellation()
        guard !state.courses.recoveryBlocked else { throw ModulePathMigrationError.pendingRecovery }
        guard serial == organizeRuntime.serial, organizeOwnerIsCurrent, !state.account.isAuthenticating else { throw ModulePathMigrationError.planChanged }
    }

    /// The last check and the reservation, with no suspension in between: a sign-out runs before it, and is seen
    /// here, or after it, and is refused.
    private func admitOrganize(_ serial: UInt64) throws {
        try checkOrganize(serial)
        state.organize?.isCommitted = true
        publish([.status], rejection: nil)
    }

    private func readOrganizeContents(_ store: any CourseFolderStore, _ owner: FolderSheetOwner, serial: UInt64) async throws {
        try checkOrganize(serial)
        let contents = try await store.contents(courseID: owner.courseID, token: loadRunToken())
        try checkOrganize(serial)
        organizeRuntime.contents = contents
        state.organize?.canPlan = true
        organizeRuntime.needsFreshContents = false
        state.organize?.moduleNames = contents.sections.filter { $0.modules.contains { !$0.files.isEmpty } }.map(\.name)
    }

    private func runOrganizeOpen(_ store: any CourseFolderStore, _ owner: FolderSheetOwner, restore: Bool, serial: UInt64) async {
        do {
            let current = try await store.layout(courseID: owner.courseID, rootID: owner.rootID)
            try await readOrganizeContents(store, owner, serial: serial)
            // Read before the assignment: `state.organize?.x = state.organize?.y` is an exclusivity violation at run time.
            let hasModules = state.organize?.moduleNames.isEmpty == false
            state.organize?.current = current
            state.organize?.target = current != .webeep ? .webeep : hasModules ? .module : .week
            if restore, current != .webeep {
                state.organize?.step = .preview
                publish([.status], rejection: nil)
                try await makeOrganizePlan(store, owner, serial: serial)
            }
            state.organize?.isLoading = false
            publish([.status], rejection: nil)
        } catch { failOrganize(error, applying: false, serial: serial) }
    }

    private func runOrganizePreview(_ store: any CourseFolderStore, _ owner: FolderSheetOwner, serial: UInt64) async {
        do {
            try await makeOrganizePlan(store, owner, serial: serial)
            state.organize?.isLoading = false
            publish([.status], rejection: nil)
        } catch { failOrganize(error, applying: false, serial: serial) }
    }

    /// Leaves the plan in the sheet, still loading: the caller publishes.
    private func makeOrganizePlan(_ store: any CourseFolderStore, _ owner: FolderSheetOwner, serial: UInt64) async throws {
        if organizeRuntime.needsFreshContents { try await readOrganizeContents(store, owner, serial: serial) }
        try checkOrganize(serial)
        guard let sheet = state.organize, let contents = organizeRuntime.contents else { throw ModulePathMigrationError.planChanged }
        let plan = try await store.preview(
            sheet.target, courseID: owner.courseID, folder: owner.folder, contents: contents, moveEditedFiles: sheet.moveEditedFiles,
            rootID: owner.rootID, rootPath: owner.rootPath, check: { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.checkOrganize(serial)
            })
        try checkOrganize(serial)
        organizeRuntime.lastPlanID += 1
        state.organize?.plan = plan
        state.organize?.planID = organizeRuntime.lastPlanID
    }

    private func runOrganizeApply(_ store: any CourseFolderStore, _ owner: FolderSheetOwner, _ plan: CourseLayoutPreview, serial: UInt64) async {
        let result: Result<Void, any Error>
        do {
            try checkOrganize(serial)
            result = .success(try await store.apply(
                plan, folder: owner.folder, token: loadRunToken(), rootPath: owner.rootPath, check: { [weak self] in
                    guard let self else { throw CancellationError() }
                    try await self.checkOrganize(serial)
                }, admit: { [weak self] in
                    guard let self else { throw CancellationError() }
                    try await self.admitOrganize(serial)
                }, progress: { [weak self] done, total in
                    // One update per percent: a course can have hundreds of files.
                    guard done == total || done * 100 / total != (done - 1) * 100 / total else { return }
                    Task { [weak self] in await self?.organizeProgressed(done, serial: serial) }
                }))
        } catch { result = .failure(error) }
        var events: [EngineEvent] = [.status]
        if state.isMovingFolders, serial == organizeRuntime.serial {
            state.organize?.isCommitted = false
            filesMoved(owner.courseID)
            if organizeRuntime.accountLost {
                organizeRuntime.accountLost = false
                resetAccount()  // Closes the sheet: the answer below is dropped.
                events.append(.account)
            }
        }
        switch result {
        case .success:
            if serial == organizeRuntime.serial, !state.isShutDown {
                let previous = state.organize?.current
                state.organize?.previous = previous
                state.organize?.current = plan.layout
                state.organize?.movedFiles = plan.files.count
                state.organize?.plan = nil
                state.organize?.step = .done
                state.organize?.isLoading = false
            }
            publish(events, rejection: nil)
        case .failure(let error):
            if events.count > 1 { publish(events, rejection: nil) }
            failOrganize(error, applying: true, serial: serial)
            // Core says so before it moves anything. The new plan replaces the old one, under the message, and
            // waits for its own confirmation.
            guard case .planChanged? = error as? ModulePathMigrationError, serial == organizeRuntime.serial, organizeOwnerIsCurrent,
                  !Task.isCancelled else { return }
            organizeRuntime.needsFreshContents = true
            state.organize?.isLoading = true
            state.organize?.plan = nil
            publish([.status], rejection: nil)
            await runOrganizePreview(store, owner, serial: serial)
        }
    }

    /// Reports come on tasks of their own, in any order.
    private func organizeProgressed(_ done: Int, serial: UInt64) {
        guard serial == organizeRuntime.serial, let sheet = state.organize, sheet.step == .moving, done > sheet.movedFiles else { return }
        state.organize?.movedFiles = done
        publish([.status], rejection: nil)
    }

    private func failOrganize(_ error: any Error, applying: Bool, serial: UInt64) {
        guard serial == organizeRuntime.serial, state.organize != nil, !state.isShutDown else {
            platform.log.log(.info, "stale organize answer discarded")
            return
        }
        if organizeOwnerIsCurrent {
            state.organize?.isLoading = false
            if applying { state.organize?.step = .preview }
            if let message = OrganizeCopy.message(for: error, applying: applying, platform: courseSite.platformName) { state.organize?.problem = message }
        } else {
            rejectOrganize()
        }
        publish([.status], rejection: nil)
    }

    /// Files of the course changed place: its listing is read again if it is on screen, else when it opens.
    func filesMoved(_ courseID: Int64) {
        state.materials.files[courseID] = nil
        if materialsRuntime.openCourseID == courseID { refreshOpenMaterials() }
    }
}

/// The sheet's messages (4.0.x `CourseOrganizeDecisions`).
enum OrganizeCopy {
    /// `nil` for a cancellation, which is the student's choice.
    static func message(for error: any Error, applying: Bool, platform: String) -> BilingualText? {
        switch error {
        case is CancellationError: return nil
        case let error as ModulePathMigrationError:
            switch error {
            case .planChanged:
                return BilingualText("Il corso è cambiato mentre guardavi l'anteprima: nessun file è stato spostato. Controlla la nuova anteprima.",
                                     "The course changed while you were looking at the preview: no file was moved. Check the new preview.")
            case .destinationOccupied(let path), .trackedPathCollision(let path), .normalizedPathCollision(let path):
                return BilingualText("In «\(path)» c'è già un altro elemento e BeepBar non lo sovrascrive. Spostalo o rinominalo, poi riprova.",
                                     "There is already something else at “\(path)” and BeepBar won't overwrite it. Move or rename it, then try again.")
            case .pendingRecovery, .pendingOperation:
                return BilingualText("BeepBar sta completando un'operazione interrotta su questa cartella. Riprova dopo la prossima sincronizzazione.",
                                     "BeepBar is finishing an interrupted operation on this folder. Try again after the next sync.")
            case .unresolvedMove:
                return BilingualText("Non tutti i file sono stati spostati. BeepBar completa lo spostamento alla prossima sincronizzazione, senza sovrascrivere nulla.",
                                     "Not every file was moved. BeepBar finishes the move at the next sync, without overwriting anything.")
            case .openConflict:
                return BilingualText("Alcuni file aspettano una tua scelta in «Da risolvere». Risolvili, poi riprova.",
                                     "Some files are waiting for your choice in “To resolve”. Resolve them, then try again.")
            case .invalidFolder:
                return BilingualText("Il percorso di una cartella non è valido o supera i limiti consentiti: nessun file è stato spostato.",
                                     "A folder path is invalid or exceeds the allowed limits: no file was moved.")
            default: break
            }
        case is PendingCourseFolderRenameError:
            return BilingualText("Una rinomina della cartella del corso non è ancora finita. Riprova dopo la prossima sincronizzazione.",
                                 "A rename of the course folder hasn't finished yet. Try again after the next sync.")
        case is RootOperationGateError:
            return BilingualText("BeepBar sta già lavorando su questa cartella. Riprova tra poco.", "BeepBar is already working on this folder. Try again in a moment.")
        // The Mac tests for `URLError`, which its API client turns into this one before it gets there.
        case WeBeepAPIError.network, is URLError:
            return BilingualText("Impossibile leggere il corso da \(platform). Controlla la connessione e riprova.",
                                 "Couldn't read the course from \(platform). Check your connection and try again.")
        default: break
        }
        return applying
            ? BilingualText("Organizzazione non riuscita. I file già spostati sono nelle nuove cartelle; gli altri vengono completati alla prossima sincronizzazione.",
                            "Organizing failed. Files already moved are in the new folders; the rest are completed at the next sync.")
            : BilingualText("Impossibile preparare l'anteprima. Nessun file è stato spostato.", "Couldn't prepare the preview. No file was moved.")
    }

    static let stale = BilingualText(
        "Il corso, la cartella o l'account sono cambiati nel frattempo: questo risultato non vale più. Riapri «Organizza le cartelle…».",
        "The course, folder or account changed in the meantime: this result no longer applies. Open “Organize Folders…” again.")
}
