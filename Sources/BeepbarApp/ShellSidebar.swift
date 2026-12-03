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

/// The window's sidebar (spec §3, mockup `.sb`): Home, Watchlist and Novità, the synced courses
/// with their colour and short name, «Non sincronizzati», and a footer with the sync state, the
/// account and the gear that opens Settings (its own window, ⌘,).
///
/// A click goes through `open`, the same path as the ⌘-digit keys and the Vista menu.
struct ShellSidebar: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let open: (ShellPage) -> Void
    let openSettings: () -> Void
    let requestSignOut: () -> Void
    /// Shown or hidden by its header; closed by default, as in the mockup.
    @State private var showsUnsynced = false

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
        List(selection: Binding<ShellPage?>(get: { shown }, set: { if let page = $0 { open(page) } })) {
            Section {
                ForEach(ShellPage.fixedPages.filter { $0 != .watchlist || showsRecordings }, id: \.self) { page in
                    SidebarPageRow(page: page, badge: badge(for: page))
                        .tag(page)
                }
            }
            Section(tr("Corsi", "Courses")) {
                ForEach(groups.synced) { course in
                    SidebarCourseRow(course: course, shortcut: shortcuts[course.id])
                        .equatable()
                        .tag(ShellPage.course(course.id))
                        .contextMenu { CourseOrganizeScreen.courseMenu(course: course, authentication: authentication, router: router) }
                }
            }
            if !groups.unsynced.isEmpty {
                Section(isExpanded: $showsUnsynced) {
                    ForEach(groups.unsynced) { course in
                        SidebarCourseRow(course: course, shortcut: nil, dimmed: true)
                            .equatable()
                            .tag(ShellPage.unsynced)
                            .contextMenu { CourseOrganizeScreen.unsyncedMenu(course: course, authentication: authentication, open: open) }
                    }
                } header: {
                    Text(tr("Non sincronizzati", "Not synced")) + Text(" \(groups.unsynced.count)").foregroundStyle(.tertiary)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 236, max: 320)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountFooter(authentication: authentication, recordings: recordings, router: router, openSettings: openSettings, requestSignOut: requestSignOut)
        }
        .onAppear { if showsRecordings { authentication.seedWatchSummariesIfNeeded() } }
        .onChange(of: showsRecordings) { _, on in if on { authentication.seedWatchSummariesIfNeeded() } }
    }

    private func badge(for page: ShellPage) -> Int {
        switch page {
        case .watchlist:
            return recordings.watchlistCount(visibleCourseIDs: authentication.enabledCourseIDs)
        case .news:
            return ActivityTableModel.changeCount(authentication.lastSyncSummary) + ShellLiveState.pendingChoices(authentication)
        default: return 0
        }
    }
}

/// Home, Watchlist or Novità, with its symbol and count.
private struct SidebarPageRow: View {
    let page: ShellPage
    let badge: Int

    private var symbol: String {
        switch page {
        case .home: "house"
        case .watchlist: "bookmark"
        case .news: "sparkles"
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
        Label(page.title, systemImage: symbol)
            .badge(badge)
            .help("\(page.title) (⌘\(digit))")
    }
}

/// A course: its coloured tile with the short name, the full name in the tooltip, and the new
/// files of the last sync as its badge (hidden at 0).
///
/// `Equatable` on plain values on purpose: the sidebar sits in a view that reruns on every
/// controller publication, and a playback tick must not rerun any row body (principle 6).
private struct SidebarCourseRow: View, Equatable {
    let course: ShellCourseLink
    let shortcut: String?
    var dimmed = false

    var body: some View {
#if DEBUG
        let _ = RecordingsPageProbes.sidebarRow?(course.abbreviation, "\(course.newCount)")
#endif
        Label {
            Text(course.abbreviation).lineLimit(1)
        } icon: {
            // The mockup's 20 pt `.th`: colour only, since the abbreviation is the row's text
            // (a label in the old 18 pt tile was cut to «N…», issue #337).
            CourseTileIcon(abbreviation: course.abbreviation, hueIndex: course.hueIndex, size: 20, cornerRadius: 6, showsLabel: false)
                .opacity(dimmed ? 0.55 : 1)
        }
        .foregroundStyle(dimmed ? .secondary : .primary)
        .badge(course.newCount)
        .help(shortcut.map { "\(course.name) (\($0))" } ?? course.name)
        .accessibilityLabel(course.name)
    }
}

/// The sync state as a dot plus its line (`syncLine`): the dot's colour never says it alone.
struct ShellSyncLine: View {
    let presentation: ShellSyncPresentation
    /// 11 pt in the sidebar footer (`.who small`), 12 pt in the toolbar (`.stt`).
    var fontSize: CGFloat = 11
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
            let glass: Glass = kind == .control ? .regular.interactive() : .regular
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

/// The pinned footer: the account button (an account menu, with the sync state as its second
/// line) and the gear that opens the Settings window.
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
        HStack(spacing: 6) {
            Menu { accountMenu } label: { accountLabel }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(GlassChrome(shape: .rounded, padding: 6))
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(GlassChrome(shape: .circle))
            .help(tr("Impostazioni (⌘,)", "Settings (⌘,)"))
            .accessibilityLabel(tr("Impostazioni", "Settings"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .modifier(FooterSeparator())
    }

    private var accountLabel: some View {
        HStack(spacing: 8) {
            Avatar(initials: signedIn ? AccountPresentation.initials(name) : nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(signedIn ? name : tr("Non connesso", "Not signed in"))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if signedIn { ShellSyncLine(presentation: presentation) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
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

/// A line above the footer on macOS 14–15; on 26 and later the glass elements stand on their own
/// over the floating sidebar and a separator would cut across it.
private struct FooterSeparator: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
        } else {
            content.overlay(alignment: .top) { Divider() }
        }
    }
}

/// A 28 pt circle with initials on a neutral gray gradient, or a person symbol when signed out.
private struct Avatar: View {
    let initials: String?

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(nsColor: .systemGray), Color(nsColor: .systemGray).opacity(0.7)], startPoint: .top, endPoint: .bottom))
            if let initials {
                Text(initials).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill").font(.system(size: 13)).foregroundStyle(.white)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}
