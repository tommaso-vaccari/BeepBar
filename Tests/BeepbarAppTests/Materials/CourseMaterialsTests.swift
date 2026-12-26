import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Fixtures exercise the shipped pure model; no account, filesystem or global language changes.
@Suite struct CourseMaterialsTests {
    private func file(_ id: String, _ path: String, _ seconds: Double = 0, _ bytes: Int64 = 10,
                      _ state: CourseMaterialsFile.State = .synced) -> CourseMaterialsFile {
        CourseMaterialsFile(id: id, path: path, modified: Date(timeIntervalSince1970: seconds), bytes: bytes, state: state)
    }
    private var fixtures: [CourseMaterialsFile] {
        [file("a", "Slide/A.pdf", 30, 200), file("b", "Slide/Sub/B.pdf", 10, 300, .new),
         file("c", "Slide/C.pdf", 20, 100, .modified), file("d", "Notes/D.md", 40, 50, .personal),
         file("e", "Slide/E.pdf", 50, 400, .excluded), file("f", "Notes/F.pdf", 60, 500, .trashed)]
    }

    /// Descendant counts exclude excluded/trash files, include nested files and remain truthful
    /// when a folder is collapsed. Equal folder names in separate branches never share identity.
    @Test func treeCountsAndCollapse() {
        var model = CourseMaterialsModel(files: fixtures)
        #expect(model.rows.filter(\.isFolder).map(\.count) == [3, 1, 1])
        #expect(model.rows.first { $0.file?.id == "b" }?.depth == 2)
        model.collapsed = ["Slide"]
        #expect(model.rows.compactMap(\.file).map(\.id) == ["d"])
        #expect(model.rows.first?.count == 3)
        model = CourseMaterialsModel(files: [file("x", "A/Sub/X.pdf"), file("y", "B/Sub/Y.pdf")], collapsed: ["A/Sub"])
        #expect(model.rows.compactMap(\.file).map(\.id) == ["y"])
        #expect(Set(model.rows.map(\.id)).count == model.rows.count)
        // Presentation input cannot crash the tree by recursively descending an empty prefix.
        #expect(CourseMaterialsModel(files: [file("bad", "/A.pdf")]).rows.count == 1)
    }

    /// New/Yours show exactly their states, automatically expand matching paths and do not
    /// leak excluded entries or leave empty folders from another filter.
    /// System clutter (.DS_Store, AppleDouble files, Thumbs.db, __MACOSX…) is never listed: no rows, no count, not
    /// in the excluded section, not in the other view modes. Other hidden items such as .git and .venv stay listed.
    @Test func systemClutterIsNotListed() {
        func hidden(_ id: String, _ path: String, _ state: CourseMaterialsFile.State = .personal) -> CourseMaterialsFile {
            var entry = file(id, path, 0, 10, state); entry.isHiddenLocal = true; return entry
        }
        let model = CourseMaterialsModel(files: [file("a", "Slide/A.pdf"), file("m", "muon/main.py", 0, 10, .personal),
            hidden("ds", ".DS_Store"), hidden("ds2", "muon/.DS_Store"), hidden("ad", "Slide/._A.pdf"),
            file("tb", "Slide/Thumbs.db", 0, 10, .personal), file("mx", "__MACOSX/Slide/A.pdf", 0, 10, .personal),
            hidden("t", "muon/.DS_Store", .trashed), hidden("g", "muon/.git/HEAD"), hidden("v", "muon/.venv/bin/python")])
        #expect(model.total == 4)
        #expect(model.excluded.isEmpty)
        #expect(model.rows.compactMap(\.file).map(\.id).sorted() == ["a", "g", "m", "v"])
        #expect(model.children(of: "muon").folders.map(\.name) == [".git", ".venv"])
        #expect(model.children(of: "").files.isEmpty)
        #expect(!CourseMaterialsFile.isSystemClutter(path: "Notes/.env"))
        #expect(!CourseMaterialsFile.isSystemClutter(path: "Slide/Icon.pdf"))
    }

