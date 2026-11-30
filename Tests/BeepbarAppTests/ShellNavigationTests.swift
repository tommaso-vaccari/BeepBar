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
    @Test func numberedShortcutsOpenTheirPages() {
        #expect(ShellPage.shortcutTarget(digit: 1, showsRecordings: false) == .page(.home))
        #expect(ShellPage.shortcutTarget(digit: 2, showsRecordings: false) == .page(.activity))
        #expect(ShellPage.shortcutTarget(digit: 3, showsRecordings: false) == .page(.conflicts))
        #expect(ShellPage.shortcutTarget(digit: 4, showsRecordings: true) == .watchlist)
        #expect(ShellPage.shortcutTarget(digit: 5, showsRecordings: true) == nil)
    }

    /// Guards "Recordings hidden when disabled": the Watchlist shortcut does nothing without the
    /// feature, and a stale Recordings route shows Courses.
    @Test func recordingsAreHiddenWhenDisabled() {
        #expect(ShellPage.shortcutTarget(digit: 4, showsRecordings: false) == nil)
        #expect(ShellPage.shown(.recordings, showsRecordings: false) == .home)
        #expect(ShellPage.shown(.recordings, showsRecordings: true) == .recordings)
        #expect(ShellPage.shown(.settings, showsRecordings: false) == .settings)
        #expect(ShellPage.libraryPages == [.home, .activity, .conflicts])
    }

    @Test func settingsRemembersWhereItCameFrom() {
        #expect(ShellRouter.transition(from: .activity, before: nil, to: .settings) == (.settings, .activity))
        // Asking for Settings again (⌘, or the account menu) keeps the page to return to.
        #expect(ShellRouter.transition(from: .settings, before: .activity, to: .settings) == (.settings, .activity))
        #expect(ShellRouter.transition(from: .settings, before: .activity, to: .conflicts) == (.conflicts, nil))
        #expect(ShellRouter.pageAfterSettings(before: .conflicts, showsRecordings: true) == .conflicts)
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

    @Test func accountMenuMirrorsSettings() {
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

    /// "Open Settings" from the menu bar lands on General (the folder control), not on whatever
    /// section was last open; a request without a section keeps the section; onboarding ignores
    /// the request. Fails if `show` stops passing the section through to `router.go`.
    @MainActor @Test func openSettingsRequestLandsOnTheNamedSection() {
        let router = ShellRouter()
        router.settingsSection = .account
        router.apply(page: .settings, section: .general, needsOnboarding: false)
        #expect(router.page == .settings && router.settingsSection == .general)
        router.settingsSection = .privacy
        router.apply(page: .conflicts, section: nil, needsOnboarding: false)
        #expect(router.page == .conflicts && router.settingsSection == .privacy)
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
        press("3", keyCode: 20, flags: .command, in: window)
        settle { router.page == .conflicts }
        #expect(router.page == .conflicts)
    }
}
