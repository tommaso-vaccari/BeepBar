import BeepbarCore
import Foundation

// The files of a course and what the student does with them (#460), ported from
// `WeBeepAuthenticationController.performCourseMaterials`/`refreshCourseMaterials` and
// `CourseMaterialsRepository`: list, rename, move, Trash, download again, Undo. Core owns every check at the
// point of action, the journals and the wait for the folder's `RootOperationGate`. The engine keeps one read and
// one action at a time, and the Undo history of this session, for one account and one root (`epoch`).
// Exclusions of a previous account are not cleared here: which account may use a root is #581.

/// What the student asks for one file of a course.
public enum MaterialChange: Sendable, Equatable {
    /// A changed extension is refused (`MaterialsFailure.extensionConfirmation`) until confirmed.
    case rename(String, extensionConfirmed: Bool = false)
    /// A folder relative to the course, `/`-separated; empty is the course folder itself.
    case move(toFolder: String)
    /// Trash or Recycle Bin: a synced file is then excluded from the next syncs.
    case trash
    /// Ends the exclusion: the file arrives with the next sync.
    case downloadAgain
}

/// One entry of the Undo history; never stored.
public enum MaterialsUndo: Sendable, Equatable {
    case move(LocalMoveRecord), trash(LocalTrashRecord)

    /// 4.0.x `CourseMaterialsUndo.message`.
    public var message: BilingualText {
        switch self {
        case .move(let record):
            let name = record.to.components.last ?? ""
            if record.remoteID == nil { return BilingualText("Spostato in «\(name)»", "Moved to “\(name)”") }
            if record.from.components.dropLast() == record.to.components.dropLast() {
                return BilingualText("Rinominato in «\(name)» · resta sincronizzato", "Renamed to “\(name)” · stays synced")
            }
            return BilingualText("Spostato in «\(name)» · resta sincronizzato", "Moved to “\(name)” · stays synced")
        case .trash(let record):
            let name = record.path.components.last ?? ""
            if record.remoteID == nil { return BilingualText("«\(name)» nel Cestino", "“\(name)” in Trash") }
            return BilingualText("«\(name)» nel Cestino · non verrà più scaricato", "“\(name)” in Trash · will no longer be downloaded")
        }
    }
}

/// Why the last read or action failed (4.0.x `CourseMaterialsFailure`).
public enum MaterialsFailure: Error, Sendable, Equatable {
    case local(LocalFileActionError)
    /// Ask the student, then send the same name with `extensionConfirmed`.
    case extensionConfirmation
    case unavailable

    init(_ error: any Error) {
        self = (error as? Self) ?? (error as? LocalFileActionError).map(Self.local) ?? .unavailable
    }

    var message: BilingualText {
        switch self {
        case .local(let error): error.bilingualMessage
        case .extensionConfirmation: BilingualText("Conferma prima il cambio di estensione.", "Confirm the extension change first.")
        case .unavailable: BilingualText(
            "Impossibile completare l’operazione. Aggiorna la pagina e riprova.", "Couldn’t complete the operation. Refresh the page and try again.")
        }
    }
}

public struct MaterialsSnapshot: Sendable, Equatable {
    /// The listings read in this session; a course that is missing has not been read.
    public internal(set) var files: [Int64: [MaterialInput]] = [:]
    /// The layout each listing of `files` was read with (`MaterialsListing`); written and dropped with it.
    public internal(set) var layouts: [Int64: CourseLayout] = [:]
    public internal(set) var loadingCourseID: Int64?
    /// An action is running, or waiting for the sync to leave the folder.
    public internal(set) var isBusy = false
    public internal(set) var problem: MaterialsFailure?
    /// The last action that can be undone, as the page announces it.
    public internal(set) var undo: BilingualText?
    public internal(set) var undoDepth = 0
    /// The action `undo` announces.
    public internal(set) var lastUndo: MaterialsUndo?
    /// Courses of a `.listMaterials` still being read.
    public internal(set) var listingCourseIDs: Set<Int64> = []
    /// Grows each time a `.listMaterials` read every course it asked for and nothing newer had landed.
    public internal(set) var batchRevision: UInt64 = 0

