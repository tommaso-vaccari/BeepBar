import BeepbarEngine
import SwiftUI
import BeepbarCore

/// Reads the controllers into the plain values the shell's pure functions take
/// (`ShellSidebarModel`, `ShellSyncState`, `ShellSyncPresentation`). One place, so the sidebar,
/// the toolbar and the app menus can never derive the same thing two ways.
@MainActor enum ShellLiveState {
    /// Every course of the account, synced or not, with its name as Moodle gives it.
    static func courseNames(_ authentication: WeBeepAuthenticationController) -> [(id: Int64, name: String)] {
        authentication.courses.map { (id: $0.id, name: $0.displayName) }
    }

    /// New files per course from the last sync: the blue badge of a course row.
    static func newCounts(_ authentication: WeBeepAuthenticationController) -> [Int64: Int] {
        newCounts(summary: authentication.lastSyncSummary, seen: authentication.fileNewsSeen)
    }
    /// Courses the student already opened since this summary show no badge (#384).
    nonisolated static func newCounts(summary: SyncCompletionSummary?, seen: FileNewsSeen) -> [Int64: Int] {
        guard let summary else { return [:] }
        let opened = seen.seenCourses(for: SyncSummaryIdentity(summary))
        return Dictionary(summary.perCourse.filter { !opened.contains($0.courseID) }.map { ($0.courseID, $0.added) }, uniquingKeysWith: +)
    }
    /// The What's New row's file-change count: 0 once Novità was opened for this summary.
    nonisolated static func newsCount(summary: SyncCompletionSummary?, seen: FileNewsSeen) -> Int {
        guard let summary, !seen.seesNews(for: SyncSummaryIdentity(summary)) else { return 0 }
        return ActivityTableModel.changeCount(summary)
    }

    typealias Groups = (synced: [ShellCourseLink], unsynced: [ShellCourseLink])
    struct GroupInputs: Equatable {
        let courses: [RemoteCourseSummary]
        let enabled: Set<Int64>
        let summary: SyncSummaryIdentity?
        let colors: Int
        let seen: Set<Int64>
        let site: String
        let account: Int?
    }
    struct FilterInputs: Equatable { let base: GroupInputs; let query: String }
    static func groupInputs(_ authentication: WeBeepAuthenticationController) -> GroupInputs {
        .init(courses: authentication.courses, enabled: authentication.enabledCourseIDs,
            summary: authentication.lastSyncSummary.map(SyncSummaryIdentity.init), colors: authentication.courseColorRevision,
            seen: authentication.fileNewsSeen.seenCourses(for: authentication.lastSyncSummaryIdentity),
            site: authentication.selectedSite.id, account: authentication.recordingsOwnerUserID)
    }
    static func groups(_ authentication: WeBeepAuthenticationController, query: String = "") -> Groups {
        let inputs = groupInputs(authentication)
        let base = authentication.shellGroupsCache.value(for: inputs) { _ in
            let names = courseNames(authentication)
            return ShellSidebarModel.groups(courses: names, enabledIDs: authentication.enabledCourseIDs,
                newCounts: newCounts(authentication), chosen: authentication.chosenCourseHues(for: names.map(\.id)))
        }
        guard !query.isEmpty else { return base }
        return authentication.shellFilteredGroupsCache.value(for: .init(base: inputs, query: query)) { _ in
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            func matches(_ link: ShellCourseLink) -> Bool {
                needle.isEmpty || link.name.localizedStandardContains(needle) || link.abbreviation.localizedStandardContains(needle)
            }
            return (base.synced.filter(matches), base.unsynced.filter(matches))
        }
    }

    /// Conflicts plus remote changes: «Da risolvere».
    static func pendingChoices(_ authentication: WeBeepAuthenticationController) -> Int {
        PendingChoicesSection.count(conflicts: authentication.conflicts.count, remoteChanges: authentication.remoteChanges.count)
    }

    /// The state the toolbar and the footer show. `override` is the `--ui-preview` harness's.
    static func syncState(_ authentication: WeBeepAuthenticationController, recordings: RecordingsController?, override: ShellSyncState? = nil) -> ShellSyncState {
        if let override { return override }
        let recordingsOn = recordings?.isEnabled ?? false
        return ShellSyncState.resolve(.init(
            syncState: authentication.syncState,
            isSyncActive: authentication.isSyncActive,
            dataSaverPaused: authentication.visibleDataSaverPause != nil,
            pendingChoices: pendingChoices(authentication),
            recordingsEnabled: recordingsOn,
            polimiSignInNeeded: { if case .needsSignIn? = recordings?.access { true } else { false } }(),
            // Not known in this wave without reading every course's summary on each publication:
            // `nil` keeps the state at «ok» rather than claiming «tutto visto» (wave 4, panel).
            lessonsToWatch: nil
        ))
    }

    static func syncPresentation(_ authentication: WeBeepAuthenticationController, recordings: RecordingsController?, override: ShellSyncState? = nil) -> ShellSyncPresentation {
        let state = syncState(authentication, recordings: recordings, override: override)
        let summary = authentication.lastSyncSummary
        let lastSync = authentication.lastSyncAt.map { AccountPresentation.syncTimeText($0, now: PreviewClock.now, calendar: PreviewClock.calendar, locale: BeepbarStyle.locale) }
        return ShellSyncPresentation.make(state, .init(
            lastSync: lastSync ?? (override != nil ? "10:42" : nil),
            newFiles: summary?.added ?? 0,
            pendingChoices: pendingChoices(authentication),
            folder: authentication.rootURL.map(CoursesTableModel.displayPath(of:)),
            platform: authentication.selectedSite.platformName
        ))
        // Owner decision (5 Dec 2026): files waiting for a choice keep the dot amber, unlike the
        // prototype's green `ok && resolveLeft`, so pending choices stay visible at a glance.
    }
}

/// The window's sidebar (mockup `.side`): Home, Watchlist and Novità, the synced courses
/// with their tile and short name, «Non sincronizzati» listed open, and the account footer with
/// the sync state and the gear that opens Settings (its own window, ⌘,).
///
/// It is drawn as the mockup's floating panel: a 232 pt glass panel inset 8 pt from the window's
/// edges (`.side`: left/top/bottom 8, radius 16, padding 10 8 8), over the window's own
/// background (`ShellWindowBackground`). The system sidebar of macOS 26-27 is flush with the
/// window edge, so the panel is ours: the column's background is replaced by the window
/// background plus the panel (`ShellSidebarPanel`), and the list draws no background of its own.
///
/// A click goes through `open`, the same path as the ⌘-digit keys and the Vista menu.
struct ShellSidebar: View {
    @State private var unsyncedHeaderHover = false
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let open: (ShellPage) -> Void
    let openSettings: () -> Void
    let requestSignOut: () -> Void

    /// The column: the panel's 232 pt plus 8 pt of window on each side (`.main` starts at 248).
    nonisolated static let columnWidth: CGFloat = ShellMetrics.columnWidth
    /// The window margin around the panel (`.side` left/top/bottom).
    nonisolated static let panelInset: CGFloat = ShellMetrics.panelInset

    private var showsRecordings: Bool { recordings.isEnabled }
    /// Whether the rows hold the keyboard focus: set by a click on a row and by Tab, so the arrow
    /// keys move the selection afterwards, as in the system list this panel replaced.
    @FocusState private var rowsFocused: Bool
    @Namespace private var selectionCursor
    @State private var unsyncedExpanded = true
    @State private var courseMenus = CourseMenuMemo()
    private struct NavigationInputs: Equatable {
        let expanded: Bool
        let groups: ShellLiveState.GroupInputs
        let query: String
        let recordings: Bool
    }
    @State private var navigationCache = DerivedValueCache<NavigationInputs, (shortcuts: [Int64: String], order: [ShellPage])>()

    // A global failure cannot identify the course. CourseSyncCount also distinguishes
    // an actual failure from a file Moodle has refused to serve (#1064).
    nonisolated static func failedCourseIDs(_ summary: SyncCompletionSummary?) -> Set<Int64> {
        guard let summary, summary.failures > 0 else { return [] }
        return Set(summary.perCourse.lazy.filter { $0.failures > 0 }.map(\.courseID))
    }

