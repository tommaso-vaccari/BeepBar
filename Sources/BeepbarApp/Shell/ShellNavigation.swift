import Combine
import SwiftUI
import BeepbarCore
import BeepbarEngine

/// The pages of the window (issue #337, the new UI's shell): Home, Watchlist, Novità, one page
/// per course, and the courses that are not synced. The value is never stored on disk: a window
/// opens on Home, as it always did, and what is remembered across launches is the Recordings
/// destination (`RecordingsController.study.destination`), which `ShellRoute.recordings` maps
/// back to a page.
enum ShellPage: Hashable, Sendable {
    case home, watchlist, news
    case lecture(LectureRoute)
    /// A synced course, by its Moodle ID. A course that has gone (unsynced, left, another
    /// account) is never shown: `ShellPage.shown` falls back to Home.
    case course(Int64)
    /// Compatibility route for older callers; shown as Home. Course clicks request confirmation.
    case unsynced

    /// The page's name in the toolbar, the sidebar and the Vista menu.
    var title: String {
        switch self {
        case .home: tr("Home", "Home")
        case .watchlist: tr("Watchlist", "Watchlist")
        case .news: tr("Novità", "What's New")
        case .course: tr("Corso", "Course")
        case .lecture: tr("Lezione", "Lecture")
        case .unsynced: tr("Non sincronizzati", "Not synced")
        }
    }

    /// The fixed pages at the top of the sidebar, in order, each with its ⌘-digit.
    static let fixedPages: [ShellPage] = [.home, .watchlist, .news]

    /// The page actually drawn for `page`:
    /// - the Watchlist while Recordings is off (turned off, or not Polimi) falls back to Home;
    /// - a course that is not among the synced ones any more (unsynced while open, removed from
    ///   Moodle, another account after a sign-in) falls back to Home.
    /// Never an empty window: whatever was asked, a page with content is drawn.
    nonisolated static func shown(_ page: ShellPage, syncedCourseIDs: Set<Int64>, showsRecordings: Bool, lectureOwner: Int? = nil) -> ShellPage {
        switch page {
        case .lecture(let route):
            #if DEBUG
            // The screenshot harness draws the lecture board without a Recordings session.
            if ProcessInfo.processInfo.arguments.contains("--shell-preview"), ProcessInfo.processInfo.arguments.contains("--page=lecture") { return page }
            #endif
            return showsRecordings && route.owner == lectureOwner ? page : .home
        case .unsynced: return .home
        case .watchlist: return showsRecordings ? .watchlist : .home
        case .course(let id): return syncedCourseIDs.contains(id) ? page : .home
        default: return page
        }
    }
}

/// A request to show something in the window, from outside the sidebar: a notification click, the
/// menu bar, the app menus, a link on a page. Several arrive from code written for the window of
/// BeepBar 2.x (`NotificationDestination` values sit in notifications delivered before an update),
/// so each maps to a page of the new window (`ShellRouter.resolve`).
enum ShellRoute: Equatable, Sendable {
    case page(ShellPage)
    /// Novità, scrolled to «Da risolvere» (the old "resolveActivity" route).
    case resolve
    /// Novità on its «File» tab (the Home «Nuovi materiali» link). New in the redesign: no
    /// notification stores it, so adding it leaves every stored raw value as it was.
    case newsFiles
    /// The Recordings destination the student last chose (the old Recordings page): the Watchlist
    /// or a course, read from `RecordingsController.study.destination`.
    case recordings
    /// The Settings window, on a section (General when `nil`).
    case settings(SettingsSection?)

    /// The route of a notification click. The raw values are stored in notifications already
    /// delivered, so every one of them, including those of the old window's pages, still opens a
    /// page that exists.
    init(_ destination: NotificationDestination) {
        switch destination {
        case .conflicts: self = .resolve
        case .activity: self = .page(.news)
        case .home: self = .page(.home)
        case .recordings: self = .recordings
        }
    }
}

/// What a route resolves to: a page of the window (with Novità optionally scrolled to «Da
/// risolvere»), Novità on the File tab, or the Settings window.
enum ShellRouteTarget: Equatable, Sendable {
    case page(ShellPage, scrollToResolve: Bool)
    case newsFiles
    case settings(SettingsSection)
}

