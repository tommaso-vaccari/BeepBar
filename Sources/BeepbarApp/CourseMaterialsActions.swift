import AppKit
import SwiftUI
import BeepbarCore

/// Point-of-action dispatch with a generation tied to selection and view lifetime. A delayed
/// lookup must never open the previous row after another selection, filter, root or page wins.
/// The resolver belongs to the source owner; this coordinator performs no file/database reads.
@MainActor final class CourseMaterialsActions: ObservableObject {
    @Published private(set) var selection: String?
    @Published private(set) var problem: ActivityItemProblem?
    @Published var previewURL: URL?
    private var generation = UUID()
    private var mutationTask: Task<Void, Never>?
    private let opener: any ActivityFileOpening
    private let copyPath: (String) -> Void

    init(opener: any ActivityFileOpening = WorkspaceFileOpener(), copyPath: @escaping (String) -> Void = {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString($0, forType: .string)
    }) {
        self.opener = opener
        self.copyPath = copyPath
    }

    /// Selection itself invalidates a lookup, including one started from a context menu.
    func select(_ id: String?) {
        generation = UUID(); selection = id; problem = nil; previewURL = nil
    }

    /// Escape belongs to the page only while it can dismiss something. Clearing selection
    /// also invalidates a suspended resolver, so it cannot reopen a dismissed preview (#340).
    @discardableResult func escape(panelOpen: Bool) -> Bool {
        guard selection != nil || previewURL != nil || panelOpen else { return false }
        select(nil)
        return true
    }

    /// Invalidates pending work when the source/view disappears or its visible rows change.
    func invalidate() { generation = UUID(); previewURL = nil; problem = nil }

    /// Selection/row invalidation must never cancel an explicit mutation queued behind sync.
    /// Only leaving the page cancels interruptible work; the controller retains committed Undo.
    @discardableResult func mutate(_ command: CourseMaterialsCommand,
                                  perform: @escaping @MainActor (CourseMaterialsCommand) async -> Void) -> Task<Void, Never>? {
        guard mutationTask == nil else { return nil }
        let task = Task { @MainActor in
            await perform(command)
            mutationTask = nil
        }
        mutationTask = task
        return task
    }

    func disappear() {
        invalidate()
        mutationTask?.cancel()
    }

    /// Every sync mutation is rejected before resolving anything, even if a future shortcut
    /// bypasses disabled controls. Unknown/executable types retain Activity's Finder fallback.
    func perform(_ action: CourseMaterialsAction, file: CourseMaterialsFile,
                 resolve: (CourseMaterialsFile) async -> ActivityFileAction) async {
        guard action.enabled(for: file) else { return }
        select(file.id)
        let token = generation
        let result = await resolve(file)
        guard generation == token else { return }
        let url: URL
        switch result {
        case .missing: problem = .missing; return
        case .unreadable: problem = .unreadable; return
        case .open(let target), .reveal(let target): url = target
        }
        if action == .copyPath { copyPath(url.path) }
        else if action == .reveal { opener.reveal(url) }
        else if case .reveal = result { opener.reveal(url) }
        else if action == .preview { previewURL = url }
        else if action == .open { opener.open(url) }
    }
}

/// Keep typed Core failures until rendering: resolving errorDescription here follows a language
/// switch. Unknown I/O failures use app-owned bilingual text rather than a cached system string.
nonisolated enum CourseMaterialsFailure: Error, Sendable, Equatable {
    case local(LocalFileActionError)
    case unavailable
    case extensionConfirmation
    init(_ error: Error) {
        self = (error as? Self) ?? (error as? LocalFileActionError).map(Self.local) ?? .unavailable
    }
    var message: String { bilingualMessage.text }
    var bilingualMessage: BilingualText {
        switch self {
        case .local(let error): error.bilingualMessage
        case .unavailable: Self.fallback
        case .extensionConfirmation: BilingualText("Conferma prima il cambio di estensione.", "Confirm the extension change first.")
        }
    }
    static var fallback: BilingualText {
        BilingualText("Impossibile completare l’operazione. Aggiorna la pagina e riprova.",
                      "Couldn’t complete the operation. Refresh the page and try again.")
    }
}

