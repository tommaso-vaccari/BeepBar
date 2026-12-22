import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Isolation tests use only the injected protocol/browser and owned UUID directories. Removing
/// the offline guard is a safe mutation: it still answers synthetic Moodle in-process (#95).
@MainActor struct UIFixtureTests {
    private func scenario(_ name: String) throws -> UIFixtureScenario {
        try UIFixtureScenario(arguments: ["--scenario", name, "--report", "/tmp/ui-fixture-unused-\(UUID().uuidString).json"])
    }

    /// A typo, partial arguments or relative output must fail before touching any dependency.
    @Test func malformedWorkloadsAreRefused() {
        for arguments in [[], ["--scenario", "activity-1500", "--report", "/tmp/x"], ["--scenario", "courses-500", "--report", "x"], ["--scenario", "courses-500", "--report", "/tmp/x", "--extra"]] {
            #expect(throws: UIFixtureError.self) { try UIFixtureScenario(arguments: arguments) }
        }
    }

    /// Returning focus must not turn a late activation into the reported initial key latency.
    @Test func firstKeyTimestampSurvivesLaterFocusChanges() {
        var timing = UIFixtureWindowTiming()
        let first = timing.becameKey(milliseconds: 4)
        let later = timing.becameKey(milliseconds: 100)
        #expect(first)
        #expect(!later)
        #expect(timing.keyMilliseconds == 4)
        timing = UIFixtureWindowTiming()
        let reopened = timing.becameKey(milliseconds: 7)
        #expect(reopened)
        #expect(timing.keyMilliseconds == 7)
    }