    mutating func store(_ listing: MaterialsListing, for courseID: Int64) {
        files[courseID] = listing.files
        layouts[courseID] = listing.layout
    }

    mutating func drop(_ courseID: Int64) {
        files[courseID] = nil
        layouts[courseID] = nil
    }
}

/// A course's files and the layout they were in, read together: a layout read apart could be the one of after
/// an «Organizza le cartelle», and pick the wrong rule for these paths (`LessonFiles`, #1052).
public struct MaterialsListing: Sendable, Equatable {
    public var files: [MaterialInput]
    /// `nil` for a course without a record.
    public var layout: CourseLayout?

    public init(files: [MaterialInput], layout: CourseLayout?) {
        self.files = files
        self.layout = layout
    }
}

// MARK: Core

/// A `MaterialChange` over the file as the page showed it (4.0.x `CourseMaterialsCommand`).
public enum MaterialsAction: Sendable, Equatable {
    case rename(MaterialInput, String, extensionConfirmed: Bool)
    case move(MaterialInput, RelativePath)
    case trash(MaterialInput)
    case downloadAgain(String)
    case undo(MaterialsUndo)
}

public protocol MaterialsStore: Sendable {
    func listing(courseID: Int64, rootID: UUID, rootPath: String) async throws -> MaterialsListing
    /// Waits for the folder to be free. Returns what undoes it; `nil` for `downloadAgain` and `undo`.
    func perform(_ action: MaterialsAction, rootID: UUID, rootPath: String) async throws -> MaterialsUndo?
}

/// Made by `EngineRootServices.materials`, so it shares the root's one gate with the runs.
public struct CoreMaterialsStore: MaterialsStore {
    let lazyDatabase: LazySyncDatabase
    let gate: RootOperationGate
    let fileStore: FileStore?
    /// Tests hold a listing here, inside its lease.
    var whileListing: (@Sendable () async -> Void)? = nil
    /// Core cannot take a file out of the Recycle Bin (`restoreFromTrash` is unsupported), so Undo of a trash
    /// ends the exclusion instead (#920). Not told from the record: its `location` is set on Windows too.
    var binCannotRestore = Self.isWindows

    #if os(Windows)
    private static let isWindows = true
    #else
    private static let isWindows = false
    #endif

    public func perform(_ action: MaterialsAction, rootID: UUID, rootPath: String) async throws -> MaterialsUndo? {
        let database = try await lazyDatabase.database()
        let root = URL(fileURLWithPath: rootPath)
        let actions = LocalFileActions(
            rootID: rootID, rootURL: root, database: database, fileStore: try fileStore ?? FileStore(root: root), gate: gate)
        switch action {
        case .rename(let file, let name, let confirmed):
            if let problem = LocalFileActions.nameProblem(name) { throw LocalFileActionError.invalidName(problem) }
            let (path, identity) = try Self.target(file)
            guard confirmed || !LocalFileActions.changesExtension(from: path.components.last ?? "", to: name) else {
                throw MaterialsFailure.extensionConfirmation
            }
            return .move(try await actions.rename(path, to: name, expectedIdentity: identity))
        case .move(let file, let folder):
            let (path, identity) = try Self.target(file)
            return .move(try await actions.move(path, toFolder: folder, expectedIdentity: identity))
        case .trash(let file):
            let (path, identity) = try Self.target(file)
            return .trash(try await actions.moveToTrash(path, expectedIdentity: identity))
        case .downloadAgain(let id): try await actions.downloadAgain(remoteID: id)
        case .undo(.move(let record)): _ = try await actions.undo(record)
        case .undo(.trash(let record)):
            if binCannotRestore { try await actions.undoWithoutRestoring(record) }
            // Core's `.notInTrash` would say the file is gone.
            else if record.location == nil { throw LocalFileActionError.undoUnavailable }
            else { try await actions.undo(record) }
        }
        return nil
    }

