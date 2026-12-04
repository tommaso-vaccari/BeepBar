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
        guard let summary = authentication.lastSyncSummary else { return [:] }
        return Dictionary(summary.perCourse.map { ($0.courseID, $0.added) }, uniquingKeysWith: +)
    }

    static func groups(_ authentication: WeBeepAuthenticationController, query: String = "") -> (synced: [ShellCourseLink], unsynced: [ShellCourseLink]) {
        ShellSidebarModel.groups(courses: courseNames(authentication), enabledIDs: authentication.enabledCourseIDs,
                                 newCounts: newCounts(authentication), query: query)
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
        let lastSync = summary.map { AccountPresentation.syncTimeText($0.completedAt, now: Date(), calendar: .current, locale: BeepbarStyle.locale) }
        return ShellSyncPresentation.make(state, .init(
            lastSync: lastSync ?? (override != nil ? "10:42" : nil),
            newFiles: summary?.added ?? 0,
            pendingChoices: pendingChoices(authentication),
            folder: authentication.rootURL.map(CoursesTableModel.displayPath(of:))
        ))
    }
}

/// The window's sidebar (spec §3, mockup `.side`): Home, Watchlist and Novità, the synced courses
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

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("ShellSidebar")
#endif
        // The sidebar filters by the toolbar's query in this wave (scope «corsi»).
        let query = router.searchScope == .courses ? router.searchQuery : ""
        let groups = ShellLiveState.groups(authentication, query: query)
        // The ⌘-digits follow the unfiltered list, as the Vista menu and the window keys bind
        // them: a search must not relabel Parallel Computing ⌘4 while ⌘4 still opens NAML.
        let shortcuts = ShellShortcutTable.sidebarGlyphs(shown: groups.synced, unfiltered: query.isEmpty ? groups.synced : ShellLiveState.groups(authentication).synced)
        let shown = ShellPage.shown(router.page, syncedCourseIDs: Set(authentication.enabledCourseIDs), showsRecordings: showsRecordings)
        // Drawn to app.css rather than as a system List: the mockup's rows, headers and selection
        // (`.it`, `.sh`, `--sel-strong`) differ from the system sidebar's insets, symbol sizes and
        // accent selection (owner, Codex round 3 P2, #337). Every size is `ShellMetrics`.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ShellPage.fixedPages.filter { $0 != .watchlist || showsRecordings }, id: \.self) { page in
                    SidebarItem(selected: shown == page, action: { open(page) }) {
                        SidebarPageRow(page: page, counts: counts(for: page), selected: shown == page)
                    }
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
                    SidebarItem(selected: shown == page, action: { open(page) }) {
                        SidebarCourseRow(course: course, shortcut: shortcuts[course.id], selected: shown == page)
                            .equatable()
                    }
                    .contextMenu { CourseOrganizeScreen.courseMenu(course: course, authentication: authentication, router: router) }
                }
                // Listed open, as in the mockup: two or three courses the user can turn on, not a
                // folded «Non sincronizzati 2» line they have to discover (owner fidelity pass, #337).
                if !groups.unsynced.isEmpty {
                    SidebarSectionHeader(title: tr("Non sincronizzati", "Not synced"))
                    ForEach(groups.unsynced) { course in
                        SidebarItem(selected: false, action: { open(.unsynced) }) {
                            SidebarCourseRow(course: course, shortcut: nil, dimmed: true)
                                .equatable()
                        }
                        .contextMenu { CourseOrganizeScreen.unsyncedMenu(course: course, authentication: authentication, open: open) }
                    }
                }
            }
            .padding(.horizontal, ShellMetrics.panelInset + ShellMetrics.panelPadding)
        }
        .scrollIndicators(.never)
        // `.side` starts 8 pt from the window's top and the rows below its traffic-light strip
        // (`.lights`), so they begin `ShellMetrics.sidebarContentTop` (44 pt) from the window's
        // top, inside the toolbar band, not below it.
        .contentMargins(.top, ShellMetrics.sidebarContentTop, for: .scrollContent)
        .ignoresSafeArea(.container, edges: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountFooter(authentication: authentication, recordings: recordings, router: router, openSettings: openSettings, requestSignOut: requestSignOut)
                .padding(EdgeInsets(top: 0, leading: ShellMetrics.panelInset + ShellMetrics.panelPadding, bottom: ShellMetrics.panelInset + ShellMetrics.panelPadding, trailing: ShellMetrics.panelInset + ShellMetrics.panelPadding))
        }
        // The board has no sidebar button: the Vista menu's «Mostra/Nascondi barra laterale»
        // (⌃⌘S) collapses it.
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
            return .init(plain: recordings.watchlistCount(visibleCourseIDs: authentication.enabledCourseIDs))
        case .news:
            return .init(plain: ActivityTableModel.changeCount(authentication.lastSyncSummary),
                         warning: ShellLiveState.pendingChoices(authentication))
        default: return .init()
        }
    }
}