    /// The pages the Up and Down arrows step through, in the order the rows are drawn: Home,
    /// Watchlist (when Recordings is on), Novità, then synced and unsynced courses.
    /// Unsynced destinations request confirmation without leaving the selected page.
    nonisolated static func arrowOrder(showsRecordings: Bool, syncedCourseIDs: [Int64], hasUnsynced: Bool, unsyncedCourseIDs: [Int64] = []) -> [ShellPage] {
        ShellPage.fixedPages.filter { $0 != .watchlist || showsRecordings } + syncedCourseIDs.map(ShellPage.course) + (hasUnsynced ? unsyncedCourseIDs.map(ShellPage.course) : [])
    }

    /// The page an arrow key moves to from `current`, or `nil` at either end (no wrap, as a list)
    /// or when `current` is not in the order. `step` is -1 for Up and +1 for Down.
    nonisolated static func pageAfterArrow(from current: ShellPage, step: Int, in order: [ShellPage]) -> ShellPage? {
        guard let index = order.firstIndex(of: current) else { return step > 0 ? order.first : order.last }
        let next = index + step
        return order.indices.contains(next) ? order[next] : nil
    }

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("ShellSidebar")
#endif
        // The sidebar filters by the toolbar's query in this wave (scope «corsi»).
        let query = router.searchScope == .courses ? router.searchQuery : ""
        let groups = ShellLiveState.groups(authentication, query: query)
        // The target set changes with the published phase. Avoid observing byte updates
        // in every row, and never apply the run-wide percentage to a single course (#1064).
        let transferring = authentication.runs.engineSync.transferringCourseIDs
        let failed = Self.failedCourseIDs(authentication.lastSyncSummary)
        // The ⌘-digits follow the unfiltered list, as the Vista menu and the window keys bind
        // them: a search must not relabel Parallel Computing ⌘4 while ⌘4 still opens NAML.
        let navigation = navigationCache.value(for: .init(expanded: unsyncedExpanded, groups: ShellLiveState.groupInputs(authentication), query: query, recordings: showsRecordings)) { _ in
            (ShellShortcutTable.sidebarGlyphs(shown: groups.synced, unfiltered: query.isEmpty ? groups.synced : ShellLiveState.groups(authentication).synced),
             Self.arrowOrder(showsRecordings: showsRecordings, syncedCourseIDs: groups.synced.map(\.id), hasUnsynced: unsyncedExpanded, unsyncedCourseIDs: unsyncedExpanded ? groups.unsynced.map(\.id) : []))
        }
        let shortcuts = navigation.shortcuts
        let shown = ShellPage.shown(router.page, syncedCourseIDs: Set(authentication.enabledCourseIDs), showsRecordings: showsRecordings, lectureOwner: recordings.manualLessonOwner)
        // Drawn to app.css rather than as a system List: the mockup's rows, headers and selection
        // (`.it`, `.sh`, `--sel-strong`) differ from the system sidebar's insets, symbol sizes and
        // accent selection (owner, Codex round 3 P2, #337). Every size is `ShellMetrics`.
        let order = navigation.order
        let open: (ShellPage) -> Void = { rowsFocused = true; self.open($0) }
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(ShellPage.fixedPages.filter { $0 != .watchlist || showsRecordings }, id: \.self) { page in
                    SidebarItem(selected: shown == page, cursor: selectionCursor, action: { open(page) }) {
                        SidebarPageRow(page: page, counts: counts(for: page), selected: shown == page)
                    }
                    .id(page)
                    .tourTarget(page == .home ? .sidebarHome : page == .watchlist ? .sidebarWatchlist : page == .news ? .sidebarNews : nil)
#if DEBUG
                    .modifier(SidebarProbe(name: page == .home ? "home" : nil))
#endif
                }
                SidebarSectionHeader(title: tr("Corsi", "Courses"))
#if DEBUG
                    .modifier(SidebarProbe(name: "courses-header"))
#endif
                ForEach(groups.synced) { course in
                    let page = ShellPage.course(course.id)
                    CourseContextMenu(menu: courseMenus.menu(course: course, authentication: authentication, router: router)) {
                        SidebarItem(selected: shown == page, cursor: selectionCursor, action: { open(page) }) {
                            SidebarCourseRow(course: course, shortcut: shortcuts[course.id],
                                             syncing: transferring.contains(course.id), failed: failed.contains(course.id),
                                             selected: shown == page)
                                .equatable()
                        }
                    }
                    .id(page)
                    .tourTarget(course.id == groups.synced.first?.id ? .sidebarCourse : nil)
#if DEBUG
                    .modifier(SidebarProbe(name: shown == page ? "selected" : nil))
#endif
                }
                if !groups.unsynced.isEmpty {
                    Button {
                        unsyncedExpanded.toggle()
                    } label: {
                        HStack {
                            SidebarSectionHeader(title: tr("Non sincronizzati", "Not synced"))
                            // The mockup's `.sh` has the title alone: the collapse arrow is drawn only
                            // under the pointer or with keyboard focus, so the header reads as the board's.
                            Image(systemName: unsyncedExpanded ? "chevron.down" : "chevron.forward")
                                .font(.caption).foregroundStyle(.secondary)
                                .padding(.top, ShellMetrics.sectionHeaderPadding)
                                .padding(.trailing, ShellMetrics.sectionHeaderPadding)
                                .opacity(unsyncedHeaderHover ? 1 : 0)
                        }.contentShape(Rectangle())
                        .tourTarget(.sidebarUnsynced)
                        .onHover { unsyncedHeaderHover = $0 }
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(unsyncedExpanded ? tr("Espanso", "Expanded") : tr("Compresso", "Collapsed"))
                    if unsyncedExpanded {
                        ForEach(groups.unsynced) { course in
                            // Keep the current page selected until the student confirms this course's sync.
                            SidebarItem(selected: false, cursor: selectionCursor, action: { open(.course(course.id)) }) {
                                SidebarCourseRow(course: course, shortcut: nil, dimmed: true, queued: authentication.pendingCourseIDs.contains(course.id), selected: false)
                                    .equatable()
                            }
                            .disabled(authentication.pendingCourseIDs.contains(course.id))
                            .id(ShellPage.course(course.id))
                            .contextMenu { CourseOrganizeScreen.unsyncedMenu(course: course, authentication: authentication, open: open) }
                        }
                    }
                }
            }
            .padding(.horizontal, ShellMetrics.panelInset + ShellMetrics.panelPadding)
            .motionAnimation(BeepbarStyle.Motion.selection, value: shown)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .scrollIndicators(.automatic)
        // Up and Down move the selection and the page follows (`open`, the same path as a click
        // and the ⌘-digits). The system List this panel replaced did it for free; a ScrollView of
        // buttons does not (Codex review of wave 2, P1). The rows form one list for VoiceOver,
        // each a selected-or-not button.
        .focusable()
        .focusEffectDisabled()
        .focused($rowsFocused)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard let next = Self.pageAfterArrow(from: shown, step: press.key == .upArrow ? -1 : 1, in: order) else { return .handled }
            open(next)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Barra laterale", "Sidebar"))
        // Keeps the selected row in view when an arrow key (or ⌘-digit, or the Vista menu) moves
        // it past the visible part of a long course list (Codex review, P2). Minimal scroll.
        .onChange(of: shown) { _, page in proxy.scrollTo(page) }
        }
        // `.side` starts 8 pt from the window's top and the rows below its traffic-light strip
        // (`.lights`), so they begin `ShellMetrics.sidebarContentTop` (44 pt) from the window's
        // top, inside the toolbar band, not below it. A content margin only offsets the rows at rest:
        // scrolling slid them up under the traffic lights. The mask clips the drawing at that line
        // and the indicator's margin starts it there, as the mockup's `.scroll` (a flex child below
        // `.lights`) clips at its own top edge. A padding on the ScrollView instead stopped the
        // LazyVStack from realising its rows.
        .contentMargins(.top, ShellMetrics.sidebarContentTop, for: .scrollContent)
        .contentMargins(.top, ShellMetrics.sidebarContentTop, for: .scrollIndicators)
        .mask(alignment: .bottom) { Rectangle().padding(.top, ShellMetrics.sidebarContentTop) }
        .ignoresSafeArea(.container, edges: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountFooter(authentication: authentication, recordings: recordings, router: router, openSettings: openSettings, requestSignOut: requestSignOut)
                .padding(EdgeInsets(top: 0, leading: ShellMetrics.panelInset + ShellMetrics.panelPadding, bottom: ShellMetrics.panelInset + ShellMetrics.panelPadding, trailing: ShellMetrics.panelInset + ShellMetrics.panelPadding))
        }
        // The sidebar button is drawn by the shell next to the traffic lights (the system's own is
        // removed below, the title bar being custom); the Vista menu's «Mostra/Nascondi barra
        // laterale» (⌃⌘S) does the same.
        .environment(\.courseArtworkCache, authentication.courseArtwork)
        .toolbar(removing: .sidebarToggle)
        .background { ShellSidebarPanel() }
        .navigationSplitViewColumnWidth(min: Self.columnWidth, ideal: Self.columnWidth, max: 320)
        .onAppear { if showsRecordings { authentication.seedWatchSummariesIfNeeded() } }
        .onChange(of: showsRecordings) { _, on in if on { authentication.seedWatchSummariesIfNeeded() } }
    }

    /// The counts beside a fixed page: the Watchlist's lessons; Novità's choices to resolve
    /// (amber, `.bdg.w`) and its changes of the last sync (plain count), as the mockup's «3 9».
    private func counts(for page: ShellPage) -> SidebarPageRow.Counts {
        switch page {
        case .watchlist:
            #if DEBUG
            if ShellPreview.isRunning { return .init(plain: WatchlistSample.lessons().count) }
            #endif
            // The page's own set (`WatchlistLiveScreen`: the synced courses WeBeep lists), so a
            // linked lesson pinned there because its course is gone counts here too.
            let visible = authentication.enabledCourseIDs.intersection(authentication.courses.map(\.id))
            return .init(plain: recordings.watchlistCount(visibleCourseIDs: visible))
        case .news:
            return .init(plain: ShellLiveState.newsCount(summary: authentication.lastSyncSummary, seen: authentication.fileNewsSeen),
                         warning: ShellLiveState.pendingChoices(authentication))
        default: return .init()
        }
    }
}

