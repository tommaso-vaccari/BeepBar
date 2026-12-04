import SwiftUI
import BeepbarCore

/// The main window's content (issue #337, spec §3): a `NavigationSplitView` with the sidebar
/// (`ShellSidebar`) and one page, a toolbar with «Indietro», the page's title, the sync state, the
/// search field (⌘F); the shortcuts sheet is on ⌘/. Settings is its own window
/// (`SettingsWindowController`).
///
/// Every page is a wave 3 skeleton (`HomeScreen`, `CourseScreen`, …) that shows today's content
/// until its slice lands, so no feature of today is out of reach.
struct BeepbarShellView: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    /// Owned here so the account menu shares one dialog with Settings' Account section.
    @State private var showSignOutConfirmation = false

    // Strings are resolved when a body runs, and rows that take plain values wouldn't rerun on
    // their own, so a language change rebuilds the whole tree. The page lives in the router, so it
    // stays open across the switch.
    var body: some View {
        page
            .id(authentication.language)
            .environment(\.locale, authentication.language.locale)
    }

    @ViewBuilder private var page: some View {
        if authentication.needsOnboarding {
            OnboardingScreen(authentication: authentication)
                .frame(minWidth: 680, minHeight: 500)
                .navigationTitle(ShellRouter.windowTitle(page: router.page, courseName: nil, needsOnboarding: true))
        } else {
            NavigationSplitView(columnVisibility: $router.columnVisibility) {
                ShellSidebar(authentication: authentication, recordings: recordings, router: router,
                             open: { router.go($0) }, openSettings: openSettings,
                             requestSignOut: { showSignOutConfirmation = true })
            } detail: {
                detail
            }
            // The SwiftUI minimum is the window's below the toolbar: the hosting controller adds
            // the title bar's safe area to it (`sizingOptions = [.minSize]`), so the whole
            // window's minimum is `contentMinSize` (Codex round 2 P2: it measured 960 × 652).
            .frame(minWidth: ConfigurationWindowController.contentMinSize.width,
                   minHeight: ConfigurationWindowController.contentMinSize.height - ConfigurationWindowController.toolbarHeight)
            // The window's own translucent background (`--win`); the sidebar panel floats on it.
            .background { ShellWindowBackground() }
            .searchable(text: $router.searchQuery, placement: .toolbar, prompt: ShellRouter.searchPrompt(for: shownPage, showsRecordings: showsRecordings, recordingsDestination: recordings.study.destination))
            .environment(\.shellSearchQuery, $router.searchQuery)
            .background { shortcuts }
            .sheet(isPresented: $router.showsShortcuts) { ShortcutsSheet() }
            .sheet(isPresented: $router.addingWebexLesson) { ShellAddWebexLessonSheet(authentication: authentication, recordings: recordings) }
            .sheet(item: Binding(get: { router.organizingCourseID.map(OrganizingCourse.init) }, set: { router.organizingCourseID = $0?.id })) {
                CourseOrganizeSheet(authentication: authentication, courseID: $0.id)
            }
            .modifier(SignOutConfirmation(authentication: authentication, isPresented: $showSignOutConfirmation))
        }
    }

    private var showsRecordings: Bool { recordings.isEnabled }
    private var syncedIDs: Set<Int64> { authentication.enabledCourseIDs }
    private var shownPage: ShellPage { ShellPage.shown(router.page, syncedCourseIDs: syncedIDs, showsRecordings: showsRecordings) }

    private var courseName: String? {
        guard case .course(let id) = shownPage else { return nil }
        return authentication.courses.first { $0.id == id }?.displayName
    }

    // MARK: Detail

    /// The identity is the kind of page, not the course: a per-course identity would end and
    /// restart the Recordings page (`pageDisappeared`/`pageAppeared`, a refresh) on every click in
    /// the sidebar. The course's own content follows `RecordingsController.selectDestination`.
    @ViewBuilder private var detail: some View {
        pageContent
            .id(pageKind)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(ShellRouter.windowTitle(page: shownPage, courseName: courseName, needsOnboarding: false))
            .modifier(ShellSubtitleModifier(subtitle: subtitle))
            .toolbar { toolbar }
    }

    private var pageKind: String {
        switch shownPage {
        case .home: "home"
        case .watchlist: "watchlist"
        case .news: "news"
        case .course: "course"
        case .unsynced: "unsynced"
        }
    }

    @ViewBuilder private var pageContent: some View {
        switch shownPage {
        case .home: HomeScreen(authentication: authentication, open: open)
        case .watchlist: WatchlistScreen(authentication: authentication, recordings: recordings)
        case .news: NewsScreen(authentication: authentication, router: router)
        case .course(let id): CourseScreen(authentication: authentication, recordings: recordings, router: router, courseID: id)
        case .unsynced: UnsyncedScreen(authentication: authentication, open: open)
        }
    }

    /// The window subtitle the shell sets, or `nil` where the hosted page sets its own: today's
    /// Recordings page (Watchlist, a course's lessons) publishes the course summary («2026 / 27 ·
    /// … registrazioni …») and an outer subtitle, even an empty one, would hide it.
    private var subtitle: String? {
        switch shownPage {
        case .watchlist: return nil
        case .course where showsRecordings: return nil
        case .home:
            return ShellSubtitle.home(date: Date(), lessonsToWatch: lessonsToWatch, newFiles: authentication.lastSyncSummary?.added ?? 0,
                                      locale: BeepbarStyle.locale, calendar: .current)
        case .news:
            return ShellSubtitle.activity(changes: ActivityTableModel.changeCount(authentication.lastSyncSummary),
                                          pending: ShellLiveState.pendingChoices(authentication))
        case .course(let id):
            return CourseAbbreviation.make(authentication.courses.first { $0.id == id }?.displayName ?? "")
        default: return ""
        }
    }

    /// The lessons left in the synced courses, from the stored watch summaries; `nil` while
    /// Recordings is off or no summary has been read yet, so Home never claims «0 da guardare».
    private var lessonsToWatch: Int? {
        guard showsRecordings else { return nil }
        let keys = authentication.courses.filter { syncedIDs.contains($0.id) }.compactMap(RecmanCourseKey.init(course:))
        let summaries = keys.compactMap { authentication.watchSummaries[$0] }
        guard !summaries.isEmpty else { return nil }
        return summaries.reduce(0) { $0 + max(0, $1.total - $1.done) }
    }

    // MARK: Toolbar

    private var presentation: ShellSyncPresentation {
#if DEBUG
        ShellLiveState.syncPresentation(authentication, recordings: recordings, override: router.previewSyncState)
#else
        ShellLiveState.syncPresentation(authentication, recordings: recordings)
#endif
    }

    /// The mockup's toolbar (`.tbar`), the same on every page: «Indietro», the page's title and
    /// subtitle, the sync state with its words and its button (Sincronizza ora, or Ferma while a
    /// sync runs), the search field (`.searchable`, 200 pt as `.srch`) and the shortcuts button.
    /// It is the window's only toolbar: today's pages keep their own actions in a bar at the top
    /// of their content (`PageActionBar`), so nothing a page adds can push a shell control into
    /// the toolbar's overflow menu. `ShellGeometryTests.toolbarKeepsEveryControlAtTheMinimum`
    /// pins every control at the minimum window (`ConfigurationWindowController.contentMinSize`).
    ///
    /// One difference from the mockup: SwiftUI always places the `.searchable` field last, so the
    /// shortcuts button sits before the field instead of after it.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { perform(.back) } label: { Image(systemName: "chevron.left") }
                .disabled(!router.canGoBack)
                .help(tr("Indietro (⌘[)", "Back (⌘[)"))
                .accessibilityLabel(tr("Indietro", "Back"))
        }
        ToolbarItem(placement: .primaryAction) {
            let presentation = presentation
            HStack(spacing: 7) {
                ShellSyncLine(presentation: presentation, fontSize: ShellMetrics.syncLineSize)
                    .fixedSize()
                if presentation.showsStop {
                    Button { perform(.stopSync) } label: { Image(systemName: "stop.fill") }
                        .help(tr("Ferma (⌘.)", "Stop (⌘.)"))
                        .accessibilityLabel(tr("Ferma la sincronizzazione", "Stop syncing"))
                } else {
                    Button { perform(.syncNow) } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                        .disabled(!authentication.canSynchronize)
                        .help(authentication.enabledCourseIDs.isEmpty ? tr("Attiva almeno un corso", "Enable at least one course") : tr("Sincronizza ora (⌘R)", "Sync now (⌘R)"))
                        .accessibilityLabel(tr("Sincronizza ora", "Sync now"))
                }
            }
            .buttonStyle(.borderless)
            .padding(.leading, 10)
            .padding(.trailing, 4)
        }
        // Its own glass circle, as the mockup's: without the spacer macOS 26 groups it into the
        // sync state's capsule.
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { perform(.shortcuts) } label: { Image(systemName: "keyboard") }
                .help(tr("Scorciatoie da tastiera (⌘/)", "Keyboard shortcuts (⌘/)"))
                .accessibilityLabel(tr("Scorciatoie da tastiera", "Keyboard shortcuts"))
        }
    }

    // MARK: Navigation

    /// Every way into a page from the hosted pages (Home's «Risolvi», «Dettagli»).
    private func open(_ route: ShellRoute) {
        let target = ShellRouter.resolve(route, storedDestination: recordings.study.destination, showsRecordings: showsRecordings)
        if case .settings(let section) = target {
            SettingsWindowController.shared.show(authentication, section: section)
        } else {
            router.open(target)
        }
    }

    private func openSettings() {
        SettingsWindowController.shared.show(authentication)
    }

    /// Navigation moves this window's router directly (so a window hosted by a test behaves as the
    /// app's); every other command goes to `ShellCommandCenter`, behind a main-actor hop.
    private func perform(_ command: ShellCommand) {
        let context = ShellCommandCenter.context(authentication: authentication, router: router, hasWindow: true)
        switch command {
        case .home, .watchlist, .news, .openCourse, .back, .shortcuts:
            guard MenuCommandPolicy.isEnabled(command, in: context) else { return }
            switch command {
            case .home: router.go(.home)
            case .watchlist: router.go(.watchlist)
            case .news: router.go(.news)
            case .openCourse(let id): router.go(.course(id))
            case .shortcuts: router.showsShortcuts = true
            default:
                let synced = syncedIDs, recordingsOn = showsRecordings
                router.back { ShellPage.shown($0, syncedCourseIDs: synced, showsRecordings: recordingsOn) == $0 }
            }
        default:
            Task { @MainActor in ShellCommandCenter.shared.perform(command) }
        }
    }

    // MARK: Shortcuts

    /// The window's key equivalents, from the same table as the app menus
    /// (`ShellMenuCatalog.windowKeyCommands`). BeepBar is an accessory app: its menu bar shows
    /// only while the player makes it a regular app, so the main window binds the ⌘ shortcuts
    /// itself on invisible buttons, tried before the main menu. Each runs through
    /// `ShellCommandCenter.perform`, which checks `MenuCommandPolicy` again.
    private var shortcuts: some View {
        // Commands owned by a later slice are left out, not just disabled: their keys (⌘Z, ⌘D)
        // must keep reaching the text fields and the system menus until the slice wires them.
        let context = ShellCommandCenter.context(authentication: authentication, router: router, hasWindow: true)
        let items = ShellMenuCatalog.windowKeyCommands(context: context).filter { $0.command.owner == nil }
        return Group {
            ForEach(items, id: \.command) { item in
                if let shortcut = item.shortcut {
                    Button("") { perform(item.command) }
                        .keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.eventModifiers)
                        .disabled(!item.isEnabled)
                }
            }
            Button(tr("Mostra/Nascondi barra laterale", "Show/Hide Sidebar")) { router.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.control, .command])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// Sets the window subtitle only when the shell has one (see `BeepbarShellView.subtitle`). The
