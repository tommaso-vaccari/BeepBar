import AppKit
import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The window's navigation and the sidebar's account row, as pure decisions: which page each
/// shortcut opens, where "back" from Settings goes, which Recordings destination is shown, and what
/// the account row says. Tests run with the Italian default (`AppLanguage.current` is never
/// switched here).
struct ShellNavigationTests {
    /// The three shortcuts keep their destinations with either Recordings setting.
    @Test(arguments: [false, true]) func numberedShortcutsOpenTheirPages(showsRecordings: Bool) {
        #expect(ShellPage.shortcutTarget(digit: 1, showsRecordings: showsRecordings) == .page(.home))
        #expect(ShellPage.shortcutTarget(digit: 2, showsRecordings: showsRecordings) == .page(.activity))
        #expect(ShellPage.shortcutTarget(digit: 3, showsRecordings: showsRecordings) == (showsRecordings ? .watchlist : nil))
        #expect(ShellPage.shortcutTarget(digit: 4, showsRecordings: showsRecordings) == nil)
    }

    /// The Library contains Activity once, and its badge includes both kinds of pending choice.
    @Test func activityBadgeCountsConflictsAndRemoteChanges() {
        #expect(ShellPage.libraryPages == [.home, .activity])
        #expect(ShellPage.activity.sidebarBadge(conflicts: 2, remoteChanges: 3) == 5)
        #expect(ShellPage.activity.sidebarBadge(conflicts: 0, remoteChanges: 1) == 1)
        #expect(ShellPage.activity.sidebarBadge(conflicts: 0, remoteChanges: 0) == 0)
        #expect(ShellPage.home.sidebarBadge(conflicts: 2, remoteChanges: 3) == 0)
    }

    /// The old Conflicts page identity still leads to the pending choices in Activity.
    @MainActor @Test func oldConflictsPageOpensActivityAtPendingChoices() throws {
        let oldPage = try #require(ShellPage(rawValue: 2))
        let router = ShellRouter()
        router.apply(page: oldPage, section: nil, needsOnboarding: false)
        #expect(router.page == .activity)
        #expect(router.activityScrollRequest?.target == .toResolve)
    }

    /// The menu and Courses banner share the resolution route, which can run twice in Activity.
    @MainActor @Test func resolutionRouteScrollsEveryTime() throws {
        let router = ShellRouter()
        router.go(.resolveActivity)
        let first = try #require(router.activityScrollRequest)
        #expect(router.page == .activity && first.target == .toResolve)
        router.go(.resolveActivity)
        #expect(router.page == .activity && router.activityScrollRequest?.target == .toResolve)
        #expect(router.activityScrollRequest != first)
        router.go(.activity)
        #expect(router.activityScrollRequest == nil)
    }

    /// Guards "Recordings hidden when disabled": the Watchlist shortcut does nothing without the
    /// feature, and a stale Recordings route shows Courses.
    @Test func recordingsAreHiddenWhenDisabled() {
        #expect(ShellPage.shown(.recordings, showsRecordings: false) == .home)
        #expect(ShellPage.shown(.recordings, showsRecordings: true) == .recordings)
        #expect(ShellPage.shown(.settings, showsRecordings: false) == .settings)
    }

    @Test func settingsRemembersWhereItCameFrom() {
        #expect(ShellRouter.transition(from: .activity, before: nil, to: .settings) == (.settings, .activity))
        // Asking for Settings again (⌘, or the account menu) keeps the page to return to.
        #expect(ShellRouter.transition(from: .settings, before: .activity, to: .settings) == (.settings, .activity))
        #expect(ShellRouter.pageAfterSettings(before: .resolveActivity, showsRecordings: true) == .activity)
        #expect(ShellRouter.pageAfterSettings(before: nil, showsRecordings: true) == .home)
        // Recordings turned off inside Settings: back goes to Courses, not a vanished page.
        #expect(ShellRouter.pageAfterSettings(before: .recordings, showsRecordings: false) == .home)
    }

