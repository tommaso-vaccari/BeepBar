import SwiftUI
import BeepbarCore

/// The window's pages and the legacy route to pending choices. The raw value is never stored.
/// Recordings is one page here; which course (or the Watchlist) it shows is
/// `RecordingsController.study.destination`, whose single writer stays
/// `RecordingsController.selectDestination`.
enum ShellPage: Int, CaseIterable, Identifiable {
    case home, activity, resolveActivity, recordings, settings

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .home: tr("Corsi", "Courses")
        case .activity, .resolveActivity: tr("Attività", "Activity")
        case .recordings: tr("Registrazioni", "Recordings")
        case .settings: tr("Impostazioni", "Settings")
        }
    }

    var systemImage: String {
        switch self {
        case .home: "books.vertical"
        case .activity, .resolveActivity: "clock"
        case .recordings: "play.rectangle"
        case .settings: "gearshape"
        }
    }

    /// The ⌘-digit that opens this page (the inverse of `shortcutTarget`, which a test keeps in
    /// step), `nil` for a page without one.
    var shortcutDigit: Int? {
        switch self {
        case .home: 1
        case .activity: 2
        case .resolveActivity, .recordings, .settings: nil
        }
    }

    /// The sidebar row's tooltip: the page's name and its shortcut.
    var sidebarHelp: String {
        shortcutDigit.map { "\(title) (⌘\($0))" } ?? title
    }

    /// The rows of the sidebar's Library section, in order.
    static let libraryPages: [ShellPage] = [.home, .activity]

    /// The Library badge counts only the choices that still require the user.
    nonisolated func sidebarBadge(conflicts: Int, remoteChanges: Int) -> Int {
        self == .activity ? PendingChoicesSection.count(conflicts: conflicts, remoteChanges: remoteChanges) : 0
    }

    /// Pending choices are part of Activity. Keeping this route separate from the page lets a
    /// second click on a conflict notification scroll again while Activity is already open.
    nonisolated static func destination(for route: ShellPage) -> (page: ShellPage, scrollTarget: ActivityScrollTarget?) {
        route == .resolveActivity ? (.activity, .toResolve) : (route, nil)
    }

    /// The page actually shown: Recordings while the feature is off (just turned off, or a stale
    /// route) falls back to Courses instead of an empty window.
    static func shown(_ page: ShellPage, showsRecordings: Bool) -> ShellPage {
        page == .recordings && !showsRecordings ? .home : destination(for: page).page
    }

    /// Where ⌘1…⌘3 go: Courses, Activity and (when enabled) the Watchlist.
    nonisolated static func shortcutTarget(digit: Int, showsRecordings: Bool) -> ShellShortcutTarget? {
        switch digit {
        case 1: .page(.home)
        case 2: .page(.activity)
        case 3: showsRecordings ? .watchlist : nil
        default: nil
        }
    }
}

/// The part of Activity a pending-choice route asks to reveal.
enum ActivityScrollTarget: Equatable {
    case toResolve
}

/// A single Activity entry refresh, optionally requesting a scroll to the choices.
struct ActivityScrollRequest: Equatable {
    let target: ActivityScrollTarget?
    private let id = UUID()
}

/// What a numbered shortcut opens.
enum ShellShortcutTarget: Equatable {
    case page(ShellPage)
    case watchlist
}

/// The sections of Settings, shown in the sidebar while Settings is open. Each keeps the content,
/// controls and disabled rules the single Settings page used to hold, regrouped.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, sync, recordings, notifications, account, privacy, terminal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: tr("Generali", "General")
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

/// The window's navigation state, owned outside the SwiftUI tree so the window controller can
/// route it (e.g. "Apri conflitti" from the menu bar) before the tree exists, and so a language
/// change, which rebuilds the whole tree, does not lose it.
@MainActor final class ShellRouter: ObservableObject {
    @Published var page: ShellPage = .home
    @Published private(set) var activityScrollRequest: ActivityScrollRequest?
    @Published private(set) var openedToResolve = false
    @Published var settingsSection: SettingsSection = .general
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    /// The page the user was on when Settings opened. Settings is a destination of this window,
    /// not a separate one, so every way out (back row, toolbar arrow, Esc, ⌘[, the gear) returns
    /// here rather than to a fixed page. `nil` outside Settings.
    @Published private(set) var pageBeforeSettings: ShellPage?

