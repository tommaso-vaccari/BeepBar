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
