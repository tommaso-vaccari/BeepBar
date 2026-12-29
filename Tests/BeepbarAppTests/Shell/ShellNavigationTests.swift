import AppKit
import Combine
import Foundation
import BeepbarEngine
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The window's navigation and the sidebar's account row, as pure decisions: which page each
/// shortcut opens, where "back" from Settings goes, which Recordings destination is shown, and what
/// the account row says. Tests run with the Italian default (`AppLanguage.current` is never
/// switched here).
struct ShellNavigationTests {
    @MainActor @Test func menuOnlyStateDoesNotInvalidateShell() {
        let window = ConfigurationWindowController(savesFrame: false)
        let baseline = ConfigurationWindowController(savesFrame: false)
        var shell = 0, menu = 0, baselineShell = 0, baselineMenu = 0
        let shellSubscription = window.router.objectWillChange.sink { shell += 1 }
        let menuSubscription = window.routerChanges.sink { menu += 1 }
        let baselineShellSubscription = baseline.router.objectWillChange.sink { baselineShell += 1 }
        let baselineMenuSubscription = baseline.routerChanges.sink { baselineMenu += 1 }
        window.router.lessonSelectionCount = 2
        window.router.lessonsShowAll = true
        window.router.materialsFilter = "new"
        window.router.lessonSelectionCount = 2
        window.router.lessonsShowAll = true
        window.router.materialsFilter = "new"
        #expect(shell == 0 && menu == 3)
        window.router.reset()
        baseline.router.reset()
        #expect(shell == baselineShell)
        #expect(menu == baselineMenu + 6)
        #expect(window.router.lessonSelectionCount == 0 && !window.router.lessonsShowAll && window.router.materialsFilter == "all")
        withExtendedLifetime((shellSubscription, menuSubscription, baselineShellSubscription, baselineMenuSubscription)) {}
    }
    @MainActor @Test func navigationPublishesOnlyChangesAndKeepsRequests() {
        let router = ShellRouter()
        var changes = 0
        var navigated: [ShellPage] = []
        let subscription = router.objectWillChange.sink { changes += 1 }
        router.didNavigate = { navigated.append($0) }
        router.back()
        router.forward()
        #expect(changes == 0)
        router.go(.course(4))
        #expect(changes == 1)
        router.setLessonSelectionCount(0)
        router.go(.course(4))
        #expect(changes == 1)
        router.back()
        #expect(changes == 2 && router.page == .home && router.forwardHistory == [.course(4)])
        router.forward()
        #expect(changes == 3 && router.page == .course(4) && router.history == [.home])
        router.forward()
        #expect(changes == 3)
        #expect(navigated == [.course(4), .course(4), .home, .course(4)])
        router.go(.news)
        let first = router.activityScrollRequest
        router.go(.news)
        #expect(router.activityScrollRequest != first)
        withExtendedLifetime(subscription) {}
    }

    @MainActor @Test func invalidHistoryIsDiscardedWithOnePublication() {
        let router = ShellRouter()
        router.go(.course(4))
        var changes = 0
        var navigated: [ShellPage] = []
        let subscription = router.objectWillChange.sink { changes += 1 }
        router.didNavigate = { navigated.append($0) }
        router.back { _ in false }
        #expect(changes == 1 && router.history.isEmpty && router.page == .course(4))
        router.back { _ in false }
        #expect(changes == 1 && navigated.isEmpty)
        router.go(.home)
        router.back()
        let before = changes
        router.forward { _ in false }
        #expect(changes == before + 1 && router.forwardHistory.isEmpty && router.page == .course(4))
        router.forward { _ in false }
        #expect(changes == before + 1 && navigated == [.home, .course(4)])
        withExtendedLifetime(subscription) {}
    }
    /// ⌘1 Home, ⌘2 Watchlist, ⌘3 Novità, ⌘4… the synced courses in sidebar order (issue #337;
    /// BeepBar 2.x had ⌘2 Attività and ⌘3 Watchlist). A digit past the courses opens nothing.
    @Test func numberedShortcutsOpenTheirPages() {
        let courses: [Int64] = [11, 12]
        #expect(ShellShortcutTable.command(forDigit: 1, courses: courses) == .home)
        #expect(ShellShortcutTable.command(forDigit: 2, courses: courses) == .watchlist)
        #expect(ShellShortcutTable.command(forDigit: 3, courses: courses) == .news)
        #expect(ShellShortcutTable.command(forDigit: 4, courses: courses) == .openCourse(11))
        #expect(ShellShortcutTable.command(forDigit: 5, courses: courses) == .openCourse(12))
        #expect(ShellShortcutTable.command(forDigit: 6, courses: courses) == nil)
        #expect(ShellShortcutTable.command(forDigit: 0, courses: courses) == nil)
        #expect(ShellShortcutTable.courseShortcut(position: 0) == .command("4"))
        #expect(ShellShortcutTable.courseShortcut(position: 5) == .command("9"))
        #expect(ShellShortcutTable.courseShortcut(position: 6) == nil)
    }

