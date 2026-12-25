import AppKit
import SwiftUI
import BeepbarCore
import BeepbarEngine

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
    init(_ failure: MaterialsFailure) {
        switch failure {
        case .local(let error): self = .local(error)
        case .extensionConfirmation: self = .extensionConfirmation
        case .unavailable: self = .unavailable
        }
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

/// The last file action of this session, as the engine keeps it.
typealias CourseMaterialsUndo = MaterialsUndo

/// Read-only: what a click on a listed file opens, looked up when clicked, off the main actor.
/// One per root and account, created without I/O.
actor CourseMaterialsResolver {
    private let rootID: UUID
    private let rootURL: URL
    private let database: SyncDatabase
    private var fileStore: FileStore?

    init(rootID: UUID, rootURL: URL, database: SyncDatabase, fileStore: FileStore? = nil) {
        self.rootID = rootID; self.rootURL = rootURL; self.database = database
        self.fileStore = fileStore
    }

    /// Re-resolves tracked ids at click time; personal files must retain their displayed identity.
    func resolve(_ file: CourseMaterialsFile) async -> ActivityFileAction {
        do {
            let store = try fileStore ?? FileStore(root: rootURL)
            fileStore = store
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