    @Test func filtersAndBadges() {
        var model = CourseMaterialsModel(files: fixtures, filter: .new, collapsed: ["Slide", "Slide/Sub"])
        #expect(model.rows.compactMap(\.file).map(\.id) == ["b"])
        #expect(model.rows.filter(\.isFolder).map(\.count) == [1, 1])
        model.filter = .mine
        #expect(Set(model.rows.compactMap(\.file).map(\.id)) == ["c", "d"])
        model.filter = .all; model.collapsed = []
        #expect(model.rows.compactMap(\.file).count == 4)
        #expect(fixtures[0].badge == nil)
        #expect(fixtures[1].badge == tr("Nuovo", "New"))
        #expect(fixtures[2].badge == tr("Modificato da te", "Edited by you"))
        #expect(fixtures[3].badge == tr("Tuo", "Yours"))
    }

    /// Each sort uses metadata rather than formatted strings; reverse and equal-value ties are
    /// deterministic, including non-ASCII names. Folder grouping is preserved.
    @Test func sortNameDateSize() {
        let files = [file("z", "S/Z.pdf", 10, 400), file("a", "S/A.pdf", 30, 200), file("b", "S/B.pdf", 20, 300)]
        var model = CourseMaterialsModel(files: files)
        #expect(model.rows.compactMap(\.file).map(\.id) == ["a", "b", "z"])
        model.sort = .date
        #expect(model.rows.compactMap(\.file).map(\.id) == ["z", "b", "a"])
        model.sort = .size
        #expect(model.rows.compactMap(\.file).map(\.id) == ["a", "b", "z"])
        model.ascending = false
        #expect(model.rows.compactMap(\.file).map(\.id) == ["z", "b", "a"])
        model = CourseMaterialsModel(files: [file("z", "S/È.pdf"), file("a", "S/È.pdf")], sort: .size)
        #expect(model.rows.compactMap(\.file).map(\.id) == ["a", "z"])
    }

    @Test func nameSortPreservesNaturalOrderTiesAndFolders() {
        let files = [file("ten", "S/File 10.pdf"), file("z", "S/File 2.pdf"), file("a", "S/File 2.pdf"),
                     file("hidden", "S/Sub/File 1.pdf"), file("other", "T/File 3.pdf")]
        var model = CourseMaterialsModel(files: files, collapsed: ["S/Sub"])
        #expect(model.rows.map(\.id) == ["folder:S", "folder:S/Sub", "file:a", "file:z", "file:ten", "folder:T", "file:other"])
        #expect(model.rows.first { $0.id == "file:a" }?.name == "File 2.pdf")
        model.ascending = false
        #expect(model.rows.compactMap(\.file).map(\.id) == ["ten", "a", "z", "other"])
        model.collapsed = []
        #expect(model.rows.first { $0.id == "file:hidden" }?.depth == 2)
    }

    /// Footer totals describe the full course, never the active filter. Time appears only when
    /// known and the link exists exactly when there are excluded/trash entries.
    @Test func footerAndExcludedLink() {
        var model = CourseMaterialsModel(files: fixtures)
        #expect(model.total == 4)
        #expect(model.excluded.count == 2)
        #expect(model.excludedLink == tr("2 esclusi", "2 excluded"))
        #expect(!model.footer.contains(tr("sincronizzati alle", "synced at")))
        let date = Date(timeIntervalSince1970: 3600)
        model.syncedAt = date
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_GB_POSIX"); formatter.dateFormat = "H:mm"
        #expect(model.footer.contains(formatter.string(from: date)))
        let footer = model.footer
        model.filter = .new
        #expect(model.footer == footer)
        model = CourseMaterialsModel(files: [fixtures[4]])
        #expect(model.excludedLink == tr("1 escluso", "1 excluded"))
        model = CourseMaterialsModel(files: [])
        #expect(model.excludedLink == nil)
    }

    /// Empty filter results differ from an empty course and never invent a placeholder file.
    @Test func emptyStates() {
        var model = CourseMaterialsModel(files: [])
        #expect(model.rows.isEmpty)
        #expect(model.emptyText == tr("Nessun materiale in questo corso.", "No materials in this course."))
        model.filter = .new
        #expect(model.emptyText == tr("Nessun file nuovo.", "No new files."))
        model.filter = .mine
        #expect(model.emptyText == tr("Nessun file tuo o modificato da te.", "No personal files or files edited by you."))
        #expect(CourseMaterialsModel(files: [fixtures[4], fixtures[5]]).rows.isEmpty)
    }