    /// The menu and Courses banner share the resolution route, which can run twice in Activity.
    @MainActor @Test func resolutionRouteScrollsEveryTime() throws {
        let router = ShellRouter()
        router.goToResolve()
        let first = try #require(router.activityScrollRequest)
        #expect(router.page == .news && first.target == .toResolve)
        router.goToResolve()
        #expect(router.page == .news && router.activityScrollRequest?.target == .toResolve)
        let second = try #require(router.activityScrollRequest)
        #expect(!router.consumeActivityRequest(first))
        #expect(router.consumeActivityRequest(second))
        #expect(!router.consumeActivityRequest(second))
        #expect(router.activityScrollRequest == nil)
        #expect(router.openedToResolve)
        router.go(.news)
        #expect(router.activityScrollRequest != nil && router.activityScrollRequest?.target == nil)
        #expect(!router.openedToResolve)
    }

    /// A page whose data went away is never drawn: a course no longer synced, the Watchlist with
    /// Recordings off, both fall back to Home instead of an empty window.
    @Test func removedPagesFallBackToHome() {
        #expect(ShellPage.shown(.course(7), syncedCourseIDs: [7], showsRecordings: false) == .course(7))
        #expect(ShellPage.shown(.course(7), syncedCourseIDs: [8], showsRecordings: true) == .home)
        #expect(ShellPage.shown(.watchlist, syncedCourseIDs: [], showsRecordings: false) == .home)
        #expect(ShellPage.shown(.watchlist, syncedCourseIDs: [], showsRecordings: true) == .watchlist)
        #expect(ShellPage.shown(.news, syncedCourseIDs: [], showsRecordings: false) == .news)
        #expect(ShellPage.shown(.unsynced, syncedCourseIDs: [], showsRecordings: false) == .home)
    }

    /// The back stack: the page left goes on top, the same page twice adds nothing, the stack is
    /// bounded (principle 6), and «Indietro» skips pages that can no longer be drawn.
    @Test func backStackIsBoundedAndSkipsVanishedPages() {
        #expect(ShellRouter.pushed([], leaving: .home, for: .news) == [.home])
        #expect(ShellRouter.pushed([.home], leaving: .news, for: .news) == [.home], "a second click on the open page")
        let long = (0..<60).map { ShellPage.course(Int64($0)) }
        let pushed = ShellRouter.pushed(long, leaving: .home, for: .news)
        #expect(pushed.count == ShellRouter.historyLimit && pushed.last == .home && pushed.first == .course(11))
        let back = ShellRouter.popBack([.home, .course(3), .watchlist], current: .news) { $0 != .course(3) && $0 != .watchlist }
        #expect(back.page == .home && back.history.isEmpty)
        #expect(ShellRouter.popBack([.news, .news], current: .news) { _ in true }.page == nil, "the current page is not a step back")
        #expect(ShellRouter.popBack([], current: .home) { _ in true }.page == nil)
    }

