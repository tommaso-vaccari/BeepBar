import SwiftUI
import BeepbarCore

/// The configuration window's content: a `NavigationSplitView` with the sidebar (`ShellSidebar`)
/// and one detail page. Settings is a destination of this same window: the sidebar switches to
/// the Settings sections, and every way back returns to the page the user was on
/// (`ShellRouter.pageBeforeSettings`).
struct BeepbarShellView: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    /// Owned here so the account menu and Settings' Account section share one dialog.
    @State private var showSignOutConfirmation = false

    // Strings are resolved when a body runs, and rows that take plain values wouldn't rerun on
    // their own, so a language change rebuilds the whole tree. The page lives in the router, so
    // Settings (and the page to return to) stays open across the switch.
    var body: some View {
        page
            .id(authentication.language)
            .environment(\.locale, authentication.language.locale)
    }

    @ViewBuilder private var page: some View {
        if authentication.needsOnboarding {
            OnboardingView(authentication: authentication)
                .frame(minWidth: 680, minHeight: 500)
                .navigationTitle(ShellRouter.windowTitle(page: shownPage, section: shownSection, isPolimi: isPolimi, showsRecordings: showsRecordings, needsOnboarding: true))
        } else {
            NavigationSplitView(columnVisibility: $router.columnVisibility) {
                ShellSidebar(authentication: authentication, recordings: recordings, router: router,
                             open: open, select: select, closeSettings: closeSettings,
                             requestSignOut: { showSignOutConfirmation = true })
            } detail: {
                detail
            }
            .frame(minWidth: 820, minHeight: 520)
            .background { shortcuts }
            .modifier(SignOutConfirmation(authentication: authentication, isPresented: $showSignOutConfirmation))
        }
    }

    private var showsRecordings: Bool { recordings.isEnabled }
    private var isPolimi: Bool { authentication.selectedSite.university == .polimi }
    private var shownPage: ShellPage { ShellPage.shown(router.page, showsRecordings: showsRecordings) }
    private var shownSection: SettingsSection { SettingsSection.shown(router.settingsSection, isPolimi: isPolimi) }

    // MARK: Detail

    /// The identity is the page, never the course or the section: a per-course identity would end
    /// and restart the Recordings page (`pageDisappeared`/`pageAppeared`, a refresh) on every
    /// click in the sidebar.
    @ViewBuilder private var detail: some View {
        Group {
            if shownPage == .recordings {
                RecordingsPage(authentication: authentication, recordings: recordings)
            } else {
                libraryDetail
                    .navigationTitle(ShellRouter.windowTitle(page: shownPage, section: shownSection, isPolimi: isPolimi, showsRecordings: showsRecordings))
                    .navigationSubtitle(subtitle)
            }
        }
        .id(shownPage)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolbar {
            if shownPage == .settings {
                ToolbarItem(placement: .navigation) {
                    Button(action: closeSettings) { Image(systemName: "chevron.left") }
                        .help(tr("Torna a BeepBar (esc)", "Back to BeepBar (esc)"))
                        .accessibilityLabel(tr("Torna a BeepBar", "Back to BeepBar"))
                }
            }
        }
    }

    @ViewBuilder private var libraryDetail: some View {
        switch shownPage {
        case .home: HomePage(authentication: authentication, open: open)
        case .activity, .resolveActivity:
            ActivityPage(authentication: authentication, scrollRequest: router.activityScrollRequest,
                         openedToResolve: router.openedToResolve, consumeRequest: router.consumeActivityRequest)
        case .settings: SettingsPage(authentication: authentication, section: shownSection, requestSignOut: { showSignOutConfirmation = true })
        case .recordings: EmptyView()
        }
    }

    private var subtitle: String {
        switch shownPage {
        case .home:
            let enabled = authentication.courses.reduce(0) { $0 + (authentication.isCourseEnabled($1) ? 1 : 0) }
            return CoursesTableModel.subtitle(enabled: enabled, total: authentication.courses.count, root: authentication.rootURL.map(CoursesTableModel.displayPath(of:)))
        case .activity, .resolveActivity:
            return ShellSubtitle.activity(
                changes: ActivityTableModel.changeCount(authentication.lastSyncSummary),
                pending: PendingChoicesSection.count(conflicts: authentication.conflicts.count, remoteChanges: authentication.remoteChanges.count)
            )
        default: return ""
        }
    }

    // MARK: Navigation

    /// Every way into a page: the sidebar, ⌘-number shortcuts, the Courses page's "Dettagli" and
    /// "Risolvi".
    private func open(_ page: ShellPage) {
        router.go(page)
    }

    /// A click in the sidebar. A Recordings choice is written by the one writer,
    /// `RecordingsController.selectDestination`, then the page is shown.
    private func select(_ selection: ShellSelection) {
        switch selection {
        case .page(let page): open(page)
        case .recordings(let destination):
            recordings.selectDestination(destination)
            router.go(.recordings)
        }
    }

    private func closeSettings() {
        router.closeSettings(showsRecordings: showsRecordings)
    }

    // MARK: Shortcuts

    /// The app is `LSUIElement` with no menu bar of its own, so the window's shortcuts live on
    /// invisible buttons in the window. They are tried before the main menu, whose "Settings…"
    /// (⌘,) and "Quit" (a plain terminate) must not take these keys. Opening Settings with ⌘,
    /// never toggles, so a shortcut declared twice (here and in the account menu) can't undo
    /// itself.
    private var shortcuts: some View {
        Group {
            ForEach(1...3, id: \.self) { digit in
                if let target = ShellPage.shortcutTarget(digit: digit, showsRecordings: showsRecordings) {
                    Button("") { go(target) }
                        .keyboardShortcut(KeyEquivalent(Character(String(digit))), modifiers: .command)
                }
            }
            Button(tr("Mostra/Nascondi barra laterale", "Show/Hide Sidebar")) {
                router.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            Button("") { open(.settings) }.keyboardShortcut(",", modifiers: .command)
            Button("") { if let root = authentication.rootURL { Finder.reveal(root) } }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("") { let authentication = authentication; Task { @MainActor in await authentication.performMenuQuit() } }
                .keyboardShortcut("q", modifiers: .command)
            if shownPage == .settings {
                Button("") { escape() }.keyboardShortcut(.cancelAction)
                // Here and not on the toolbar button: a toolbar item's shortcut only works while
                // the toolbar has realized it, and ⌘[ must work from the first frame.
                Button("") { closeSettings() }.keyboardShortcut("[", modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func go(_ target: ShellShortcutTarget) {
        switch target {
        case .page(let page): open(page)
        case .watchlist: select(.recordings(.watchlist))
        }
    }

    /// Esc in Settings: back to the previous page, unless a text field is being edited, in which
    /// case it lets go of the field first (the same two steps as a search field's Esc).
    private func escape() {
        if let window = NSApp.keyWindow, ConfigurationWindow.isEditingText(firstResponder: window.firstResponder) {
            window.makeFirstResponder(nil)
        } else {
            closeSettings()
        }
    }
}