/// The mockup's `--wall` (`.mac { background }`): the desktop the window floats over. Four
/// elliptical radial gradients over a vertical two-stop base, light and dark. The `.win` is
/// `--win` (28% see-through) over this, so the panel's glass and the window's tint show its
/// colour: without it the window shows whatever the real desktop is, and the sidebar panel reads
/// as an opaque grey (owner, #337). Values are app.css's; `DesignCSSParityTests` compares them.
nonisolated enum ShellWall {
    /// The wall's base under `--win`, as one colour: what mostly lies under the aura.
    @MainActor static func flat(for scheme: ColorScheme) -> RGBA {
        let top = base.top.value(for: scheme), bottom = base.bottom.value(for: scheme)
        return BeepbarStyle.Tokens.window.value(for: scheme).over(top.mixed(0.5, with: bottom))
    }

    /// `radial-gradient(rx% ry% at cx% cy%, colour 0%, transparent fade%)`, all as fractions.
    struct Layer: Equatable, Sendable {
        let colour: ColorToken
        let radius: CGSize
        let centre: CGPoint
        let fade: CGFloat
    }

    /// Where each of the four layers sits, as in the CSS (radius and centre are the same in every
    /// palette; only the colours differ).
    static let geometryForPreview = geometry
    private static let geometry: [(radius: CGSize, centre: CGPoint, fade: CGFloat)] = [
        (CGSize(width: 0.7, height: 0.6), CGPoint(x: 0.08, y: 0), 0.62),
        (CGSize(width: 0.6, height: 0.55), CGPoint(x: 1, y: 0.08), 0.6),
        (CGSize(width: 0.7, height: 0.7), CGPoint(x: 0.7, y: 1), 0.64),
        (CGSize(width: 0.5, height: 0.5), CGPoint(x: 0, y: 1), 0.6),
    ]

    /// First is on top, as in the CSS. The colours are the palette in use's `--wall`.
    static var layers: [Layer] {
        let palette = PaletteRuntime.current
        return zip(geometry, zip(palette.light.wall, palette.dark.wall)).map { shape, colours in
            Layer(colour: ColorToken(light: colours.0, dark: colours.1), radius: shape.radius, centre: shape.centre, fade: shape.fade)
        }
    }
    /// `linear-gradient(top, bottom)` underneath.
    static var base: (top: ColorToken, bottom: ColorToken) {
        let palette = PaletteRuntime.current
        return (ColorToken(light: palette.light.wallTop, dark: palette.dark.wallTop),
                ColorToken(light: palette.light.wallBottom, dark: palette.dark.wallBottom))
    }
}

/// Draws `ShellWall` in the size it is given. A `Canvas`, so the ellipses are true radial
/// gradients (a circle scaled by the two radii) and nothing animates: one draw per resize.
private struct ShellWallView: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .linearGradient(
                Gradient(colors: [ShellWall.base.top.value(for: scheme).color, ShellWall.base.bottom.value(for: scheme).color]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            for layer in ShellWall.layers.reversed() {
                let solid = layer.colour.value(for: scheme)
                var layerContext = context
                layerContext.translateBy(x: size.width * layer.centre.x, y: size.height * layer.centre.y)
                layerContext.scaleBy(x: size.width * layer.radius.width, y: size.height * layer.radius.height)
                layerContext.fill(Path(CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
                    Gradient(stops: [.init(color: solid.color, location: 0), .init(color: solid.with(alpha: 0).color, location: layer.fade)]),
                    center: .zero, startRadius: 0, endRadius: 1))
            }
        }
    }
}

/// The window's background (`--win` over the wall, `.win` in app.css): the panel floats over it
/// and it shows around the panel and under the toolbar. The mockup's `backdrop-filter` has no
/// public equivalent for a window, so the wall it blurs is drawn here, under the tint, on every
/// macOS: the same picture on 14-15 and on 26-27.
///
/// `reportingSizeTo` is the window-size model the shell fills (`ShellWindowSizeModel`): the size
/// is measured on the backdrop *inside* `ignoresSafeArea`, so it is the whole window's. Measured
/// from outside, SwiftUI reports the size without the safe area, 52 pt short under the toolbar,
/// and everything drawn at that size left a pale band along the bottom of the page (#337).
struct ShellWindowBackground: View {
    var reportingSizeTo: ShellWindowSizeModel?

    var body: some View {
        ShellBackdrop(probe: "backdrop-window")
            .onGeometryChange(for: CGSize.self) { $0.size } action: { reportingSizeTo?.size = $0 }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// The window's whole background stack, wall then `--win` tint then aura (`.win`, `.aura`), always
/// drawn at the window's size and placed so that each point of it sits where the same point of
/// the window's own background sits, whatever the frame this view is given. Two users:
/// the window background itself, and the sidebar panel's `backdrop-filter` copy (`.lg`), which
/// must show the very picture that lies behind the panel, blurred (`filter`). The still part is
/// filtered by SwiftUI; the aura draws itself already filtered, because SwiftUI's filters do not
/// reach its layers.
///
/// `bleed` grows the drawn area past the view's frame on every side with the wall's base colour
/// and the tint, so that a blur sampled near the frame's edge finds colour rather than the
/// transparency outside it. The caller clips. The aura moves, or stands still, exactly as
/// `ShellAuraLayer` decides, so the copy is frozen when the aura is.
struct ShellBackdrop: View {
    @Environment(\.shellWindowSize) private var windowSizeModel
    var bleed: CGFloat = 0
    var filter: ShellBackdropFilter?
    /// DEBUG only: the name under which the stack's frame is recorded (`SidebarProbes.frames`).
    var probe: String?

    var body: some View {
        GeometryReader { proxy in
            let known = (windowSizeModel?.size ?? .zero) != .zero
            let window = known ? windowSizeModel!.size : proxy.size
            // Without the window's size (a test host) the view is its own window.
            let shift = known ? proxy.frame(in: .global).origin : .zero
            let area = CGSize(width: proxy.size.width + 2 * bleed, height: proxy.size.height + 2 * bleed)
            let offset = CGSize(width: bleed - shift.x, height: bleed - shift.y)
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if bleed > 0 { ShellWallEdge().frame(width: area.width, height: area.height) }
                    ZStack {
                        ShellWallView()
                        BeepbarStyle.Tokens.window.color
                    }
                    .frame(width: window.width, height: window.height)
#if DEBUG
                    .modifier(SidebarProbe(name: probe))
#endif
                    .offset(offset)
                }
                .frame(width: area.width, height: area.height, alignment: .topLeading)
                .modifier(ShellBackdropFiltering(filter: filter))
                // `.aura` is inside `.win`, above its background and below `.side` and `.main`.
                ShellAuraLayer(filter: filter)
                    .frame(width: window.width, height: window.height)
                    .offset(offset)
            }
            .frame(width: area.width, height: area.height, alignment: .topLeading)
            .clipped()
            .offset(x: -bleed, y: -bleed)
        }
    }
}

