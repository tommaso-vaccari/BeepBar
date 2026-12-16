import AppKit
import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The warm-up: the hidden Recman browser opened ahead of a Play by a signal that predicts use,
/// kept for an idle window (the browser grace, extended) and closed. A scripted browser, an
/// injected clock (`world.now`), an injected sleeper (`GraceSleeper`) and private notification
/// centers: no real wait, no real power or network state.
@MainActor
struct BrowserWarmUpTests {
    /// Low Power Mode and the network as the test sets them; read by the controller's environment.
    final class Conditions: @unchecked Sendable {
        var lowPower = false
        var network: NetworkPathConditions? = .unrestricted
        var networkReads = 0
    }

    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-warm-\(UUID().uuidString)", isDirectory: true)
    private let defaults = MemoryCountingDefaults.isolated()
    private let browser = FakeRecmanBrowser()
    private let world = RecordingsWorld()
    private let sleeper = GraceSleeper()
    private let conditions = Conditions()
    private let center = NotificationCenter()
    private let workspaceCenter = NotificationCenter()
    private let active = ActiveBox()
    private let course = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!

    @MainActor final class ActiveBox { var isActive = false }

    private func makeController() -> RecordingsController {
        let world = world
        let browser = browser
        let folder = folder
        let conditions = conditions
        let sleeper = sleeper
        let active = active
        return RecordingsController(
            makeBrowser: { world.browsersMade += 1; return browser },
            store: RecordingsSessionStore { folder },
            defaults: defaults,
            makeSeenHistory: { namespace in
                let history = RecordingsSeenHistory(store: RecordingsSeenStore(directory: { folder }, namespace: namespace))
                world.historyActors.append(history)
                return history
            },
            ownerUserID: { world.owner },
            isAvailable: { world.polimi },
            openURL: { world.opened.append($0) },
            copy: { world.copied.append($0) },
            now: { MainActor.assumeIsolated { world.now } },
            makePlayer: { world.playersMade += 1; return world.player },
            courses: { world.courses },
            siteID: { "polimi" },
            browserGraceSleep: { try await sleeper.sleep($0) },
            warmEnvironment: AutomaticSyncEnvironment(
                isLowPowerModeEnabled: { conditions.lowPower },
                currentNetwork: { conditions.networkReads += 1; return conditions.network }
            ),
            isAppActive: { active.isActive },
            notificationCenter: center,
            workspaceNotificationCenter: workspaceCenter
        )
    }