/// The part of Novità a pending-choice route asks to reveal.
enum ActivityScrollTarget: Equatable {
    case toResolve
    /// Novità on its «File» tab, no scrolling.
    case files
}

/// A single Novità entry refresh, optionally requesting a scroll to the choices.
struct ActivityScrollRequest: Equatable {
    let target: ActivityScrollTarget?
    private let id = UUID()
}

/// The sections of Settings, listed in the Settings window's sidebar. Each keeps the content,
/// controls and disabled rules the single Settings page used to hold, regrouped. Slice 3h
/// replaces them with the mockup's five tabs.
enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general, appearance, sync, recordings, notifications, account, privacy, terminal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: tr("Generali", "General")
        case .appearance: tr("Aspetto", "Appearance")
        case .sync: tr("Sincronizzazione", "Sync")
        case .recordings: tr("Registrazioni", "Recordings")
        case .notifications: tr("Notifiche", "Notifications")
        case .account: tr("Account", "Account")
        case .privacy: tr("Privacy", "Privacy")
        case .terminal: tr("Terminale", "Terminal")
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .sync: "arrow.triangle.2.circlepath"
        case .recordings: "play.fill"
        case .notifications: "bell.fill"
        case .account: "person.fill"
        case .privacy: "hand.raised.fill"
        case .terminal: "terminal"
        }
    }

    /// The icon tile's colour, System Settings style: semantic system colours only.
    var tint: Color {
        switch self {
        case .general: .gray
        case .appearance: .pink
        case .sync: .blue
        case .recordings: .red
        case .notifications: .orange
        case .account: .green
        case .privacy: .indigo
        case .terminal: Color(nsColor: .darkGray)
        }
    }

    /// The rows shown: Recordings only for Polimi, where the feature exists.
    static func visible(isPolimi: Bool) -> [SettingsSection] {
        allCases.filter { $0 != .recordings || isPolimi }
    }

    /// The section actually shown: a hidden one (the site changed to a university without
    /// Recordings while it was selected) falls back to General.
    static func shown(_ section: SettingsSection, isPolimi: Bool) -> SettingsSection {
        visible(isPolimi: isPolimi).contains(section) ? section : .general
    }
}