private struct ShellBackdropFiltering: ViewModifier {
    let filter: ShellBackdropFilter?

    func body(content: Content) -> some View {
        if let filter {
            content.blur(radius: filter.blur).saturation(filter.saturation)
        } else {
            content
        }
    }
}

/// The wall's base gradient under the tint: what `ShellBackdrop` extends past its frame.
private struct ShellWallEdge: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            LinearGradient(colors: [ShellWall.base.top.value(for: scheme).color, ShellWall.base.bottom.value(for: scheme).color],
                           startPoint: .top, endPoint: .bottom)
            BeepbarStyle.Tokens.window.color
        }
    }
}

// MARK: Aura

/// The window's coloured atmosphere (`.aura` in app.css): four blurred blobs (`.b1`…`.b4`) that
/// drift slowly behind the sidebar and the page. Values are app.css's; `DesignCSSParityTests`
/// compares them. On a course page `--a1`/`--a2` take the course colour, as the prototype's
/// `aura` binding does (`hexA(color2, .7 | .55)`, `hexA(color, .38 | .5)`).
nonisolated enum ShellAura {
    /// One blob: its size, and its position as the CSS writes it (a left or right edge, a top or
    /// bottom edge; a fraction is a percentage of the window's width).
    struct Blob: Equatable, Sendable {
        enum Horizontal: Equatable, Sendable { case left(CGFloat), leftFraction(CGFloat), right(CGFloat), rightFraction(CGFloat) }
        enum Vertical: Equatable, Sendable { case top(CGFloat), bottom(CGFloat) }
        let size: CGSize
        let horizontal: Horizontal
        let vertical: Vertical
        /// `animation-duration` and `animation-delay` (negative: the blob starts mid-way).
        let duration: Double
        let delay: Double

        /// The blob's rectangle in a window of `window` size, top-left origin, before the drift.
        func frame(in window: CGSize) -> CGRect {
            let x: CGFloat = switch horizontal {
            case .left(let v): v
            case .leftFraction(let f): window.width * f
            case .right(let v): window.width - v - size.width
            case .rightFraction(let f): window.width - window.width * f - size.width
            }
            let y: CGFloat = switch vertical {
            case .top(let v): v
            case .bottom(let v): window.height - v - size.height
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }

    static let blobs: [Blob] = [
        Blob(size: CGSize(width: 640, height: 520), horizontal: .left(-160), vertical: .top(-200), duration: 42, delay: 0),
        Blob(size: CGSize(width: 580, height: 560), horizontal: .right(-180), vertical: .top(-140), duration: 51, delay: -14),
        Blob(size: CGSize(width: 760, height: 520), horizontal: .leftFraction(0.28), vertical: .bottom(-300), duration: 47, delay: -7),
        Blob(size: CGSize(width: 440, height: 440), horizontal: .rightFraction(0.06), vertical: .bottom(-160), duration: 58, delay: -21),
    ]

    /// `filter: blur(70px)`.
    static let blurRadius: CGFloat = 70
    /// `.aura i { opacity }`: app.css sets .6 and later overrides it with .78; `.mac.dark .aura i`
    /// (more specific) keeps .55 in dark.
    static let opacity = (light: 0.78, dark: 0.55)
    /// `.aura { transition: --a1 .6s, --a2 .6s }`.
    static let colourTransition: Double = 0.6
    /// Steps of the drift per second, plenty for a few points a second.
    static let framesPerSecond: Double = 6

    /// `--a1`…`--a4` of the palette in use.
    static var defaultColours: [ColorToken] {
        let palette = PaletteRuntime.current
        return zip(palette.light.aura, palette.dark.aura).map { ColorToken(light: $0, dark: $1) }
    }

    /// The four colours for a page: the defaults, or on a course page the course's hue in
    /// `--a1` (its B value) and `--a2` (its A value), as the prototype's `aura` binding.
    static func colours(courseHue: CourseHue?) -> [ColorToken] {
        guard let hue = courseHue else { return defaultColours }
        return [ColorToken(light: hue.dark.with(alpha: 0.7), dark: hue.dark.with(alpha: 0.55)),
                ColorToken(light: hue.light.with(alpha: 0.38), dark: hue.light.with(alpha: 0.5)),
                defaultColours[2], defaultColours[3]]
    }

    /// `@keyframes drift`: 0% at rest, 50% moved (48, 34) and 1.08×, 100% moved (-36, 22) and
    /// .95×, `ease-in-out` per segment, `infinite alternate`. `time` is seconds since the start.
    static func drift(_ blob: Blob, at time: Double) -> (offset: CGSize, scale: CGFloat) {
        let elapsed = max(0, time - blob.delay)
        let cycle = Int(elapsed / blob.duration)
        var progress = (elapsed / blob.duration) - Double(cycle)
        if cycle % 2 == 1 { progress = 1 - progress }
        typealias Key = (x: Double, y: Double, scale: Double)
        let keys: [Key] = [(0, 0, 1), (48, 34, 1.08), (-36, 22, 0.95)]
        let (from, to, local) = progress < 0.5 ? (keys[0], keys[1], progress * 2) : (keys[1], keys[2], (progress - 0.5) * 2)
        let eased = easeInOut(local)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * eased }
        return (CGSize(width: mix(from.x, to.x), height: mix(from.y, to.y)), mix(from.scale, to.scale))
    }

    /// CSS `ease-in-out`, `cubic-bezier(.42, 0, .58, 1)`, solved for x by bisection.
    static func easeInOut(_ x: Double) -> Double {
        func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
        }
        var low = 0.0, high = 1.0, t = x
        for _ in 0..<24 {
            t = (low + high) / 2
            if bezier(t, 0.42, 0.58) < x { low = t } else { high = t }
        }
        return bezier(t, 0, 1)
    }

    /// Whether the blobs drift. «Quiet at rest» (AGENTS.md): never while the window is closed,
    /// hidden, occluded or miniaturised, never with Reduce Motion (they stay at their first
    /// pose), and never while BeepBar is not the active app: a window that is still on screen
    /// behind another app's is not being looked at (owner decision, #337). Everything stops
    /// together and resumes when the app becomes active again. When this is false the layers
    /// carry no animation, so the render server has nothing to do either. Drives every copy of the aura, the sidebar
    /// panel's blurred backdrop included.
    static func animates(windowVisible: Bool, reduceMotion: Bool, appActive: Bool) -> Bool {
        windowVisible && appActive && !reduceMotion
    }

    /// Whether a window can be seen: ordered in, not occluded (macOS clears `.visible` when the
    /// window is covered, on another Space, or the display sleeps), not miniaturised, not closing.
    static func windowVisible(occlusion: NSWindow.OcclusionState, isVisible: Bool, isMiniaturized: Bool, closing: Bool) -> Bool {
        !closing && isVisible && !isMiniaturized && occlusion.contains(.visible)
    }

    /// The common start of every blob's clock, so the window's two aura layers (behind the
    /// sidebar column and behind the page) stay aligned.
    private static let epoch = CACurrentMediaTime()

    /// Seconds on the drift's clock, which is Core Animation's: it stops while the Mac sleeps,
    /// as the running animations do. A wall clock here would make a held blob jump after a wake,
    /// and put a copy built after the wake out of phase with one still running from before it.
    static func elapsed() -> Double { CACurrentMediaTime() - epoch }
}

/// The window's size, from the shell, so the aura layer behind the sidebar column places its
/// blobs in window coordinates like the one behind the page (`.zero`: use the layer's own size).
private struct ShellWindowSizeKey: EnvironmentKey {
    static let defaultValue: ShellWindowSizeModel? = nil
}

/// The window's size, for the aura only. A reference the shell root writes on every resize
/// frame without reading it, so only `ShellAuraLayer` (which reads `size` in its body) re-renders:
/// as `@State` on the root it re-ran the whole shell body on each frame of a live resize
/// (Codex review of wave 2, P2). `nil` in the environment means «use the layer's own size».
@Observable @MainActor final class ShellWindowSizeModel {
    var size: CGSize = .zero
}

/// The course hue the aura takes on a course page (`nil` elsewhere).
private struct ShellAuraHueKey: EnvironmentKey {
    static let defaultValue: CourseHue? = nil
}