/// Validation is shared by the inline field and the controller, including keyboard submission.
nonisolated enum CourseMaterialsRenameDecision: Equatable {
    case invalid(LocalFileActionError.NameProblem), confirmExtension, ready
    nonisolated static func resolve(from old: String, to new: String, confirmed: Bool) -> Self {
        if let problem = LocalFileActions.nameProblem(new) { return .invalid(problem) }
        if !confirmed && LocalFileActions.changesExtension(from: old, to: new) { return .confirmExtension }
        return .ready
    }
}

/// A captured user choice; extension confirmation travels with the exact submitted name.
nonisolated enum CourseMaterialsCommand: Sendable {
    case rename(CourseMaterialsFile, String, extensionConfirmed: Bool = false)
    case move(CourseMaterialsFile, RelativePath)
    case trash(CourseMaterialsFile)
    case downloadAgain(String)
    case undo(CourseMaterialsUndo)
}

/// Never persisted; the controller drops the complete history with the root/account epoch.
nonisolated enum CourseMaterialsUndo: Sendable, Equatable {
    case move(LocalMoveRecord), trash(LocalTrashRecord)
    var message: String {
        switch self {
        case .move(let record):
            let name = record.to.components.last ?? ""
            if record.remoteID == nil {
                return tr("Spostato in «\(name)»", "Moved to “\(name)”")
            }
            if record.from.components.dropLast() == record.to.components.dropLast() {
                return tr("Rinominato in «\(name)» · resta sincronizzato", "Renamed to “\(name)” · stays synced")
            }
            return tr("Spostato in «\(name)» · resta sincronizzato", "Moved to “\(name)” · stays synced")
        case .trash(let record):
            let name = record.path.components.last ?? ""
            if record.remoteID == nil { return tr("«\(name)» nel Cestino", "“\(name)” in Trash") }
            return tr("«\(name)» nel Cestino · non verrà più scaricato", "“\(name)” in Trash · will no longer be downloaded")
        }
    }
}