/// The window's navigation state, owned outside the SwiftUI tree so the window controller and
/// the app menus can route it before the tree exists, and so a language change, which rebuilds
/// the whole tree, does not lose it.
///
/// Invariants:
/// - `page` is what was asked; what is drawn is `ShellPage.shown(page, …)`, so a page whose data
///   went away never leaves the window empty.
/// - `history` holds the pages "Indietro" (⌘[, the toolbar arrow) returns to, newest last, at
///   most `historyLimit` of them (bounded, principle 6); going to the page already open adds
///   nothing.
/// - `forwardHistory` holds the pages «Avanti» (the toolbar's › arrow) returns to after
///   «Indietro», newest last. Opening any page clears it, as in a browser. The prototype gives
///   «Avanti» no menu item or shortcut (`menuDefs`/`keyGroups` list only ⌘[), so neither does BeepBar.
/// - Every navigation clears the search: the query belongs to the page it was typed on.
@MainActor final class ShellRouter: ObservableObject {
    private struct Navigation: Equatable {
        var page: ShellPage = .home
        var history: [ShellPage] = []
        var forwardHistory: [ShellPage] = []
    }
    @Published private var navigation = Navigation()
    var page: ShellPage { navigation.page }
    var history: [ShellPage] { navigation.history }
    var forwardHistory: [ShellPage] { navigation.forwardHistory }
    @Published private(set) var activityScrollRequest: ActivityScrollRequest?
    @Published private(set) var openedToResolve = false
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    /// The toolbar search field's text, shared by every page (`ShellSearchQuery`). Hook for slices
    /// 3b and 3c: `searchScope` says what the field searches; this wave filters courses by name.
    @Published var searchQuery = ""
    @Published var searchScope: ShellSearchScope = .courses
    /// The ⌘/ sheet.
    @Published var showsShortcuts = false
    /// The «Aggiungi lezione da link Webex» sheet (⌘N), presented by the shell over the Watchlist.
    @Published var addingWebexLesson = false
    /// The course whose «Organizza le cartelle…» sheet was asked for (slice 3g). Setting it
    /// opens the sheet (`BeepbarShellView` turns the request into `organizeFlow`); slice 3b's
    /// toolbar, the Vista menu and the course menu all write it. `organizeRestore` asks for
    /// «Ripristina il layout di WeBeep…», which opens on the preview of going back.
    @Published var organizingCourseID: Int64?
    /// A Settings request to show this course's exclusions. Cleared when the materials pane
    /// goes away, so another account/root never inherits a navigation request.
    @Published var settingsExcludedCourseID: Int64?
    @Published var organizeRestore = false
    /// The open Organize flow. It outlives a hidden sheet («Continua in background») and the
    /// window, so a move in progress is never dropped: only `closeOrganize(_:)` ends it.
    @Published private(set) var organizeFlow: CourseOrganizeFlow?
    /// The course whose «Rinomina la cartella…» sheet is open.
    @Published var renamingCourseID: Int64?
    /// The course whose «Non sincronizzare più…» alert is open.
    @Published var unsyncingCourseID: Int64?
    /// A course click is a request, never implicit consent to enable its sync (#335).
    @Published var syncingCourseID: Int64?
    var courseNeedsSyncConfirmation: ((Int64) -> Bool)?
    var courseConfirmationIdentity: (() -> UUID?)?
    private(set) var syncingCourseIdentity: UUID?
    /// The course whose per-module folder editor (`ModuleDestinationsSheet`) is open.
    @Published var moduleFoldersCourseID: Int64?
    /// The file selected in Novità's table (today's Activity page), for the File menu's «Apri con
    /// l'app predefinita» (⌘↓) and «Mostra nel Finder» (⌥⌘R). Written by the page as its
    /// selection changes and cleared when it goes; the menus read it only while Novità is shown
    /// (`ShellCommandCenter.context`).
    @Published var selectedActivityFile: ShellSelectedFile?
    /// The open materials list, written by its page through `showPageFiles`. `@Published`, unlike the
    /// menu-only values below: the shell's hidden key buttons take their enabled state from it, and
    /// `menuChanges` does not redraw the shell.
    @Published private(set) var pageFiles = ShellPageFiles()
    private var pageFilesOwner: UUID?
    var materialsSelection: ShellMaterialsSelection? { pageFiles.selection }
    var hasExcludedFiles: Bool { pageFiles.hasExcluded }
    var isEditingFileName: Bool { pageFiles.isRenaming }
    /// `PassthroughSubject`, not `@Published`: a stored command cleared by its receiver is written back
    /// by the publishing assignment and replayed to the next subscriber.
    let fileCommands = PassthroughSubject<ShellFileCommand, Never>()

    func showPageFiles(_ files: ShellPageFiles, owner: UUID) {
        pageFilesOwner = owner
        if pageFiles != files { pageFiles = files }
    }

    /// Only the page that published last clears: the new page appears before the old one disappears.
    func clearPageFiles(owner: UUID) {
        guard pageFilesOwner == owner else { return }
        pageFilesOwner = nil
        if pageFiles != ShellPageFiles() { pageFiles = ShellPageFiles() }
    }
    @Published var isSearchFocused = false
    /// Any field of the main window that may hold the cursor.
    var isEditingText: Bool {
        isSearchFocused || isEditingFileName || renamingCourseID != nil || addingWebexLesson || organizingCourseID != nil
    }
    let menuChanges = PassthroughSubject<Void, Never>()
    /// Lessons selected on the open course page (issue #339), written by the page: the menus'
    /// «Deseleziona», «Segna come fatta» and «Aggiungi alla watchlist» read it.
    var lessonSelectionCount = 0 { didSet { if lessonSelectionCount != oldValue { menuChanges.send() } } }
    /// The course page's filter, so the Vista menu checks the right one.
    var lessonsShowAll = false { didSet { if lessonsShowAll != oldValue { menuChanges.send() } } }
    /// A lesson command from the menus, for the open course page. An event like `fileCommands`: stored,
    /// a «mark as done» would run again on a later selection.
    let lessonCommands = PassthroughSubject<CourseLessonCommand, Never>()
    /// The materials filter the open course page shows («all», «new», «mine»), so the Vista menu checks the right one.
    var materialsFilter = "all" { didSet { if materialsFilter != oldValue { menuChanges.send() } } }
    /// A filter chosen in the Vista menu, for the open course page. An event like `fileCommands`
    /// (#918, step 3.5): a `@Published` value cleared by its receiver is written back by the publishing
    /// assignment and replayed to the next subscriber, which would override the filter chosen since.
    let materialsFilterCommands = PassthroughSubject<String, Never>()
#if DEBUG
    /// `--ui-preview` only: the sync state the toolbar and footer show, so the harness can draw
    /// every state without a real sync.
    @Published var previewSyncState: ShellSyncState?
#endif
    /// Called after every change of page, on the main actor, so the owner can point the Recordings
    /// page at the right destination (`RecordingsController.selectDestination`) before it draws.
    var didNavigate: ((ShellPage) -> Void)?