    /// Explicit expected actions prevent a future action being accidentally enabled merely by
    /// changing the UI. All six sync mutations stay disabled for every file state in wave 3c.
    @Test func syncActionsStayDisabled() {
        let mutations: [CourseMaterialsAction] = [.rename, .move, .trash, .exclude, .restore, .include]
        for file in fixtures {
            for action in mutations { #expect(action.changesSync); #expect(!action.enabled(for: file)) }
            for action in [CourseMaterialsAction.preview, .open, .reveal, .copyPath] {
                #expect(!action.changesSync)
                #expect(action.enabled(for: file) == !file.isExcluded)
            }
        }
        #expect(!CourseMaterialsAction.wave5Help.isEmpty)
    }

    /// Normal/personal/edited/new files retain all context actions, while excluded and trashed
    /// entries offer only the appropriate disabled recovery actions.
    @Test func contextMenusPerState() {
        for file in fixtures.prefix(4) {
            #expect(CourseMaterialsAction.menu(for: file) == [.preview, .open, .reveal, .rename, .move, .copyPath, .trash, .exclude])
        }
        #expect(CourseMaterialsAction.menu(for: fixtures[4]) == [.include])
        #expect(CourseMaterialsAction.menu(for: fixtures[5]) == [.restore, .include])
    }

    /// P1 regression: previous/next use visible tree order, never wrap at either end,
    /// and never include excluded, collapsed or filtered-out files.
    @Test func quickLookNavigationEnds() {
        var model = CourseMaterialsModel(files: fixtures)
        // Nested folders precede their parent's leaves, exactly as drawn in the table.
        #expect(model.rows.compactMap(\.file).map(\.id) == ["b", "a", "c", "d"])
        #expect(model.adjacentPreview(selection: "b", offset: -1) == nil)
        #expect(model.adjacentPreview(selection: "b", offset: 1)?.id == "a")
        #expect(model.adjacentPreview(selection: "a", offset: -1)?.id == "b")
        #expect(model.adjacentPreview(selection: "d", offset: 1) == nil)
        #expect(model.adjacentPreview(selection: "missing", offset: 1) == nil)
        model.ascending = false
        #expect(model.adjacentPreview(selection: "b", offset: 1)?.id == "c")
        model.collapsed = ["Slide"]
        #expect(model.adjacentPreview(selection: "d", offset: -1) == nil)
        #expect(model.adjacentPreview(selection: "b", offset: 1) == nil)
        model.filter = .new
        #expect(model.adjacentPreview(selection: "b", offset: 1) == nil)
        #expect(model.adjacentPreview(selection: "b", offset: -1) == nil)
        #expect(CourseMaterialsModel(files: []).adjacentPreview(selection: nil, offset: 1) == nil)
    }

    /// Space previews the selected visible file, never a folder, a hidden file, an excluded
    /// entry, or a stale selection left over from a filter/listing change.
    @Test func quickLookSelection() {
        var model = CourseMaterialsModel(files: fixtures)
        #expect(model.previewTarget(selection: "b")?.id == "b")
        let invalid: [String?] = [nil, "folder:Slide", "e", "f", "missing"]
        for id in invalid {
            #expect(model.previewTarget(selection: id) == nil)
        }
        model.collapsed = ["Slide"]
        #expect(model.previewTarget(selection: "b") == nil)
        model.filter = .new
        #expect(model.previewTarget(selection: "b")?.id == "b")
        #expect(model.previewTarget(selection: "a") == nil)
    }
}

/// The action seam proves real dispatch without opening apps or putting URLs on the pasteboard.
@MainActor @Suite struct CourseMaterialsActionTests {
    private final class Opener: ActivityFileOpening {
        var opened: [URL] = []
        var revealed: [URL] = []
        func open(_ url: URL) { opened.append(url) }
        func reveal(_ url: URL) { revealed.append(url) }
    }
    private var file: CourseMaterialsFile {
        CourseMaterialsFile(id: "a", path: "S/A.pdf", modified: .distantPast, bytes: 10)
    }
    private var url: URL { URL(fileURLWithPath: "/synthetic/A.pdf") }