    private static func target(_ file: MaterialInput) throws -> (RelativePath, DirectoryIdentity) {
        guard file.state != .excluded, let path = file.rootPath, let identity = file.identity else { throw LocalFileActionError.changed }
        return (path, identity)
    }

    /// One coherent listing under a lease the sync waits for. No hashing: synced files, the student's own files
    /// and the excluded ones come from a walk of the folder and the database.
    public func listing(courseID: Int64, rootID: UUID, rootPath: String) async throws -> MaterialsListing {
        let database = try await lazyDatabase.database()
        let store = try fileStore ?? FileStore(root: URL(fileURLWithPath: rootPath))
        return try await gate.withLeaseWhenFree(.listingMaterials(UUID())) { [whileListing] in
            await whileListing?()
            guard let scope = try await database.scope(rootID: rootID, courseID: courseID) else { return MaterialsListing(files: [], layout: nil) }
            let folder = try RelativePath(scope.localFolder)
            let prefix = folder.value + "/"
            let entries = try await store.regularFiles(under: folder)
            // Compared as the volume does (`PathKey`), and by course too: a baseline spelled «Lectures/a.pdf» while
            // the disk says «lectures/a.pdf» is still the same synced file, not one of the student's.
            let folderKey = PathKey.of(folder.value) + "/"
            var tracked: [String: String] = [:]
            for baseline in try await database.baselines(rootID: rootID).values {
                let key = PathKey.of(baseline.relativePath.value)
                if tracked[key] == nil, key.hasPrefix(folderKey) || baseline.courseID == courseID { tracked[key] = baseline.remoteID }
            }
            var files = entries.map { entry in
                let remoteID = tracked[PathKey.of(entry.path.value)]
                return MaterialInput(
                    id: remoteID ?? "local:" + entry.path.value, path: String(entry.path.value.dropFirst(prefix.count)),
                    modified: entry.modified.map { Date(timeIntervalSince1970: Double($0) / 1_000_000_000) } ?? .distantPast,
                    bytes: entry.size, state: remoteID == nil ? .personal : .synced, rootPath: entry.path, identity: entry.identity,
                    isHiddenLocal: remoteID == nil && entry.isHidden)
            }
            for item in try await database.excludedItems(rootID: rootID) where item.phase == .excluded {
                let isInside = item.relativePath.value.hasPrefix(prefix)
                guard item.courseID == courseID || (item.courseID == nil && isInside) else { continue }
                files.append(MaterialInput(
                    id: item.remoteID, path: isInside ? String(item.relativePath.value.dropFirst(prefix.count)) : item.relativePath.components.last ?? "",
                    modified: item.excludedAt, bytes: 0, state: .excluded, updatedOnMoodle: item.isUpdatedOnMoodle,
                    isLocallyModified: item.isLocallyModified, rootPath: item.relativePath, identity: item.identity,
                    remoteUpdatedAt: item.remoteUpdatedAt))
            }
            return MaterialsListing(files: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }, layout: scope.layout)
        }
    }
}

extension CoreMaterialsStore {
    init(database: SyncDatabase, gate: RootOperationGate, fileStore: FileStore?) {
        self.init(lazyDatabase: LazySyncDatabase(database), gate: gate, fileStore: fileStore)
    }
}

// MARK: Engine

