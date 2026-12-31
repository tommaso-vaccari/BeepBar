import AppKit
import Combine
import SwiftUI
import QuickLook
import BeepbarCore

/// Cached listing plus a point-of-action resolver. The owner resolves the remote id under its
/// current account/root and checks it with FileStore, as openActivityItem does. Never append an
/// unvalidated display path to a root URL. Live sources contain only memory snapshots (#348).
@MainActor struct CourseMaterialsSource {
    var files: [CourseMaterialsFile]
    var syncedAt: Date?
    var hueIndex = 0
    var isPreviewFixture = false
    var referenceDate: Date? = nil
    /// Change with account/root/listing generation, rejecting stale asynchronous results.
    let identity: UUID
    var resolve: (CourseMaterialsFile) async -> ActivityFileAction
    var mutate: (@MainActor (CourseMaterialsCommand) async -> Void)? = nil
    var busy = false
    var failure: CourseMaterialsFailure? = nil
    var undo: CourseMaterialsUndo? = nil
    var undoDepth = 0
    var excludedUpdates: [ExcludedUpdate] = []
    /// The site's `platformName`.
    var platformName = "WeBeep"
}

/// The materials slot hosted unchanged by CourseScreen / CourseLessonsScreen. Live rendering
/// reads memory only. Today's path, last-sync counts and both folder actions remain available.
struct CourseMaterialsScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var router: ShellRouter
    let courseID: Int64
    var source: CourseMaterialsSource? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var awaitingInitialRead = true

    private var isLoading: Bool {
        authentication.courseMaterialsLoadingCourseID == courseID
            || (awaitingInitialRead && authentication.canLoadCourseMaterials
                && authentication.courseMaterialsProblem == nil)
    }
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
        guard authentication.courseMaterialsFiles[courseID] != nil else { return nil }
        return authentication.courseMaterialsSource(courseID: courseID)
    }

    @ViewBuilder private func sampleOrLive(_ source: CourseMaterialsSource) -> some View {
        #if DEBUG
        if let sampleState {
            CourseMaterialsSample.content(state: sampleState)
        } else { CourseMaterialsContent(source: source, initiallyShowsExcluded: router.settingsExcludedCourseID == courseID, router: router) }
        #else
        CourseMaterialsContent(source: source, initiallyShowsExcluded: router.settingsExcludedCourseID == courseID, router: router)
        #endif
    }

    var body: some View {
        let contentSource = resolvedSource
        return ZStack {
            if let source = contentSource {
                sampleOrLive(source).id("\(source.identity)-\(courseID)")
                    .transition(.opacity)
                    // The excluded-update rows are acknowledged once on screen (#410); again after a
                    // run, during which the engine refuses it.
                    .whileOnScreen(key: [authentication.isSyncActive ? 1 : 0, source.excludedUpdates.count]) {
                        authentication.acknowledgeShownExcludedUpdates(courseID: courseID)
                    }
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
                                .disabled(authentication.folderRefusesCourseChanges)
                        }
                        if isLoading {
                            CourseListSkeleton(kind: .materials)
                                .padding(.horizontal, -ComponentMetrics.header.horizontal)
                                .transition(.opacity)
                        } else if let message = authentication.rootMessage {
                            // A folder BeepBar cannot use is never shown as a course without files.
                            Text(message.text)
                                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body))
                                .fixedSize(horizontal: false, vertical: true)
                            if authentication.rootPrompt != nil {
                                ComponentButton(title: tr("Mostra", "Show")) { authentication.openFolderPrompt() }
                            }
                        } else if let problem = authentication.courseMaterialsProblem {
                            ComponentTableFooter(text: problem.message)
                        }
                        Spacer(minLength: 0)
                    }.padding(ComponentMetrics.header.horizontal)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.3), value: contentSource != nil)
        .task(id: "\(authentication.courseMaterialsIdentity)-\(courseID)-\(authentication.canLoadCourseMaterials)") {
            guard source == nil else { return }
            #if DEBUG
            guard sampleState == nil else { return }
            #endif
            awaitingInitialRead = true
            await authentication.refreshCourseMaterials(courseID: courseID)
            if !Task.isCancelled { awaitingInitialRead = false }
        }
        .onDisappear {
            authentication.courseMaterialsPageDisappeared(courseID: courseID)
            if router.settingsExcludedCourseID == courseID { router.settingsExcludedCourseID = nil }
        }
    }
}

/// Ephemeral page state dispatches through the identity-scoped controller source. Fixtures
/// omit the mutation closure so board previews never touch a real account or local files.
struct CourseMaterialsContent: View {
    #if DEBUG
    @Environment(\.quickLookProbe) private var quickLookProbe
    #endif
    @State private var toastID = UUID()
    @State private var toastSuppressed = true
    let source: CourseMaterialsSource
    var initialFilter: CourseMaterialsModel.Filter = .all
    var initiallyShowsExcluded = false
    var renameExampleID: String? = nil
    var contextExampleID: String? = nil
    var quickLookExample = false
    var trashExample = false
    /// The shell's router, for the Vista menu's Tutti / Nuovi / Tuoi (`materialsFilterCommand`). nil in fixtures.
    var router: ShellRouter? = nil
    /// Inside the Lecture page, whose own surface and «Materiali di questa lezione» header already
    /// frame the list: only the rows are drawn (otherwise the page showed two headers, #335 bug 19).
    var embedded = false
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
    @FocusState private var renameFocused: Bool
    @State private var renaming: CourseMaterialsFile?
    @State private var newName = ""
    @State private var renameProblem: LocalFileActionError?
    @State private var confirmsExtension = false
    /// Windows of a second after a user action in which new rows enter with the mockup's motion (see `RowEntry`).
    @State private var expandAnchor: (index: Int, path: String)?
    @State private var backWindow = false
    @State private var flashName: String?
    @State private var pendingRename: (CourseMaterialsFile, String)?
    /// Finder-style view of the files; one global choice. The Lecture page's embedded list stays a list.
    @AppStorage("materialsViewMode") private var storedMode = MaterialsViewMode.list.rawValue
    /// The folder Icons and Gallery show, and the deepest folder Columns opens ("" is the course).
    @State private var browsePath = ""
    @State private var columnPath = ""
    @State private var gridColumns = 1
    @State private var scrollRequest: MaterialsScrollRequest?
    private var mode: MaterialsViewMode { embedded || source.isPreviewFixture ? .list : (MaterialsViewMode(rawValue: storedMode) ?? .list) }