    @MainActor @Test func routerBackFromSettingsAndReset() {
        let router = ShellRouter()
        router.go(.activity)
        router.go(.settings, section: .account)
        #expect(router.page == .settings && router.settingsSection == .account)
        router.go(.settings)
        router.closeSettings(showsRecordings: false)
        #expect(router.page == .activity && router.pageBeforeSettings == nil)
        // Not in Settings: back does nothing.
        router.closeSettings(showsRecordings: false)
        #expect(router.page == .activity)
        router.go(.settings)
        router.reset()
        #expect(router.page == .home && router.settingsSection == .general && router.pageBeforeSettings == nil)
    }

    /// Opening Settings with the sidebar collapsed (⌘, , "Open Settings", the gear) shows the
    /// section list with it: General without the list would hide where the user is. Other pages
    /// leave a collapsed sidebar alone.
    @MainActor @Test func openingSettingsRevealsTheCollapsedSidebar() {
        let router = ShellRouter()
        router.columnVisibility = .detailOnly
        router.go(.activity)
        #expect(router.columnVisibility == .detailOnly)
        router.go(.settings)
        #expect(router.columnVisibility == .all)
        router.reset()
        router.columnVisibility = .detailOnly
        router.apply(page: .settings, section: .general, needsOnboarding: false)
        #expect(router.columnVisibility == .all)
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
        #expect(text(try at(2026, 1, 2, 9, 5), italian) == "2 gen, 09:05")
        // An earlier year: day, month and year, no time.
        let lastYear = text(try at(2025, 11, 30, 10, 30), italian)
        #expect(lastYear == "30 nov 2025", "got \(lastYear)")
        // The locale decides the wording.
        let inEnglish = text(try at(2026, 11, 29, 10, 30), english)
        #expect(inEnglish.contains("Nov") && inEnglish.contains("29") && !inEnglish.contains("2026"), "got \(inEnglish)")
        #expect(text(try at(2025, 11, 30, 10, 30), english).contains("2025"))
    }

    @Test func sidebarTooltipsNameTheBoundShortcut() throws {
        for page in ShellPage.libraryPages {
            let digit = try #require(page.shortcutDigit)
            #expect(ShellPage.shortcutTarget(digit: digit, showsRecordings: false) == .page(page))
            #expect(page.sidebarHelp == "\(page.title) (⌘\(digit))")
        }
        #expect(ShellPage.home.sidebarHelp == "Corsi (⌘1)")
    }

