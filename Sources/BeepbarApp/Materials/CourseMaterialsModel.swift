import Foundation
import BeepbarCore
import BeepbarEngine

/// A read-only listing entry, supplied by a controller rather than discovered while drawing.
/// `path` is relative to the course, for presentation only; actions resolve `id` again.
nonisolated struct CourseMaterialsFile: Identifiable, Equatable, Sendable {
    enum State: Sendable, Equatable { case synced, new, modified, personal, excluded, trashed }
    let id: String
    let path: String
    let modified: Date
    let bytes: Int64
    var state: State = .synced
    /// Captured by FileStore off the main actor. Mutations never trust the display path.
    var rootPath: RelativePath? = nil
    var identity: DirectoryIdentity? = nil
    var remoteUpdatedAt: Date? = nil
    var updatedOnMoodle = false
    var isLocallyModified = false
    var isHiddenLocal = false
    var excludedEdits: String? {
        isExcluded && isLocallyModified ? tr("Modifiche tue nel Cestino", "Your edits are in the Trash") : nil
    }
    var name: String { (path as NSString).lastPathComponent }
    var fileExtension: String { (name as NSString).pathExtension }
    /// Folder part of `path` ("" for a file at the course root).
    var folder: String { (path as NSString).deletingLastPathComponent }
    var isExcluded: Bool { state == .excluded || state == .trashed }
    /// Files the operating system leaves in folders (Finder and Windows Explorer metadata, AppleDouble
    /// resource forks, volume bookkeeping folders). Matched by name, never by the hidden flag.
    var isSystemClutter: Bool { Self.isSystemClutter(path: path) }
    nonisolated static let systemClutterNames: Set<String> = [".DS_Store", ".localized", "Icon\r", "Thumbs.db", "ehthumbs.db",
                                                              "ehthumbs_vista.db", "desktop.ini", "Desktop.ini", ".directory"]
    nonisolated static let systemClutterFolders: Set<String> = [".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems",
                                                                ".DocumentRevisions-V100", "$RECYCLE.BIN", "__MACOSX"]
    nonisolated static func isSystemClutter(path: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        guard let name = components.last else { return false }
        if systemClutterNames.contains(name) || name.hasPrefix("._") { return true }
        return components.dropLast().contains { systemClutterFolders.contains($0) }
    }
    var badge: String? {
        switch state {
        case .new: tr("Nuovo", "New")
        case .modified: tr("Modificato da te", "Edited by you")
        case .personal: tr("Tuo", "Yours")
        default: nil
        }
    }
}

/// Decisions shared by the table, its context menu and keyboard preview (#340).
nonisolated enum CourseMaterialsAction: String, CaseIterable, Sendable {
    case preview, open, reveal, rename, move, copyPath, trash, exclude, restore, include
    var changesSync: Bool { [.rename, .move, .trash, .exclude, .restore, .include].contains(self) }
    var title: String {
        switch self {
        case .preview: tr("Anteprima", "Preview")
        case .open: tr("Apri", "Open")
        case .reveal: tr("Mostra nel Finder", "Show in Finder")
        case .rename: tr("Rinomina", "Rename")
        case .move: tr("Sposta in", "Move to")
        case .copyPath: tr("Copia il percorso", "Copy Path")
        case .trash: tr("Sposta nel Cestino", "Move to Trash")
        case .exclude: tr("Escludi", "Exclude")
        case .restore: tr("Ripristina", "Restore")
        case .include: tr("Scarica di nuovo", "Download again")
        }
    }
    var shortcut: String {
        switch self {
        case .preview: tr("Spazio", "Space")
        case .open: "⌘↓"
        case .reveal: "⌥⌘R"
        case .rename: "⏎"
        case .copyPath: "⌥⌘C"
        case .trash: "⌘⌫"
        default: ""
        }
    }
    static var wave5Help: String { tr("Disponibile con la wave 5.", "Available with wave 5.") }
    func enabled(for file: CourseMaterialsFile) -> Bool { !changesSync && !file.isExcluded }
    /// Fixtures remain read-only; only a live owner can authorize a supported mutation.
    func enabled(for file: CourseMaterialsFile, live: Bool) -> Bool {
        guard changesSync else { return enabled(for: file) }
        guard live else { return false }
        if self == .include { return file.isExcluded }
        return [.rename, .move, .trash].contains(self) && !file.isExcluded && file.identity != nil
    }
    static func menu(for file: CourseMaterialsFile) -> [Self] {
        switch file.state {
        case .excluded: [.include]
        case .trashed: [.restore, .include]
        default: [.preview, .open, .reveal, .rename, .move, .copyPath, .trash, .exclude]
        }
    }
}

