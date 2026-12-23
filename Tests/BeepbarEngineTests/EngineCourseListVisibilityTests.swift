import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// The window's course-list policy (#464, G4 and G7): 4.0.x `refreshOnWindowOpen`, `loadCourses`,
/// `endOperation` and `windowClosed`, driven by `.setCourseListVisible`.
@Suite(.timeLimit(.minutes(1)))
struct EngineCourseListVisibilityTests {
    private var courses: [RemoteCourseSummary] { [remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")] }

    /// `confirmed`: Moodle already answered once, with the list not visible.
    private func make(confirmed: Bool = false) async throws -> RunHarness { try await RunHarness.make(confirm: confirmed) }

    private func fetches(_ h: RunHarness) -> Int { h.install.api.fetchCount }

    /// Submits and waits for the command to be applied, and for a refresh it started to end.
    private func apply(_ h: RunHarness, _ command: EngineCommand) async {
        let generation = h.snapshot.generation
        #expect(h.engine.submit(command) == .ok)
        await h.until { $0.generation > generation && !$0.courses.isLoading }
    }

    private func show(_ h: RunHarness, _ visible: Bool = true) async { await apply(h, .setCourseListVisible(visible)) }

    private func offline(_ h: RunHarness) { h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.network(.offline))) }
    private func online(_ h: RunHarness) { h.install.api.answer(RunHarness.token, .success(courses)) }

    /// A sync held in flight until `finish`.
    private func startRun(_ h: RunHarness) async -> PlainGate {
        let gate = PlainGate()
        h.runner.script { _, _ in
            await gate.wait()
            return FakeSyncRunner.progress()
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        return gate
    }

    private func finish(_ h: RunHarness, _ gate: PlainGate) async {
        gate.open()
        await h.until { !$0.sync.isActive && !$0.courses.isLoading }
    }

    // MARK: becoming visible

    @Test func becomingVisibleRefreshesUnlessConfirmedLessThanFiveMinutesAgo() async throws {
        let h = try await make()
        defer { h.remove() }
        #expect(fetches(h) == 0, "nothing is read for a list nobody sees")
        await show(h)
        #expect(fetches(h) == 1 && h.snapshot.courses.freshness == .current)
        await show(h, false)
        h.install.fakes.clock.advance(by: 299)
        await show(h)
        #expect(fetches(h) == 1)
        await show(h, false)
        h.install.fakes.clock.advance(by: 1)
        await show(h)
        #expect(fetches(h) == 2)
    }

    @Test func aRecentListInErrorIsRefreshed() async throws {
        let h = try await make()
        defer { h.remove() }
        await show(h)
        offline(h)
        await apply(h, .refreshCourses)
        await show(h, false)
        online(h)
        await show(h)
        #expect(fetches(h) == 3 && h.snapshot.courses.loadError == nil)
    }

    @Test func aListNotSignedInOrExpiredIsNotAskedFor() async throws {
        let h = try await make()
        defer { h.remove() }
        h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.invalidToken))
        await show(h)
        #expect(h.snapshot.account.state == .expired && fetches(h) == 1)
        await show(h)
        #expect(fetches(h) == 1)
        await apply(h, .signOut)
        await show(h)
        #expect(fetches(h) == 1 && h.snapshot.courses.loadError == nil && h.snapshot.lastRejection == nil)
    }

    // MARK: during a sync (#98)

    @Test func aRequestDuringASyncRunsWhenItEnds() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.install.fakes.clock.advance(by: 301)
        let run = await startRun(h)
        let during = fetches(h)
        await apply(h, .setCourseListVisible(true))
        #expect(fetches(h) == during)
        h.install.fakes.clock.advance(by: 301)
        run.open()
        await h.until { !$0.sync.isActive && !$0.courses.isLoading && $0.courses.freshness == .current }
        #expect(fetches(h) == during + 1)
    }

    @Test(arguments: [false, true]) func theRequestIsForgottenWithTheList(signsOut: Bool) async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.install.fakes.clock.advance(by: 301)
        let run = await startRun(h)
        let during = fetches(h)
        await apply(h, .setCourseListVisible(true))
        if signsOut {
            // Refused during a sync; a lost credential retires the run and the account.
            await apply(h, .credentialStorageFailed(.corrupt, epoch: h.snapshot.account.accountEpoch))
        } else {
            await apply(h, .setCourseListVisible(false))
        }
        run.open()
        await h.until { !$0.sync.isActive }
        await h.engine.awaitScopeWrites()
        #expect(fetches(h) == during && !h.snapshot.courses.isLoading)
    }

    @Test func anExplicitRefreshIsBusyDuringASyncVisibleOrNot() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        let run = await startRun(h)
        for visible in [false, true] {
            await apply(h, .setCourseListVisible(visible))
            await apply(h, .refreshCourses)
            #expect(h.snapshot.lastRejection == .busy)
        }
        await finish(h, run)
    }

    // MARK: network (#168)

    /// Nothing runs at rest for a user who only uses the menu bar.
    @Test func aFailureWithTheListNotVisibleWatchesNothing() async throws {
        let h = try await make()
        defer { h.remove() }
        offline(h)
        await apply(h, .refreshCourses)
        #expect(h.snapshot.courses.loadError != nil && h.install.fakes.network.subscriptionCount == 0)
    }

    @Test func hidingTheListEndsItsWatchForGood() async throws {
        let h = try await make()
        defer { h.remove() }
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        await show(h)
        await h.install.fakes.network.waitForWatchers(1)
        await apply(h, .setCourseListVisible(false))
        await h.install.fakes.network.waitForWatchers(0)
        h.install.fakes.network.update(reachable: true, constraint: .none)
        await apply(h, .refreshCourses)
        #expect(h.install.fakes.network.subscriptionCount == 1, "a failure out of sight subscribed again")
        online(h)
        await show(h)
        #expect(h.snapshot.courses.freshness == .current && h.snapshot.courses.loadError == nil)
    }

    /// 4.0.x `endOperation`: a list still failed for the connection is asked for when the sync ends.
    @Test func aConnectionFailureIsRetriedWhenTheSyncEnds() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        h.install.fakes.clock.advance(by: 301)
        await show(h)
        await h.install.fakes.network.waitForWatchers(1)
        let run = await startRun(h)
        online(h)
        run.open()
        await h.until { !$0.sync.isActive && !$0.courses.isLoading && $0.courses.loadError == nil && $0.courses.freshness == .current }
        await h.install.fakes.network.waitForWatchers(0)
    }

    /// The same when the sync's own request is the one that fails: once, then the watch.
    @Test func theSyncsOwnConnectionFailureIsRetriedWhenItEnds() async throws {
        let h = try await make()
        defer { h.remove() }
        h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.invalidResponse))
        await show(h)
        #expect(h.install.fakes.network.subscriptionCount == 0)
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        await h.runToEnd(ends: 1)
        await h.until { !$0.courses.isLoading }
        await h.install.fakes.network.waitForWatchers(1)
        #expect(fetches(h) == 3)
    }

    @Test func nothingIsAskedForWhileRecoveryIsBlocked() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: 1)
        h.install.fakes.clock.advance(by: 301)
        let before = fetches(h)
        await show(h)
        #expect(h.snapshot.courses.recoveryBlocked && fetches(h) == before && !h.snapshot.courses.isLoading)
    }
}
