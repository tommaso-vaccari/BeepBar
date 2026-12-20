import AppKit
import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// A lecture prepared ahead of its Play (`RecordingsController.lectureIntent`): the intent
/// signals, the quiet `.prepare` job, its limits (one at a time, time to live, rate limit, gating,
/// account scope) and the Play that uses it. A scripted browser, a fake player, an injected clock
/// (`world.now`) and an injected sleeper: no real wait, no real power or network state.
@MainActor
struct PlaybackPrepareTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-prepare-\(UUID().uuidString)", isDirectory: true)
    private let defaults = MemoryCountingDefaults.isolated()
    private let browser = FakeRecmanBrowser()
    private let world = RecordingsWorld()
    /// The pointer's dwell, and (`sleeper`) the time to live: told apart by their length, so releasing one never releases the other.
    private let dwell = GraceSleeper()
    private let sleeper = GraceSleeper()
    private let graceSleeper = GraceSleeper()
    private let conditions = BrowserWarmUpTests.Conditions()
    private let center = NotificationCenter()
    private let workspaceCenter = NotificationCenter()
    private let course = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!

    private func makeController() -> RecordingsController {
        let world = world
        let browser = browser
        let folder = folder
        let conditions = conditions
        let sleeper = sleeper
        let dwell = dwell
        let graceSleeper = graceSleeper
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
            browserGraceSleep: { try await graceSleeper.sleep($0) },
            warmEnvironment: AutomaticSyncEnvironment(
                isLowPowerModeEnabled: { conditions.lowPower },
                currentNetwork: { conditions.network }
            ),
            isAppActive: { true },
            notificationCenter: center,
            workspaceNotificationCenter: workspaceCenter,
            prepareSleep: { seconds in
                if seconds == PlaybackPreparePolicy.defaultDwell { try await dwell.sleep(seconds) } else { try await sleeper.sleep(seconds) }
            }
        )
    }

    /// Feature on and a saved Polimi session of account 42, with the browser open (a Recordings page showed).
    private func launched() async throws -> RecordingsController {
        defaults.set(true, forKey: RecordingsController.enabledKey)
        try RecordingsSessionStore { folder }.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "saved")], ownerUserID: 42, now: world.now))
        let controller = makeController()
        controller.pageAppeared()
        controller.pageDisappeared()
        await quiesce()
        return controller
    }

    private func settle(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<300_000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("never happened: \(comment)", sourceLocation: sourceLocation)
    }

    private func quiesce() async { for _ in 0..<3_000 { await Task.yield() } }

    private func cleanUp() {
        let actors = world.historyActors
        actors.forEach { $0.invalidate() }
        let folder = folder
        Task {
            for history in actors { try? await history.invalidateAndDelete() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func recording(_ id: String) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: course.courseCode, academicYear: course.academicYear, title: "Lezione", recordedAt: world.now.addingTimeInterval(-86_400), kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=\(id)")!)
    }

    private func stream(_ id: String) -> RecordingStream {
        RecordingStream(url: URL(string: "https://nfg1wss.webex.com/nbr/\(id)/hls.m3u8")!, title: nil, duration: 6_000, player: URL(string: "https://polimi.webex.com/webappng/sites/polimi/recording/playback/\(id)")!)
    }

    /// The hover's wait, released: the intent counts as the pointer having rested.
    private func rest(on recording: RecmanRecording, _ controller: RecordingsController) async {
        let waits = dwell.requests.count
        controller.lectureHovered(recording, hovering: true)
        await settle("the dwell was asked for") { dwell.requests.count == waits + 1 }
        dwell.release()
    }

    // MARK: Intent

    @Test func aPointerThatLeavesBeforeTheDwellPreparesNothing() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        controller.lectureHovered(recording("a"), hovering: true)
        await settle("dwell") { dwell.requests.count == 1 }
        controller.lectureHovered(nil, hovering: false)
        dwell.release()
        await quiesce()
        #expect(browser.prepareCalls.isEmpty && controller.preparesStarted == 0, "scrolling past a row prepared it")
        #expect(world.browsersMade == 0)
    }

    @Test func aRestingPointerPreparesTheLectureWithoutPlayingOrMarkingIt() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        let lecture = recording("a")
        await rest(on: lecture, controller)
        await settle("prepared") { world.player.prepared.count == 1 }
        #expect(browser.prepareCalls == ["a"])
        #expect(world.player.prepared.first?.url == stream("a").url)
        #expect(world.player.prepared.first?.recordingID == "a")
        #expect(controller.isPrepared(lecture))
        // Not a Play: nothing opened, played, copied or acknowledged, no stream or link asked for.
        await quiesce()
        #expect(world.player.plays.isEmpty && !world.player.isOpen)
        #expect(world.opened.isEmpty && world.copied.isEmpty)
        #expect(browser.streamCalls.isEmpty && browser.playCalls.isEmpty)
        #expect(controller.openingProblem == nil)
        #expect(world.historyAcknowledgementsStarted == 0, "a prepare acknowledged the lecture")
    }

    @Test func theLecturePageIsAnIntentWithNoDwell() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 }
        #expect(dwell.requests.isEmpty, "the page waited for a dwell")
    }

    // MARK: Using it

    @Test func aPlayOfThePreparedLectureUsesItWithoutAnotherLookup() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 }
        controller.play(recording("a"))
        await settle("played") { world.player.plays.count == 1 }
        #expect(world.player.plays[0].url == stream("a").url)
        #expect(browser.streamCalls.isEmpty, "the Play asked for the stream again")
        #expect(browser.playCalls.isEmpty)
        #expect(browser.prepareCalls == ["a"])
        #expect(!controller.isPrepared(recording("a")), "a used preparation is spent")
    }

    @Test func aPlayJoinsThePrepareInFlightInsteadOfRestartingIt() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        let gate = FakeRecmanBrowser.Gate()
        browser.prepareGates["a"] = gate
        browser.prepareResults["a"] = .success(stream("a"))
        controller.lecturePageAppeared(recording("a"))
        await settle("looking up") { gate.isWaiting }
        controller.play(recording("a"))
        await quiesce()
        #expect(world.player.plays.isEmpty, "the Play did not wait for the preparation")
        gate.release()
        await settle("played") { world.player.plays.count == 1 }
        #expect(browser.prepareCalls == ["a"] && browser.streamCalls.isEmpty, "the lookup restarted")
        #expect(world.player.plays[0].url == stream("a").url)
    }

    @Test func aPlayOfAnotherLectureStopsThePrepareAndLooksUpItsOwn() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        let gate = FakeRecmanBrowser.Gate()
        browser.prepareGates["a"] = gate
        browser.prepareResults["a"] = .success(stream("a"))
        browser.streamResults["b"] = [.success(stream("b"))]
        controller.lecturePageAppeared(recording("a"))
        await settle("looking up") { gate.isWaiting }
        controller.play(recording("b"))
        await settle("played") { world.player.plays.count == 1 }
        #expect(world.player.plays[0].url == stream("b").url)
        #expect(browser.streamCalls == ["stream b"])
        gate.release()
        await quiesce()
        #expect(world.player.prepared.isEmpty && !controller.isPrepared(recording("a")), "a late answer prepared a replaced lecture")
    }

    @Test func aPlayOfAnotherLectureDropsWhatWasPrepared() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        browser.streamResults["b"] = [.success(stream("b"))]
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 }
        controller.play(recording("b"))
        await settle("played") { world.player.plays.count == 1 }
        #expect(browser.streamCalls == ["stream b"])
        #expect(!controller.isPrepared(recording("a")))
    }

    // MARK: Limits

    @Test func onlyOneLectureIsHeldAtATimeAndHoversAreRateLimited() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        browser.prepareResults["b"] = .success(stream("b"))
        await rest(on: recording("a"), controller)
        await settle("prepared a") { world.player.prepared.count == 1 }
        // Another lecture straight away: inside the minimum interval, so nothing.
        await rest(on: recording("b"), controller)
        await quiesce()
        #expect(browser.prepareCalls == ["a"], "hovering many rows hammered Webex")
        world.now = world.now.addingTimeInterval(PlaybackPreparePolicy.defaultMinimumInterval)
        await rest(on: recording("b"), controller)
        await settle("prepared b") { world.player.prepared.count == 2 }
        #expect(controller.isPrepared(recording("b")) && !controller.isPrepared(recording("a")), "two lectures held")
    }

    @Test func theSameLectureIsNotPreparedTwice() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 }
        world.now = world.now.addingTimeInterval(PlaybackPreparePolicy.defaultMinimumInterval * 2)
        controller.lecturePageAppeared(recording("a"))
        await quiesce()
        #expect(browser.prepareCalls == ["a"])
    }

    @Test func theGateOfTheWarmUpApplies() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        conditions.lowPower = true
        controller.lecturePageAppeared(recording("a"))
        await quiesce()
        conditions.lowPower = false
        for network in [NetworkPathConditions.hotspot, .lowDataMode, .offline] {
            conditions.network = network
            controller.lecturePageAppeared(recording("a"))
            await quiesce()
        }
        #expect(browser.prepareCalls.isEmpty && world.browsersMade == 0, "prepared under a blocker")
    }

    @Test func aPreparationExpiresAfterItsTimeToLive() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        browser.streamResults["a"] = [.success(stream("a"))]
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 && sleeper.requests.contains(PlaybackPreparePolicy.defaultTimeToLive) }
        sleeper.release()
        await settle("expired") { !controller.isPrepared(recording("a")) }
        #expect(world.player.discards >= 1, "the player kept the item")
        controller.play(recording("a"))
        await settle("played") { world.player.plays.count == 1 }
        #expect(browser.streamCalls == ["stream a"], "an expired preparation was used")
    }

    @Test func aPreparationPastItsTimeIsStaleEvenBeforeItsTimerFires() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        browser.streamResults["a"] = [.success(stream("a"))]
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 }
        world.now = world.now.addingTimeInterval(PlaybackPreparePolicy.defaultTimeToLive + 1)
        controller.play(recording("a"))
        await settle("played") { world.player.plays.count == 1 }
        #expect(browser.streamCalls == ["stream a"])
        #expect(world.player.discards >= 1)
    }

    @Test func anotherAccountNeverUsesAPreparation() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        browser.streamResults["a"] = [.success(stream("a"))]
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 }
        world.owner = 99
        controller.play(recording("a"))
        await settle("played") { world.player.plays.count == 1 }
        #expect(browser.streamCalls == ["stream a"], "a preparation crossed accounts")
        #expect(!controller.isPrepared(recording("a")))
    }

    @Test func turningRecordingsOffDropsThePreparation() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 }
        controller.setEnabled(false)
        await quiesce()
        #expect(!controller.isPrepared(recording("a")))
        #expect(world.player.discards >= 1)
    }

    @Test func aFailedPrepareIsSilent() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .failure(RecmanBrowserError.needsEmail)
        controller.lecturePageAppeared(recording("a"))
        await settle("tried") { browser.prepareCalls == ["a"] }
        await quiesce()
        #expect(controller.openingProblem == nil)
        #expect(world.player.prepared.isEmpty && world.player.plays.isEmpty)
        #expect(!controller.isPrepared(recording("a")))
        #expect(controller.access == .ready, "a prepare changed the sign-in state")
    }

    @Test func thePlayerLinkIsRememberedFromAPrepareAndReused() async throws {
        defer { cleanUp() }
        let controller = try await launched()
        browser.prepareResults["a"] = .success(stream("a"))
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared") { world.player.prepared.count == 1 && sleeper.requests.contains(PlaybackPreparePolicy.defaultTimeToLive) }
        sleeper.release()
        await settle("expired") { !controller.isPrepared(recording("a")) }
        world.now = world.now.addingTimeInterval(PlaybackPreparePolicy.defaultMinimumInterval * 2)
        controller.lecturePageAppeared(recording("a"))
        await settle("prepared again") { browser.prepareCalls.count == 2 }
        #expect(browser.preparePlayers.last == stream("a").player, "the second prepare did not start from the remembered link")
    }
}