/// A flattened tree preserves folder identity across filters and collapse operations.
nonisolated struct CourseMaterialsRow: Identifiable, Equatable {
    let id: String
    let name: String
    let depth: Int
    let count: Int
    let file: CourseMaterialsFile?
    var isFolder: Bool { file == nil }
}

/// Pure presentation of an injected listing. No database, file or controller work occurs here.
nonisolated struct CourseMaterialsModel {
    enum Filter: String, CaseIterable { case all, new, mine
        var title: String {
            switch self { case .all: tr("Tutti", "All"); case .new: tr("Nuovi", "New"); case .mine: tr("Tuoi", "Yours") }
        }
    }
    enum Sort: String, CaseIterable { case name, date, size
        var title: String {
            switch self { case .name: tr("Nome", "Name"); case .date: tr("Modificato", "Modified"); case .size: tr("Dimensione", "Size") }
        }
    }
    let files: [CourseMaterialsFile]
    var syncedAt: Date?
    var filter: Filter = .all
    var sort: Sort = .name
    var ascending = true
    var collapsed: Set<String> = ["Esami"]

    init(files: [CourseMaterialsFile], syncedAt: Date? = nil, filter: Filter = .all,
         sort: Sort = .name, ascending: Bool = true, collapsed: Set<String> = ["Esami"]) {
        self.files = files; self.syncedAt = syncedAt; self.filter = filter
        self.sort = sort; self.ascending = ascending; self.collapsed = collapsed
    }

    private let listingCache = DerivedValueCache<[CourseMaterialsFile], Listing>()
    private let rowsCache = DerivedValueCache<RowInputs, [CourseMaterialsRow]>()
    private struct Listing {
        let active: [CourseMaterialsFile]
        let excluded: [CourseMaterialsFile]
        let folders: [String]
    }
    private struct RowInputs: Equatable {
        let files: [CourseMaterialsFile]
        let filter: Filter
        let sort: Sort
        let ascending: Bool
        let collapsed: Set<String>
    }
    private var listing: Listing {
        listingCache.value(for: files) { files in
            var active: [CourseMaterialsFile] = [], excluded: [CourseMaterialsFile] = []
            var folders = [""]
            var seen: Set<String> = [""]
            for file in files {
                // Operating-system clutter (.DS_Store, AppleDouble files, Thumbs.db…) is never course material:
                // not listed in any view or count. Other hidden items (.git, .venv, a user's dotfiles) stay
                // visible on purpose (owner decision, 20 Dec 2026).
                if file.isSystemClutter { continue }
                if file.isExcluded { excluded.append(file); continue }
                active.append(file)
                let folder = (file.path as NSString).deletingLastPathComponent
                if seen.insert(folder).inserted { folders.append(folder) }
            }
            return Listing(active: active, excluded: excluded, folders: folders)
        }
    }
    var active: [CourseMaterialsFile] { listing.active }
    var excluded: [CourseMaterialsFile] { listing.excluded }
    /// Shared by all rows; filtering out the current folder happens only when a menu opens.
    var destinationFolders: [String] { listing.folders }
    /// Move targets for `file`: every folder of this listing except its own. Built from the cached
    /// listing, so opening a menu never scans the files.
    func destinations(for file: CourseMaterialsFile) -> [String] {
        let current = file.folder
        return listing.folders.filter { $0 != current }
    }
    /// How many times the listing and the row tree were derived, for tests (equal inputs cost nothing).
    var derivationCounts: (listing: Int, rows: Int) { (listingCache.computations, rowsCache.computations) }
    var total: Int { active.count }
    var excludedLink: String? {
        guard !excluded.isEmpty else { return nil }
        return excluded.count == 1 ? tr("1 escluso", "1 excluded") : tr("\(excluded.count) esclusi", "\(excluded.count) excluded")
    }
    var footer: String {
        var parts = [tr("\(total) file", englishCount(total, "file", "files"))]
        if let syncedAt {
            let time = ClockText.time(syncedAt)
            parts.append(tr("sincronizzati alle \(time)", "synced at \(time)"))
        }
        if let excludedLink { parts.append(excludedLink) }
        return parts.joined(separator: " · ")
    }
    var emptyText: String {
        switch filter {
        case .all: tr("Nessun materiale in questo corso.", "No materials in this course.")
        case .new: tr("Nessun file nuovo.", "No new files.")
        case .mine: tr("Nessun file tuo o modificato da te.", "No personal files or files edited by you.")
        }
    }
    var matching: [CourseMaterialsFile] {
        switch filter {
        case .all: active
        case .new: active.filter { $0.state == .new }
        case .mine: active.filter { $0.state == .modified || $0.state == .personal }
        }
    }

    /// Only visible files can become preview targets: hidden folders and stale selections cannot.
    func previewTarget(selection: String?) -> CourseMaterialsFile? {
        rows.first { $0.file?.id == selection }?.file
    }

    /// Navigation follows the rendered tree, including sorting, filtering and collapsed folders.
    /// Ends never wrap, and a stale target cannot jump to an unrelated first file.
    func adjacentPreview(selection: String?, offset: Int) -> CourseMaterialsFile? {
        let visible = rows.compactMap(\.file)
        guard let index = visible.firstIndex(where: { $0.id == selection }),
              visible.indices.contains(index + offset) else { return nil }
        return visible[index + offset]
    }

    var rows: [CourseMaterialsRow] {
        rowsCache.value(for: RowInputs(files: files, filter: filter, sort: sort, ascending: ascending, collapsed: collapsed)) { _ in
            makeRows()
        }
    }

    /// The files in the current sort. Shared by the list's rows and the other view modes' folders.
    func sortedFiles(_ entries: [CourseMaterialsFile]) -> [CourseMaterialsFile] {
        let names = entries.map(\.name)
        return entries.indices.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch sort {
            case .name: comparison = names[lhs].localizedStandardCompare(names[rhs])
            case .date: comparison = entries[lhs].modified.compare(entries[rhs].modified)
            case .size:
                let a = entries[lhs].bytes, b = entries[rhs].bytes
                comparison = a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending
            }
            if comparison == .orderedSame { return entries[lhs].id < entries[rhs].id }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }.map { entries[$0] }
    }

    /// A folder as the Icons, Columns and Gallery modes show it; `path` is relative to the course.
    struct FolderEntry: Identifiable, Equatable {
        let path: String
        let name: String
        /// Files in the folder and everything below it.
        let count: Int
        var id: String { "folder:" + path }
    }
    struct Children: Equatable {
        let folders: [FolderEntry]
        let files: [CourseMaterialsFile]
        var isEmpty: Bool { folders.isEmpty && files.isEmpty }
    }
    /// Filled lazily per folder; the model itself is replaced when its inputs change, so the boxes never go stale.
    private final class ChildrenBox { var byPath: [String: Children] = [:] }
    private let childrenBox = ChildrenBox()

    /// The immediate contents of `prefix` ("" is the course root): subfolders in listing order, files in the
    /// current sort. Ignores `collapsed`, which only belongs to the list's disclosure triangles.
    func children(of prefix: String) -> Children {
        if let cached = childrenBox.byPath[prefix] { return cached }
        var folders: [FolderEntry] = []
        var counts: [String: Int] = [:]
        var leaves: [CourseMaterialsFile] = []
        let lead = prefix.isEmpty ? "" : prefix + "/"
        for file in matching where lead.isEmpty || file.path.hasPrefix(lead) {
            let rest = lead.isEmpty ? file.path : String(file.path.dropFirst(lead.count))
            if let slash = rest.firstIndex(of: "/"), slash != rest.startIndex {
                let name = String(rest[..<slash])
                if counts[name] == nil { folders.append(FolderEntry(path: lead + name, name: name, count: 0)) }
                counts[name, default: 0] += 1
            } else { leaves.append(file) }
        }
        let result = Children(folders: folders.map { FolderEntry(path: $0.path, name: $0.name, count: counts[$0.name] ?? 0) },
                              files: sortedFiles(leaves))
        childrenBox.byPath[prefix] = result
        return result
    }

    /// A visible file by id regardless of folder disclosure (the non-list modes ignore `collapsed`).
    func matchingFile(id: String?) -> CourseMaterialsFile? {
        guard let id else { return nil }
        return matching.first { $0.id == id }
    }

    private func makeRows() -> [CourseMaterialsRow] {
        let visible = matching
        func orderedRows(_ entries: [CourseMaterialsFile], depth: Int) -> [CourseMaterialsRow] {
            sortedFiles(entries).map { CourseMaterialsRow(id: "file:" + $0.id, name: $0.name, depth: depth, count: 0, file: $0) }
        }
        func walk(_ prefix: String, depth: Int, entries: [CourseMaterialsFile]) -> [CourseMaterialsRow] {
            var folders: [String] = []
            var children: [String: [CourseMaterialsFile]] = [:]
            var leaves: [CourseMaterialsFile] = []
            for file in entries {
                let rest = prefix.isEmpty ? file.path : String(file.path.dropFirst(prefix.count + 1))
                if let slash = rest.firstIndex(of: "/"), slash != rest.startIndex {
                    let folder = String(rest[..<slash])
                    if children[folder] == nil { folders.append(folder) }
                    children[folder, default: []].append(file)
                } else { leaves.append(file) }
            }
            // Folder order follows the listing (the board uses Slide, Esercitazioni, Problem set).
            // Sort applies to the files within each folder, retaining that course organization.
            var result: [CourseMaterialsRow] = []
            for folder in folders {
                let path = prefix.isEmpty ? folder : prefix + "/" + folder
                let nested = children[folder] ?? []
                let count = nested.count
                result.append(CourseMaterialsRow(id: "folder:" + path, name: folder, depth: depth, count: count, file: nil))
                if filter != .all || !collapsed.contains(path) { result += walk(path, depth: depth + 1, entries: nested) }
            }
            result += orderedRows(leaves, depth: depth)
            return result
        }
        return walk("", depth: 0, entries: visible)
    }
}