    nonisolated static let historyLimit = 50

    /// The Vista menu's «Tutte» / «Da fare»: written by the course page on every filter change, so an equal value is not published.
    func setLessonsShowAll(_ value: Bool) { if lessonsShowAll != value { lessonsShowAll = value } }
    func setLessonSelectionCount(_ value: Int) { if lessonSelectionCount != value { lessonSelectionCount = value } }

    var canGoBack: Bool { !history.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }

    /// Opens `target`. The page left behind goes on the back stack.
    func go(_ target: ShellPage) {
        let signpost = PerformanceTrace.shared.begin("shell.navigate", category: .ui)
        defer { PerformanceTrace.shared.end("shell.navigate", category: .ui, state: signpost) }
        // A `@Published` write notifies every observer even when the value is unchanged, so each
        // setter below is skipped when it would not change anything.
        if openedToResolve { openedToResolve = false }
        if target == .news || activityScrollRequest != nil { activityScrollRequest = target == .news ? ActivityScrollRequest(target: nil) : nil }
        navigate(to: target)
    }

    /// Novità, scrolled to «Da risolvere». A second request while Novità is open scrolls again.
    func goToResolve() {
        openedToResolve = true
        activityScrollRequest = ActivityScrollRequest(target: .toResolve)
        navigate(to: .news)
    }

    /// Novità on its «File» tab. Like `goToResolve`, a second request while Novità is open
    /// switches the tab again (each request is a new value).
    func goToNewsFiles() {
        openedToResolve = false
        activityScrollRequest = ActivityScrollRequest(target: .files)
        navigate(to: .news)
    }

    /// Back to the previous page, skipping pages that cannot be drawn any more (`isValid` false):
    /// a course unsynced since, the Watchlist after Recordings was turned off. Nothing happens
    /// with an empty history.
    func back(isValid: (ShellPage) -> Bool = { _ in true }) {
        let next = Self.popBack(history, current: page, isValid: isValid)
        var state = navigation
        state.history = next.history
        guard let target = next.page else { setNavigation(state); return }
        state.forwardHistory = Self.pushed(forwardHistory, leaving: page, for: target)
        state.page = target
        land(state)
    }

    /// Forward to the page «Indietro» left, skipping pages that cannot be drawn any more, exactly
    /// as `back` does. The page left goes back on the back stack. Nothing happens with nothing ahead.
    func forward(isValid: (ShellPage) -> Bool = { _ in true }) {
        let next = Self.popBack(forwardHistory, current: page, isValid: isValid)
        var state = navigation
        state.forwardHistory = next.history
        guard let target = next.page else { setNavigation(state); return }
        state.history = Self.pushed(history, leaving: page, for: target)
        state.page = target
        land(state)
    }

    private func setNavigation(_ state: Navigation) {
        if navigation != state { navigation = state }
    }

    private func land(_ state: Navigation) {
        let target = state.page
        if !searchQuery.isEmpty { searchQuery = "" }
        if openedToResolve { openedToResolve = false }
        if target == .news || activityScrollRequest != nil { activityScrollRequest = target == .news ? ActivityScrollRequest(target: nil) : nil }
        setNavigation(state)
        didNavigate?(target)
    }

    private func navigate(to target: ShellPage) {
        if case .course(let id) = target, courseNeedsSyncConfirmation?(id) == true {
            syncingCourseIdentity = courseConfirmationIdentity?()
            syncingCourseID = id
            return
        }
        var state = navigation
        state.history = Self.pushed(history, leaving: page, for: target)
        if target != page { state.forwardHistory = [] }
        state.page = target
        if !searchQuery.isEmpty { searchQuery = "" }
        setNavigation(state)
        didNavigate?(target)
    }