/// The window's background (`--win` over a behind-window blur, `.win` in app.css): the panel
/// floats over it and it shows around the panel and under the toolbar. One recipe on every
/// macOS: the system's behind-window material, tinted with `--win` (translucent white or ink).
/// macOS has no public way to give a window the mockup's backdrop-filter, and this is the
/// closest the system draws on 14-15 and on 26-27 alike.
struct ShellWindowBackground: View {
    var body: some View {
        ZStack {
            BehindWindowMaterial()
            BeepbarStyle.Tokens.window.color
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// `NSVisualEffectView` blending behind the window: what makes the window translucent.
private struct BehindWindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .underWindowBackground
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// The sidebar column's background: the window background (covering the system sidebar
/// material) and the floating glass panel inset 8 pt from the window edges, radius 16.
/// Liquid Glass tinted with `.lg`'s fill on macOS 26 and later; on 14-15 the same fill over
/// the thin material, with the rim and shadow (`GlassChrome`, `.panel`).
private struct ShellSidebarPanel: View {
    var body: some View {
        ZStack {
            ShellWindowBackground()
            Color.clear
                .beepbarGlass(.radius(ShellMetrics.panelRadius), kind: .panel)
                .padding(ShellSidebar.panelInset)
                .ignoresSafeArea()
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
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, ShellMetrics.rowPadding)
                .frame(maxWidth: .infinity, minHeight: ShellMetrics.rowHeight, maxHeight: ShellMetrics.rowHeight, alignment: .leading)
                .background(selected ? ShellMetrics.rowSelectedFill.color : hovering ? ShellMetrics.rowHoverFill.color : .clear,
                            in: RoundedRectangle(cornerRadius: ShellMetrics.rowRadius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#if DEBUG
/// Records a sidebar element's frame in window coordinates for `ShellGeometryTests` (P2 offsets).
@MainActor enum SidebarProbes {
    static var frames: [String: CGRect] = [:]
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
            if counts.warning > 0 { CountBadge(count: counts.warning, style: .warning) }
            if counts.plain > 0 {
                Text("\(counts.plain)")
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
    static let rowSelectedFill = BeepbarStyle.Tokens.selectionStrong
    static let rowHoverFill = BeepbarStyle.Tokens.fill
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
    var selected = false

    var body: some View {
#if DEBUG
        let _ = RecordingsPageProbes.sidebarRow?(course.abbreviation, "\(course.newCount)")
#endif
        HStack(spacing: ShellMetrics.rowGap) {
            if dimmed {
                // `.th.off`: a crossed cloud (`.ic` 12 pt) on `--fill-2`.
                Image(systemName: "icloud.slash")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ShellMetrics.offIconSize, height: ShellMetrics.offIconSize)
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .frame(width: ShellMetrics.tileSize, height: ShellMetrics.tileSize)
                    .background(BeepbarStyle.Tokens.fill2.color, in: RoundedRectangle(cornerRadius: ShellMetrics.tileRadius, style: .continuous))
            } else {
                // The mockup's 20 pt `.th` holds the course picture; without one the tile
                // shows its colour and the abbreviation's initial (the whole abbreviation
                // was cut to «N…» at this size, issue #337; it is written beside the tile).
                CourseTileIcon(abbreviation: String(course.abbreviation.prefix(1)), hueIndex: course.hueIndex, size: ShellMetrics.tileSize, cornerRadius: ShellMetrics.tileRadius)
            }
            Text(dimmed ? course.name : course.abbreviation)
                .font(.system(size: BeepbarStyle.TypeSize.body, weight: selected ? .semibold : .regular))
                .foregroundStyle((dimmed ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.label).color)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if course.newCount > 0 { CountBadge(count: course.newCount) }
        }
        .help(shortcut.map { "\(course.name) (\($0))" } ?? course.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(course.name)
        .accessibilityValue(course.newCount > 0 ? tr("\(course.newCount) nuovi", "\(course.newCount) new") : "")
    }
}

/// The sync state as a dot plus its line (`syncLine`): the dot's colour never says it alone.
struct ShellSyncLine: View {
    let presentation: ShellSyncPresentation
    /// 11 pt in the sidebar footer (`.who small`), 12 pt in the toolbar (`.stt`).
    var fontSize: CGFloat = ShellMetrics.accountLineSize
    var body: some View {
        HStack(spacing: 5) {
            switch presentation.tone {
            case .syncing: ProgressView().controlSize(.mini)
            case .ok: StatusDot(token: BeepbarStyle.Tokens.ok)
            case .warning: StatusDot(token: BeepbarStyle.Tokens.warn)
            case .muted: StatusDot(token: BeepbarStyle.Tokens.tertiary)
            }
            Text(presentation.line)
                .font(.system(size: fontSize))
                .foregroundStyle(.secondary)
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
    /// The sidebar panel (`.side.lg`): floating glass tinted with the mockup's `.lg` fill
    /// (`BeepbarStyle.Tokens.panel`), so it reads lighter than the window behind it.
    case panel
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
            case .panel: .regular.tint(BeepbarStyle.Tokens.panel.color)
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
            case .panel:
                switch shape {
                case .radius(let radius): content.padding(padding).background(BeepbarStyle.Tokens.panel.color, in: RoundedRectangle(cornerRadius: radius, style: .continuous)).modifier(FallbackGlassRect(radius: radius, material: .thinMaterial))
                default: content.padding(padding).modifier(FallbackGlassRect(radius: 12, material: .thinMaterial))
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
            Menu { accountMenu } label: { accountLabel }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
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
                    .lineLimit(1)
                if signedIn { ShellSyncLine(presentation: presentation) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var accountMenu: some View {
        if signedIn {
            Section {
                Text(name)
                if let email { Text(email) }
                Text("\(siteName) · \(authentication.selectedSite.displayName)")
            }
        } else {
            Text(tr("Non connesso", "Not signed in"))
        }
        // No shortcut here: ⌘, belongs to the app menu (`BeepbarCommands`), and a key equivalent
        // declared twice would run twice.
        Button(tr("Impostazioni…", "Settings…"), action: openSettings)
        Button(tr("Apri \(siteName) nel browser", "Open \(siteName) in Browser")) { NSWorkspace.shared.open(authentication.selectedSite.baseURL) }
        Button(tr("Apri la cartella dei corsi", "Open Courses Folder")) {
            if let root = authentication.rootURL { Finder.reveal(root) }
        }
        .disabled(authentication.rootURL == nil)
        Divider()
        if AccountPresentation.showsSignIn(accountState: authentication.accountState) {
            Button(authentication.accountState == .expired ? tr("Accedi di nuovo…", "Sign In Again…") : tr("Accedi…", "Sign In…")) { authentication.startLogin() }
                .disabled(authentication.isAuthenticating || authentication.isVerifying)
        }
        if AccountPresentation.showsSignOut(hasStoredCredential: signedIn) {
            Button(tr("Disconnetti…", "Sign Out…"), action: requestSignOut)
                .disabled(AccountPresentation.signOutDisabled(isSyncActive: authentication.isSyncActive, isLoadingCourses: authentication.isLoadingCourses, isVerifying: authentication.isVerifying, isAuthenticating: authentication.isAuthenticating))
        }
        Divider()
        Button(tr("Esci da BeepBar", "Quit BeepBar")) { quit() }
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