/// One actor per root/account, created without I/O. All FileStore construction, directory reads
/// and Core calls run on this actor. The gate is supplied by the controller, never created here.
actor CourseMaterialsRepository {
    let rootID: UUID
    let rootURL: URL
    private let database: SyncDatabase
    private let gate: RootOperationGate
    private var storage: (FileStore, LocalFileActions)?
    private let suppliedStore: FileStore?

    init(rootID: UUID, rootURL: URL, database: SyncDatabase, gate: RootOperationGate,
         fileStore: FileStore? = nil) {
        self.suppliedStore = fileStore
        self.rootID = rootID; self.rootURL = rootURL; self.database = database
        self.gate = gate
    }

    private func prepared() async throws -> (FileStore, LocalFileActions) {
        try Task.checkCancellation()
        if let storage { return storage }
        let store = try suppliedStore ?? FileStore(root: rootURL)
        let actions = LocalFileActions(rootID: rootID, rootURL: rootURL, database: database, fileStore: store, gate: gate)
        storage = (store, actions)
        return (store, actions)
    }

    func perform(_ command: CourseMaterialsCommand) async throws -> CourseMaterialsUndo? {
        let (_, actions) = try await prepared()
        switch command {
        case .rename(let file, let name, let confirmed):
            switch CourseMaterialsRenameDecision.resolve(from: file.name, to: name, confirmed: confirmed) {
            case .invalid(let problem): throw LocalFileActionError.invalidName(problem)
            case .confirmExtension: throw CourseMaterialsFailure.extensionConfirmation
            case .ready: break
            }
            let (path, identity) = try target(file)
            return .move(try await actions.rename(path, to: name, expectedIdentity: identity))
        case .move(let file, let folder):
            let (path, identity) = try target(file)
            return .move(try await actions.move(path, toFolder: folder, expectedIdentity: identity))
        case .trash(let file):
            let (path, identity) = try target(file)
            return .trash(try await actions.moveToTrash(path, expectedIdentity: identity))
        case .downloadAgain(let id):
            // Core also handles a put-back and calls restoreExcluded when appropriate.
            try await actions.downloadAgain(remoteID: id)
        case .undo(.trash(let record)): try await actions.undo(record)
        case .undo(.move(let record)): _ = try await actions.undo(record)
        }
        return nil
    }

    private func target(_ file: CourseMaterialsFile) throws -> (RelativePath, DirectoryIdentity) {
        guard !file.isExcluded, let path = file.rootPath, let identity = file.identity else {
            throw LocalFileActionError.changed
        }
        return (path, identity)
    }

    #if DEBUG
    private var beforeListingForTesting: (@Sendable () async -> Void)?
    func setBeforeListingForTesting(_ hook: @escaping @Sendable () async -> Void) {
        beforeListingForTesting = hook
    }
    private func pauseListingForTesting() async { await beforeListingForTesting?() }
    #endif

    /// Coherent listing under a read-specific lease that sync waits for. No hashing: personal files, tracked
    /// files and exclusions come from a no-follow walk and the database, never from View.body.
    func listing(courseID: Int64) async throws -> [Int64: [CourseMaterialsFile]] {
        let (store, _) = try await prepared()
        return try await gate.withLeaseWhenFree(.listingMaterials(UUID())) {
            #if DEBUG
            await self.pauseListingForTesting()
            #endif
            let baselines = try await self.database.baselines(rootID: self.rootID)
            let exclusions = try await self.database.excludedItems(rootID: self.rootID)
            let scopes = try await self.database.scopes(rootID: self.rootID)
            var result: [Int64: [CourseMaterialsFile]] = [:]
            for scope in scopes where scope.courseID == courseID {
                try Task.checkCancellation()
                let folder = try RelativePath(scope.localFolder)
                let prefix = folder.value + "/"
                let entries = try await store.regularFiles(under: folder)
                // Match on PathKey (normalization- and case-insensitive, like the volume itself) and also on the
                // course id: a baseline recorded as «Lectures/a.pdf» while the disk (or the scope's folder) spells
                // it «lectures/a.pdf» used to look untracked, so every synced file showed «Yours». Read-only.
                let folderKey = PathKey.of(folder.value) + "/"
                var tracked: [String: String] = [:]
                for baseline in baselines.values {
                    let key = PathKey.of(baseline.relativePath.value)
                    guard key.hasPrefix(folderKey) || baseline.courseID == scope.courseID else { continue }
                    if tracked[key] == nil { tracked[key] = baseline.remoteID }
                }
                var files = entries.map { entry -> CourseMaterialsFile in
                    let remoteID = tracked[PathKey.of(entry.path.value)]
                    return CourseMaterialsFile(id: remoteID ?? "local:" + entry.path.value,
                        path: String(entry.path.value.dropFirst(prefix.count)),
                        modified: entry.modified.map { Date(timeIntervalSince1970: Double($0) / 1_000_000_000) } ?? .distantPast,
                        bytes: entry.size, state: remoteID == nil ? .personal : .synced,
                        rootPath: entry.path, identity: entry.identity, isHiddenLocal: remoteID == nil && entry.isHidden)
                }
                files += exclusions.filter {
                    $0.phase == .excluded && ($0.courseID == scope.courseID || ($0.courseID == nil && $0.relativePath.value.hasPrefix(prefix)))
                }.map { item in
                    CourseMaterialsFile(id: item.remoteID,
                        path: item.relativePath.value.hasPrefix(prefix) ? String(item.relativePath.value.dropFirst(prefix.count)) : item.relativePath.components.last ?? "",
                        modified: item.excludedAt, bytes: 0, state: .excluded, rootPath: item.relativePath,
                        identity: item.identity, remoteUpdatedAt: item.remoteUpdatedAt, updatedOnMoodle: item.isUpdatedOnMoodle,
                        isLocallyModified: item.isLocallyModified)
                }
                result[scope.courseID] = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            }
            return result
        }
    }

    /// Re-resolves tracked ids at click time; personal files must retain their displayed identity.
    func resolve(_ file: CourseMaterialsFile) async -> ActivityFileAction {
        do {
            let (store, _) = try await prepared()
            let path: RelativePath?
            if file.state == .personal {
                guard let original = file.rootPath,
                      try await store.regularFileIdentity(original) == file.identity else { return .missing }
                path = original
            } else { path = try await database.baseline(rootID: rootID, remoteID: file.id)?.relativePath }
            guard let path else { return .missing }
            return ActivityFilePolicy.action(trackedPath: path, root: rootURL, fileState: try await store.openableFileState(path))
        } catch { return .unreadable }
    }
}