    /// Retained evidence is immutable: the fixture must not overwrite a previous output file.
    @Test func existingReportIsRefusedWithoutChangingIt() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "UIFixtureReport-\(UUID().uuidString)")
        try Data("kept".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: UIFixtureError.self) { try UIFixtureScenario(arguments: ["--scenario", "courses-100", "--report", file.path]) }
        #expect(try Data(contentsOf: file) == Data("kept".utf8))
    }

    /// Two controllers retain their own courses/credential/session/defaults; one cannot borrow
    /// the other's token or grow a corpus silently. Both owned roots disappear on disposal.
    @Test func independentFixturesOwnEveryPersistentDependency() async throws {
        let small = try await UIFixture.make(scenario("courses-100"))
        let large = try await UIFixture.make(scenario("courses-500"))
        defer { small.dispose(); large.dispose() }
        #expect(small.root != large.root && small.token != large.token)
        #expect(small.controller.courses.count == 100 && large.controller.courses.count == 500)
        #expect(small.controller.recordingsOwnerUserID == 7 && large.controller.recordingsOwnerUserID == 7)
        #expect(small.controller.automaticSyncEnabled == false)
        #expect(small.controller.rootURL == small.root)
        #expect(try await small.database.scopes(rootID: small.rootID, enabledOnly: true).count == 1)
        small.defaults.set("only small", forKey: "fixture-test")
        #expect(large.defaults.object(forKey: "fixture-test") == nil)
        small.dispose()
        #expect(!FileManager.default.fileExists(atPath: small.root.path))
        #expect(UIFixtureProtocol.accounts.withLock { $0[small.token] == nil })
        #expect(FileManager.default.fileExists(atPath: large.root.path))
    }

    /// The motion scenario's Watchlist and News have content, where the real screens read it.
    @Test func motionFixtureSeedsItsWatchlistAndNews() async throws {
        let fixture = try await UIFixture.make(scenario("motion-session"))
        defer { fixture.dispose() }
        fixture.controller.recordings.selectDestination(.watchlist)
        #expect(fixture.controller.recordings.study.bookmarks.count == 8 * UIFixture.motionBookmarksPerCourse)
        await fixture.controller.refreshOnWindowOpen().value  // as the harness does after opening
        let names = Dictionary(uniqueKeysWithValues: fixture.controller.courses.map { ($0.id, $0.displayName) })
        #expect(NewsModel.materials(summary: fixture.controller.lastSyncSummary, courseNames: names, platform: "WeBeep").count == 12)
        #expect(NewsModel.materials(summary: fixture.controller.lastSyncSummary, courseNames: [:], platform: "WeBeep").count == 12)
    }

    /// Full growth where it fits, less on a small screen without going under half or the app's
    /// minimum window, and a refusal below that.
    @Test func motionResizePlanFitsTheScreen() throws {
        let minimum = CGSize(width: 960, height: 600), window = CGSize(width: 1280, height: 820)
        let large = try UIFixtureResizePlan(visible: CGSize(width: 1710, height: 1069), window: window, minimum: minimum)
        #expect(large.base == window && large.growth == UIFixtureResizePlan.fullGrowth)
        let small = try UIFixtureResizePlan(visible: CGSize(width: 1440, height: 806), window: window, minimum: minimum)
        #expect(small.base == CGSize(width: 1280, height: 736) && small.growth == CGSize(width: 160, height: 70))
        let least = try UIFixtureResizePlan(visible: CGSize(width: 1090, height: 670), window: window, minimum: minimum)
        #expect(least.base == minimum && least.growth == UIFixtureResizePlan.minimumGrowth)
        #expect(throws: UIFixtureError.self) { try UIFixtureResizePlan(visible: CGSize(width: 1089, height: 900), window: window, minimum: minimum) }
        #expect(throws: UIFixtureError.self) { try UIFixtureResizePlan(visible: CGSize(width: 1500, height: 669), window: window, minimum: minimum) }
    }

    /// An unknown address still enters the fixture protocol and fails; it cannot fall through
    /// to real DNS/network or expose a synthetic credential to a different host.
    @Test func unknownNetworkRequestFailsClosed() async throws {
        let session = UIFixtureProtocol.session()
        defer { session.invalidateAndCancel() }
        do {
            _ = try await session.data(from: URL(string: "https://fixture.invalid/unregistered")!)
            Issue.record("Unknown request escaped the fail-closed protocol")
        } catch {}
    }

    /// The offline fixture keeps its known UI model while a real controller refresh reports
    /// an error. This proves an offline *refresh*, not persisted course restoration (D10).
    @Test func offlineRefreshRetainsKnownCoursesAndReportsFailure() async throws {
        let fixture = try await UIFixture.make(scenario("launch-offline"))
        defer { fixture.dispose() }
        let before = fixture.controller.courses
        await fixture.controller.refreshOnWindowOpen().value
        #expect(fixture.controller.courseLoadError != nil)
        #expect(fixture.controller.courses == before)
        #expect(UIFixtureProtocol.accounts.withLock { ($0[fixture.token]?.requests ?? 0) > 2 })
    }

    /// The reopen scenario can hold a genuine sync at course contents, close/rebuild its UI,
    /// then release the request and finish. Merely assigning `.syncing` would fail this test.
    @Test(.timeLimit(.minutes(2))) func contentsGateKeepsARealSyncRunningUntilReleased() async throws {
        let fixture = try await UIFixture.make(scenario("reopen-sync"))
        defer { fixture.dispose() }
        let held = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { held.continuation.finish() }
        UIFixtureProtocol.accounts.withLock {
            $0[fixture.token]?.holdContents = true
            $0[fixture.token]?.contentsHeld = held.continuation
        }
        fixture.controller.synchronizeNow()
        do {
            let arrived = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await _ in held.stream { return true }
                    return false
                }
                group.addTask { do { try await Task.sleep(for: .seconds(45)) } catch { return false }; return false }
                let result = await group.next() ?? false
                group.cancelAll()
                return result
            }
            try #require(arrived && UIFixtureProtocol.accounts.withLock { $0[fixture.token]?.heldRequests.count == 1 })
            #expect(fixture.controller.isSyncActive)
            UIFixtureProtocol.releaseContents(token: fixture.token)
            await fixture.controller.waitForSyncForTesting()
            #expect(!fixture.controller.isSyncActive)
            if case .synced = fixture.controller.syncState {} else { Issue.record("Synthetic sync did not complete successfully") }
            #expect(UIFixtureProtocol.accounts.withLock { $0[fixture.token]?.heldRequests.isEmpty == true })
        } catch {
            UIFixtureProtocol.releaseContents(token: fixture.token)
            if fixture.controller.isSyncActive { fixture.controller.cancelSynchronization() }
            await fixture.controller.waitForSyncForTesting()
            throw error
        }
    }

    /// Activity and Recordings retain their full large corpus. The browser exercises the real
    /// controller's listing/session flow; it never uses WebKit or a real sign-in.
    @Test(.timeLimit(.minutes(2))) func largeCorporaReachRealControllers() async throws {
        let activity = try await UIFixture.make(scenario("activity-15000"))
        defer { activity.dispose() }
        #expect(activity.controller.lastSyncSummary?.perCourse.first?.items.count == 15_000)
        let fixture = try await UIFixture.make(scenario("recordings-5000"))
        defer { fixture.dispose() }
        let recordings = fixture.controller.recordings
        let key = try #require(RecmanCourseKey(course: fixture.controller.courses[0]))
        recordings.pageAppeared()
        recordings.refresh([key], selected: key)
        try await waitUntil { recordings.listings[key]?.recordings?.count == 5_000 }
        #expect(recordings.access == .ready)
        // Leaving the page keeps a ready browser for the grace period; closing the window drops it.
        recordings.pageDisappeared()
        #expect(fixture.browser.isOpen)
        recordings.windowClosed()
        try await waitUntil { !fixture.browser.isOpen }
        #expect(!fixture.browser.isOpen)
    }

    /// The `progress-burst` workload must travel the real sync progress path. The final totals
    /// prove every event reached the sink; at least one but far fewer main-actor entries than
    /// events prove D08's throttle decided off the main actor. A burst that writes the store
    /// directly records no entry, and one that hops per event records thousands. Afterwards no
    /// sync is shown as active and the run is closed: a late final event, which an open run's
    /// throttle would always pass, must not even enter the main actor.
    @Test(.timeLimit(.minutes(2))) func progressBurstTravelsTheThrottledSyncPath() async throws {
        let fixture = try await UIFixture.make(scenario("progress-burst"))
        defer { fixture.dispose() }
        let start = ContinuousClock.now
        let sink = await UIFixtureProgressBurst.run(fixture.controller)
        let elapsed = start.duration(to: .now)
        let store = fixture.controller.progressStore
        let allowed = 2 + Int(elapsed / .milliseconds(200))
        #expect(store.progress.completed == UIFixtureProgressBurst.events)
        #expect(store.mainActorEntries >= 1)
        #expect(store.mainActorEntries <= allowed, "\(store.mainActorEntries) main-actor entries in \(elapsed); at most \(allowed) allowed")
        #expect(!fixture.controller.isSyncActive)
        #expect(fixture.controller.syncState == .readyUnchecked, "the burst left the menu showing a running sync")
        let entries = store.mainActorEntries
        await sink(SyncProgress(completed: 20_000, total: 20_000, installed: 20_000, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
        #expect(store.mainActorEntries == entries, "a late event of the finished burst reached the main actor")
        #expect(store.progress.completed == UIFixtureProgressBurst.events)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
        #expect(condition())
        if !condition() { throw UIFixtureError.missingContent }
    }
}