    /// Seed the isolated fixture before the first preference pass. onAppear state changes can
    /// race the shell's first layout and must not be required to make Quick Look visible (#340).
    init(source: CourseMaterialsSource, initialFilter: CourseMaterialsModel.Filter = .all,
         initiallyShowsExcluded: Bool = false, renameExampleID: String? = nil,
         contextExampleID: String? = nil, quickLookExample: Bool = false, trashExample: Bool = false,
         actionsOwner: CourseMaterialsActions? = nil, router: ShellRouter? = nil, embedded: Bool = false) {
        self.source = source
        self.embedded = embedded
        self.router = router
        _actions = StateObject(wrappedValue: actionsOwner ?? CourseMaterialsActions())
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

    private struct ModelInputs: Equatable {
        let files: [CourseMaterialsFile]
        let syncedAt: Date?
        let filter: String
        let sort: CourseMaterialsModel.Sort
        let ascending: Bool
        let collapsed: Set<String>
        let language: String
    }
    @State private var modelCache = DerivedValueCache<ModelInputs, CourseMaterialsModel>()
    private var model: CourseMaterialsModel {
        modelCache.value(for: ModelInputs(files: source.files, syncedAt: source.syncedAt, filter: filter,
            sort: sort, ascending: ascending, collapsed: collapsed, language: AppLanguage.current.rawValue)) { input in
            CourseMaterialsModel(files: input.files, syncedAt: input.syncedAt,
                filter: .init(rawValue: input.filter) ?? .all, sort: input.sort,
                ascending: input.ascending, collapsed: input.collapsed)
        }
    }

    private struct FormatInputs: Equatable {
        let files: [CourseMaterialsFile]
        let reference: Date?
        let language: String
    }
    private struct FileText { let date: String; let size: String }
    /// Date and size strings are formatted for the rows that are drawn, once each, instead of for
    /// every file when a course opens: at thousands of files that meant thousands of formatters and
    /// a long main-thread stretch. A class so filling it during `body` mutates no view state; the
    /// cache below replaces it when the files, reference day or language change.
    @MainActor private final class FileTexts {
        private let reference: Date?
        private let formatter = DateFormatter()
        private var texts: [String: FileText] = [:]
        init(reference: Date?) {
            self.reference = reference
            formatter.locale = AppLanguage.current.locale
        }
        subscript(file: CourseMaterialsFile) -> FileText {
            if let cached = texts[file.id] { return cached }
            let text = FileText(
                date: file.modified == .distantPast ? "—" : CourseMaterialsContent.date(file.modified, relativeTo: reference, formatter: formatter),
                size: CourseMaterialsContent.size(file.bytes))
            texts[file.id] = text
            return text
        }
    }
    @State private var formatCache = DerivedValueCache<FormatInputs, FileTexts>()
    private var fileText: FileTexts {
        formatCache.value(for: .init(files: source.files, reference: source.referenceDate,
            language: AppLanguage.current.rawValue)) { input in FileTexts(reference: input.reference) }
    }

    /// The pane scrolls itself; embedded in the Lecture page it takes only its rows' height, so the
    /// page's own scroll view owns scrolling and the card does not stretch into empty space.
    @ViewBuilder private func scroller<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if embedded { content() } else { ScrollView { content() } }
    }