/// Engine-private bookkeeping of the slice; none of it is published.
struct MaterialsRuntime {
    /// Bumped when the account or the root goes: whatever started before is dropped. A new sign-in to the same
    /// account keeps it, and with it the Undo history (as 4.0.x).
    var epoch: UInt64 = 0
    /// The page on screen: only its listing is read again after a sync.
    var openCourseID: Int64?
    var read: Task<Void, Never>?
    var readSerial: UInt64 = 0
    /// Reads of the page on screen so far, for the tests: a second one cancels the first.
    var readsStarted = 0
    /// `problem` is about a read, so the next good read clears it; an action's stays until the next action.
    var problemIsRead = false
    /// The last action, retained until it has returned even after its account or root is gone.
    var worker: Task<Void, Never>?
    var history: [(undo: MaterialsUndo, courseID: Int64)] = []
    /// The `.listMaterials` in progress; a newer one replaces it.
    var batch: Task<Void, Never>?
    var batchSerial: UInt64 = 0
    /// Grows with every published listing and every action: a batch read before it must not replace them.
    var revision: UInt64 = 0
}

extension EngineSnapshot {
    /// Why no command about the files or folders of a course can run now, whatever its arguments.
    var courseFilesRefusal: EngineStatus? {
        guard account.state != .notConnected else { return .notSignedIn }
        guard !courses.recoveryBlocked, root.state == .authorized, settings.rootID != nil, settings.rootPath != nil else { return .state }
        return nil
    }

    /// `courseFilesRefusal` for the two commands that only list: a folder open for reading answers them.
    var courseListingRefusal: EngineStatus? {
        guard account.state != .notConnected else { return .notSignedIn }
        guard !courses.recoveryBlocked, root.state == .authorized || root.readOnlyUserID != nil,
              settings.rootID != nil, settings.rootPath != nil else { return .state }
        return nil
    }
}

extension BeepbarEngine {
    /// 4.0.x `resetCourseMaterials`. An action already in Core finishes there; its result is dropped.
    func purgeMaterials() {
        materialsRuntime.epoch += 1
        materialsRuntime.worker?.cancel()
        cancelMaterialsRead()
        cancelMaterialsBatch()
        materialsRuntime.openCourseID = nil
        materialsRuntime.history = []
        materialsRuntime.problemIsRead = false
        state.materials = MaterialsSnapshot()
    }

    /// Shutdown: an action waiting for the folder gives up, one already in Core finishes and is recorded.
    func stopMaterials() async {
        materialsRuntime.worker?.cancel()
        await materialsRuntime.worker?.value
        let read = materialsRuntime.read
        cancelMaterialsRead()
        await read?.value
        let batch = materialsRuntime.batch
        cancelMaterialsBatch()
        await batch?.value
    }

    private func cancelMaterialsBatch() {
        materialsRuntime.batch?.cancel()
        materialsRuntime.batchSerial += 1
        state.materials.listingCourseIDs = []
    }

    private func cancelMaterialsRead() {
        materialsRuntime.read?.cancel()
        materialsRuntime.readSerial += 1
        state.materials.loadingCourseID = nil
    }

    // MARK: Listing

    /// `.showMaterials`: the page of a course appeared, or `nil` when it left. Leaving cancels an action still
    /// waiting for the folder; one that already changed the disk keeps its Undo.
    func showMaterials(_ courseID: Int64?) -> CourseOutcome {
        guard platform.materials != nil else { return .rejected(.unsupported) }
        if courseID != materialsRuntime.openCourseID {
            materialsRuntime.worker?.cancel()
            cancelMaterialsRead()
            materialsRuntime.openCourseID = nil
        }
        guard let courseID else { return CourseOutcome() }
        if let refusal = state.courseListingRefusal { return .rejected(refusal) }
        guard state.courses.courses.contains(where: { $0.id == courseID }) else { return .rejected(.notFound) }
        materialsRuntime.openCourseID = courseID
        refreshOpenMaterials()
        return CourseOutcome()
    }

