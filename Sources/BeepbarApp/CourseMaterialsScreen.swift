import AppKit
import SwiftUI
import QuickLook
import BeepbarCore

/// Cached listing plus a point-of-action resolver. The owner resolves the remote id under its
/// current account/root and checks it with FileStore, as openActivityItem does. Never append an
/// unvalidated display path to a root URL. No complete cached listing is currently published by
/// authentication; nil deliberately keeps today's useful folder content (#340).
@MainActor struct CourseMaterialsSource {
    let files: [CourseMaterialsFile]
    var syncedAt: Date?
    var hueIndex = 0
    var isPreviewFixture = false
    var referenceDate: Date? = nil
    /// Change with account/root/listing generation, rejecting stale asynchronous results.
    let identity: UUID
    var resolve: (CourseMaterialsFile) async -> ActivityFileAction
}

/// The materials slot hosted unchanged by CourseScreen / CourseLessonsScreen. Live rendering
/// reads memory only. Today's path, last-sync counts and both folder actions remain available.
struct CourseMaterialsScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var router: ShellRouter
    let courseID: Int64
    var source: CourseMaterialsSource? = nil
    #if DEBUG
    @Environment(\.courseMaterialsPreviewState) private var previewState

    private var sampleState: String? {
        guard courseID == 101 else { return nil }
        return previewState ?? (CourseMaterialsSample.isActive ? CourseMaterialsSample.state : nil)
    }
    #endif

    private var folderURL: URL? {
        guard let root = authentication.rootURL, let folder = authentication.courseFolders[courseID] else { return nil }
        return root.appending(path: folder, directoryHint: .isDirectory)
    }
    private var resolvedSource: CourseMaterialsSource? {
        if let source { return source }
        #if DEBUG
        if let sampleState { return CourseMaterialsSample.source(state: sampleState) }
        #endif
        return nil
    }

    @ViewBuilder private func sampleOrLive(_ source: CourseMaterialsSource) -> some View {
        #if DEBUG
        if let sampleState {
            CourseMaterialsSample.content(state: sampleState)
        } else { CourseMaterialsContent(source: source) }
        #else
        CourseMaterialsContent(source: source)
        #endif
    }

    var body: some View {
        if let source = resolvedSource {
            sampleOrLive(source).id(source.identity)
        } else {
            ComponentSurface {
                VStack(alignment: .leading, spacing: ComponentMetrics.paneHeader.gap) {
                    ComponentPaneHeader(title: tr("Materiali", "Materials")) { EmptyView() }
                    if let folderURL {
                        Label(CoursesTableModel.displayPath(of: folderURL), systemImage: "folder")
                            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body))
                            .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                            .lineLimit(2).truncationMode(.middle)
                    }
                    if let lastSync = authentication.lastSyncSummary?.perCourse.first(where: { $0.courseID == courseID }) {
                        Text(tr("Ultima sincronizzazione: \(lastSync.added) nuovi, \(lastSync.updated) aggiornati",
                                "Last sync: \(lastSync.added) new, \(lastSync.updated) updated"))
                            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body))
                    }
                    HStack {
                        ComponentButton(title: tr("Apri la cartella", "Open Folder")) {
                            if let folderURL { Finder.reveal(folderURL) }
                        }.disabled(folderURL == nil)
                        ComponentButton(title: tr("Organizza le cartelle…", "Organize Folders…")) { router.organizingCourseID = courseID }
                    }
                    Spacer(minLength: 0)
                }.padding(ComponentMetrics.header.horizontal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// Ephemeral table state only: no action writes sync data. The resolver is supplied by the
/// listing owner; the same UI can be exercised with fixtures without touching a real account.
struct CourseMaterialsContent: View {
    let source: CourseMaterialsSource
    var initialFilter: CourseMaterialsModel.Filter = .all
    var initiallyShowsExcluded = false
    var renameExampleID: String? = nil
    var contextExampleID: String? = nil
    var quickLookExample = false
    var trashExample = false
    @State private var filter = "all"
    @State private var sort: CourseMaterialsModel.Sort = .name
    @State private var ascending = true
    @State private var collapsed: Set<String> = ["Esami"]
    @StateObject private var actions = CourseMaterialsActions()
    @State private var showsExcluded = false
    @State private var samplePreview: CourseMaterialsFile?
    @State private var samplePage = 0
    @State private var contextDismissed = false
    @FocusState private var focused: Bool

    /// Seed the isolated fixture before the first preference pass. onAppear state changes can
    /// race the shell's first layout and must not be required to make Quick Look visible (#340).
    init(source: CourseMaterialsSource, initialFilter: CourseMaterialsModel.Filter = .all,
         initiallyShowsExcluded: Bool = false, renameExampleID: String? = nil,
         contextExampleID: String? = nil, quickLookExample: Bool = false, trashExample: Bool = false) {
        self.source = source
        self.initialFilter = initialFilter
        self.initiallyShowsExcluded = initiallyShowsExcluded
        self.renameExampleID = renameExampleID
        self.contextExampleID = contextExampleID
        self.quickLookExample = quickLookExample
        self.trashExample = trashExample
        _filter = State(initialValue: initialFilter.rawValue)
        _showsExcluded = State(initialValue: initiallyShowsExcluded)
        #if DEBUG
        let initialModel = CourseMaterialsModel(files: source.files, filter: initialFilter, collapsed: ["Esami"])
        _samplePreview = State(initialValue: source.isPreviewFixture && quickLookExample
            ? initialModel.rows.compactMap(\.file).first { $0.state == .modified } : nil)
        #endif
    }

    private var model: CourseMaterialsModel {
        CourseMaterialsModel(files: source.files, syncedAt: source.syncedAt,
                             filter: .init(rawValue: filter) ?? .all, sort: sort,
                             ascending: ascending, collapsed: collapsed)
    }

    var body: some View {
        // Read presentation state during body evaluation, not inside SwiftUI's deferred
        // preference transform, so opening/closing the panel invalidates this publisher.
        let overlays = boardOverlays
        ComponentSurface {
            VStack(spacing: 0) {
                ComponentPaneHeader(title: tr("Materiali", "Materials"), note: tr("\(model.total) file", englishCount(model.total, "file", "files"))) {
                    ComponentSegment(items: CourseMaterialsModel.Filter.allCases.map { .init(id: $0.rawValue, title: $0.title) }, selection: $filter)
                }
                ComponentMaterialsHeader(selected: sort.rawValue, ascending: ascending) { key in
                    if key == sort.rawValue { ascending.toggle() } else { sort = .init(rawValue: key) ?? .name; ascending = true }
                }
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if model.rows.isEmpty { ComponentTableFooter(text: model.emptyText) }
                        ForEach(model.rows) { row in materialsRow(row) }
                        if showsExcluded {
                            ComponentGroupHeader(title: tr("Esclusi", "Excluded"), note: tr("non vengono più scaricati", "no longer downloaded"))
                            ForEach(model.excluded) { file in
                                ComponentRow(title: file.name, subtitle: file.state == .trashed ? tr("Spostato nel Cestino", "Moved to Trash") : tr("Escluso dalla sincronizzazione", "Excluded from sync")) {
                                    ComponentFileIcon(fileExtension: file.fileExtension)
                                } trailing: {
                                    if file.state == .trashed { disabledButton(.restore) }
                                    disabledButton(.include)
                                }.contextMenu { menu(file) }
                            }
                            if model.excluded.isEmpty { ComponentTableFooter(text: tr("Nessun file escluso.", "No excluded files.")) }
                        }
                    }.padding(.top, ComponentMaterialsMetrics.scrollTop)
                        .padding(.horizontal, ComponentMetrics.row.horizontal)
                        .padding(.bottom, ComponentMetrics.row.horizontal)
                }
                if let problem = actions.problem { ComponentTableFooter(text: problem.message) }
                ComponentMaterialsFooter(text: model.footer, link: model.excludedLink.map { showsExcluded ? tr("Nascondi gli esclusi", "Hide excluded") : $0 }) {
                    showsExcluded.toggle()
                }
            }
        }
        .focusable().focused($focused)
        .onKeyPress(.space) {
            guard focused, let file = model.previewTarget(selection: actions.selection) else { return .ignored }
            perform(.preview, file); return .handled
        }
        .onKeyPress(.escape) {
            guard actions.escape(panelOpen: samplePreview != nil || (contextExampleID != nil && !contextDismissed) || showsExcluded) else { return .ignored }
            samplePreview = nil; contextDismissed = true; showsExcluded = false
            return .handled
        }
        .quickLookPreview($actions.previewURL)
        .onChange(of: filter) { _, _ in invalidateSelection() }
        .onChange(of: sort) { _, _ in invalidateSelection() }
        .onChange(of: ascending) { _, _ in invalidateSelection() }
        .onChange(of: collapsed) { _, _ in invalidateSelection() }
        .onDisappear { actions.invalidate() }
        .onAppear { if samplePreview != nil { focused = true } }
        // Publish board presentations upward: the shell hosts them above its entire page,
        // outside the split view and ScrollView clips. Live files retain system Quick Look.
        .transformPreference(ComponentMaterialsOverlayKey.self) { $0 += overlays }
    }

    private var boardOverlays: [ComponentMaterialsOverlay] {
        #if DEBUG
        guard source.isPreviewFixture else { return [] }
        var overlays: [ComponentMaterialsOverlay] = []
        if trashExample {
            overlays.append(.init(kind: .trash, content: { _ in
                AnyView(UndoBanner(text: tr("«Problem set 8.pdf» nel Cestino · non verrà più scaricato", "“Problem set 8.pdf” in Trash · will no longer be downloaded"), icon: .trash, wraps: true, undo: {})
                    .disabled(true).help(CourseMaterialsAction.wave5Help))
            }))
        }
        if let file = samplePreview {
            let previous = model.adjacentPreview(selection: file.id, offset: -1)
            let next = model.adjacentPreview(selection: file.id, offset: 1)
            overlays.append(.init(kind: .quickLook, content: { available in
                AnyView(ComponentQuickLook(title: file.name, subtitle: previewSubtitle(file), pages: 3,
                    selectedPage: $samplePage, close: { samplePreview = nil }, open: { perform(.open, file) },
                    previous: previous.map { target in { showSamplePreview(target) } },
                    next: next.map { target in { showSamplePreview(target) } },
                    reveal: { perform(.reveal, file) }, mutationHelp: CourseMaterialsAction.wave5Help, maximumSize: available) {
                        ComponentMaterialsDocument()
                    }.accessibilityIdentifier("materials-quicklook"))
            }))
        }
        return overlays
        #else
        return []
        #endif
    }

    private func previewSubtitle(_ file: CourseMaterialsFile) -> String {
        let visible = model.rows.compactMap(\.file)
        let position = (visible.firstIndex { $0.id == file.id } ?? 0) + 1
        let folder = (file.path as NSString).deletingLastPathComponent
        return tr("NAML · \(folder) · \(Self.size(file.bytes)) · \(position) di \(visible.count)",
                  "NAML · \(folder) · \(Self.size(file.bytes)) · \(position) of \(visible.count)")
    }

    private func showSamplePreview(_ file: CourseMaterialsFile) {
        actions.select(file.id); samplePage = 0; samplePreview = file
    }

    @ViewBuilder private func materialsRow(_ row: CourseMaterialsRow) -> some View {
        if let file = row.file {
            ComponentMaterialsRow(title: file.name, fileExtension: file.fileExtension, depth: row.depth,
                                  selected: actions.selection == file.id, fresh: file.state == .new, badge: file.badge,
                                  modified: Self.date(file.modified, relativeTo: source.referenceDate), size: Self.size(file.bytes), hueIndex: source.hueIndex,
                                  select: { actions.select(file.id); focused = true },
                                  preview: { focused = true; perform(.preview, file) }, menuItems: exampleMenu(file), mutationHelp: CourseMaterialsAction.wave5Help) {
                if renameExampleID == file.id {
                    ComponentField(label: tr("Nuovo nome", "New name"), text: .constant("L23 Training in practice.pdf"), renaming: true, fillsWidth: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("materials-rename")
                        .disabled(true).help(CourseMaterialsAction.wave5Help)
                } else { Text(file.name) }
            }
            .contentShape(Rectangle())
            .contextMenu { menu(file) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("materials-file-\(file.id)")
            .accessibilityAddTraits(actions.selection == file.id ? .isSelected : [])
            .accessibilityAction(named: CourseMaterialsAction.preview.title) { perform(.preview, file) }
            .anchorPreference(key: ComponentMaterialsOverlayKey.self, value: .bounds) { anchor in
                guard source.isPreviewFixture, contextExampleID == file.id, !contextDismissed else { return [] }
                return [.init(kind: .context, anchor: anchor, menuHeight: ComponentMaterialsOverlayHost.menuHeight(items: exampleMenu(file)),
                              menuRowOffset: ComponentMaterialsOverlayHost.menuRowOffset(items: exampleMenu(file), id: CourseMaterialsAction.rename.rawValue), content: { _ in
                    AnyView(ComponentMenu(items: exampleMenu(file), opaque: true, dismiss: { contextDismissed = true })
                        .help(CourseMaterialsAction.wave5Help).accessibilityIdentifier("materials-context"))
                })]
            }
        } else {
            let path = String(row.id.dropFirst("folder:".count))
            ComponentMaterialsRow(title: row.name, depth: row.depth, folder: true,
                                  expanded: filter != "all" || !collapsed.contains(path),
                                  modified: tr("\(row.count) file", englishCount(row.count, "file", "files")), hueIndex: source.hueIndex,
                                  toggle: { if collapsed.contains(path) { collapsed.remove(path) } else { collapsed.insert(path) } }) {
                Text(row.name)
            }
        }
    }

    @ViewBuilder private func menu(_ file: CourseMaterialsFile) -> some View {
        ForEach(CourseMaterialsAction.menu(for: file), id: \.rawValue) { action in
            if action == .rename || action == .copyPath { Divider() }
            if action == .move {
                Menu(action.title) {
                    ForEach(destinationFolders(file), id: \.self) { folder in
                        Button(folder) {}.disabled(true).help(CourseMaterialsAction.wave5Help)
                    }
                }.disabled(true).help(CourseMaterialsAction.wave5Help)
            } else {
                Button(action.title) { perform(action, file) }
                    .disabled(!action.enabled(for: file))
                    .help(action.changesSync ? CourseMaterialsAction.wave5Help : action.title)
            }
        }
    }

    private func disabledButton(_ action: CourseMaterialsAction) -> some View {
        ComponentButton(title: action.title) {}.disabled(true).help(CourseMaterialsAction.wave5Help)
    }

    private func destinationFolders(_ file: CourseMaterialsFile) -> [String] {
        var result: [String] = []
        let current = (file.path as NSString).deletingLastPathComponent
        for entry in source.files where !entry.isExcluded {
            let folder = (entry.path as NSString).deletingLastPathComponent
            if !folder.isEmpty, folder != current, !result.contains(folder) { result.append(folder) }
        }
        return result
    }

    private func exampleMenu(_ file: CourseMaterialsFile) -> [ComponentMenu.Item] {
        var items: [ComponentMenu.Item] = []
        for action in CourseMaterialsAction.menu(for: file) {
            items.append(ComponentMenu.Item(id: action.rawValue, title: action.title, shortcut: action.shortcut,
                                            destructive: action == .trash, disabled: !action.enabled(for: file),
                                            separatorBefore: action == .rename || action == .copyPath,
                                            action: { perform(action, file) }))
            if action == .move {
                items += destinationFolders(file).map { .init(id: "move:" + $0, title: $0, disabled: true) }
            }
        }
        return items
    }

    /// Guard sync changes a second time here. Reject results from an old view lifetime/request.
    private func perform(_ action: CourseMaterialsAction, _ file: CourseMaterialsFile) {
        guard action.enabled(for: file) else { return }
        #if DEBUG
        if source.isPreviewFixture {
            if action == .preview { showSamplePreview(file) }
            return
        }
        #endif
        Task { @MainActor in
            await actions.perform(action, file: file, resolve: source.resolve)
        }
    }

    private func invalidateSelection() {
        actions.invalidate(); samplePreview = nil
        if model.previewTarget(selection: actions.selection) == nil { actions.select(nil) }
    }

    private static func date(_ date: Date, relativeTo reference: Date?) -> String {
        let format = DateFormatter(); format.locale = AppLanguage.current.locale
        if let reference {
            let calendar = Calendar.current
            if calendar.isDate(date, inSameDayAs: reference) {
                format.dateFormat = "H:mm"
                return tr("oggi ", "today ") + format.string(from: date)
            }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: reference), calendar.isDate(date, inSameDayAs: yesterday) {
                format.dateFormat = "H:mm"
                return tr("ieri ", "yesterday ") + format.string(from: date)
            }
        }
        format.dateFormat = "d MMM"
        return format.string(from: date)
    }
    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
