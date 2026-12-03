import SwiftUI
import BeepbarCore

/// The window's sidebar, in two modes that replace each other: the main list (Library, and
/// Recordings when it is on) and, while Settings is open, "Back to BeepBar" plus the Settings
/// sections. The account row and gear are pinned under both.
///
/// Navigation goes through the closures the shell passes (`open`, `select`), so that ⌘-number
/// shortcuts, notification routes and a click here all take the same path. Activity refreshes
/// its pending choices on entry.
struct ShellSidebar: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let open: (ShellPage) -> Void
    let select: (ShellSelection) -> Void
    let closeSettings: () -> Void
    let requestSignOut: () -> Void

    var body: some View {
        Group {
            if router.page == .settings {
                SettingsSidebarList(authentication: authentication, router: router, closeSettings: closeSettings)
            } else {
                MainSidebarList(authentication: authentication, recordings: recordings, router: router, select: select)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountFooter(authentication: authentication, recordings: recordings, router: router, open: open, closeSettings: closeSettings, requestSignOut: requestSignOut)
        }
    }
}

/// Library and Recordings. One `List` selection for the whole window: a Library page, or a
/// Recordings destination whose writer is `RecordingsController.selectDestination` (via `select`).
private struct MainSidebarList: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let select: (ShellSelection) -> Void
    /// The sidebar derived from the synced courses (#100): worked out again only when the course
    /// list, the chosen courses or the folders change, not on every publication (a spinner, a
    /// bookmark). A cache, not view state.
    @State private var sidebarCache = DerivedValueCache<RecmanCourseSidebar.Inputs, RecmanCourseSidebar>()

    private var model: RecmanCourseSidebar {
        sidebarCache.value(for: .init(courses: authentication.courses, enabledIDs: authentication.enabledCourseIDs, folders: authentication.courseFolders), compute: RecmanCourseSidebar.init)
    }

    private var showsRecordings: Bool { recordings.isEnabled }

    private var selection: ShellSelection {
        let page = ShellPage.shown(router.page, showsRecordings: showsRecordings)
        guard page == .recordings else { return .page(page) }
        let stored = recordings.study.destination
        let courseID: Int64? = stored == .watchlist ? nil : model.selectedCourse(id: { if case .course(let id)? = stored { id } else { nil } }())?.id
        return .recordings(RecordingsPresentation.resolvedDestination(stored: stored, resolvedCourseID: courseID))
    }

    var body: some View {
#if DEBUG
        let _ = UIBodyProbe.hit?("ShellSidebar")
#endif
        List(selection: Binding<ShellSelection?>(get: { selection }, set: { if let value = $0 { select(value) } })) {
            Section(tr("Libreria", "Library")) {
                ForEach(ShellPage.libraryPages) { page in
                    Label(page.title, systemImage: page.systemImage)
                        .badge(page.sidebarBadge(conflicts: authentication.conflicts.count, remoteChanges: authentication.remoteChanges.count))
                        .help(page.sidebarHelp)
                        .tag(ShellSelection.page(page))
                }
            }
            if showsRecordings { recordingsSection }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        // The course badges read the saved summaries, which show before any listing loads (and
        // without a Polimi session); they are seeded once the sidebar has them to show.
        .onAppear { if showsRecordings { authentication.seedWatchSummariesIfNeeded() } }
        .onChange(of: showsRecordings) { _, on in if on { authentication.seedWatchSummariesIfNeeded() } }
    }

    @ViewBuilder private var recordingsSection: some View {
        Section(tr("Registrazioni", "Recordings")) {
            Label(tr("Watchlist", "Watchlist"), systemImage: "bookmark")
                .badge(recordings.watchlistCount(visibleCourseIDs: Set(model.courses.map(\.id))))
                .help(tr("Watchlist (⌘3)", "Watchlist (⌘3)"))
                .tag(ShellSelection.recordings(.watchlist))
            // The linked lessons' counts of every course, in one pass over the lessons.
            let linked = recordings.manualLessons.summaries()
            ForEach(model.searchable) { entry in
                SidebarCourseRow(name: entry.sidebarName, key: entry.key,
                                 toWatch: RecordingsPresentation.lecturesToWatchCount(summary: authentication.watchSummaries[entry.key], linked: linked[entry.course.id]))
                    .equatable()
                    .tag(ShellSelection.recordings(.course(entry.course.id)))
            }
            // Courses without a code or year come last, in secondary colour. They stay selectable:
            // their page says why they can't list recordings.
            ForEach(model.unsearchable) { entry in
                Label { Text(entry.sidebarName).lineLimit(1) } icon: { Image(systemName: "play.rectangle") }
                    .foregroundStyle(.secondary)
                    .help(tr("Senza codice o anno: non si possono cercare le registrazioni", "No code or year: its recordings can't be searched"))
                    .tag(ShellSelection.recordings(.course(entry.course.id)))
            }
        }
    }
}