    /// «Avanti» undoes «Indietro»: the page left by back is the page forward returns to, the page
    /// left by forward goes back on the back stack, opening any page clears what was ahead, and
    /// a page that cannot be drawn any more is skipped, as back skips it. Fails if forward keeps a
    /// stale stack after a new navigation, or if back stops feeding it.
    @MainActor @Test func routerGoesForwardAfterBack() {
        let router = ShellRouter()
        var navigated: [ShellPage] = []
        router.didNavigate = { navigated.append($0) }
        #expect(!router.canGoForward)
        router.go(.news)
        router.go(.course(4))
        router.back()
        router.back()
        #expect(router.page == .home && router.forwardHistory == [.course(4), .news])
        router.searchQuery = "naml"
        router.forward()
        #expect(router.page == .news && router.history == [.home] && router.forwardHistory == [.course(4)])
        #expect(router.searchQuery.isEmpty)
        router.forward { $0 != .course(4) }
        #expect(router.page == .news && !router.canGoForward, "an invalid page ahead is dropped, nothing else to go to")
        router.back()
        #expect(router.canGoForward)
        router.go(.watchlist)
        #expect(!router.canGoForward, "a new page clears what was ahead")
        router.back()
        router.go(.home)
        #expect(router.canGoForward, "opening the page already open is not a navigation")
        router.reset()
        #expect(!router.canGoForward)
        #expect(navigated == [.news, .course(4), .news, .home, .news, .home, .watchlist, .home, .home])
    }

    @MainActor @Test func routerGoesBackAndResets() {
        let router = ShellRouter()
        var navigated: [ShellPage] = []
        router.didNavigate = { navigated.append($0) }
        router.go(.news)
        router.searchQuery = "naml"
        router.go(.course(4))
        #expect(router.searchQuery.isEmpty, "the query belongs to the page it was typed on")
        #expect(router.canGoBack && router.history == [.home, .news])
        router.back()
        #expect(router.page == .news && router.history == [.home])
        router.back { $0 != .home }
        #expect(router.page == .news && !router.canGoBack, "nothing valid left: stays")
        #expect(navigated == [.news, .course(4), .news])
        router.go(.watchlist)
        router.showsShortcuts = true
        router.organizingCourseID = 4
        router.reset()
        #expect(router.page == .home && router.history.isEmpty && !router.showsShortcuts && router.organizingCourseID == nil)
    }

    /// The Home «Nuovi materiali» link opens Novità on the File tab (#374): the route resolves to
    /// it, the router lands on Novità with a `.files` request and not the resolve scroll, and
    /// «Da risolvere» keeps its own route. Mutation: send the link to `.resolve` or to a bare page.
    @MainActor @Test func newsFilesRouteOpensTheFileTab() throws {
        #expect(ShellRouter.resolve(.newsFiles, storedDestination: nil, showsRecordings: false) == .newsFiles)
        #expect(ShellRouter.resolve(.resolve, storedDestination: nil, showsRecordings: false) == .page(.news, scrollToResolve: true))
        let router = ShellRouter()
        router.apply(.newsFiles, needsOnboarding: false)
        #expect(router.page == .news)
        #expect(router.activityScrollRequest?.target == .files)
        #expect(!router.openedToResolve)
        router.goToResolve()
        #expect(router.activityScrollRequest?.target == .toResolve && router.openedToResolve)
        router.goToNewsFiles()
        #expect(router.activityScrollRequest?.target == .files && !router.openedToResolve)
        let onboarding = ShellRouter()
        onboarding.apply(.newsFiles, needsOnboarding: true)
        #expect(onboarding.page == .home && onboarding.activityScrollRequest == nil)
    }

    /// First launch after updating: every route BeepBar 2.x could produce (notifications already
    /// delivered, the menu bar, the Recordings page) lands on a page that exists. Recordings goes
    /// to the destination the student last chose; with Recordings off, Home.
    @Test func legacyRoutesMapToValidPages() {
        #expect(ShellRouter.resolve(.recordings, storedDestination: .course(9), showsRecordings: true) == .page(.course(9), scrollToResolve: false))
        #expect(ShellRouter.resolve(.recordings, storedDestination: .watchlist, showsRecordings: true) == .page(.watchlist, scrollToResolve: false))
        #expect(ShellRouter.resolve(.recordings, storedDestination: nil, showsRecordings: true) == .page(.watchlist, scrollToResolve: false))
        #expect(ShellRouter.resolve(.recordings, storedDestination: .course(9), showsRecordings: false) == .page(.home, scrollToResolve: false))
        #expect(ShellRouter.resolve(.resolve, storedDestination: nil, showsRecordings: false) == .page(.news, scrollToResolve: true))
        #expect(ShellRouter.resolve(.settings(nil), storedDestination: nil, showsRecordings: false) == .settings(.general))
        #expect(ShellRouter.resolve(.settings(.privacy), storedDestination: nil, showsRecordings: false) == .settings(.privacy))
        for destination in [NotificationDestination.conflicts, .activity, .home, .recordings] {
            let target = ShellRouter.resolve(ShellRoute(destination), storedDestination: nil, showsRecordings: false)
            if case .page(let page, _) = target {
                #expect(ShellPage.shown(page, syncedCourseIDs: [], showsRecordings: false) == page, "\(destination) lands on \(page)")
            } else {
                Issue.record("\(destination) does not open a page")
            }
        }
    }