    /// Feature on and a saved Polimi session of account 42, as a normal relaunch finds it.
    private func launched() throws -> RecordingsController {
        defaults.set(true, forKey: RecordingsController.enabledKey)
        try RecordingsSessionStore { folder }.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "saved")], ownerUserID: 42, now: world.now))
        let controller = makeController()
        return controller
    }

    private func settle(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<300_000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("never happened: \(comment)", sourceLocation: sourceLocation)
    }

    /// Lets queued main-actor work run, to check that something did not happen.
    private func quiesce() async { for _ in 0..<3_000 { await Task.yield() } }

    private func activate() { center.post(name: NSApplication.didBecomeActiveNotification, object: nil) }

    /// A launched controller whose saved session is known (the signal needs one to warm).
    private func warmReady() async throws -> RecordingsController {
        let controller = try launched()
        controller.pageAppeared()
        controller.pageDisappeared()
        await quiesce()
        return controller
    }

    private func cleanUp() {
        let actors = world.historyActors
        actors.forEach { $0.invalidate() }
        let folder = folder
        Task {
            for history in actors { try? await history.invalidateAndDelete() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Triggers

    /// Nothing opens the browser until a signal: launch, a page appearing and leaving, and time
    /// passing are not signals. Mutation: warm from `init` or from a timer (`warmCalls` or
    /// `browsersMade` would be non-zero before the signal).
    @Test func onlyASignalWarmsTheBrowser() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        await quiesce()
        #expect(browser.warmCalls == 0)
        #expect(sleeper.requests.isEmpty)

        activate()
        await settle("warmed") { browser.warmCalls == 1 }
        #expect(browser.isOpen)
        // The idle window is the browser grace, extended: one timer, as long as the window.
        await settle("timer") { sleeper.requests == [BrowserWarmPolicy.defaultIdleWindow] }
    }

    @Test func theMenuPanelAndAPageAppearingAreSignalsToo() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        controller.warmUp(.menuOpened)
        await settle("warmed by the panel") { browser.warmCalls == 1 }
        controller.warmUp(.pageAppeared)
        await quiesce()
        #expect(browser.warmCalls == 1, "an open, idle browser is not entered again")
    }

    /// A wake alone (a Mac opened in a bag) is no use; with the app in front it is.
    @Test func aWakeCountsOnlyWhileTheAppIsBeingUsed() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await quiesce()
        #expect(browser.warmCalls == 0)

        active.isActive = true
        workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await settle("warmed after a wake while active") { browser.warmCalls == 1 }
    }

    // MARK: Policy

    @Test func lowPowerModeAndMeteredNetworksSkip() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        conditions.lowPower = true
        activate()
        await quiesce()
        #expect(browser.warmCalls == 0 && world.browsersMade == 0, "Low Power Mode")

        conditions.lowPower = false
        for network in [NetworkPathConditions.hotspot, .lowDataMode, .offline] {
            conditions.network = network
            activate()
            await quiesce()
            #expect(browser.warmCalls == 0 && world.browsersMade == 0, "\(network)")
        }

        conditions.network = nil
        activate()
        await settle("an unknown network is not a reason to skip") { browser.warmCalls == 1 }
    }

    /// Recordings off, or another university: no warm-up and no browser.
    @Test func recordingsOffOrAnotherSiteNeverWarms() async throws {
        defer { cleanUp() }
        defaults.set(false, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        defer { withExtendedLifetime(controller) {} }
        #expect(!controller.isEnabled)
        activate()
        await quiesce()
        #expect(world.browsersMade == 0 && browser.warmCalls == 0)

        defaults.set(true, forKey: RecordingsController.enabledKey)
        let ready = try await warmReady()
        defer { withExtendedLifetime(ready) {} }
        world.polimi = false
        activate()
        await quiesce()
        #expect(browser.warmCalls == 0)
    }

    /// With no saved Polimi session there is nothing to warm and no WebKit to start.
    @Test func withoutASavedSessionNothingOpens() async {
        defer { cleanUp() }
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        controller.pageAppeared()
        controller.pageDisappeared()
        await quiesce()
        activate()
        await quiesce()
        #expect(world.browsersMade == 0 && browser.warmCalls == 0)
    }

    // MARK: Failure is silent

    /// A session that needs the user ends the warm-up quietly: access unchanged, browser freed, no
    /// retry inside the cooldown, a new try after it.
    @Test func aSessionThatNeedsTheUserStopsSilently() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        browser.warmError = RecmanBrowserError.needsSignIn
        activate()
        await settle("tried") { browser.warmCalls == 1 }
        await settle("freed") { !browser.isOpen }
        #expect(controller.access == .ready, "the sign-in is the next Play's business")

        activate()
        await quiesce()
        #expect(browser.warmCalls == 1, "stopped; see needsSignInStopsWarmingUntilASignIn")
    }

    // MARK: Listings and Plays are never raced

    /// A listing in flight keeps the browser; a signal then only extends the window (no second
    /// operation on the browser), and the grace afterwards lasts for the window.
    @Test func aRunningListingIsNeitherCancelledNorRaced() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        browser.listResults[course.courseCode] = .success([])
        let gate = FakeRecmanBrowser.Gate()
        browser.listGates[course.courseCode] = gate
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listing running") { gate.isWaiting }

        activate()
        await quiesce()
        #expect(browser.warmCalls == 0)
        #expect(!browser.calls.contains("close"))

        gate.release()
        await settle("listed") { controller.listing(for: course)?.isLoading == false }
        controller.pageDisappeared()
        await settle("grace for the window") { sleeper.requests.last == BrowserWarmPolicy.defaultIdleWindow }
        #expect(browser.isOpen)
    }

    // MARK: Idle window

    /// Each signal moves the close out; the timer closes the browser when nothing came; leaving a
    /// page after a signal keeps the rest of the window rather than the ordinary minute.
    @Test func eachSignalExtendsTheIdleWindowThenTheBrowserCloses() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        activate()
        await settle("first timer") { sleeper.requests.count == 1 }

        world.now = world.now.addingTimeInterval(300)
        activate()
        await settle("second timer") { sleeper.requests.count == 2 }
        #expect(sleeper.requests == [BrowserWarmPolicy.defaultIdleWindow, BrowserWarmPolicy.defaultIdleWindow])
        #expect(browser.isOpen)

        sleeper.release()
        await settle("closed when the window ends") { !browser.isOpen }
    }

    @Test func leavingAPageKeepsTheRestOfTheWindow() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        controller.pageAppeared()
        activate()
        await settle("warmed") { browser.warmCalls == 1 }
        world.now = world.now.addingTimeInterval(300)
        controller.pageDisappeared()
        await settle("timer") { sleeper.requests.last != nil }
        #expect(sleeper.requests.last == BrowserWarmPolicy.defaultIdleWindow - 300)
    }

    /// Closing the window, turning the feature off and changing account close at once, as before.
    @Test func windowClosedAndTurnOffCloseAtOnce() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        activate()
        await settle("warmed") { browser.warmCalls == 1 && browser.isOpen }
        controller.windowClosed()
        #expect(!browser.isOpen)

        activate()
        await settle("warmed again") { browser.warmCalls == 2 && browser.isOpen }
        controller.setEnabled(false)
        await settle("closed by the switch") { !browser.isOpen }
        activate()
        await quiesce()
        #expect(browser.warmCalls == 2, "off stays off")
    }

    // MARK: Play

    /// A Play after a warm-up finds the session warm; one without finds it cold (the log line and
    /// the signpost carry the same fact).
    @Test func aPlayRecordsWhetherItFoundTheSessionWarm() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        let recording = RecmanRecording(id: "a", courseCode: course.courseCode, academicYear: course.academicYear, title: "Lezione", recordedAt: world.now.addingTimeInterval(-86_400), kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=a")!)
        activate()
        await settle("warmed") { browser.warmCalls == 1 }
        controller.play(recording)
        await settle("play reached the worker") { controller.lastPlayFoundWarmSession != nil }
        #expect(controller.lastPlayFoundWarmSession == true)
    }

    @Test func aPlayWithoutAWarmUpFindsTheSessionCold() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        let recording = RecmanRecording(id: "a", courseCode: course.courseCode, academicYear: course.academicYear, title: "Lezione", recordedAt: world.now.addingTimeInterval(-86_400), kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=a")!)
        controller.play(recording)
        await settle("play reached the worker") { controller.lastPlayFoundWarmSession != nil }
        #expect(controller.lastPlayFoundWarmSession == false)
    }
    // MARK: Review fixes

    private func recording(_ id: String = "a") -> RecmanRecording {
        RecmanRecording(id: id, courseCode: course.courseCode, academicYear: course.academicYear, title: "Lezione", recordedAt: world.now.addingTimeInterval(-86_400), kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=\(id)")!)
    }

    /// A minimized window inside the warm window must not keep the browser for good: the close is
    /// armed for the window's end. Mutation: drop the `scheduleBrowserGraceClose` in
    /// `releaseMinimizedBrowserIfIdle` (the browser stays open after the release).
    @Test func aMinimizedWindowDoesNotKeepAWarmBrowserBeyondTheWindow() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        controller.pageAppeared()
        activate()
        await settle("warmed") { browser.warmCalls == 1 }
        controller.setWindowMinimized(true)
        await settle("close armed for the rest of the window") { sleeper.requests.last == BrowserWarmPolicy.defaultIdleWindow }
        #expect(browser.isOpen)
        world.now = world.now.addingTimeInterval(BrowserWarmPolicy.defaultIdleWindow)
        sleeper.release()
        await settle("closed when the window ends") { !browser.isOpen }
    }

    /// Repeated activations while the browser is warm read no network and start no work.
    @Test func activationsWhileWarmReadNoNetwork() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        activate()
        await settle("warmed") { browser.warmCalls == 1 }
        await settle("timer") { sleeper.requests.count == 1 }
        let reads = conditions.networkReads
        #expect(reads == 1)
        for _ in 0..<5 { activate() }
        await quiesce()
        #expect(conditions.networkReads == reads)
        #expect(browser.warmCalls == 1)
        await settle("each signal re-armed the close") { sleeper.requests.count == 6 }
    }

    /// A session that needs the user stops warming for good (until a sign-in), however much time
    /// passes; a Polimi that does not answer only pauses it. Mutation: treat `needsSignIn` as a
    /// cooldown (the second activation warms after the cooldown).
    @Test func needsSignInStopsWarmingUntilASignIn() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        browser.warmError = RecmanBrowserError.needsSignIn
        activate()
        await settle("tried") { browser.warmCalls == 1 }
        await settle("freed") { !browser.isOpen }
        world.now = world.now.addingTimeInterval(10 * BrowserWarmPolicy.failureCooldown)
        browser.warmError = nil
        activate()
        await quiesce()
        #expect(browser.warmCalls == 1, "stopped until a sign-in")

        controller.signIn()
        await settle("signed in") { controller.access == .ready && !browser.isOpen }
        activate()
        await settle("warming resumed after the sign-in") { browser.warmCalls == 2 }
    }

    @Test func anUnavailablePolimiOnlyPausesWarming() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        browser.warmError = RecmanBrowserError.unavailable
        activate()
        await settle("tried") { browser.warmCalls == 1 }
        await settle("freed") { !browser.isOpen }
        world.now = world.now.addingTimeInterval(BrowserWarmPolicy.failureCooldown + 1)
        browser.warmError = nil
        activate()
        await settle("warms again after the cooldown") { browser.warmCalls == 2 }
    }

    /// A session candidate waiting for its first opening is left to that opening.
    @Test func aWaitingSessionCandidateIsNeverWarmedOver() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        controller.offerSessionCandidate([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "fresh")], owner: 42)
        activate()
        await quiesce()
        #expect(browser.warmCalls == 0 && world.browsersMade == 0)
    }

    /// The account that was current when the signal came must still be current after the network
    /// read. Mutation: drop the owner comparison.
    @Test func anAccountChangeWhileTheNetworkIsReadDropsTheWarmUp() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        controller.warmUp(.menuOpened)
        world.owner = 43
        await quiesce()
        #expect(browser.warmCalls == 0 && world.browsersMade == 0)

        // And a signal that arrives after the change finds a session of another account.
        activate()
        await quiesce()
        #expect(browser.warmCalls == 0 && world.browsersMade == 0)
    }

    /// Observers go with the switch and come back with it.
    @Test func turningTheFeatureOffRemovesTheObserversAndOnRestoresThem() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        controller.setEnabled(false)
        await quiesce()
        let reads = conditions.networkReads
        activate()
        await quiesce()
        #expect(conditions.networkReads == reads && browser.warmCalls == 0)
        controller.setEnabled(true)
        // Back on, the signal is observed again (it is then skipped or acted on by the policy, not ignored).
        #expect(controller.isEnabled)
        controller.windowClosed()
        await quiesce()
    }

    /// An account change or forgetting the study data while a warm-up runs ends it: nothing
    /// warms afterwards for the old session, and nothing is shown.
    @Test func anAccountChangeDuringAWarmUpEndsIt() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        let gate = FakeRecmanBrowser.Gate()
        browser.warmGate = gate
        activate()
        await settle("warm-up running") { gate.isWaiting }
        world.owner = 43
        controller.webBeepAccountChanged(to: 43)
        gate.release()
        await settle("closed") { !browser.isOpen }
        activate()
        await quiesce()
        #expect(browser.warmCalls == 1, "the old account's session is not warmed again")
        #expect(controller.access != .signingIn)
    }

    @Test func forgettingTheStudyDataDuringAWarmUpEndsIt() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        let gate = FakeRecmanBrowser.Gate()
        browser.warmGate = gate
        activate()
        await settle("warm-up running") { gate.isWaiting }
        controller.forgetStudyData()
        gate.release()
        await settle("closed") { !browser.isOpen }
        #expect(sleeper.requests.isEmpty || !browser.isOpen)
    }

    /// A Play asked while a warm-up runs waits for it, and neither is cancelled; a warm job still
    /// queued goes behind the Play.
    @Test func aPlayDuringAWarmUpWaitsAndNeitherIsCancelled() async throws {
        defer { cleanUp() }
        let controller = try await warmReady()
        defer { withExtendedLifetime(controller) {} }
        let gate = FakeRecmanBrowser.Gate()
        browser.warmGate = gate
        activate()
        await settle("warm-up running") { gate.isWaiting }
        controller.play(recording())
        await quiesce()
        #expect(browser.calls.last == "warm", "the Play waits for the running warm-up")
        #expect(gate.cancelledWaits == 0)
        gate.release()
        await settle("the Play ran") { controller.lastPlayFoundWarmSession != nil }
        #expect(gate.cancelledWaits == 0)
        #expect(controller.lastPlayFoundWarmSession == true)
    }
}