/// A course in the Recordings section: one line, truncated, and the lectures still to watch as
/// its badge (hidden at 0).
///
/// `Equatable` on plain values on purpose: the sidebar sits in a view that reruns on every
/// controller publication, and a playback tick must not rerun any row body (principle 6).
private struct SidebarCourseRow: View, Equatable {
    let name: String
    let key: RecmanCourseKey
    let toWatch: Int

    var body: some View {
#if DEBUG
        let _ = RecordingsPageProbes.sidebarRow?(name, "\(toWatch)")
#endif
        Label { Text(name).lineLimit(1) } icon: { Image(systemName: "play.rectangle") }
            .badge(toWatch)
            .help("\(name) · \(key.courseCode) · \(key.academicYearLabel)")
    }
}

/// The Settings mode: "‹ Back to BeepBar" on top, then one row per section.
private struct SettingsSidebarList: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var router: ShellRouter
    let closeSettings: () -> Void

    private var isPolimi: Bool { authentication.selectedSite.university == .polimi }

    var body: some View {
        List(selection: Binding<SettingsSection?>(
            get: { SettingsSection.shown(router.settingsSection, isPolimi: isPolimi) },
            set: { if let value = $0 { router.settingsSection = value } }
        )) {
            Section {
                BackRow(action: closeSettings)
                    .listRowSeparator(.hidden)
            }
            Section(tr("Impostazioni", "Settings")) {
                ForEach(SettingsSection.visible(isPolimi: isPolimi)) { section in
                    Label { Text(section.title) } icon: { SettingsIconTile(section: section) }
                        .tag(section)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
    }
}

/// "‹ Back to BeepBar": accent colour, no shortcut hint (⌘[ and Esc work all the same).
/// On macOS 26 and later it is a Liquid Glass capsule; on 14–15 plain accent text.
private struct BackRow: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(tr("Torna a BeepBar", "Back to BeepBar"), systemImage: "chevron.left")
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(GlassChrome(shape: .capsule, padding: 7))
        .help(tr("Torna a BeepBar (esc)", "Back to BeepBar (esc)"))
    }
}

/// A 20 pt rounded colour tile with a white symbol, System Settings style.
private struct SettingsIconTile: View {
    let section: SettingsSection

    var body: some View {
        Image(systemName: section.systemImage)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(section.tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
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

/// The pinned footer: the account button (an account menu) and the gear that toggles Settings.
struct AccountFooter: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    let open: (ShellPage) -> Void
    let closeSettings: () -> Void
    let requestSignOut: () -> Void

    /// The name comes from `accountFullName` (layer 4), else from the one account email known
    /// locally, the one Recordings holds for the signed-in account (Polimi with Recordings on),
    /// else the site name.
    private var email: String? { recordings.isEnabled ? recordings.confirmedEmail?.value : nil }
    private var signedIn: Bool { authentication.hasStoredCredential }
    private var siteName: String { authentication.selectedSite.platformName }
    private var name: String { AccountPresentation.displayName(fullName: authentication.accountFullName, email: email, siteName: siteName) }
    private var settingsOpen: Bool { router.page == .settings }

    private var status: AccountPresentation.Status {
        AccountPresentation.status(for: authentication.syncState, pauseTitle: authentication.visibleDataSaverPause?.title) {
            AccountPresentation.syncTimeText($0, now: Date(), calendar: .current, locale: BeepbarStyle.locale)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Menu { accountMenu } label: { accountLabel }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(GlassChrome(shape: .rounded, padding: 6))
            Button { settingsOpen ? closeSettings() : open(.settings) } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .foregroundStyle(settingsOpen ? Color.accentColor : Color.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(GlassChrome(shape: .circle))
            .help(tr("Impostazioni (⌘,)", "Settings (⌘,)"))
            .accessibilityLabel(tr("Impostazioni", "Settings"))
            .accessibilityAddTraits(settingsOpen ? .isSelected : [])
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
                if signedIn { statusLine }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private var statusLine: some View {
        HStack(spacing: 5) {
            switch status.tone {
            case .spinner: ProgressView().controlSize(.mini)
            case .green: Circle().fill(.green).frame(width: 6, height: 6)
            case .orange: Circle().fill(.orange).frame(width: 6, height: 6)
            case .red: Circle().fill(.red).frame(width: 6, height: 6)
            case .gray: Circle().fill(.gray).frame(width: 6, height: 6)
            }
            Text(status.text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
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
        Button(tr("Impostazioni…", "Settings…")) { open(.settings) }
            .keyboardShortcut(",", modifiers: .command)
        Button(tr("Apri \(siteName) nel browser", "Open \(siteName) in Browser")) { NSWorkspace.shared.open(authentication.selectedSite.baseURL) }
        Button(tr("Apri la cartella dei corsi", "Open Courses Folder")) {
            if let root = authentication.rootURL { Finder.reveal(root) }
        }
        .keyboardShortcut("o", modifiers: [.command, .shift])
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
            .keyboardShortcut("q", modifiers: .command)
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