    @ViewBuilder private func surface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if embedded { content() } else { ComponentSurface { content() } }
    }

    var body: some View {
        // Read presentation state during body evaluation, not inside SwiftUI's deferred
        // preference transform, so opening/closing the panel invalidates this publisher.
        let overlays = boardOverlays
        // Derived once per body. Each read compares the whole `files` array with the cache's key, so
        // reading `model` or `fileText` inside the row builder paid that comparison once per row.
        let model = self.model
        let texts = fileText
        // Row entry motion needs a row's position only during the second after a user action.
        let entryIndexes: [String: Int]? = expandAnchor == nil ? nil
            : Dictionary(model.rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        surface {
            VStack(spacing: 0) {
                if !embedded {
                    ComponentPaneHeader(title: tr("Materiali", "Materials"), note: tr("\(model.total) file", englishCount(model.total, "file", "files"))) {
                        HStack(spacing: 10) {
                            MaterialsViewPicker(mode: Binding(get: { mode }, set: { storedMode = $0.rawValue }))
                            ComponentSegment(items: CourseMaterialsModel.Filter.allCases.map { .init(id: $0.rawValue, title: $0.title) }, selection: $filter)
                        }
                    }
                    if mode == .list {
                        ComponentMaterialsHeader(selected: sort.rawValue, ascending: ascending) { key in
                            if key == sort.rawValue { ascending.toggle() } else { sort = .init(rawValue: key) ?? .name; ascending = true }
                        }
                    } else {
                        MaterialsModeBar(showsPath: mode != .columns,
                                         path: Binding(get: { browsePath }, set: { browsePath = $0; actions.select(nil) }),
                                         sort: Binding(get: { sort.rawValue }, set: { key in
                                             if key == sort.rawValue { ascending.toggle() } else { sort = .init(rawValue: key) ?? .name; ascending = true }
                                         }))
                    }
                }
                if mode != .list {
                    if showsExcluded {
                        ScrollView { LazyVStack(spacing: 0) { excludedRows(model) }.padding(.horizontal, ComponentMetrics.row.horizontal) }
                    } else { modeContent(model, texts: texts) }
                } else {
                ScrollViewReader { listProxy in
                scroller {
                    LazyVStack(spacing: 0) {
                        if model.rows.isEmpty { ComponentTableFooter(text: model.emptyText) }
                        let firstFile = model.rows.first { $0.file != nil }?.id, firstFolder = model.rows.first { $0.file == nil }?.id
                        ForEach(model.rows) { row in
                            materialsRow(row, model: model, texts: texts).modifier(RowEntryMotion(entry: entry(for: row, at: entryIndexes?[row.id] ?? 0)))
                                .tourTarget(row.id == firstFile ? .materialFile : row.id == firstFolder ? .materialFolder : nil)
                                .transition(.asymmetric(insertion: .identity, removal: .opacity))
                        }
                        if showsExcluded { excludedRows(model) }
                    }.padding(.top, ComponentMaterialsMetrics.scrollTop)
                        .padding(.horizontal, ComponentMetrics.row.horizontal)
                        .padding(.bottom, ComponentMetrics.row.horizontal)
                        // Empty space deselects. A background only receives taps the rows (which own a
                        // contentShape and their own gestures) did not take, so a row click never deselects.
                        .background { Color.clear.contentShape(Rectangle()).onTapGesture { actions.select(nil); focused = true } }
                }
                .onChange(of: scrollRequest) { _, new in
                    if let new, !embedded { listProxy.scrollTo("file:" + new.id) }
                }
                }
                }
                ForEach(source.excludedUpdates, id: \.remoteID) { update in
                    ComponentTableFooter(text: tr("«\(update.fileName)» (escluso) è stato aggiornato su \(source.platformName)", "“\(update.fileName)” (excluded) was updated on \(source.platformName)"))
                }
                if source.busy { ComponentTableFooter(text: tr("Operazione in attesa o in corso…", "Operation waiting or in progress…")) }
                if let problem = renameProblem { ComponentTableFooter(text: problem.errorDescription ?? "") }
                if let failure = source.failure { ComponentTableFooter(text: failure.message) }
                if let problem = actions.problem { ComponentTableFooter(text: problem.message) }
                ComponentMaterialsFooter(text: model.footer, link: model.excludedLink.map { showsExcluded ? tr("Nascondi gli esclusi", "Hide excluded") : $0 }) {
                    showsExcluded.toggle()
                }
            }
        }
        // The mockup has no focus ring: a click inside the pane used to paint the system's thick blue ring around
        // the whole surface. Keyboard handling (Return/Space/Esc/⌘Z), the focus state and the accessibility
        // selected trait stay; the selected row's own highlight is the visible feedback.
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.return) {
            if mode != .list, let id = actions.selection, id.hasPrefix("folder:"), !renameFocused {
                openFolder(String(id.dropFirst("folder:".count))); return .handled
            }
            guard !renameFocused, let file = target(actions.selection), canPerform(.rename, file) else { return .ignored }
            perform(.rename, file); return .handled
        }
        .onKeyPress(.space) {
            guard !renameFocused, focused, let file = target(actions.selection) else { return .ignored }
            perform(.preview, file); return .handled
        }
        // Tab must not carry the focus from the selected file to the sidebar's gear button, where the next
        // Return/Space would open Settings instead of acting on the file. Inside the rename field Tab stays untouched.
        .onKeyPress(.tab) { !renameFocused && actions.selection != nil ? .handled : .ignored }
        .onKeyPress(.upArrow) { moveSelection(.upArrow) }
        .onKeyPress(.downArrow) { moveSelection(.downArrow) }
        .onKeyPress(.leftArrow) { moveSelection(.leftArrow) }
        .onKeyPress(.rightArrow) { moveSelection(.rightArrow) }
        .onChange(of: storedMode) { _, _ in
            invalidateSelection()
            // Land the new mode on what is selected.
            let folder = target(actions.selection)?.folder ?? ""
            browsePath = folder; columnPath = folder
        }
        .onKeyPress(.escape) {
            if renaming != nil { renaming = nil; renameProblem = nil; pendingRename = nil; return .handled }
            guard actions.escape(panelOpen: samplePreview != nil || (contextExampleID != nil && !contextDismissed) || showsExcluded) else { return .ignored }
            samplePreview = nil; contextDismissed = true; showsExcluded = false
            return .handled
        }
        .onKeyPress("z", phases: .down) { press in
            guard press.modifiers.contains(.command), !renameFocused, let record = source.undo, !source.busy else { return .ignored }
            mutate(.undo(record)); return .handled
        }
        .quickLookPreview($actions.previewURL)
        // The menus and ⌘ keys (#918 A12-F01/F02). The lecture page's embedded list is not their target.
        .onChange(of: menuSelection, initial: true) { _, value in if !embedded { router?.materialsSelection = value } }
        .onChange(of: renaming != nil, initial: true) { _, value in if !embedded { router?.isEditingFileName = value } }
        .onChange(of: model.excludedLink != nil, initial: true) { _, value in if !embedded { router?.hasExcludedFiles = value } }
        .onDisappear {
            if !embedded { router?.materialsSelection = nil; router?.isEditingFileName = false; router?.hasExcludedFiles = false }
        }
        .onReceive(router?.$fileCommand.compactMap { $0 }.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { command in
            guard !embedded else { return }
            router?.fileCommand = nil
            if command == .toggleExcluded { showsExcluded.toggle() }
            else if let action = CourseMaterialsAction.of(command), let file = target(actions.selection) { perform(action, file) }
        }
        .onChange(of: initiallyShowsExcluded) { _, value in
            if value { showsExcluded = true }
        }
        .onReceive(router?.$materialsFilterCommand.compactMap { $0 }.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { value in
            router?.materialsFilterCommand = nil
            filter = value
            router?.materialsFilter = value
        }
        .onChange(of: filter) { _, new in invalidateSelection(); router?.materialsFilter = new }
        .onChange(of: sort) { _, _ in invalidateSelection() }
        .onChange(of: ascending) { _, _ in invalidateSelection() }
        .onChange(of: collapsed) { _, _ in invalidateSelection() }
        .onChange(of: source.undoDepth) { old, new in
            toastSuppressed = new <= old
            toastID = UUID()
        }
        .onChange(of: source.files) { _, _ in invalidateSelection() }
        .onDisappear { actions.disappear(); pendingRename = nil }
        .overlayAlert(isPresented: $confirmsExtension,
                      title: tr("Vuoi cambiare l’estensione del file?", "Change the file extension?"),
                      message: tr("Il file potrebbe aprirsi con un’app diversa o non aprirsi più.", "The file may open in a different app or stop opening."),
                      confirmTitle: tr("Cambia estensione", "Change extension")) {
            if let (file, name) = pendingRename { submitRename(file, name: name, confirmed: true) }
            pendingRename = nil
        } cancel: { pendingRename = nil }
        .onAppear { if samplePreview != nil { focused = true } }
        // Publish board presentations upward: the shell hosts them above its entire page,
        // outside the split view and ScrollView clips. Live files retain system Quick Look.
        .transformPreference(ComponentMaterialsOverlayKey.self) { $0 += overlays }
    }

    @ViewBuilder private func excludedRows(_ model: CourseMaterialsModel) -> some View {
        ComponentGroupHeader(title: tr("Esclusi", "Excluded"), note: tr("non vengono più scaricati", "no longer downloaded"))
            .modifier(EntranceModifier(duration: 0.28, pageOnly: false))
        ForEach(Array(model.excluded.enumerated()), id: \.element.id) { index, file in
            ComponentRow(title: file.name, subtitle: excludedSubtitle(file)) {
                ComponentFileIcon(fileExtension: file.fileExtension)
            } trailing: {
                if file.state == .trashed { disabledButton(.restore) }
                ComponentButton(title: CourseMaterialsAction.include.title) { perform(.include, file) }
                    .disabled(!canPerform(.include, file) || source.busy)
            }.dropdownContextMenu { exampleMenu(file) }
                .modifier(EntranceModifier(delay: 0.04 + Double(index) * 0.04, duration: 0.28, pageOnly: false))
        }
        if model.excluded.isEmpty { ComponentTableFooter(text: tr("Nessun file escluso.", "No excluded files.")) }
    }

    private var boardOverlays: [ComponentMaterialsOverlay] {
        var overlays: [ComponentMaterialsOverlay] = []
        if let record = source.undo, !toastSuppressed {
            overlays.append(.init(kind: .trash, content: { _ in
                AnyView(UndoBanner(text: record.message.text, icon: undoIcon(record), wraps: true,
                    undo: { mutate(.undo(record)) }).id(toastID).disabled(source.busy))
            }))
        }
        #if DEBUG
        guard source.isPreviewFixture else { return overlays }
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
                    }.accessibilityIdentifier("materials-quicklook")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { quickLookProbe?.frame = $0 }
                    .onDisappear { quickLookProbe?.frame = nil })
            }))
        }
        return overlays
        #else
        return overlays
        #endif
    }

    private func undoIcon(_ record: CourseMaterialsUndo) -> UndoBanner.Icon {
        if case .trash = record { return .trash }
        return .done
    }

    private func previewSubtitle(_ file: CourseMaterialsFile) -> String {
        let visible = model.rows.compactMap(\.file)
        let position = (visible.firstIndex { $0.id == file.id } ?? 0) + 1
        let folder = file.folder
        return tr("NAML · \(folder) · \(Self.size(file.bytes)) · \(position) di \(visible.count)",
                  "NAML · \(folder) · \(Self.size(file.bytes)) · \(position) of \(visible.count)")
    }

    private func showSamplePreview(_ file: CourseMaterialsFile) {
        actions.select(file.id); samplePage = 0; samplePreview = file
    }

    /// Live rename/trash handlers, or nil for the read-only preview fixture (#348).
    private func liveActions(for file: CourseMaterialsFile) -> ComponentMaterialsLive? {
        guard !source.isPreviewFixture else { return nil }
        // Without a mutation owner (a folder open for reading) the row's buttons stay, disabled.
        let live = source.mutate != nil
        return ComponentMaterialsLive(rename: { perform(.rename, file) }, trash: { perform(.trash, file) },
            renameEnabled: !source.busy && CourseMaterialsAction.rename.enabled(for: file, live: live),
            trashEnabled: !source.busy && CourseMaterialsAction.trash.enabled(for: file, live: live))
    }

    @ViewBuilder private func materialsRow(_ row: CourseMaterialsRow, model: CourseMaterialsModel, texts: FileTexts) -> some View {
        if let file = row.file {
            ComponentMaterialsRow(title: file.name, fileExtension: file.fileExtension, depth: row.depth,
                                  selected: actions.selection == file.id, fresh: file.state == .new, badge: file.badge,
                                  modified: texts[file].date, size: texts[file].size, hueIndex: source.hueIndex,
                                  select: { actions.select(file.id); focused = true },
                                  preview: { focused = true; perform(.preview, file) }, lazyMenuItems: { exampleMenu(file) }, mutationHelp: CourseMaterialsAction.wave5Help,
                                  live: liveActions(for: file)) {
                nameContent(file)
            }
            .modifier(RenameFlashMotion(trigger: flashName == file.name))
            .contentShape(Rectangle())
            .dropdownContextMenu { exampleMenu(file) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("materials-file-\(file.id)")
            .accessibilityAddTraits(actions.selection == file.id ? .isSelected : [])
            .accessibilityAction(named: CourseMaterialsAction.preview.title) { perform(.preview, file) }
            .modifier(FixtureAnchor(active: source.isPreviewFixture && (samplePreview?.id == file.id || (contextExampleID == file.id && !contextDismissed))) { anchor in
                if samplePreview?.id == file.id {
                    return [.init(kind: .quickLookOrigin, anchor: anchor, content: { _ in AnyView(EmptyView()) })]
                }
                return [.init(kind: .context, anchor: anchor, menuHeight: ComponentMaterialsOverlayHost.menuHeight(items: exampleMenu(file)),
                              menuRowOffset: ComponentMaterialsOverlayHost.menuRowOffset(items: exampleMenu(file), id: CourseMaterialsAction.rename.rawValue), content: { _ in
                    AnyView(ComponentMenu(items: exampleMenu(file), opaque: true, dismiss: { contextDismissed = true })
                        .help(CourseMaterialsAction.wave5Help).accessibilityIdentifier("materials-context"))
                })]
            })
        } else {
            let path = String(row.id.dropFirst("folder:".count))
            ComponentMaterialsRow(title: row.name, depth: row.depth, folder: true,
                                  expanded: filter != "all" || !collapsed.contains(path),
                                  modified: tr("\(row.count) file", englishCount(row.count, "file", "files")), hueIndex: source.hueIndex,
                                  toggle: {
                                      // The opened folder's rows enter as `row-in` (.3 s var(--ease), from 6 pt above),
                                      // 22 ms apart: `entry(for:at:)` reads this anchor for a second.
                                      if collapsed.contains(path), let at = model.rows.firstIndex(where: { $0.id == row.id }) {
                                          expandAnchor = (at, path)
                                          clearLater { expandAnchor = nil }
                                      }
                                      withAnimation(BeepbarStyle.Motion.ease(0.3)) {
                                          if collapsed.contains(path) { collapsed.remove(path) } else { collapsed.insert(path) }
                                      }
                                  }) {
                Text(row.name)
            }
        }
    }

    /// The file's name, or its inline rename field: shared by the list row and the other view modes.
    @ViewBuilder private func nameContent(_ file: CourseMaterialsFile) -> some View {
        if renaming?.id == file.id {
            TextField(tr("Nuovo nome", "New name"), text: $newName)
                .textFieldStyle(.plain).padding(.horizontal, 8).frame(height: 24)
                .background(BeepbarStyle.Tokens.surface2.color, in: RoundedRectangle(cornerRadius: 6))
                .hairlineRing(cornerRadius: 6)
                .focused($renameFocused).onAppear { renameFocused = true }
                .onSubmit { submitRename(file, name: newName, confirmed: false) }
                .onChange(of: newName) { _, value in
                    renameProblem = LocalFileActions.nameProblem(value).map { .invalidName($0) }
                }
                .accessibilityIdentifier("materials-rename")
        } else if renameExampleID == file.id {
            ComponentField(label: tr("Nuovo nome", "New name"), text: .constant("L23 Training in practice.pdf"), renaming: true, fillsWidth: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("materials-rename")
                .disabled(true).help(CourseMaterialsAction.wave5Help)
        } else { Text(file.name).modifier(RenameFlashMotion(trigger: flashName == file.name, wash: false)) }
    }

    private func disabledButton(_ action: CourseMaterialsAction) -> some View {
        ComponentButton(title: action.title) {}.disabled(true).help(CourseMaterialsAction.wave5Help)
    }

    private func destinationFolders(_ file: CourseMaterialsFile) -> [String] {
        model.destinations(for: file)
    }

    private func exampleMenu(_ file: CourseMaterialsFile) -> [ComponentMenu.Item] {
        var items: [ComponentMenu.Item] = []
        for action in CourseMaterialsAction.menu(for: file) {
            items.append(ComponentMenu.Item(id: action.rawValue, title: action.title, shortcut: action.shortcut,
                                            destructive: action == .trash, disabled: !canPerform(action, file) || (action.changesSync && source.busy),
                                            separatorBefore: action == .rename || action == .copyPath,
                                            // «Sposta in…» is only a heading for the destinations listed under it.
                                            action: { if action != .move { perform(action, file) } }))
            if action == .move {
                items += destinationFolders(file).map { folder in
                    .init(id: "move:" + folder, title: folder.isEmpty ? tr("Cartella del corso", "Course folder") : folder,
                          disabled: !canPerform(.move, file) || source.busy, action: { move(file, to: folder) })
                }
            }
        }
        return items
    }

    private func canPerform(_ action: CourseMaterialsAction, _ file: CourseMaterialsFile) -> Bool {
        action.enabled(for: file, live: source.mutate != nil && !source.isPreviewFixture)
    }

    private func excludedSubtitle(_ file: CourseMaterialsFile) -> String {
        let note = excludedUpdateSubtitle(file)
        return [note, file.excludedEdits].compactMap { $0 }.joined(separator: " · ")
    }

    private func excludedUpdateSubtitle(_ file: CourseMaterialsFile) -> String {
        if file.updatedOnMoodle {
            if let date = file.remoteUpdatedAt {
                let day = Self.date(date, relativeTo: nil)
                return tr("Aggiornato su \(source.platformName) il \(day)", "Updated on \(source.platformName) on \(day)")
            }
            return source.platformName == "WeBeep" ? tr("Aggiornato su WeBeep", "Updated on WeBeep") : tr("Aggiornato su \(source.platformName)", "Updated on \(source.platformName)")
        }
        return tr("Escluso · torna alla prossima sincronizzazione con «Scarica di nuovo»", "Excluded · returns at the next sync with “Download again”")
    }

    /// The page owns this task: disappearing cancels its gate wait. Completed Core actions still retain Undo.
    private func mutate(_ command: CourseMaterialsCommand) {
        guard !source.busy, let mutate = source.mutate else { return }
        // Hiding Undo must never expose an older toast from the controller’s history.
        toastSuppressed = true
        // An undo brings a row back as `row-back`; a rename flashes the row under its new name.
        if case .undo = command { backWindow = true; clearLater { backWindow = false } }
        actions.mutate(command, perform: mutate)
    }

    /// One-shot reset of an entry window; nothing keeps running afterwards.
    private func clearLater(_ reset: @escaping @MainActor () -> Void) {
        Task { @MainActor in try? await Task.sleep(for: .seconds(1.2)); reset() }
    }

    private func entry(for row: CourseMaterialsRow, at index: Int) -> RowEntry {
        if backWindow { return .back }
        if let anchor = expandAnchor, index > anchor.index {
            let path = row.file?.path ?? String(row.id.dropFirst("folder:".count))
            if path.hasPrefix(anchor.path + "/") { return .stagger(delay: Double(min(index - anchor.index - 1, 12)) * 0.022) }
        }
        return .none
    }

    private func submitRename(_ file: CourseMaterialsFile, name: String, confirmed: Bool) {
        switch CourseMaterialsRenameDecision.resolve(from: file.name, to: name, confirmed: confirmed) {
        case .invalid(let problem): renameProblem = .invalidName(problem)
        case .confirmExtension: pendingRename = (file, name); confirmsExtension = true
        case .ready:
            renameProblem = nil; renaming = nil
            flashName = name; clearLater { flashName = nil }
            mutate(.rename(file, name, extensionConfirmed: confirmed))
        }
    }

    private func move(_ file: CourseMaterialsFile, to folder: String) {
        guard let rootPath = file.rootPath else { return }
        let course = rootPath.components.dropLast(file.path.split(separator: "/").count)
        guard let destination = try? RelativePath((Array(course) + folder.split(separator: "/").map(String.init)).joined(separator: "/")) else { return }
        mutate(.move(file, destination))
    }

    private var menuSelection: ShellMaterialsSelection? {
        target(actions.selection).map {
            CourseMaterialsAction.menuSelection($0, live: source.mutate != nil && !source.isPreviewFixture, busy: source.busy)
        }
    }

    /// Guard again at dispatch, including actions reached from keyboard or accessibility.
    private func perform(_ action: CourseMaterialsAction, _ file: CourseMaterialsFile) {
        guard canPerform(action, file) else { return }
        if action.changesSync {
            guard !source.busy else { return }
            switch action {
            case .rename: renaming = file; newName = file.name; renameProblem = nil
            case .trash: mutate(.trash(file))
            case .include: mutate(.downloadAgain(file.id))
            default: break
            }
            return
        }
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
        // Row/filter refresh invalidates selection lookups, never the user's queued mutation.
        pendingRename = nil; renaming = nil; renameProblem = nil
        actions.invalidate(); samplePreview = nil
        let model = self.model
        if let id = actions.selection, id.hasPrefix("folder:") {
            if mode == .list || model.children(of: String(id.dropFirst("folder:".count))).isEmpty { actions.select(nil) }
        } else if target(actions.selection) == nil { actions.select(nil) }
        if !browsePath.isEmpty, model.children(of: browsePath).isEmpty { browsePath = "" }
        if !columnPath.isEmpty, model.children(of: columnPath).isEmpty { columnPath = "" }
    }

    /// The selected file. The list only knows files in open folders; the other modes ignore disclosure.
    private func target(_ selection: String?) -> CourseMaterialsFile? {
        mode == .list ? model.previewTarget(selection: selection) : model.matchingFile(id: selection)
    }

    private func selectFile(_ file: CourseMaterialsFile) {
        actions.select(file.id)
        if mode == .columns { columnPath = file.folder }
        focused = true
    }

    private func selectFolder(_ path: String) {
        actions.select("folder:" + path)
        if mode == .columns { columnPath = path }
        focused = true
    }

    /// Double-click or Return on a folder: Icons and Gallery go into it, Columns already show it.
    private func openFolder(_ path: String) {
        switch mode {
        case .icons, .gallery: browsePath = path; actions.select(nil)
        case .columns: selectFolder(path)
        case .list: break
        }
        focused = true
    }

    private func selectItem(_ id: String) {
        if id.hasPrefix("folder:") { selectFolder(String(id.dropFirst("folder:".count))) }
        else if let file = model.matchingFile(id: id) { selectFile(file) }
        scrollRequest = MaterialsScrollRequest(id: id, nonce: (scrollRequest?.nonce ?? 0) + 1)
    }

    /// Arrow keys move the selection in every mode: up/down in the list, a grid's rows and columns' rows,
    /// left/right along tiles, the strip and between columns.
    private func moveSelection(_ key: KeyEquivalent) -> KeyPress.Result {
        guard !renameFocused, !embedded, !source.isPreviewFixture else { return .ignored }
        let model = self.model
        var ids: [String] = []
        var delta = 0
        func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        func listing(_ prefix: String) -> [String] {
            let children = model.children(of: prefix)
            return children.folders.map(\.id) + children.files.map(\.id)
        }
        switch mode {
        case .list:
            guard key == .upArrow || key == .downArrow else { return .ignored }
            ids = model.rows.compactMap { $0.file?.id }
            delta = key == .downArrow ? 1 : -1
        case .icons, .gallery:
            let path = model.children(of: browsePath).isEmpty ? "" : browsePath
            ids = listing(path)
            switch key {
            case .leftArrow: delta = -1
            case .rightArrow: delta = 1
            case .upArrow where mode == .icons: delta = -gridColumns
            case .downArrow where mode == .icons: delta = gridColumns
            default: return .ignored
            }
        case .columns:
            let current = actions.selection
            let file = model.matchingFile(id: current)
            switch key {
            case .upArrow, .downArrow:
                let prefix: String
                if let file { prefix = file.folder }
                else if let current, current.hasPrefix("folder:") { prefix = parent(String(current.dropFirst("folder:".count))) }
                else { prefix = "" }
                ids = listing(prefix)
                delta = key == .downArrow ? 1 : -1
            case .rightArrow:
                if let current, current.hasPrefix("folder:") {
                    guard let first = listing(String(current.dropFirst("folder:".count))).first else { return .handled }
                    selectItem(first)
                } else if current == nil, let first = listing("").first { selectItem(first) }
                return .handled
            case .leftArrow:
                if let file { file.folder.isEmpty ? actions.select(nil) : selectFolder(file.folder) }
                else if let current, current.hasPrefix("folder:") {
                    let up = parent(String(current.dropFirst("folder:".count)))
                    if up.isEmpty { actions.select(nil); columnPath = "" } else { selectFolder(up) }
                }
                return .handled
            default: return .ignored
            }
        }
        guard !ids.isEmpty else { return .handled }
        guard let index = actions.selection.flatMap({ ids.firstIndex(of: $0) }) else {
            selectItem(delta < 0 ? ids[ids.count - 1] : ids[0]); return .handled
        }
        selectItem(ids[min(max(index + delta, 0), ids.count - 1)])
        return .handled
    }

    /// Icons, Columns and Gallery. The list is drawn inline in `body`.
    @ViewBuilder private func modeContent(_ model: CourseMaterialsModel, texts: FileTexts) -> some View {
        let ctx = MaterialsBrowseContext(
            model: model, identity: source.identity, hueIndex: source.hueIndex, selection: actions.selection,
            scrollTarget: scrollRequest,
            texts: { file in (texts[file].date, texts[file].size) },
            resolve: source.resolve,
            selectFile: { selectFile($0) }, selectFolder: { selectFolder($0) }, openFolder: { openFolder($0) },
            preview: { file in focused = true; perform(.preview, file) },
            deselect: { actions.select(nil); focused = true },
            menu: { exampleMenu($0) },
            name: { AnyView(nameContent($0)) })
        switch mode {
        case .icons:
            MaterialsIconsView(ctx: ctx, path: model.children(of: browsePath).isEmpty ? "" : browsePath, columns: $gridColumns)
        case .gallery:
            MaterialsGalleryView(ctx: ctx, path: model.children(of: browsePath).isEmpty ? "" : browsePath)
        case .columns:
            MaterialsColumnsView(ctx: ctx, path: model.children(of: columnPath).isEmpty ? "" : columnPath)
        case .list:
            EmptyView()
        }
    }

    fileprivate static func date(_ date: Date, relativeTo reference: Date?, formatter: DateFormatter? = nil) -> String {
        let format = formatter ?? DateFormatter(); format.locale = AppLanguage.current.locale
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
    /// One formatter per language instead of one per row (a course holds hundreds of rows).
    @MainActor private static var cachedFormatter: (language: String, formatter: NumberFormatter)?
    @MainActor private static func megabyteFormatter() -> NumberFormatter {
        let language = String(describing: AppLanguage.current)
        if let cached = cachedFormatter, cached.language == language { return cached.formatter }
        let number = NumberFormatter()
        number.locale = AppLanguage.current.locale
        number.minimumFractionDigits = 1
        number.maximumFractionDigits = 1
        cachedFormatter = (language, number)
        return number
    }
    fileprivate static func size(_ bytes: Int64) -> String {
        // Megabytes and above always show one decimal («4,0 MB»), as the board does; ByteCountFormatter
        // drops it for whole numbers. Smaller sizes keep the system's wording.
        guard bytes >= 1_000_000 else { return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        let units = ["MB", "GB", "TB"]
        var value = Double(bytes) / 1_000_000
        var unit = 0
        while value >= 1000, unit < units.count - 1 { value /= 1000; unit += 1 }
        let number = megabyteFormatter()
        return "\(number.string(from: NSNumber(value: value)) ?? "") \(units[unit])"
    }
}

/// Publishes a row's bounds as an overlay anchor, and only for the row that needs one (the fixture's
/// previewed or context-menu row). Every row used to carry the anchor preference, so each layout pass
/// of a scrolling list reduced one preference value per visible row for nothing. `active` is constant
/// for a live source, so a live row never changes structure.
private struct FixtureAnchor: ViewModifier {
    let active: Bool
    let overlays: (Anchor<CGRect>) -> [ComponentMaterialsOverlay]
    func body(content: Content) -> some View {
        if active {
            content.anchorPreference(key: ComponentMaterialsOverlayKey.self, value: .bounds, transform: overlays)
        } else { content }
    }
}

/// Initial list placeholders for #335. The prototype skeletons use its
/// .row/.frow geometry and neutral fills, with a fixed row budget independent of list size.
/// This view exists only while loading; removing it also removes the repeating animation.
struct CourseListSkeleton: View {
    enum Kind { case materials, lessons }
    let kind: Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if kind == .lessons {
                    HStack {
                        bar(width: 92, height: 12)
                        Spacer(minLength: 0)
                        bar(width: 48, height: 10)
                    }
                    .padding(.horizontal, ComponentMetrics.row.horizontal)
                    .padding(.top, 12).padding(.bottom, 4)
                }
                ForEach(0..<7, id: \.self) { index in
                    if kind == .materials { materialsRow(index).modifier(SkeletonPulse(row: index)) }
                    else { lessonRow(index).modifier(SkeletonPulse(row: index)) }
                }
            }
            .padding(.top, kind == .materials ? ComponentMaterialsMetrics.scrollTop : 0)
            .padding(.horizontal, ComponentMetrics.row.horizontal)
            .padding(.bottom, ComponentMetrics.row.horizontal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Caricamento", "Loading"))

    }

    private func bar(width: CGFloat, height: CGFloat = 10) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(BeepbarStyle.Tokens.fill2.color)
            .frame(maxWidth: width).frame(height: height)
    }

    /// Same disclosure column, 22 pt glyph, file indentation and metadata columns as .frow.
    private func materialsRow(_ index: Int) -> some View {
        let folder = index == 0 || index == 4
        return HStack(spacing: ComponentMetrics.row.gap) {
            if folder {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10))
                    .foregroundStyle(BeepbarStyle.Tokens.fill2.color)
                    .frame(width: ComponentMetrics.disclosure.width, height: 16)
                UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 4,
                                       bottomTrailingRadius: 4, topTrailingRadius: 3)
                    .fill(BeepbarStyle.Tokens.fill2.color)
                    .frame(width: 22, height: 18)
                    .overlay(alignment: .topLeading) {
                        UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                            .fill(BeepbarStyle.Tokens.fill2.color)
                            .frame(width: 9, height: 5).offset(y: -3)
                    }
            } else {
                UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3,
                                       bottomTrailingRadius: 3, topTrailingRadius: 7)
                    .fill(BeepbarStyle.Tokens.fill2.color)
                    .frame(width: 22, height: 26)
            }
            bar(width: folder ? 100 : (index.isMultiple(of: 2) ? 148 : 196), height: 11)
                .frame(maxWidth: .infinity, alignment: .leading)
            bar(width: 58, height: 9)
                .frame(width: ComponentMaterialsMetrics.dateWidth, alignment: .trailing)
            bar(width: 34, height: 9)
                .frame(width: ComponentMaterialsMetrics.sizeWidth, alignment: .trailing)
        }
        .padding(.leading, folder ? ComponentMetrics.row.horizontal : ComponentMaterialsMetrics.fileIndent)
        .padding(.trailing, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
    }

    /// Same 24 pt checkbox slot, stacked name/date, and trailing metadata as CourseLessonRow.
    private func lessonRow(_ index: Int) -> some View {
        HStack(spacing: ComponentMetrics.row.gap) {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(BeepbarStyle.Tokens.fill2.color, lineWidth: 1.5)
                .frame(width: 18, height: 18).frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 5) {
                bar(width: index.isMultiple(of: 2) ? 196 : 148, height: 11)
                bar(width: 112, height: 9)
            }.frame(maxWidth: .infinity, alignment: .leading)
            bar(width: 34, height: 9)
        }
        .padding(.horizontal, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
    }
}

extension View {
    /// Runs `action` when the view's window can be seen, and again when `key` changes while it can. A view
    /// tree outlives a hidden app (Cmd-H), another Space and a covering window, so `.task` alone would act
    /// on things nobody saw (#410). Driven by the window's own notifications: nothing wakes at rest.
    func whileOnScreen(key: [Int], perform action: @escaping @MainActor () -> Void) -> some View {
        modifier(WhileOnScreen(key: key, action: action))
    }
}

private struct WhileOnScreen: ViewModifier {
    let key: [Int]
    let action: @MainActor () -> Void
    @State private var onScreen = false

    func body(content: Content) -> some View {
        content
            .background { WindowVisibilityReader(onChange: { onScreen = $0 }) }
            .task(id: key + [onScreen ? 1 : 0]) {
                if onScreen { action() }
            }
    }
}