    /// Opens `target`. Opening Settings remembers where it came from (kept if Settings is
    /// already open); opening anything else forgets it. Settings always opens with the sidebar
    /// visible: there the sidebar is the section list, and General without it would leave the user
    /// not knowing where they are (⌘, and "Open Settings" can arrive with the sidebar collapsed).
    func go(_ target: ShellPage, section: SettingsSection? = nil) {
        let destination = ShellPage.destination(for: target)
        openedToResolve = destination.scrollTarget == .toResolve
        activityScrollRequest = destination.page == .activity ? ActivityScrollRequest(target: destination.scrollTarget) : nil
        let next = Self.transition(from: page, before: pageBeforeSettings, to: destination.page)
        page = next.page
        pageBeforeSettings = next.before
        if let section { settingsSection = section }
        if target == .settings { columnVisibility = .all }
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

    /// Leaves Settings for the page the user was on (Courses when there is none).
    func closeSettings(showsRecordings: Bool) {
        guard page == .settings else { return }
        page = Self.pageAfterSettings(before: pageBeforeSettings, showsRecordings: showsRecordings)
        pageBeforeSettings = nil
    }

    /// The title the window shows for the current page (a Settings section's name inside Settings).
    func windowTitle(isPolimi: Bool, showsRecordings: Bool, needsOnboarding: Bool = false) -> String {
        Self.windowTitle(page: page, section: settingsSection, isPolimi: isPolimi, showsRecordings: showsRecordings, needsOnboarding: needsOnboarding)
    }

    /// While onboarding the window is not "Corsi" (there is no course list yet): it carries the
    /// app's own name.
    nonisolated static func windowTitle(page: ShellPage, section: SettingsSection, isPolimi: Bool, showsRecordings: Bool, needsOnboarding: Bool = false) -> String {
        if needsOnboarding { return "BeepBar" }
        let shown = ShellPage.shown(page, showsRecordings: showsRecordings)
        return shown == .settings ? SettingsSection.shown(section, isPolimi: isPolimi).title : shown.title
    }

    /// What a request to show the window does to the router: nothing while onboarding (it shows
    /// onboarding anyway, and keeping the page would land the user on, say, Activity once it ends);
    /// otherwise the page, and the Settings section when one is named.
    func apply(page requested: ShellPage?, section: SettingsSection?, needsOnboarding: Bool) {
        guard let requested, !needsOnboarding else { return }
        go(requested, section: section)
    }

    /// Back to the initial state when the window closes.
    func reset() {
        columnVisibility = .all
        activityScrollRequest = nil
        openedToResolve = false
        page = .home
        settingsSection = .general
        pageBeforeSettings = nil
    }

    nonisolated static func transition(from page: ShellPage, before: ShellPage?, to target: ShellPage) -> (page: ShellPage, before: ShellPage?) {
        guard target == .settings else { return (target, nil) }
        return page == .settings ? (.settings, before) : (.settings, page)
    }

    /// The page "back" returns to. Recordings turned off while Settings was open (it is a setting
    /// there) must not return to a page that no longer exists.
    nonisolated static func pageAfterSettings(before: ShellPage?, showsRecordings: Bool) -> ShellPage {
        ShellPage.shown(before ?? .home, showsRecordings: showsRecordings)
    }
}

/// The sidebar's one selection in the main (non-Settings) mode.
enum ShellSelection: Hashable {
    case page(ShellPage)
    case recordings(RecordingsDestination)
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
        if calendar.isDate(completedAt, inSameDayAs: now) { return completedAt.formatted(style().hour().minute()) }
        if calendar.component(.year, from: completedAt) == calendar.component(.year, from: now) {
            return completedAt.formatted(style().day().month(.abbreviated).hour().minute())
        }
        return completedAt.formatted(style().day().month(.abbreviated).year())
    }

    /// Sign In / Sign Out visibility, mirroring Settings' Account section exactly.
    nonisolated static func showsSignIn(accountState: AccountState) -> Bool { accountState != .connected }
    nonisolated static func showsSignOut(hasStoredCredential: Bool) -> Bool { hasStoredCredential }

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