    /// While onboarding a request to show a page changes nothing: the window shows onboarding,
    /// and it must not land on that page once onboarding ends.
    @MainActor @Test func applyIgnoresPagesDuringOnboarding() {
        let router = ShellRouter()
        router.apply(.page(.news, scrollToResolve: true), needsOnboarding: false)
        #expect(router.page == .news && router.activityScrollRequest?.target == .toResolve)
        let onboarding = ShellRouter()
        onboarding.apply(.page(.news, scrollToResolve: false), needsOnboarding: true)
        #expect(onboarding.page == .home && !onboarding.canGoBack)
        onboarding.apply(.settings(.general), needsOnboarding: false)
        #expect(onboarding.page == .home, "Settings is its own window, never a page")
    }

    /// The window title: the app's name while onboarding, else the page's (the course's name).
    @Test func windowTitleFollowsThePage() {
        #expect(ShellRouter.windowTitle(page: .home, courseName: nil, needsOnboarding: true) == "BeepBar")
        #expect(ShellRouter.windowTitle(page: .home, courseName: nil, needsOnboarding: false) == "Home")
        #expect(ShellRouter.windowTitle(page: .news, courseName: nil, needsOnboarding: false) == "Novità")
        #expect(ShellRouter.windowTitle(page: .course(3), courseName: "Parallel Computing", needsOnboarding: false) == "Parallel Computing")
    }