    /// The back stack after leaving `current` for `target`: unchanged when they are the same page
    /// (a second click on the open page), otherwise `current` on top, the oldest entries dropped
    /// beyond `historyLimit`.
    nonisolated static func pushed(_ history: [ShellPage], leaving current: ShellPage, for target: ShellPage) -> [ShellPage] {
        guard current != target else { return history }
        return Array((history + [current]).suffix(historyLimit))
    }

    /// The page "Indietro" lands on and the stack left after it: the newest valid entry, dropping
    /// invalid ones on the way and any entry equal to the current page (it would look like a dead
    /// click). `nil` when nothing valid is left.
    nonisolated static func popBack(_ history: [ShellPage], current: ShellPage, isValid: (ShellPage) -> Bool) -> (page: ShellPage?, history: [ShellPage]) {
        var stack = history
        while let candidate = stack.popLast() {
            if candidate != current && isValid(candidate) { return (candidate, stack) }
        }
        return (nil, [])
    }

    /// Where a route goes, from plain values so it can be tested:
    /// - `.recordings` (a notification of new recordings, or the old Recordings page) opens the
    ///   destination the student last chose: the Watchlist, or that course; with nothing chosen,
    ///   the Watchlist. With Recordings off, Home.
    /// - `.resolve` opens Novità scrolled to «Da risolvere».
    /// - `.newsFiles` opens Novità on the File tab.
    /// - `.settings(nil)` is Settings on General.
    nonisolated static func resolve(_ route: ShellRoute, storedDestination: RecordingsDestination?, showsRecordings: Bool) -> ShellRouteTarget {
        switch route {
        case .page(let page): return .page(page, scrollToResolve: false)
        case .resolve: return .page(.news, scrollToResolve: true)
        case .newsFiles: return .newsFiles
        case .settings(let section): return .settings(section ?? .general)
        case .recordings:
            guard showsRecordings else { return .page(.home, scrollToResolve: false) }
            switch storedDestination {
            case .course(let id)?: return .page(.course(id), scrollToResolve: false)
            case .watchlist?, nil: return .page(.watchlist, scrollToResolve: false)
            }
        }
    }

    /// Opens a resolved page target. Settings is not a page of this window: the caller opens
    /// the Settings window for it.
    func open(_ target: ShellRouteTarget) {
        switch target {
        case .page(let page, let scrollToResolve):
            if scrollToResolve { goToResolve() } else { go(page) }
        case .newsFiles: goToNewsFiles()
        case .settings: return
        }
    }

    /// A stale view cannot consume a newer route. Clearing the request also survives view rebuilds.
    func consumeActivityRequest(_ request: ActivityScrollRequest) -> Bool {
        guard activityScrollRequest == request else { return false }
        activityScrollRequest = nil
        return true
    }

    func toggleSidebar() {
        columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
    }

    /// While onboarding the window carries the app's own name (there is no page yet).
    nonisolated static func windowTitle(page: ShellPage, courseName: String?, needsOnboarding: Bool) -> String {
        if needsOnboarding { return "BeepBar" }
        if case .course = page { return courseName ?? page.title }
        if case .lecture = page { return courseName ?? page.title }
        return page.title
    }

    /// What a request to show the window does to the router: nothing while onboarding (it shows
    /// onboarding anyway, and keeping the page would land the user on, say, Novità once it ends);
    /// otherwise the requested page target.
    func apply(_ target: ShellRouteTarget?, needsOnboarding: Bool) {
        guard let target, !needsOnboarding else { return }
        open(target)
    }

    func suspendPresentation() {
        syncingCourseID = nil
        organizingCourseID = nil
        organizeRestore = false
        if organizeFlow?.step == .moving { organizeFlow?.inBackground = true } else { organizeFlow?.close(); organizeFlow = nil }
        renamingCourseID = nil
        unsyncingCourseID = nil
        moduleFoldersCourseID = nil
        settingsExcludedCourseID = nil
        selectedActivityFile = nil
        lessonSelectionCount = 0
    }