extension EnvironmentValues {
    var shellWindowSize: ShellWindowSizeModel? {
        get { self[ShellWindowSizeKey.self] }
        set { self[ShellWindowSizeKey.self] = newValue }
    }

    var shellAuraHue: CourseHue? {
        get { self[ShellAuraHueKey.self] }
        set { self[ShellAuraHueKey.self] = newValue }
    }
}

/// The aura in the window: reads the window's visibility, whether BeepBar is the active app and
/// Reduce Motion, and drifts only while `ShellAura.animates` allows it.
struct ShellAuraLayer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shellWindowSize) private var windowSizeModel
    @Environment(\.shellAuraHue) private var hue
    @State private var windowVisible = false
    /// The app's active state, kept by the reader from the active-app notifications. Starts true:
    /// the reader's first report, on moving to the window, corrects it before anything is drawn
    /// that matters.
    @State private var appActive = true
    var filter: ShellBackdropFilter?
    /// Where the machine's states are read; a test supplies its own.
    var system = WindowVisibilityReader.System()

    var body: some View {
        ShellAuraView(windowVisible: windowVisible, reduceMotion: system.reduceMotion ?? reduceMotion, appActive: appActive, windowSize: windowSizeModel?.size ?? .zero, hue: hue, filter: filter)
            .background { WindowVisibilityReader(system: system, onChange: { windowVisible = $0 }, onActiveChange: { appActive = $0 }) }
    }
}

/// The blobs themselves, with every input explicit so a test can host them with Reduce Motion
/// or a hidden window.
struct ShellAuraView: View {
    let windowVisible: Bool
    let reduceMotion: Bool
    /// Whether BeepBar is the active app; false freezes the drift (`ShellAura.animates`).
    var appActive = true
    var windowSize: CGSize = .zero
    var hue: CourseHue?
    /// Set on the copy seen through the sidebar panel.
    var filter: ShellBackdropFilter?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let animates = ShellAura.animates(windowVisible: windowVisible, reduceMotion: reduceMotion, appActive: appActive)
        GeometryReader { proxy in
            let window = windowSize == .zero ? proxy.size : windowSize
            let blur = ShellAura.blurRadius, edge = filter?.blur ?? 0
            let colours = ShellAura.colours(courseHue: hue).map { $0.value(for: scheme) }
            ShellAuraDrawing(picture: .init(
                window: window,
                origin: proxy.frame(in: .global).origin,
                // A blur and a saturation of the whole picture are the same as a wider blur and
                // saturated colours, and need no filter on a moving layer.
                colours: filter.map { filter in colours.map { $0.saturated(filter.saturation, over: ShellWall.flat(for: scheme)) } } ?? colours,
                opacity: scheme == .dark ? ShellAura.opacity.dark : ShellAura.opacity.light,
                blur: (blur * blur + edge * edge).squareRoot(),
                edgeBlur: edge,
                // Reduce Motion holds the first pose; a hidden window or an inactive app keeps the current one.
                motion: animates ? .drifting : .held(at: reduceMotion ? 0 : ShellAura.elapsed()),
                hue: hue,
                fades: !reduceMotion))
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The sidebar panel's `backdrop-filter`: what lies behind it, blurred and saturated.
struct ShellBackdropFilter: Equatable {
    let blur: CGFloat
    let saturation: Double
}

/// Reports whether the hosting window can be seen (on screen, not occluded, not miniaturised, not
/// closed) and whether BeepBar is the active app (`NSApplication` becoming or resigning active). AppKit posts the notifications on the main thread; the reader still hops to the
/// main actor before calling back (hard rule, issue #30) and never changes view state during
/// an update.
///
/// The AppKit entry points (`viewDidMoveToWindow`, the notification blocks) are `nonisolated`
/// and touch no custom state: each only starts a `Task { @MainActor }`, inside which the
/// observers are added or removed and the visibility is read (Codex review of wave 2, P0). The
/// observers live in an `ObserverBag` so that nothing outlives the view or the window: they are
/// removed when the view leaves its window, when SwiftUI dismantles it, when the window closes
/// (`willClose`, after the last report) and, as a last resort, when the view is deallocated.
struct WindowVisibilityReader: NSViewRepresentable {
    /// The states a test cannot set, so that none depends on the machine it runs on: a test
    /// process is not the active app, macOS decides whether its window is occluded, and Reduce
    /// Motion is a system setting (on, on the CI runner).
    struct System {
        var occlusion: @MainActor (NSWindow) -> NSWindow.OcclusionState = { $0.occlusionState }
        var appIsActive: @MainActor () -> Bool = { NSApplication.shared.isActive }
        /// In place of the environment's Reduce Motion; nil, as in the app, uses the environment's.
        var reduceMotion: Bool?
    }

    var system = System()
    let onChange: @MainActor (Bool) -> Void
    var onActiveChange: @MainActor (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> ReaderView { ReaderView(system: system, onChange: onChange, onActiveChange: onActiveChange) }
    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
        view.onActiveChange = onActiveChange
    }
    static func dismantleNSView(_ view: ReaderView, coordinator: ()) { view.stopObserving() }

    /// Owns the notification tokens. `deinit` is nonisolated and the tokens are not `Sendable`,
    /// so the bag is the one place that removes them without the main actor; a lock guards it.
    final class ObserverBag: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [NSObjectProtocol] = []

        var count: Int { lock.withLock { tokens.count } }

        func replace(with new: [NSObjectProtocol]) {
            let old = lock.withLock { let old = tokens; tokens = new; return old }
            old.forEach(NotificationCenter.default.removeObserver)
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    final class ReaderView: NSView {
        var onChange: @MainActor (Bool) -> Void
        var onActiveChange: @MainActor (Bool) -> Void
        private let system: System
        private let bag = ObserverBag()
        private var reported: Bool?
        private var reportedActive: Bool?

        /// How many notifications are being observed (four of the window, two of the app); 0 once
        /// the window has closed or the view has left it (`ShellAuraTests` checks it).
        var observerCount: Int { bag.count }

        init(system: System = System(), onChange: @escaping @MainActor (Bool) -> Void, onActiveChange: @escaping @MainActor (Bool) -> Void = { _ in }) {
            self.system = system
            self.onChange = onChange
            self.onActiveChange = onActiveChange
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        /// An AppKit callback: it only hops. Never read `window` or the observers here (#30).
        nonisolated override func viewDidMoveToWindow() {
            Task { @MainActor [weak self] in self?.windowChanged() }
        }

        private func windowChanged() {
            guard let window else {
                stopObserving()
                reportVisibility(closing: false)
                return
            }
            let bag = bag
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                                              NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification]
            // The app going inactive or active: «not the frontmost app» freezes the aura, as a
            // hidden window does. Same rule as above: the block only hops, then reads `isActive`.
            let appObservers = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.reportActive() }
                }
            }
            bag.replace(with: appObservers + names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        // `willClose` is announced before the close finishes: the hop checks the
                        // window really is gone. A window ordered back in before the hop lands
                        // (a quick reopen) is still watched, or its aura would stay frozen.
                        let closed = closing && !(self.window?.isVisible ?? false)
                        self.reportVisibility(closing: closed)
                        if closed { self.stopObserving() }
                    }
                }
            })
            reportVisibility(closing: false)
            reportActive()
        }

        /// Removes every observer. Idempotent.
        func stopObserving() { bag.replace(with: []) }

        private func reportActive() {
            let active = system.appIsActive()
            guard active != reportedActive else { return }
            reportedActive = active
            onActiveChange(active)
        }

        private func reportVisibility(closing: Bool) {
            let visible = window.map {
                ShellAura.windowVisible(occlusion: system.occlusion($0), isVisible: $0.isVisible, isMiniaturized: $0.isMiniaturized, closing: closing)
            } ?? false
            guard visible != reported else { return }
            reported = visible
            onChange(visible)
        }
    }
}

/// The sidebar column's background: the window background (covering the system sidebar
/// material) and the floating glass panel inset 8 pt from the window edges, radius 16.
/// The `.lg` recipe drawn as the CSS gives it, the same on every macOS (`MockupPanelSurface`):
/// system Liquid Glass drew an opaque grey and hid the aura.
private struct ShellSidebarPanel: View {
    var body: some View {
        ZStack {
            ShellWindowBackground()
            Color.clear
                .modifier(MockupPanelSurface(radius: ShellMetrics.panelRadius))
                .padding(ShellSidebar.panelInset)
                .ignoresSafeArea()
                .tourTarget(.sidebar)
        }
    }
}