    /// The footer's "Up to date · …" names the day too once the last sync is not from today, in the
    /// app language's locale: a bare "10:30" next to yesterday's sync reads as a fresh one.
    /// Fails if the day is dropped, or if the formatter ignores the locale it is given.
    @Test func syncTimeNamesTheDayWhenNotToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)))
        }
        let now = try at(2026, 11, 30, 18, 0)
        let italian = Locale(identifier: "it")
        let english = Locale(identifier: "en_US")
        func text(_ date: Date, _ locale: Locale) -> String { AccountPresentation.syncTimeText(date, now: now, calendar: calendar, locale: locale) }
        // Today: the time only.
        #expect(text(try at(2026, 11, 30, 10, 30), italian) == "10:30")
        #expect(text(try at(2026, 11, 30, 10, 30), english).hasPrefix("10:30"))
        // Another day this year: day, month and time, no year.
        let yesterday = text(try at(2026, 11, 29, 10, 30), italian)
        #expect(yesterday == "29 nov, 10:30", "got \(yesterday)")
        #expect(text(try at(2026, 1, 2, 9, 5), italian) == "2 gen, 9:05")
        // An earlier year: day, month and year, no time.
        let lastYear = text(try at(2025, 11, 30, 10, 30), italian)
        #expect(lastYear == "30 nov 2025", "got \(lastYear)")
        // The locale decides the wording.
        let inEnglish = text(try at(2026, 11, 29, 10, 30), english)
        #expect(inEnglish.contains("Nov") && inEnglish.contains("29") && !inEnglish.contains("2026"), "got \(inEnglish)")
        #expect(text(try at(2025, 11, 30, 10, 30), english).contains("2025"))
    }

    @Test func settingsSectionsFollowTheUniversity() {
        #expect(SettingsSection.visible(isPolimi: true).map(\.rawValue) == ["general", "appearance", "sync", "recordings", "notifications", "account", "privacy", "terminal"])
        #expect(!SettingsSection.visible(isPolimi: false).contains(.recordings))
        #expect(SettingsSection.shown(.recordings, isPolimi: false) == .general)
        #expect(SettingsSection.shown(.recordings, isPolimi: true) == .recordings)
    }

    @Test func recordingsDestinationResolution() {
        #expect(RecordingsPresentation.resolvedDestination(stored: .watchlist, resolvedCourseID: 7) == .watchlist)
        #expect(RecordingsPresentation.resolvedDestination(stored: .course(7), resolvedCourseID: 7) == .course(7))
        #expect(RecordingsPresentation.resolvedDestination(stored: nil, resolvedCourseID: 3) == .course(3))
        #expect(RecordingsPresentation.resolvedDestination(stored: .course(9), resolvedCourseID: nil) == .watchlist)
    }

    @Test func accountNameAndInitials() {
        #expect(AccountPresentation.displayName(email: "max.kernel@mail.polimi.it", siteName: "WeBeep") == "Max Kernel")
        #expect(AccountPresentation.displayName(email: "anna_rossi-bianchi@x.it", siteName: "WeBeep") == "Anna Rossi Bianchi")
        #expect(AccountPresentation.displayName(email: nil, siteName: "WeBeep") == "WeBeep")
        #expect(AccountPresentation.displayName(email: "@x.it", siteName: "WeBeep") == "WeBeep")
        // The full name wins over the email; blank falls through the chain.
        #expect(AccountPresentation.displayName(fullName: "Ada Lovelace", email: "max.kernel@x.it", siteName: "WeBeep") == "Ada Lovelace")
        #expect(AccountPresentation.displayName(fullName: "  ", email: "max.kernel@x.it", siteName: "WeBeep") == "Max Kernel")
        #expect(AccountPresentation.displayName(fullName: nil, email: nil, siteName: "WeBeep") == "WeBeep")
        #expect(AccountPresentation.initials("Max Kernel") == "MK")
        #expect(AccountPresentation.initials("Anna Rossi Bianchi") == "AR")
        #expect(AccountPresentation.initials("WeBeep") == "WE")
        #expect(AccountPresentation.initials("") == "")
    }

    @Test func accountStatusLine() {
        let time: (Date) -> String = { _ in "10:30" }
        func status(_ state: AppSyncState, pause: String? = nil) -> AccountPresentation.Status {
            AccountPresentation.status(for: state, pauseTitle: pause, time: time)
        }
        #expect(status(.syncing).tone == .spinner)
        #expect(status(.checking).tone == .spinner)
        #expect(status(.cancelling).tone == .spinner)
        #expect(status(.loginRequired).tone == .red)
        #expect(status(.needsFolder).tone == .red)
        #expect(status(.conflicts(2, nil)).tone == .orange)
        #expect(status(.readyUnchecked).tone == .gray)
        let summary = SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0, unchanged: 1, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [])
        #expect(status(.synced(summary)) == .init(tone: .green, text: "Aggiornato · 10:30"))
        // A Data Saver pause shows in place of "up to date", but never over a running sync.
        #expect(status(.synced(summary), pause: "In pausa").text == "In pausa")
        #expect(status(.syncing, pause: "In pausa").tone == .spinner)
    }

    /// The visibility and disabled rules the account menu and Settings' Account section share
    /// (both call these helpers). It checks the rules themselves, not that each view uses them.
    @Test func accountActionRulesFollowTheAccountState() {
        #expect(AccountPresentation.showsSignIn(accountState: .notConnected))
        #expect(AccountPresentation.showsSignIn(accountState: .expired))
        #expect(!AccountPresentation.showsSignIn(accountState: .connected))
        #expect(AccountPresentation.showsSignOut(hasStoredCredential: true, credentialUnreadable: false))
        #expect(!AccountPresentation.showsSignOut(hasStoredCredential: false, credentialUnreadable: false))
        #expect(AccountPresentation.showsSignOut(hasStoredCredential: false, credentialUnreadable: true))
        #expect(AccountPresentation.signOutDisabled(isSyncActive: true, isLoadingCourses: false, isVerifying: false, isAuthenticating: false))
        #expect(!AccountPresentation.signOutDisabled(isSyncActive: false, isLoadingCourses: false, isVerifying: false, isAuthenticating: false))
    }

    /// Where the window opens (owner rework, #337): no saved frame gives the mockup's 1280 x 820
    /// centred on the main screen; a saved frame smaller than the minimum grows to it; a larger
    /// one is kept exactly (existing users keep their window); one on no connected screen falls
    /// back to the default, centred; a screen smaller than the default gets a window that fits,
    /// never below the minimum. Fails if the default, the minimum or the saved frame is ignored.
    @Test func initialFrameKeepsSavedFramesAndDefaultsToTheMockup() {
        let main = NSRect(x: 0, y: 25, width: 1728, height: 1092)
        let minimum = NSSize(width: 960, height: 628)
        let defaultSize = NSSize(width: 1280, height: 848)
        func frame(_ saved: NSRect?, screens: [NSRect] = [main], mainVisible: NSRect? = main) -> NSRect {
            ConfigurationWindowController.initialFrame(saved: saved, visibleScreens: screens, mainVisible: mainVisible, minimum: minimum, defaultSize: defaultSize)
        }
        #expect(frame(nil) == NSRect(x: 224, y: 147, width: 1280, height: 848), "default, centred")
        let small = NSRect(x: 100, y: 300, width: 820, height: 560)
        let grown = frame(small)
        #expect(grown.size == minimum && grown.minX == 100 && grown.maxY == small.maxY, "grown to the minimum, top-left kept")
        let large = NSRect(x: 40, y: 60, width: 1500, height: 1000)
        #expect(frame(large) == large, "a larger saved frame is kept")
        let offScreen = NSRect(x: 5000, y: 3000, width: 1100, height: 700)
        #expect(frame(offScreen) == frame(nil), "off-screen: the default, centred")
        let tiny = NSRect(x: 0, y: 0, width: 1024, height: 700)
        let fitted = frame(nil, screens: [tiny], mainVisible: tiny)
        #expect(fitted.width == 1024 && fitted.height == 700, "a small screen gets a window that fits")
        #expect(frame(nil, screens: [], mainVisible: nil).size == defaultSize)
    }

    /// A saved frame from an older build (about 780 wide) grows to the new minimum, keeping its
    /// top-left corner; a bigger one is untouched.
    @Test func smallSavedFramesAreEnlarged() {
        let minimum = NSSize(width: 820, height: 520)
        let old = NSRect(x: 100, y: 300, width: 780, height: 500)
        let grown = ConfigurationWindowController.enlarged(old, toAtLeast: minimum)
        #expect(grown.size == NSSize(width: 820, height: 520))
        #expect(grown.minX == 100 && grown.maxY == old.maxY)
        let big = NSRect(x: 0, y: 0, width: 1200, height: 800)
        #expect(ConfigurationWindowController.enlarged(big, toAtLeast: minimum) == big)
    }

    /// A grown saved frame never extends past the screen's usable area: near the right edge it
    /// moves left, near the bottom up; one that already fits is untouched; one larger than the
    /// screen shrinks to it.
    @Test func grownFramesStayOnScreen() {
        let screen = NSRect(x: 0, y: 25, width: 1440, height: 875)
        let nearRight = NSRect(x: 1300, y: 300, width: 820, height: 520)
        #expect(ConfigurationWindowController.constrained(nearRight, toVisible: screen) == NSRect(x: 620, y: 300, width: 820, height: 520))
        let nearBottom = NSRect(x: 100, y: -40, width: 820, height: 520)
        #expect(ConfigurationWindowController.constrained(nearBottom, toVisible: screen) == NSRect(x: 100, y: 25, width: 820, height: 520))
        let fits = NSRect(x: 100, y: 300, width: 820, height: 520)
        #expect(ConfigurationWindowController.constrained(fits, toVisible: screen) == fits)
        let tooBig = NSRect(x: 100, y: 300, width: 2000, height: 1200)
        #expect(ConfigurationWindowController.constrained(tooBig, toVisible: screen) == screen)
        // On a second display whose origin is not zero.
        let second = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
        #expect(ConfigurationWindowController.constrained(NSRect(x: 3000, y: 900, width: 820, height: 520), toVisible: second)
            == NSRect(x: 2540, y: 560, width: 820, height: 520))
    }

    /// The Terminal command follows the running app's location and quotes it, and uses `ln -sf`
    /// so a second run replaces an old link.
    @Test func terminalCommandFollowsTheBundlePath() {
        #expect(TerminalSettingsSection.command(bundlePath: "/Users/me/Apps/My Beep's.app")
            == "mkdir -p ~/.local/bin && ln -sf '/Users/me/Apps/My Beep'\\''s.app/Contents/MacOS/Beepbar' ~/.local/bin/beepbar")
        #expect(TerminalSettingsSection.command(bundlePath: "/Applications/Beepbar.app").contains("ln -sf '/Applications/Beepbar.app/Contents/MacOS/Beepbar'"))
    }

    /// The symlink command is offered only for a copy in a lasting place. A translocated or
    /// Downloads copy, or one on a read-only volume (a disk image), would leave a link that breaks
    /// (or changes every launch), so Settings asks to move the app first; an app on a writable
    /// external volume is fine. Fails if any check is dropped, or `/Volumes/` is blocked wholesale.
    @Test func terminalCommandIsNotOfferedFromATemporaryLocation() {
        func offered(_ path: String, readOnly: Bool = false) -> String? { TerminalSettingsSection.offeredCommand(bundlePath: path, isOnReadOnlyVolume: readOnly) }
        #expect(offered("/private/var/folders/ab/xyz/AppTranslocation/0A1B-2C3D/d/Beepbar.app") == nil)
        #expect(offered("/Volumes/Beepbar 3.0/Beepbar.app", readOnly: true) == nil)
        #expect(offered("/Users/me/Downloads/Beepbar.app") == nil)
        #expect(offered("/Volumes/External/Applications/BeepBar.app") == TerminalSettingsSection.command(bundlePath: "/Volumes/External/Applications/BeepBar.app"))
        #expect(offered("/Applications/Beepbar.app") == TerminalSettingsSection.command(bundlePath: "/Applications/Beepbar.app"))
        #expect(offered("/Users/me/Applications/Beepbar.app") != nil)
    }

    @Test func lecturesToWatchCount() {
        #expect(RecordingsPresentation.lecturesToWatchCount(summary: nil) == 0)
        #expect(RecordingsPresentation.lecturesToWatchCount(summary: CourseWatchSummary(done: 1, total: 4, remainingMinutes: 1, unknownDurationCount: 0)) == 3)
        #expect(RecordingsPresentation.lecturesToWatchCount(summary: CourseWatchSummary(done: 4, total: 4, remainingMinutes: 0, unknownDurationCount: 0)) == 0)
    }
}