/// branch is stable per page: the detail is identified by the kind of page.
private struct ShellSubtitleModifier: ViewModifier {
    let subtitle: String?

    func body(content: Content) -> some View {
        if let subtitle {
            content.navigationSubtitle(subtitle)
        } else {
            content
        }
    }
}

/// `sheet(item:)` needs an `Identifiable`.
private struct OrganizingCourse: Identifiable {
    let id: Int64
}

/// The actions today's pages used to put in the window toolbar (Home's cadence menu and
/// refresh, Novità's filters, Recordings' «+» and refresh), now in a bar at the top of the page,
/// as the mockup's pane headers (`.ph`: at least 48 pt, padding 8 12 4 16) carry a pane's own
/// actions. The shell's toolbar is the window's only toolbar (`BeepbarShellView.toolbar`), so a
/// page's actions can never push the search field or the sync state into the overflow menu at
/// the minimum window, which happened while both shared it (owner decision, 3 Dec 2026).
///
/// Leading content (a summary line) is optional; the actions sit on the trailing side.
struct PageActionBar<Leading: View, Actions: View>: View {
    let leading: Leading
    let actions: Actions

    init(@ViewBuilder leading: () -> Leading, @ViewBuilder actions: () -> Actions) {
        self.leading = leading()
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 8) {
            leading
            Spacer(minLength: 8)
            actions
        }
        .lineLimit(1)
        .padding(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 12))
        .frame(minHeight: 40)
    }
}

extension PageActionBar where Leading == EmptyView {
    init(@ViewBuilder actions: () -> Actions) {
        self.init(leading: { EmptyView() }, actions: actions)
    }
}

extension View {
    /// The page with `PageActionBar` above it, in place of `.toolbar { … }`.
    func pageActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        VStack(spacing: 0) {
            PageActionBar(actions: actions)
            self.frame(maxHeight: .infinity)
        }
    }
}