/// A section title (`.sh`): 28 pt tall with 8 pt above and at the sides, 11 pt semibold, secondary.
private struct SidebarSectionHeader: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.system(size: ShellMetrics.sectionHeaderSize, weight: .semibold))
            .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .frame(maxWidth: .infinity, minHeight: ShellMetrics.sectionHeaderHeight - ShellMetrics.sectionHeaderPadding, alignment: .leading)
            .padding(.top, ShellMetrics.sectionHeaderPadding)
            .padding(.horizontal, ShellMetrics.sectionHeaderPadding)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One sidebar row (`.it`): 32 pt, 8 pt padding, radius 8; `--sel-strong` when it is the page
/// shown, `--fill` under the pointer. A plain button, so a click opens the page.
private struct SidebarItem<Content: View>: View {
    let selected: Bool
    let cursor: Namespace.ID
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, ShellMetrics.rowPadding)
                .frame(maxWidth: .infinity, minHeight: ShellMetrics.rowHeight, maxHeight: ShellMetrics.rowHeight, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: ShellMetrics.rowRadius, style: .continuous)
                        .fill(ShellMetrics.rowHoverFill.color)
                        .opacity(hovering && !selected ? 1 : 0)
                        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
                    if selected {
                        RoundedRectangle(cornerRadius: ShellMetrics.rowRadius, style: .continuous)
                            .fill(ShellMetrics.rowSelectedFill.color)
                            .motionSelection(in: cursor)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(ComponentPressStyle(scale: ComponentInteraction.tileScale))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#if DEBUG
/// Records a sidebar element's frame in window coordinates for `ShellGeometryTests` (P2 offsets).
@MainActor enum SidebarProbes {
    static var frames: [String: CGRect] = [:]
    /// Whether each course row was last drawn selected, by course name (the flag that also sets its VoiceOver selected trait).
    static var rowSelection: [String: Bool] = [:]
}

private struct SidebarProbe: ViewModifier {
    let name: String?
    func body(content: Content) -> some View {
        if let name {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { SidebarProbes.frames[name] = $0 }
        } else {
            content
        }
    }
}
#endif

/// Home, Watchlist or Novità (`.it`): its symbol, its name and its counts.
private struct SidebarPageRow: View {
    /// A plain count (`.n`, 11 pt secondary) and an amber badge for what needs a choice (`.bdg.w`).
    struct Counts: Equatable {
        var plain = 0
        var warning = 0
    }

    let page: ShellPage
    let counts: Counts
    var selected = false

    private var symbol: String {
        switch page {
        case .home: "house"
        case .watchlist: "bookmark"
        case .news: "tray"
        default: "folder"
        }
    }

    private var digit: Int {
        switch page {
        case .home: 1
        case .watchlist: 2
        default: 3
        }
    }

    var body: some View {
        HStack(spacing: ShellMetrics.rowGap) {
            // `.it .ic`: 16 pt, secondary; the label colour on the page shown (`.it.on .ic`).
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: ShellMetrics.iconSize, height: ShellMetrics.iconSize)
                .foregroundStyle((selected ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
            Text(page.title)
                .font(.system(size: BeepbarStyle.TypeSize.body, weight: selected ? .semibold : .regular))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .lineLimit(1)
            Spacer(minLength: 4)
            if counts.warning > 0 { CountBadge(count: counts.warning, style: .warning).popEntrance() }  // `.it .bdg { animation: bb-pop .36s var(--spring) }`
            if counts.plain > 0 {
                RollingText("\(counts.plain)")
                    .font(.system(size: ShellMetrics.rowCountSize))
                    .monospacedDigit()
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
        }
        .help("\(page.title) (⌘\(digit))")
        .accessibilityElement(children: .combine)
    }
}

/// The shell's sizes, each named after the app.css rule it comes from. Views read these instead of
/// writing literals, and `DesignCSSParityTests` parses `docs/new-ui/design/app.css` and fails when
/// any of them drifts from the design (owner request, #337). Change the CSS first, then here.
nonisolated enum ShellMetrics {
    /// `.content { padding: 8px … }`, under the 60 pt `.tbar` (`ShellTitleBarMetrics.height`).
    static let contentTopPadding: CGFloat = 8
    // `.win`
    static let windowWidth: CGFloat = 1280
    static let windowHeight: CGFloat = 820
    // `.side`, `.lights` (padding 4 6 10 around 12 pt lights)
    static let panelInset: CGFloat = 8
    static let panelWidth: CGFloat = 232
    static let panelRadius: CGFloat = 16
    static let panelPaddingTop: CGFloat = 10
    static let panelPadding: CGFloat = 8
    static let lightsStrip: CGFloat = 4 + 12 + 10
    /// Where the first row starts, from the window's top: 44 pt.
    static let sidebarContentTop: CGFloat = panelInset + panelPaddingTop + lightsStrip
    /// `.main { left }`: the panel plus the window margin on both sides.
    static let columnWidth: CGFloat = panelWidth + 2 * panelInset
    // `.it`, `.it.on`, `.it:hover`, `.ic`
    static let rowHeight: CGFloat = 32
    static let rowPadding: CGFloat = 8
    static let rowRadius: CGFloat = 8
    static var rowSelectedFill: ColorToken { BeepbarStyle.Tokens.selectionStrong }
    static var rowHoverFill: ColorToken { BeepbarStyle.Tokens.fill }
    static let iconSize: CGFloat = 16
    static let rowGap: CGFloat = 8
    static let rowCountSize: CGFloat = 11
    // `.sh`
    static let sectionHeaderSize: CGFloat = 11
    static let sectionHeaderHeight: CGFloat = 28
    static let sectionHeaderPadding: CGFloat = 8
    // `.bdg`
    static let badgeSize: CGFloat = 18
    static let badgePadding: CGFloat = 5
    static let badgeTextSize: CGFloat = 11
    static let badgeWarningInk = RGBA(hex: 0x2a1a00)
    static let badgeNewInkDark = RGBA(hex: 0x06162b)
    // `.lg { backdrop-filter: blur(22px) saturate(1.9) }`
    static let backdropBlur: CGFloat = 22
    static let backdropSaturation: Double = 1.9
    /// `--drop`: `0 y blur spread colour`, which the panel draws outside its edge. Light is
    /// `0 10px 28px -14px`, dark `0 12px 30px -12px`; the colour is `BeepbarStyle.Tokens.drop`.
    struct DropShadow: Equatable {
        let y: CGFloat
        let blur: CGFloat
        let spread: CGFloat
    }
    static let drop = (light: DropShadow(y: 10, blur: 28, spread: -14), dark: DropShadow(y: 12, blur: 30, spread: -12))
    /// `.th`'s inner ring: black at .16, in light and dark.
    static let tileRing = RGBA.black(0.16)
    // `.th`
    static let tileSize: CGFloat = 20
    static let tileRadius: CGFloat = 6
    static let offIconSize: CGFloat = 12
    // `.acct`, `.av`, `.who`, `.dot`
    static let footerGap: CGFloat = 8
    static let footerTopPadding: CGFloat = 8
    static let footerSidePadding: CGFloat = 4
    static let avatarSize: CGFloat = 30
    static let avatarTextSize: CGFloat = 11
    static let avatarTop = RGBA(hex: 0x5b6372)
    static let avatarBottom = RGBA(hex: 0x2a2f3a)
    static let accountNameSize: CGFloat = 12
    static let accountLineSize: CGFloat = 11
    static let dotSize: CGFloat = 6
    // `.tbb`, `.stt`, `.srch`
    static let toolbarButtonSize: CGFloat = 28
    static let searchWidth: CGFloat = 200
    static let syncLineSize: CGFloat = 12
    // `.cab` (the course abbreviation badge)
    static let courseBadgeHeight: CGFloat = 18
    static let courseBadgeMinWidth: CGFloat = 50
    static let courseBadgeRadius: CGFloat = 5
    static let courseBadgeTextSize: CGFloat = 10.5
}

/// A course: its 20 pt tile (colour and the abbreviation's initial), the short name, the full
/// name in the tooltip, and the new files of the last sync as a blue badge (hidden at 0). An
/// unsynced course shows the mockup's `.th.off` tile (a crossed cloud on a grey fill) and its
/// full name, dimmed.
///
/// `Equatable` on plain values on purpose: the sidebar sits in a view that reruns on every
/// controller publication, and a playback tick must not rerun any row body (principle 6).
private struct SidebarCourseRow: View, Equatable {
    let course: ShellCourseLink
    let shortcut: String?
    var dimmed = false
    var queued = false
    var syncing = false
    var failed = false
    var selected = false

    private var statusText: String? {
        if queued { return tr("In coda", "Queued") }
        if syncing { return tr("Sincronizzazione…", "Syncing…") }
        if failed { return tr("Sincronizzazione incompleta", "Sync incomplete") }
        return nil
    }

    /// `.th`'s `inset 0 0 0 .5px rgba(0,0,0,.16)`, on the course tile and on the unsynced one (`.th.off`).
    private var tileRing: some View {
        RoundedRectangle(cornerRadius: ShellMetrics.tileRadius, style: .continuous)
            .strokeBorder(ShellMetrics.tileRing.color, lineWidth: BeepbarStyle.hairline)
            .frame(width: ShellMetrics.tileSize, height: ShellMetrics.tileSize)
    }

    var body: some View {
#if DEBUG
        let _ = RecordingsPageProbes.sidebarRow?(course.abbreviation, "\(course.newCount)")
        let _ = { SidebarProbes.rowSelection[course.name] = selected }()
#endif
        HStack(spacing: ShellMetrics.rowGap) {
            if dimmed {
                // `.th.off`: a crossed cloud (`.ic` 12 pt) on `--fill-2`.
                Image(systemName: queued ? "clock" : "icloud.slash")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ShellMetrics.offIconSize, height: ShellMetrics.offIconSize)
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .frame(width: ShellMetrics.tileSize, height: ShellMetrics.tileSize)
                    .background(BeepbarStyle.Tokens.fill2.color, in: RoundedRectangle(cornerRadius: ShellMetrics.tileRadius, style: .continuous))
                    .overlay(tileRing)
            } else {
                // The mockup's 20 pt `.th` holds the course picture; without one the tile
                // shows its colour alone, as the mockup's `.th.ci` does (no letter; the
                // abbreviation is written beside the tile, issue #337).
                CourseTileIcon(abbreviation: course.abbreviation, hueIndex: course.hueIndex, courseID: course.id, size: ShellMetrics.tileSize, cornerRadius: ShellMetrics.tileRadius, showsLabel: false)
                    .overlay(tileRing)
            }
            Text(dimmed ? course.name : course.abbreviation)
                .font(.system(size: BeepbarStyle.TypeSize.body, weight: selected ? .semibold : .regular))
                .foregroundStyle((dimmed ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.label).color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if syncing {
                ComponentSpinner()
            } else if failed {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(BeepbarStyle.Tokens.bad.color)
            }
            if course.newCount > 0 { CountBadge(count: course.newCount).popEntrance() }
        }
        .help(statusText.map { "\(course.name) · \($0)" } ?? shortcut.map { "\(course.name) (\($0))" } ?? course.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dimmed ? tr("Sincronizza \(course.name)", "Sync \(course.name)") : course.name)
        .accessibilityValue([statusText, course.newCount > 0 ? tr("\(course.newCount) nuovi", "\(course.newCount) new") : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

/// The sync state as a dot plus its line (`syncLine`): the dot's colour never says it alone.
struct ShellSyncLine: View {
    let presentation: ShellSyncPresentation
    /// 11 pt in the sidebar footer (`.who small`), 12 pt in the toolbar (`.stt`).
    var fontSize: CGFloat = ShellMetrics.accountLineSize
    /// 5 pt in `.who small`, 7 pt in `.stt`.
    var gap: CGFloat = 5
    var body: some View {
        HStack(spacing: gap) {
            switch presentation.tone {
            case .syncing: BreathingDot()
            case .ok: StatusDot(token: BeepbarStyle.Tokens.ok)
            case .warning: StatusDot(token: BeepbarStyle.Tokens.warn)
            case .muted: StatusDot(token: BeepbarStyle.Tokens.tertiary)
            }
            Text(presentation.line)
                .font(.system(size: fontSize))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color) // `.who small`, `.stt span`: `--sec`
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .help(presentation.line)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.line)
    }
}

/// The shape a `GlassChrome` element takes.
enum GlassChromeShape: Equatable {
    case capsule, circle, rounded
    /// A rounded rectangle with the radius of the mockup element (toolbar bars, toast, menus).
    case radius(CGFloat)
}

/// Which of the mockup's glass recipes (`.lg`, `.lgm` in app.css) a `GlassChrome` element uses.
enum GlassChromeKind: Equatable {
    /// Small interactive controls in the sidebar (account row, gear, back row): the original use.
    case control
    /// Floating navigation and bars (`.lg`: toolbar capsule, selection bar, player, toast).
    case floating
    /// Menus and popovers (`.lgm`): more opaque, so text stays readable over any content.
    case menu
}

/// `.lg` for the sidebar panel, as the CSS gives it: `backdrop-filter: blur(22px) saturate(1.9)`
/// over what lies behind the panel (the window's wall, tint and aura, drawn again at the window's
/// size and offset so each point matches, blurred and saturated, then clipped to the shape), then
/// `--glass` (a vertical two-stop gradient), the top highlight `inset 0 1px 0 --spec`, the bottom
/// and edge lines in `--spec-2`, the `--rim` hairline, and `--drop` outside the edge.
///
/// The backdrop copy's aura is a `ShellAuraLayer`, in phase with the window's aura and still
/// when it is. Both copies ease their course-colour
/// changes together, so the blur never shows a stale hue.
private struct MockupPanelSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let hair = BeepbarStyle.hairline
        // Three blur radii of margin: a Gaussian's tail, so the panel's own edge samples colour.
        let bleed = ShellMetrics.backdropBlur * 3
        content
            .background(LinearGradient(colors: [BeepbarStyle.Tokens.glassStart.color, BeepbarStyle.Tokens.glassEnd.color], startPoint: .top, endPoint: .bottom), in: shape)
            .overlay(shape.strokeBorder(BeepbarStyle.Tokens.spec2.color, lineWidth: hair))
            .overlay(edge(shape, colour: BeepbarStyle.Tokens.spec.color, y: 1))
            .overlay(edge(shape, colour: BeepbarStyle.Tokens.spec2.color, y: -hair))
            .overlay(shape.inset(by: -hair / 2).strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: hair))
            .background {
                ShellBackdrop(bleed: bleed, filter: ShellBackdropFilter(blur: ShellMetrics.backdropBlur, saturation: ShellMetrics.backdropSaturation))
                    .clipShape(shape)
                    .accessibilityHidden(true)
            }
            .background { dropShadow(shape) }
    }

    /// `--drop` (`0 y blur spread`): the shape shrunk by the spread, shifted down, blurred
    /// (a CSS blur of `b` is a Gaussian of `b / 2`), and kept only outside the panel, as a
    /// `box-shadow` is: under the translucent glass it would show through.
    private func dropShadow(_ shape: RoundedRectangle) -> some View {
        let drop = scheme == .dark ? ShellMetrics.drop.dark : ShellMetrics.drop.light
        let inner = RoundedRectangle(cornerRadius: max(0, radius + drop.spread), style: .continuous)
        return inner.fill(BeepbarStyle.Tokens.drop.color)
            .padding(-drop.spread)
            .offset(y: drop.y)
            .blur(radius: drop.blur / 2)
            .mask {
                Rectangle().fill(.black).padding(-(drop.blur + abs(drop.y)) * 2)
                    .overlay { shape.fill(.black).blendMode(.destinationOut) }
                    .compositingGroup()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// `inset 0 y 0 colour`: the band of the shape that the shape shifted by `y` leaves uncovered.
    private func edge(_ shape: RoundedRectangle, colour: Color, y: CGFloat) -> some View {
        shape.fill(colour)
            .mask {
                shape.fill(.black)
                    .overlay { shape.fill(.black).offset(y: y).blendMode(.destinationOut) }
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// The one glass mechanism of the app (the sidebar's controls and the new style's bars, toast and
/// menus all go through it).
///
/// macOS 26 and later: a Liquid Glass effect, which the system lights and refracts; only `.control`
/// is interactive. macOS 14 and 15: a quiet system look behind the same content: the sidebar
/// controls keep their light fill, `.floating` uses the thin system material with the mockup's
/// hairline rim and soft drop shadow, `.menu` the thicker material. Never imitate glass by hand
/// (no hand-drawn highlights or refraction) on either path.
struct GlassChrome: ViewModifier {
    let shape: GlassChromeShape
    var kind: GlassChromeKind = .control
    var padding: CGFloat = 0

    init(shape: GlassChromeShape, kind: GlassChromeKind = .control, padding: CGFloat = 0) {
        self.shape = shape
        self.kind = kind
        self.padding = padding
    }

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            let glass: Glass = switch kind {
            case .control: .regular.interactive()
            case .floating, .menu: .regular
            }
            switch shape {
            case .capsule: content.padding(padding).glassEffect(glass, in: .capsule)
            case .circle: content.padding(padding).glassEffect(glass, in: .circle)
            case .rounded: content.padding(padding).glassEffect(glass, in: .rect(cornerRadius: 12))
            case .radius(let radius): content.padding(padding).glassEffect(glass, in: .rect(cornerRadius: radius))
            }
        } else {
            switch kind {
            case .control:
                switch shape {
                case .capsule: content.padding(padding)
                case .circle: content.padding(padding).background(.quaternary.opacity(0.5), in: Circle())
                case .rounded: content.padding(padding).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .radius(let radius): content.padding(padding).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
            case .floating, .menu:
                let material: Material = kind == .menu ? .thickMaterial : .regularMaterial
                switch shape {
                case .capsule: content.padding(padding).background(material, in: Capsule()).overlay(Capsule().strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: BeepbarStyle.hairline)).shadow(color: BeepbarStyle.Tokens.drop.color.opacity(0.5), radius: 10, y: 4)
                case .circle: content.padding(padding).background(material, in: Circle()).overlay(Circle().strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: BeepbarStyle.hairline)).shadow(color: BeepbarStyle.Tokens.drop.color.opacity(0.5), radius: 10, y: 4)
                case .rounded: content.padding(padding).modifier(FallbackGlassRect(radius: 12, material: material))
                case .radius(let radius): content.padding(padding).modifier(FallbackGlassRect(radius: radius, material: material))
                }
            }
        }
    }
}

/// The macOS 14-15 look of a floating rounded rectangle: system material, hairline rim, soft shadow.
private struct FallbackGlassRect: ViewModifier {
    let radius: CGFloat
    let material: Material

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(material, in: shape)
            .overlay(shape.strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: BeepbarStyle.hairline))
            .shadow(color: BeepbarStyle.Tokens.drop.color.opacity(0.5), radius: 10, y: 4)
    }
}

extension View {
    /// Glass chrome for a floating element; see `GlassChrome`.
    func beepbarGlass(_ shape: GlassChromeShape, kind: GlassChromeKind = .floating, padding: CGFloat = 0) -> some View {
        modifier(GlassChrome(shape: shape, kind: kind, padding: padding))
    }
}

// MARK: Account row

/// The pinned footer (`.acct`): the account (avatar, name and the sync state as its second
/// line; a click opens the account menu) and the gear that opens the Settings window.
struct AccountFooter: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let openSettings: () -> Void
    let requestSignOut: () -> Void

    /// The name comes from `accountFullName` (layer 4), else from the one account email known
    /// locally, the one Recordings holds for the signed-in account (Polimi with Recordings on),
    /// else the site name.
    private var email: String? { recordings.isEnabled ? recordings.confirmedEmail?.value : nil }
    private var signedIn: Bool { authentication.hasStoredCredential }
    private var siteName: String { authentication.selectedSite.platformName }
    private var name: String { AccountPresentation.displayName(fullName: authentication.accountFullName, email: email, siteName: siteName) }
    /// The same state and line as the toolbar (`ShellLiveState`), so the two never disagree.
    private var presentation: ShellSyncPresentation {
#if DEBUG
        ShellLiveState.syncPresentation(authentication, recordings: recordings, override: router.previewSyncState)
#else
        ShellLiveState.syncPresentation(authentication, recordings: recordings)
#endif
    }

    var body: some View {
        HStack(spacing: ShellMetrics.footerGap) {
            ComponentDropdown(heading: signedIn ? name : nil, trailing: false, above: true, items: { accountMenuItems }) { accountLabel }
                .fixedSize(horizontal: false, vertical: true)
                .help(tr("Account", "Account"))
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .frame(width: ShellMetrics.toolbarButtonSize, height: ShellMetrics.toolbarButtonSize) // `.tbb`
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tr("Impostazioni (⌘,)", "Settings (⌘,)"))
            .accessibilityLabel(tr("Impostazioni", "Settings"))
        }
        // `.acct`: padding 8 4 0 under a hairline across the panel.
        .padding(EdgeInsets(top: ShellMetrics.footerTopPadding, leading: ShellMetrics.footerSidePadding, bottom: 0, trailing: ShellMetrics.footerSidePadding))
        .overlay(alignment: .top) {
            Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: BeepbarStyle.hairline)
        }
    }

    private var accountLabel: some View {
        HStack(spacing: ShellMetrics.footerGap) {
            Avatar(initials: signedIn ? AccountPresentation.initials(name) : nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(signedIn ? name : tr("Non connesso", "Not signed in"))
                    .font(.system(size: ShellMetrics.accountNameSize, weight: .semibold))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color) // `.who b` inherits `--label`
                    .lineLimit(1)
                if signedIn { ShellSyncLine(presentation: presentation) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    /// The account menu as `.dd` items (the in-window dropdown, opening upward from the footer).
    private var accountMenuItems: [ComponentMenu.Item] {
        var items: [ComponentMenu.Item] = []
        if signedIn {
            if let email { items.append(.init(id: "email", title: email, disabled: true)) }
            items.append(.init(id: "site", title: "\(siteName) · \(authentication.selectedSite.displayName)", disabled: true))
        } else {
            items.append(.init(id: "signedout", title: tr("Non connesso", "Not signed in"), disabled: true))
        }
        // No shortcut here: ⌘, belongs to the app menu (`BeepbarCommands`), and a key equivalent
        // declared twice would run twice.
        items.append(.init(id: "settings", title: tr("Impostazioni…", "Settings…"), separatorBefore: true, action: openSettings))
        items.append(.init(id: "site-open", title: tr("Apri \(siteName) nel browser", "Open \(siteName) in Browser"),
                           action: { NSWorkspace.shared.open(authentication.selectedSite.baseURL) }))
        items.append(.init(id: "folder", title: tr("Apri la cartella dei corsi", "Open Courses Folder"), disabled: authentication.rootURL == nil,
                           action: { if let root = authentication.rootURL { Finder.reveal(root) } }))
        var first = true
        if AccountPresentation.showsSignIn(accountState: authentication.accountState) {
            items.append(.init(id: "signin", title: authentication.accountState == .expired ? tr("Accedi di nuovo…", "Sign In Again…") : tr("Accedi…", "Sign In…"),
                               disabled: authentication.isAuthenticating || authentication.isVerifying, separatorBefore: first,
                               action: { authentication.startLogin() }))
            first = false
        }
        if AccountPresentation.showsSignOut(hasStoredCredential: signedIn, credentialUnreadable: authentication.credentialUnreadable) {
            items.append(.init(id: "signout", title: tr("Disconnetti…", "Sign Out…"),
                               disabled: AccountPresentation.signOutDisabled(isSyncActive: authentication.isSyncActive, isLoadingCourses: authentication.isLoadingCourses, isVerifying: authentication.isVerifying, isAuthenticating: authentication.isAuthenticating),
                               separatorBefore: first, action: requestSignOut))
            first = false
        }
        items.append(.init(id: "quit", title: tr("Esci da BeepBar", "Quit BeepBar"), separatorBefore: true, action: { quit() }))
        return items
    }

    /// The menu bar's "Esci" routine, never a plain `NSApp.terminate` (hard rule in AGENTS.md:
    /// `terminate` from a main-queue job while a sync winds down hangs BeepBar for good).
    private func quit() {
        let authentication = authentication
        Task { @MainActor in await authentication.performMenuQuit() }
    }
}

/// The account's 30 pt circle (`.av`): initials, 11 pt bold white, on the mockup's graphite
/// gradient (#5b6372 to #2a2f3a), or a person symbol when signed out.
private struct Avatar: View {
    let initials: String?

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [ShellMetrics.avatarTop.color, ShellMetrics.avatarBottom.color], startPoint: .top, endPoint: .bottom))
            if let initials {
                Text(initials).font(.system(size: ShellMetrics.avatarTextSize, weight: .bold)).foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill").font(.system(size: 13)).foregroundStyle(.white)
            }
        }
        .frame(width: ShellMetrics.avatarSize, height: ShellMetrics.avatarSize)
        .accessibilityHidden(true)
    }
}