extension CourseMaterialsFile {
    nonisolated init(_ input: MaterialInput) {
        let state: State = switch input.state {
        case .synced: .synced
        case .new: .new
        case .modified: .modified
        case .personal: .personal
        case .excluded: .excluded
        case .trashed: .trashed
        }
        self.init(id: input.id, path: input.path, modified: input.modified, bytes: input.bytes, state: state,
                  rootPath: input.rootPath, identity: input.identity, remoteUpdatedAt: input.remoteUpdatedAt,
                  updatedOnMoodle: input.updatedOnMoodle, isLocallyModified: input.isLocallyModified, isHiddenLocal: input.isHiddenLocal)
    }
}

extension CourseMaterialsAction {
    /// The menu and key command of each action that has one.
    nonisolated static let commands: [(command: ShellCommand, action: CourseMaterialsAction)] = [
        (.preview, .preview), (.openWithDefaultApp, .open), (.showInFinder, .reveal), (.rename, .rename),
        (.copyPath, .copyPath), (.moveToTrash, .trash),
    ]
    nonisolated static func of(_ command: ShellCommand) -> Self? { commands.first { $0.command == command }?.action }

    /// The selection a materials list publishes: only what its own menu would run now.
    static func menuSelection(_ file: CourseMaterialsFile, live: Bool, busy: Bool) -> ShellMaterialsSelection {
        ShellMaterialsSelection(file: ShellSelectedFile(id: file.id, name: file.name), commands: Set(commands.filter {
            $0.action.enabled(for: file, live: live) && !($0.action.changesSync && busy)
        }.map(\.command)))
    }
}