    /// Reads the listing on screen again, if there is one. The caller publishes.
    func refreshOpenMaterials() {
        guard let courseID = materialsRuntime.openCourseID, state.account.state != .notConnected, !state.courses.recoveryBlocked,
              !state.isShutDown, let store = platform.materials, let (rootID, rootPath) = readableRoot else { return }
        cancelMaterialsRead()
        let serial = materialsRuntime.readSerial
        state.materials.loadingCourseID = courseID
        materialsRuntime.readsStarted += 1
        intake.beginWork()
        materialsRuntime.read = Task { [weak self, intake] in
            defer { intake.endWork() }
            let result: Result<MaterialsListing, any Error>
            do { result = .success(try await store.listing(courseID: courseID, rootID: rootID, rootPath: rootPath)) } catch { result = .failure(error) }
            await self?.finishMaterialsRead(courseID, result, serial: serial)
        }
    }

    /// Every cancellation and purge bumps the serial, so an older read never replaces a newer one.
    private func finishMaterialsRead(_ courseID: Int64, _ result: Result<MaterialsListing, any Error>, serial: UInt64) {
        guard serial == materialsRuntime.readSerial, !state.isShutDown else { return }
        state.materials.loadingCourseID = nil
        switch result {
        case .success(let listing):
            materialsRuntime.revision += 1
            state.materials.store(listing, for: courseID)
            if materialsRuntime.problemIsRead { state.materials.problem = nil }
            materialsRuntime.problemIsRead = false
        case .failure(let error):
            state.materials.problem = MaterialsFailure(error)
            materialsRuntime.problemIsRead = true
        }
        publish([.status], rejection: nil)
    }

    /// `.listMaterials`: the listings of several courses at once (Home), published together and only when all
    /// were read. It leaves the page on screen alone and never replaces what landed while it was reading.
    func listMaterials(_ courseIDs: [Int64]) -> CourseOutcome {
        guard let store = platform.materials else { return .rejected(.unsupported) }
        if let refusal = state.courseListingRefusal { return .rejected(refusal) }
        guard let (rootID, rootPath) = readableRoot, !state.isShutDown else { return .rejected(.state) }
        cancelMaterialsBatch()
        guard !courseIDs.isEmpty else { return CourseOutcome() }
        let serial = materialsRuntime.batchSerial
        let revision = materialsRuntime.revision
        state.materials.listingCourseIDs = Set(courseIDs)
        intake.beginWork()
        materialsRuntime.batch = Task { [weak self, intake] in
            defer { intake.endWork() }
            var files: [Int64: MaterialsListing] = [:]
            var complete = true
            for id in courseIDs {
                do {
                    try Task.checkCancellation()
                    files[id] = try await store.listing(courseID: id, rootID: rootID, rootPath: rootPath)
                } catch {
                    complete = false
                    break
                }
            }
            await self?.finishMaterialsBatch(complete ? files : nil, serial: serial, revision: revision)
        }
        return CourseOutcome()
    }

    private func finishMaterialsBatch(_ files: [Int64: MaterialsListing]?, serial: UInt64, revision: UInt64) {
        guard serial == materialsRuntime.batchSerial, !state.isShutDown else { return }
        state.materials.listingCourseIDs = []
        if let files {
            let current = revision == materialsRuntime.revision && !state.materials.isBusy
            for (id, listing) in files where current || state.materials.files[id] == nil { state.materials.store(listing, for: id) }
            if current { state.materials.batchRevision += 1 }
        }
        publish([.status], rejection: nil)
    }

    /// `.cancelMaterialChange`: an action still waiting for the folder gives up; one already in Core finishes.
    func cancelMaterialChange() -> CourseOutcome {
        materialsRuntime.worker?.cancel()
        return CourseOutcome()
    }

    // MARK: Actions

    /// `.changeMaterial`. Not refused during a sync: the action waits for it to leave the folder, as on the Mac.
    func beginMaterialChange(courseID: Int64, id: String, _ change: MaterialChange) -> CourseOutcome {
        guard let file = state.materials.files[courseID]?.first(where: { $0.id == id }) else { return .rejected(.notFound) }
        let action: MaterialsAction
        switch change {
        case .rename(let name, let confirmed): action = .rename(file, name, extensionConfirmed: confirmed)
        case .move(let folder):
            guard let destination = Self.destination(folder, of: file) else { return .rejected(.invalidArgument) }
            action = .move(file, destination)
        case .trash: action = .trash(file)
        case .downloadAgain:
            guard file.state == .excluded else { return .rejected(.state) }
            action = .downloadAgain(id)
        }
        return beginMaterials(action, courseID: courseID)
    }