    /// Back to the initial state when the window closes: the next window opens on Home, as it
    /// always did.
    func reset() {
        syncingCourseID = nil
        columnVisibility = .all
        activityScrollRequest = nil
        openedToResolve = false
        setNavigation(Navigation())
        searchQuery = ""
        searchScope = .courses
        showsShortcuts = false
        addingWebexLesson = false
        organizingCourseID = nil
        organizeRestore = false
        settingsExcludedCourseID = nil
        // A move in progress goes on with its sheet hidden; any other step is dropped.
        if organizeFlow?.step == .moving { organizeFlow?.inBackground = true } else { organizeFlow?.close(); organizeFlow = nil }
        renamingCourseID = nil
        unsyncingCourseID = nil
        moduleFoldersCourseID = nil
        selectedActivityFile = nil
        lessonSelectionCount = 0
        lessonsShowAll = false
        materialsFilter = "all"
    }

    /// Turns `organizingCourseID` into a flow. A flow that is moving files is shown again
    /// instead of starting another one: one Organize at a time.
    func openOrganize(service: CourseOrganizeService, abbreviation: (Int64) -> String, folderName: (Int64) -> String) {
        guard let courseID = organizingCourseID else { return }
        let restore = organizeRestore
        organizingCourseID = nil
        organizeRestore = false
        if let flow = organizeFlow, !flow.closed, flow.step == .moving || flow.courseID == courseID {
            flow.inBackground = false
            return
        }
        organizeFlow?.close()
        organizeFlow = CourseOrganizeFlow(courseID: courseID, abbreviation: abbreviation(courseID), folderName: folderName(courseID),
                                          restore: restore, service: service)
    }

    /// Drops the flow once it closed (`CourseOrganizeFlow.closed`).
    func closeOrganize(_ flow: CourseOrganizeFlow) {
        guard organizeFlow === flow, flow.closed else { return }
        organizeFlow = nil
    }

#if DEBUG
    /// The harness only: shows a prepared flow.
    func showOrganizeForPreview(_ flow: CourseOrganizeFlow) { organizeFlow = flow }
#endif
}

/// A selected file of a materials list and the commands that apply to it now.
struct ShellMaterialsSelection: Equatable, Sendable {
    let file: ShellSelectedFile
    let commands: Set<ShellCommand>
}

/// What the open materials list (course or Home) tells the menus.
struct ShellPageFiles: Equatable, Sendable {
    var selection: ShellMaterialsSelection?
    var hasExcluded = false
    var isRenaming = false
}

/// A file command from the menus or keys: an event, never stored. `fileID` is the file selected when
/// it was sent, so ⌘⌫ cannot reach a file selected later.
struct ShellFileCommand: Equatable, Sendable {
    let command: ShellCommand
    let fileID: String?

    func applies(toSelected selected: String?) -> Bool {
        command == .toggleExcluded || (fileID != nil && fileID == selected)
    }
}

/// A synced file the user selected (today: a row of Novità), as the File menu acts on it.
struct ShellSelectedFile: Equatable, Sendable {
    /// The remote id `WeBeepAuthenticationController.openActivityItem` resolves to a local path.
    let id: String
    let name: String
}

/// What the toolbar search field searches. This wave filters courses by name (the sidebar and
/// the course table). Slices 3b and 3c add `.lessons` and `.files` results to the pages that
/// show them, reading `ShellRouter.searchQuery`.
enum ShellSearchScope: Equatable, Sendable {
    case courses
    case lessons
    case files
}

/// The toolbar search field's text, shared with the hosted pages through the environment. Pages
/// written before the shell (`HomePage`, the Recordings panes) declare their query with this
/// wrapper: inside the shell they read and clear the shell's field and must not add a field of
/// their own (`isShared`); hosted alone (tests, previews) they keep a private query as before.
@propertyWrapper struct ShellSearchQuery: DynamicProperty {
    @Environment(\.shellSearchQuery) private var shared
    @State private var local = ""

    init() {}

    var wrappedValue: String {
        get { shared?.wrappedValue ?? local }
        nonmutating set {
            if let shared { shared.wrappedValue = newValue } else { local = newValue }
        }
    }

    var projectedValue: Binding<String> { shared ?? $local }