    /// An idle table must let Escape reach its parent. Selection, native preview and a
    /// sample/excluded panel each consume it once and clear pending native preview state.
    @Test func escapeOnlyWhenDismissible() {
        let actions = CourseMaterialsActions(opener: Opener(), copyPath: { _ in })
        #expect(!actions.escape(panelOpen: false))
        actions.select("a")
        #expect(actions.escape(panelOpen: false))
        #expect(actions.selection == nil)
        #expect(!actions.escape(panelOpen: false))
        actions.previewURL = url
        #expect(actions.escape(panelOpen: false))
        #expect(actions.previewURL == nil)
        #expect(actions.escape(panelOpen: true))
        #expect(!actions.escape(panelOpen: false))
    }

    /// P1 regression: a resolver that finishes after selection changes must do nothing. Tests
    /// the actual coordinator called by the view, with a suspended lookup rather than a timer.
    @Test func delayedPreviewCannotOutliveSelection() async {
        let opener = Opener()
        let actions = CourseMaterialsActions(opener: opener, copyPath: { _ in })
        var pending: CheckedContinuation<ActivityFileAction, Never>?
        var work: Task<Void, Never>?
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            work = Task { @MainActor in
                await actions.perform(.preview, file: file) { _ in
                    await withCheckedContinuation { continuation in
                        pending = continuation
                        started.resume()
                    }
                }
            }
        }
        actions.select("b")
        pending?.resume(returning: .open(url))
        await work?.value
        #expect(actions.selection == "b")
        #expect(actions.previewURL == nil)
        #expect(opener.opened.isEmpty && opener.revealed.isEmpty)
    }

    /// Leaving the view/filter also invalidates lookups even when the selected id is unchanged.
    @Test func delayedOpenCannotOutliveView() async {
        let opener = Opener()
        let actions = CourseMaterialsActions(opener: opener, copyPath: { _ in })
        var pending: CheckedContinuation<ActivityFileAction, Never>?
        var work: Task<Void, Never>?
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            work = Task { @MainActor in
                await actions.perform(.open, file: file) { _ in
                    await withCheckedContinuation { continuation in pending = continuation; started.resume() }
                }
            }
        }
        actions.invalidate()
        pending?.resume(returning: .open(url))
        await work?.value
        #expect(opener.opened.isEmpty && opener.revealed.isEmpty)
    }

    /// Proves that UI disabling is enforced by dispatch itself; mutations never even look up a
    /// file. An accidental future shortcut cannot write to sync through this coordinator.
    @Test func disabledActionsNeverResolve() async {
        let actions = CourseMaterialsActions(opener: Opener(), copyPath: { _ in })
        var calls = 0
        for action in [CourseMaterialsAction.rename, .move, .trash, .exclude, .restore, .include] {
            await actions.perform(action, file: file) { _ in calls += 1; return .open(url) }
        }
        #expect(calls == 0)
        #expect(actions.selection == nil)
    }

    /// Read-only actions reach the right platform seam. Preview selects its real URL, while
    /// the Activity safety policy's reveal result never opens/quick-looks unknown executables.
    @Test func openFinderPreviewAndCopy() async {
        let opener = Opener()
        var copied: [String] = []
        let actions = CourseMaterialsActions(opener: opener, copyPath: { copied.append($0) })
        await actions.perform(.open, file: file) { _ in .open(url) }
        #expect(opener.opened == [url])
        await actions.perform(.reveal, file: file) { _ in .open(url) }
        #expect(opener.revealed == [url])
        await actions.perform(.preview, file: file) { _ in .open(url) }
        #expect(actions.previewURL == url)
        await actions.perform(.copyPath, file: file) { _ in .open(url) }
        #expect(copied == [url.path])
        await actions.perform(.preview, file: file) { _ in .reveal(url) }
        #expect(actions.previewURL == nil)
        #expect(opener.opened == [url])
        #expect(opener.revealed == [url, url])
    }

    /// Missing and unreadable results preserve Activity's exact localizable problem state.
    @Test func missingAndUnreadableMessages() async {
        let opener = Opener()
        let actions = CourseMaterialsActions(opener: opener, copyPath: { _ in })
        await actions.perform(.open, file: file) { _ in .missing }
        #expect(actions.problem == .missing)
        #expect(actions.problem?.message == ActivityItemProblem.missing.message)
        await actions.perform(.preview, file: file) { _ in .unreadable }
        #expect(actions.problem == .unreadable)
        #expect(actions.problem?.message == ActivityItemProblem.unreadable.message)
        #expect(actions.previewURL == nil)
        #expect(opener.opened.isEmpty && opener.revealed.isEmpty)
    }
}