    /// The course folder is the first component of the file's path; Core refuses any other course.
    static func destination(_ folder: String, of file: MaterialInput) -> RelativePath? {
        guard let course = file.rootPath?.components.first else { return nil }
        return try? RelativePath(folder.isEmpty ? course : course + "/" + folder)
    }

    /// `.undoMaterialChange`: the most recent one, whatever course is on screen.
    func beginMaterialsUndo() -> CourseOutcome {
        guard let last = materialsRuntime.history.last else { return .rejected(.state) }
        return beginMaterials(.undo(last.undo), courseID: last.courseID)
    }

    private func beginMaterials(_ action: MaterialsAction, courseID: Int64) -> CourseOutcome {
        guard let store = platform.materials else { return .rejected(.unsupported) }
        guard state.account.state != .notConnected else { return .rejected(.notSignedIn) }
        guard !state.courses.recoveryBlocked, let (rootID, rootPath) = authorizedRoot else { return .rejected(.state) }
        guard !state.materials.isBusy else { return .rejected(.busy) }
        // A listing read before the action must not be shown after it.
        if state.materials.loadingCourseID == courseID { cancelMaterialsRead() }
        materialsRuntime.revision += 1
        state.materials.isBusy = true
        state.materials.problem = nil
        materialsRuntime.problemIsRead = false
        let epoch = materialsRuntime.epoch
        let previous = materialsRuntime.worker
        intake.beginWork()
        materialsRuntime.worker = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            let result: Result<MaterialsUndo?, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await store.perform(action, rootID: rootID, rootPath: rootPath))
            } catch { result = .failure(error) }
            await self?.finishMaterials(action, courseID: courseID, result, epoch: epoch)
        }
        return CourseOutcome()
    }

    private func finishMaterials(_ action: MaterialsAction, courseID: Int64, _ result: Result<MaterialsUndo?, any Error>, epoch: UInt64) {
        guard epoch == materialsRuntime.epoch, !state.isShutDown else {
            platform.log.log(.info, "stale materials action discarded")
            return
        }
        state.materials.isBusy = false
        switch result {
        case .success(let undo):
            if case .undo = action { materialsRuntime.history.removeLast() }
            if let undo { materialsRuntime.history.append((undo, courseID)) }
            if case .downloadAgain(let id) = action {
                materialsRuntime.history.removeAll { if case .trash(let record) = $0.undo { record.remoteID == id } else { false } }
            }
        case .failure(is CancellationError): break
        case .failure(let error):
            state.materials.problem = MaterialsFailure(error)
            // It can never succeed: keeping it would hide the older ones, which still can.
            if case .undo = action, let error = error as? LocalFileActionError, [.undoUnavailable, .notInTrash].contains(error) {
                materialsRuntime.history.removeLast()
            }
        }
        state.materials.lastUndo = materialsRuntime.history.last?.undo
        state.materials.undo = materialsRuntime.history.last?.undo.message
        state.materials.undoDepth = materialsRuntime.history.count
        // A refused action may have settled an interrupted one first, so the listing is read again anyway. One
        // that is not on screen is dropped: it is read when its page opens.
        if courseID == materialsRuntime.openCourseID { refreshOpenMaterials() } else { state.materials.drop(courseID) }
        publish([.status], rejection: nil)
        // A rename or a move carries an open conflict with it (#367): its path changed. A run reads them at its end.
        if !state.sync.isActive, choiceRuntime.task == nil { reloadChoicesAfterRun() }
    }
}