/// The shell in a real (invisible) configuration window: the toolbar title follows the page, and
/// every way back from Settings returns to the previous page.
extension ProbeHostedUI {
@MainActor @Suite(.serialized) struct ShellWindowTests {
    private func open(router: ShellRouter = ShellRouter()) throws -> (ConfigurationWindow, ShellRouter, WeBeepAuthenticationController, URL) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let authentication = WeBeepAuthenticationController(testRootURL: root)
        authentication.setCoursesForTesting((1...12).map { RemoteCourseSummary(id: Int64($0), shortName: "\($0)", displayName: "Corso \($0)", isVisible: true, startDate: nil, endDate: nil) })
        let window = ConfigurationWindowController.makeWindow(authentication: authentication, router: router)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        return (window, router, authentication, root)
    }

    private func settle(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func press(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow) {
        // AppKit offers only the key-down to `performKeyEquivalent`; offering the key-up too would
        // run a ⌘ shortcut twice (two steps back on ⌘[).
        for kind in flags.contains(.command) ? [NSEvent.EventType.keyDown] : [.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            if flags.contains(.command) { _ = window.performKeyEquivalent(with: event) } else { window.sendEvent(event) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    /// Onboarding has its own hidden welcome title. Finish opens a separate Home window;
    /// the onboarding host must not turn into a shell in place.
    @Test func onboardingWelcomeWindowIsReplacedByHome() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let authentication = WeBeepAuthenticationController(testRootURL: root)
        authentication.setNeedsOnboardingForTesting(true)
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        defer { controller.closeForTesting() }
        let onboarding = try #require(controller.currentWindowForTesting)
        #expect(onboarding.title == tr("Benvenuto in BeepBar", "Welcome to BeepBar"))
        #expect(onboarding.titleVisibility == .hidden)
        authentication.setNeedsOnboardingForTesting(false)
        for _ in 0..<600 where controller.currentWindowForTesting === onboarding {
            try await Task.sleep(for: .milliseconds(25))
        }
        let main = try #require(controller.currentWindowForTesting)
        #expect(main !== onboarding)
        #expect(!onboarding.isVisible)
        #expect(main.isVisible)
        #expect(main.title == NSWindow.dockTitle)
        for _ in 0..<600 where main.pageTitle != "Home" {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(main.pageTitle == "Home")
        #expect(main.titleVisibility == .hidden)
    }

    @Test func theWindowTitleFollowsThePage() throws {
        let (window, router, _, root) = try open()
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        #expect(window.pageTitle == "Home")
        // The mockup's Home subtitle: today's date (nothing synced or watched to count here).
        let today = ShellSubtitle.home(date: Date(), lessonsToWatch: nil, newFiles: 0, locale: BeepbarStyle.locale, calendar: .current)
        #expect(window.subtitle == today, "the subtitle says today's date: \(window.subtitle)")
        #expect(window.title == NSWindow.dockTitle)
        #expect(window.titleVisibility == .hidden)
        router.go(.news)
        settle { window.pageTitle == "Novità" }
        #expect(window.pageTitle == "Novità")
    }

    /// The account footer's two controls exist, side by side in the sidebar column. Offscreen,
    /// the glass and the SF Symbols of that footer are not captured by `cacheDisplay`, so the
    /// screenshot cannot show the gear and the chevron; this proves the controls through the
    /// sidebar column's key-view proxies SwiftUI creates for each control (an account menu wider
    /// than 100 pt and the 28 pt gear, same row; the proxies' own y is not the drawn position, so
    /// "at the bottom" is not asserted). The chevron is an image
    /// inside the account control's label and is NOT separately provable offscreen (stated in the
    /// report). Matching on `KeyViewProxy` is deliberate and fragile to a SwiftUI rename: the
    /// failure then says what to re-check.
    @Test func theAccountFooterHasItsMenuAndTheGear() throws {
        let (window, _, _, root) = try open()
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        func views(_ view: NSView, where match: (NSView) -> Bool) -> [NSView] {
            (match(view) ? [view] : []) + view.subviews.flatMap { views($0, where: match) }
        }
        let frameRoot = try #require(window.contentView?.superview)
        // Until the footer's two controls are laid out, rather than a fixed wait.
        settle { views(frameRoot) { String(describing: type(of: $0)) == "KeyViewProxy" && $0.frame.width > 100 }.isEmpty == false }
        let column = try #require(views(frameRoot) { String(describing: type(of: $0)).contains("SidebarStyleContext") }.first,
                                  "the sidebar column hosting view moved: re-check this test")
        let proxies = views(column) { String(describing: type(of: $0)) == "KeyViewProxy" }
        let menu = try #require(proxies.first { $0.frame.width > 100 && abs($0.frame.height - 30) < 2 },
                                "the account menu control is missing from the footer")
        let gear = try #require(proxies.first { abs($0.frame.width - 28) < 2 && abs($0.frame.height - 28) < 2 },
                                "the settings gear is missing from the footer")
        #expect(abs(menu.frame.midY - gear.frame.midY) < 2, "menu and gear share a row")
        #expect(gear.frame.minX > menu.frame.maxX, "the gear sits after the account menu")
    }

    /// The window's own keys come from the shortcut table: ⌘3 Novità, ⌘1 Home, ⌘4 the first
    /// synced course, ⌘[ back, ⌘/ the sheet; ⌘2 the Watchlist (nothing with Recordings off).
    /// Fails if the window stops binding the table's shortcuts or keeps BeepBar 2.x's digits.
    @Test func commandKeysNavigateFromTheTable() throws {
        let (window, router, authentication, root) = try open()
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        let first = try #require(ShellLiveState.groups(authentication).synced.first, "the fixture syncs one course")
        press("3", keyCode: 20, flags: .command, in: window)
        settle { router.page == .news }
        #expect(router.page == .news)
        // ⌘2 opens the Watchlist only while Recordings is on (`MenuCommandPolicy`).
        let showsRecordings = authentication.recordingsIfCreated?.isEnabled ?? false
        press("2", keyCode: 19, flags: .command, in: window)
        settle { router.page == (showsRecordings ? .watchlist : .news) }
        #expect(router.page == (showsRecordings ? .watchlist : .news), "⌘2 is the Watchlist, and nothing without Recordings")
        press("3", keyCode: 20, flags: .command, in: window)
        settle { router.page == .news }
        #expect(router.page == .news)
        press("4", keyCode: 21, flags: .command, in: window)
        settle { router.page == .course(first.id) }
        #expect(router.page == .course(first.id))
        press("[", keyCode: 33, flags: .command, in: window)
        settle { router.page == .news }
        #expect(router.page == .news)
        press("1", keyCode: 18, flags: .command, in: window)
        settle { router.page == .home }
        #expect(router.page == .home)
        press("/", keyCode: 44, flags: .command, in: window)
        settle { router.showsShortcuts }
        #expect(router.showsShortcuts, "⌘/ opens the shortcuts sheet")
    }
}

}