    /// Whether the shell owns the field: the page must then not add its own `.searchable`.
    var isShared: Bool { shared != nil }
}

private struct ShellSearchQueryKey: EnvironmentKey {
    static let defaultValue: Binding<String>? = nil
}

extension EnvironmentValues {
    /// The shell's search text (`ShellRouter.searchQuery`), or `nil` outside the shell.
    var shellSearchQuery: Binding<String>? {
        get { self[ShellSearchQueryKey.self] }
        set { self[ShellSearchQueryKey.self] = newValue }
    }
}

/// A course as the sidebar and the Vista menu list it.
struct ShellCourseLink: Equatable, Identifiable, Sendable {
    let id: Int64
    /// The short name drawn in the sidebar and the Vista menu (NAML, AMSC, …).
    let abbreviation: String
    /// The full name, for tooltips and the window title.
    let name: String
    let hueIndex: Int
    /// New items to show as the row's blue badge (0 hides it).
    var newCount = 0
}

/// The sidebar's two course groups, derived from plain values so they can be tested.
enum ShellSidebarModel {
    /// Synced courses first (the «Corsi» group), the others in «Non sincronizzati», each in the
    /// order the courses come, filtered by `query` on the abbreviation and the full name. Colours
    /// come from the wave 1 palette (`CoursePalette.resolve`): the colour in `chosen`, else one
    /// assigned in ascending ID order. The app passes the engine's resolved colours as `chosen`
    /// (`resolvedCourseHues`): assigning them here ignored the colours the engine had recorded, so
    /// a course added with a lower ID changed the others' (#918 B05-F02). The order rule is for
    /// previews and for courses the engine has not published yet.
    nonisolated static func groups(courses: [(id: Int64, name: String)], enabledIDs: Set<Int64>, newCounts: [Int64: Int] = [:], query: String = "", chosen: [Int64: Int] = [:]) -> (synced: [ShellCourseLink], unsynced: [ShellCourseLink]) {
        var hues = CoursePalette.resolve(courseIDs: courses.map(\.id), chosen: chosen).indices
#if DEBUG
        // The harness shows the prototype's colours (NAML violet, AMSC blue, PC teal, NMPDE
        // magenta) in the sidebar, Home, the course page and its toolbar alike: this list is the one
        // source every screen reads, so a course is never a different colour in two places.
        if PreviewMode.isActive { for (id, hue) in [101: 1, 102: 0, 103: 8, 104: 2] as [Int64: Int] where hues[id] != nil { hues[id] = hue } }
#endif
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var synced: [ShellCourseLink] = []
        var unsynced: [ShellCourseLink] = []
        for course in courses {
            let link = ShellCourseLink(id: course.id, abbreviation: CourseAbbreviation.make(course.name), name: course.name,
                                       hueIndex: hues[course.id] ?? 0, newCount: newCounts[course.id] ?? 0)
            guard needle.isEmpty || link.name.localizedStandardContains(needle) || link.abbreviation.localizedStandardContains(needle) else { continue }
            if enabledIDs.contains(course.id) { synced.append(link) } else { unsynced.append(link) }
        }
        return (synced, unsynced)
    }
}

extension RecordingsPresentation {
    /// Which Recordings destination is open: the Watchlist when chosen, else the stored course if
    /// it still exists, else the first searchable one (`RecmanCourseSidebar.selectedCourse`), else
    /// the Watchlist. The sidebar highlight and the detail pane both use this, so they agree.
    nonisolated static func resolvedDestination(stored: RecordingsDestination?, resolvedCourseID: Int64?) -> RecordingsDestination {
        if stored == .watchlist { return .watchlist }
        return resolvedCourseID.map { .course($0) } ?? .watchlist
    }
}

/// What the sidebar's account row says, derived from plain values so it can be tested.
enum AccountPresentation {
    /// The name the account row shows: the validated full name from the site when the sign-in has
    /// been checked in this launch, else the Recordings email's local part title-cased
    /// ("max.kernel@…" becomes "Max Kernel"), else the site name.
    nonisolated static func displayName(fullName: String? = nil, email: String?, siteName: String) -> String {
        if let fullName = fullName?.trimmingCharacters(in: .whitespacesAndNewlines), !fullName.isEmpty { return fullName }
        guard let local = email?.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first else { return siteName }
        let words = local.split(whereSeparator: { ".-_+".contains($0) }).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
        return words.isEmpty ? siteName : words.joined(separator: " ")
    }