    @Test func settingsSectionsFollowTheUniversity() {
        #expect(SettingsSection.visible(isPolimi: true).map(\.rawValue) == ["general", "sync", "recordings", "notifications", "account", "privacy", "terminal"])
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
        #expect(AccountPresentation.showsSignOut(hasStoredCredential: true))
        #expect(!AccountPresentation.showsSignOut(hasStoredCredential: false))
        #expect(AccountPresentation.signOutDisabled(isSyncActive: true, isLoadingCourses: false, isVerifying: false, isAuthenticating: false))
        #expect(!AccountPresentation.signOutDisabled(isSyncActive: false, isLoadingCourses: false, isVerifying: false, isAuthenticating: false))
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

    /// What `ShellRouter.apply(page:section:needsOnboarding:)` does with a request to show the
    /// window: a named section is selected, a request without one keeps the section, onboarding
    /// ignores it. It does NOT cover the callers (`show` and the menu bar's `.openSettings`, which
    /// would need the shared, visible window): dropping `section:` there is not caught here.
    @MainActor @Test func applyRoutesTheRequestedPageAndSection() {
        let router = ShellRouter()
        router.settingsSection = .account
        router.apply(page: .settings, section: .general, needsOnboarding: false)
        #expect(router.page == .settings && router.settingsSection == .general)
        router.settingsSection = .privacy
        router.apply(page: .resolveActivity, section: nil, needsOnboarding: false)
        #expect(router.page == .activity && router.settingsSection == .privacy)
        let onboarding = ShellRouter()
        onboarding.apply(page: .settings, section: .general, needsOnboarding: true)
        #expect(onboarding.page == .home, "onboarding shows onboarding, whatever was asked")
    }

    /// While onboarding the window is titled with the app's name, never "Corsi".
    @Test func onboardingIsNotTitledCorsi() {
        #expect(ShellRouter.windowTitle(page: .home, section: .general, isPolimi: false, showsRecordings: false, needsOnboarding: true) == "BeepBar")
        #expect(ShellRouter.windowTitle(page: .home, section: .general, isPolimi: false, showsRecordings: false) == "Corsi")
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
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func press(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            if flags.contains(.command) { _ = window.performKeyEquivalent(with: event) } else { window.sendEvent(event) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    /// The window opened for onboarding is not titled "Corsi", at first open and after the page
    /// change that follows onboarding it is.
    @Test func theOnboardingWindowIsNotTitledCorsi() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let authentication = WeBeepAuthenticationController(testRootURL: root)
        authentication.setNeedsOnboardingForTesting(true)
        let window = ConfigurationWindowController.makeWindow(authentication: authentication, router: ShellRouter())
        defer { window.close() }
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        #expect(window.title == "BeepBar")
        #expect(window.title != "Corsi")
        authentication.setNeedsOnboardingForTesting(false)
        settle { window.title == "Corsi" }
        #expect(window.title == "Corsi", "after onboarding the window carries the page's title")
    }

    @Test func theWindowTitleFollowsThePage() throws {
        let (window, router, _, root) = try open()
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        // At first open, before any page change: the page's title and its subtitle, not the app name.
        #expect(window.title == "Corsi")
        #expect(window.subtitle.hasPrefix("1 su 12 corsi sincronizzati"), "the subtitle counts the syncing courses: \(window.subtitle)")
        #expect(window.toolbar != nil, "the hosted window needs a real toolbar for the title, items and search")
        #expect(window.toolbarStyle == .unified)
        router.go(.activity)
        settle { window.title == "Attività" }
        #expect(window.title == "Attività")
        router.go(.settings, section: .account)
        settle { window.title == "Account" }
        #expect(window.title == "Account")
    }

    /// The account footer's two controls exist, side by side in the sidebar column. Offscreen,
    /// the glass and the SF Symbols of that footer are not captured by `cacheDisplay`, so the
    /// screenshot cannot show the gear and the chevron; this proves the controls through the
    /// sidebar column's key-view proxies SwiftUI creates for each control (an account menu wider
    /// than 100 pt and the 30 pt gear, same row; the proxies' own y is not the drawn position, so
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
        let gear = try #require(proxies.first { abs($0.frame.width - 30) < 2 && abs($0.frame.height - 30) < 2 },
                                "the settings gear is missing from the footer")
        #expect(abs(menu.frame.midY - gear.frame.midY) < 2, "menu and gear share a row")
        #expect(gear.frame.minX > menu.frame.maxX, "the gear sits after the account menu")
    }

    /// Esc in Settings goes back to the page the user was on; ⌘[ does too, and ⌘, from the page
    /// opens Settings without a second press undoing it.
    @Test func escapeAndCommandBracketLeaveSettings() throws {
        let (window, router, _, root) = try open()
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        router.go(.activity)
        press(",", keyCode: 43, flags: .command, in: window)
        settle { router.page == .settings }
        #expect(router.page == .settings)
        press(",", keyCode: 43, flags: .command, in: window)
        #expect(router.page == .settings, "a second ⌘, must not toggle")
        press("\u{1b}", keyCode: 53, in: window)
        settle { router.page == .activity }
        #expect(router.page == .activity)
        router.go(.settings)
        settle { router.page == .settings }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        press("[", keyCode: 33, flags: .command, in: window)
        settle { router.page == .activity }
        #expect(router.page == .activity)
        press("1", keyCode: 18, flags: .command, in: window)
        settle { router.page == .home }
        #expect(router.page == .home)
        press("2", keyCode: 19, flags: .command, in: window)
        settle { router.page == .activity }
        #expect(router.page == .activity)
    }
}