    /// Up to two letters: the first letters of the first two words, or the first two letters of a
    /// single word.
    nonisolated static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace })
        if words.count >= 2 { return (words[0].prefix(1) + words[1].prefix(1)).uppercased() }
        return String(words.first?.prefix(2) ?? "").uppercased()
    }

    enum Tone: Equatable { case green, orange, red, gray, spinner }

    struct Status: Equatable {
        var tone: Tone
        var text: String
    }

    /// The account row's status line from the sync state: the existing state titles, plus the
    /// spec's "Up to date · HH:mm" for a completed sync. A Data Saver pause shows when nothing
    /// more urgent does (it never hides a running sync, an error or a conflict).
    /// - Not yet checked (`starting`, `readyUnchecked`): gray.
    /// - Needing the user (`needsFolder`, `recoveryBlocked`, `loginRequired`, `failed`): red.
    /// - `cancelling`: the spinner, like a running sync.
    nonisolated static func status(for state: AppSyncState, pauseTitle: String?, time: (Date) -> String) -> Status {
        switch state {
        case .syncing, .checking: return Status(tone: .spinner, text: tr("Sincronizzazione…", "Syncing…"))
        case .cancelling: return Status(tone: .spinner, text: state.title)
        case .loginRequired, .failed, .needsFolder, .recoveryBlocked: return Status(tone: .red, text: state.title)
        case .conflicts, .partial: return Status(tone: .orange, text: state.title)
        case .synced(let summary):
            if let pauseTitle { return Status(tone: .gray, text: pauseTitle) }
            let at = time(summary.completedAt)
            return Status(tone: .green, text: tr("Aggiornato · \(at)", "Up to date · \(at)"))
        case .starting, .readyUnchecked:
            return Status(tone: .gray, text: pauseTitle ?? state.title)
        }
    }

    /// When the last sync finished, for "Up to date · …", kept short for the narrow sidebar footer:
    /// today the time alone ("10:30"), another day this year the day and month with the time
    /// ("29 nov, 10:30"), an earlier year the day, month and year without the time ("29 nov 2025").
    /// `now`, the calendar and the locale come from the caller (the app language, not the system
    /// one) so this stays pure.
    nonisolated static func syncTimeText(_ completedAt: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        func style() -> Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone) }
        if calendar.isDate(completedAt, inSameDayAs: now) { return ClockText.time(completedAt, calendar: calendar) }
        if calendar.component(.year, from: completedAt) == calendar.component(.year, from: now) {
            return completedAt.formatted(style().day().month(.abbreviated)) + ", " + ClockText.time(completedAt, calendar: calendar)
        }
        return completedAt.formatted(style().day().month(.abbreviated).year())
    }

    /// Sign In / Sign Out visibility, mirroring Settings' Account section exactly.
    nonisolated static func showsSignIn(accountState: AccountState) -> Bool { accountState != .connected }
    /// With a stored credential that cannot be read both show: nobody is signed in, and signing out
    /// removes it (#857).
    nonisolated static func showsSignOut(hasStoredCredential: Bool, credentialUnreadable: Bool) -> Bool {
        hasStoredCredential || credentialUnreadable
    }

    /// Sign Out is disabled while any of these is going on, as Settings always did.
    nonisolated static func signOutDisabled(isSyncActive: Bool, isLoadingCourses: Bool, isVerifying: Bool, isAuthenticating: Bool) -> Bool {
        isSyncActive || isLoadingCourses || isVerifying || isAuthenticating
    }
}

/// The window toolbar's search field, shown only when `isShown` (Courses has it only with more
/// than six courses). `.searchable` can't be conditional on its own, hence the modifier.
struct ToolbarSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    let isShown: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isShown {
            content.searchable(text: $text, placement: .toolbar, prompt: prompt)
        } else {
            content
        }
    }
}

/// The clock as the boards print it, in both languages: 24-hour, hour not zero-padded
/// («9:58», «10:42», `H:mm`). The system's Italian style pads («09:58»).
nonisolated enum ClockText {
    static func time(_ date: Date, calendar: Calendar = PreviewClock.calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
    }
}
