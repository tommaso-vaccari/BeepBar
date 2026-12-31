import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

extension BeepbarEngine {
    /// What a task that is not a command can do while a tick waits for the network: change an input of
    /// the decision and publish.
    func changeWhileReading(_ change: MidReadChange) {
        switch change {
        case .interval: _ = updateSettings([.autoSyncInterval(3_600)])
        case .automaticSyncOff: _ = updateSettings([.autoSync(false)])
        case .accountExpired: state.account.state = .expired
        case .newAccount: state.account.accountEpoch += 1
        case .folderPermission: state.courses.rootEpoch += 1
        }
        publish([.status], rejection: nil)
    }
}

extension BeepbarEngine {
    /// One actor turn, so what these queue has not run when they return: the command stream needs the
    /// actor. That is the window between a watch's retry and its execution.
    func reportToScheduleWatch(_ network: NetworkSnapshot, times: Int) {
        guard let id = scheduleRuntime.watch?.id else { return }
        for _ in 0..<times { networkChanged(network, watch: id, .schedule) }
    }

    var watchesSchedule: Bool { scheduleRuntime.watch != nil }
    var watchesCourses: Bool { courseRuntime.watch != nil }

    func queueRetryThenEndItsWatch(andStartAnother: Bool) {
        reportToScheduleWatch(NetworkSnapshot(), times: 1)
        stopNetworkWatch()
        if andStartAnother { startNetworkWatch() }
    }
}

enum MidReadChange: CaseIterable, Sendable { case interval, automaticSyncOff, accountExpired, newAccount, folderPermission }

/// The network contract: one subscription per failure episode, a bounded number of retries, and a
/// network read afresh before a decision. Fake streams and gates only.
@Suite(.timeLimit(.minutes(1)))
struct EngineNetworkTests {
    private func offline() -> WeBeepAPIError { .network(.offline) }

    /// Automatic sync whose runs lose the connection, and the first failure already watched.
    private func failingSchedule(initialYields: Int = 0) async throws -> RunHarness {
        let h = try await RunHarness.make()
        await h.enableAutomaticSync()
        h.fakes.network.yieldCurrentPathOnSubscribe(times: initialYields)
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(1)
        await h.fakes.network.waitForWatchers(1)
        return h
    }

    /// Returns once every command already queued has run: this one is stale, and dropping it is logged.
    private func drain(_ h: RunHarness) async {
        #expect(h.engine.submit(.expireCredential(epoch: 987_654)) == .ok)
        for await message in h.install.fakes.log.messages where message.contains("expireCredential") { return }
    }

    /// Lets the held read answer and returns once the pending tick is decided. The barrier is queued before
    /// the read opens: the engine then holds it, and it publishes together with the decision. Queued after,
    /// it could run behind the answer and publish over its rejection.
    private func decided(_ h: RunHarness, opening read: RunGate) async {
        let waits = h.snapshot.waitsCompleted
        #expect(h.engine.submit(.wait(until: .distantPast)) == .ok)
        read.open()
        await h.until { $0.waitsCompleted > waits }
    }

    private func signIn(_ h: RunHarness, _ token: String, user: Int) async {
        h.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
        h.install.api.answer(token, userID: user, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        let callback = URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
        let epoch = h.snapshot.account.accountEpoch
        #expect(h.engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
        await h.until { $0.account.accountEpoch > epoch }
    }

    // MARK: The schedule's watch

    @Test func aReachableNetworkAndAFailingServerGiveOneImmediateRetry() async throws {
        let h = try await failingSchedule(initialYields: 25)
        defer { h.remove() }
        let network = h.fakes.network
        await h.untilRuns(2)
        await network.waitForPulls(2)
        #expect(h.runner.requests.count == 2 && network.subscriptionCount == 1 && network.watcherCount == 1)
        #expect(h.schedule.retryPending && h.next == nil)
    }

    @Test func repeatedFailuresKeepOneSubscriptionAndRetryOncePerChange() async throws {
        let h = try await failingSchedule()
        defer { h.remove() }
        let network = h.fakes.network
        for runs in 2...4 {
            network.update(reachable: true, constraint: .none)
            await h.untilRuns(runs)
        }
        await network.waitForPulls(4)
        #expect(h.runner.requests.count == 4 && network.subscriptionCount == 1 && network.watcherCount == 1)
    }

    @Test func anUnreachableNetworkAsksForNothingUntilItIsReachableAgain() async throws {
        let h = try await failingSchedule()
        defer { h.remove() }
        let network = h.fakes.network
        network.update(reachable: false, constraint: .none)
        await network.waitForPulls(2)
        #expect(h.runner.requests.count == 1 && network.watcherCount == 1)
        h.runner.script { _, _ in FakeSyncRunner.progress() }
        network.update(reachable: true, constraint: .none)
        await h.untilRuns(2)
        await network.waitForWatchers(0)
    }

    @Test(arguments: [true, false])
    func aChangeDuringARetryIsRetriedOnceItFails(endsReachable: Bool) async throws {
        let h = try await failingSchedule()
        defer { h.remove() }
        let network = h.fakes.network
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); throw WeBeepAPIError.network(.offline) }
        network.update(reachable: true, constraint: .none)
        await h.until { $0.sync.isActive }
        if !endsReachable { network.update(reachable: true, constraint: .none) }
        network.update(reachable: endsReachable, constraint: .none)
        // Every element read, and the watch listening again.
        await network.waitForPulls(endsReachable ? 3 : 4)
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        gate.open()
        await h.untilRuns(endsReachable ? 3 : 2)
        #expect(h.runner.requests.count == (endsReachable ? 3 : 2))
        #expect(network.subscriptionCount == 1 && network.watcherCount == 1)
    }

    @Test func aChangeDuringTheFirstRequestIsSeenAtSubscription() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let network = h.fakes.network
        network.update(reachable: false, constraint: .none)
        network.yieldCurrentPathOnSubscribe(times: 1)
        h.runner.script { _, _ in
            network.update(reachable: true, constraint: .none)
            throw WeBeepAPIError.network(.offline)
        }
        await h.tick()
        await h.untilRuns(2)
        #expect(network.subscriptionCount == 1)
    }

    @Test func twoReportsBeforeTheRetryRunsSendOneRetry() async throws {
        let h = try await failingSchedule()
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        await h.engine.reportToScheduleWatch(NetworkSnapshot(), times: 2)
        await drain(h)
        #expect(!h.tap.rejections.contains(.busy), "a second tick was queued")
        gate.open()
        await h.untilRuns(2)
    }

    /// The retry is queued, and its watch ends before the command runs: with or without a new episode.
    @Test(arguments: [false, true])
    func aQueuedRetryOfAnEndedWatchIsDropped(anotherStarted: Bool) async throws {
        let h = try await failingSchedule()
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        await h.engine.queueRetryThenEndItsWatch(andStartAnother: anotherStarted)
        await drain(h)
        #expect(!h.snapshot.sync.isActive && h.snapshot.sync.recentRuns.count == 1)
        gate.open()
    }

    @Test func aChangeWhileATickReadsTheNetworkIsRetriedAfterItsRunFails() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(1)
        await network.waitForWatchers(1)
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); throw WeBeepAPIError.network(.offline) }
        let read = network.holdNextRead()
        #expect(h.engine.submit(.hostTick) == .ok)
        await network.waitForReads(3)
        network.update(reachable: true, constraint: .none)
        await network.waitForPulls(2)
        await decided(h, opening: read)
        try #require(!h.tap.rejections.contains(.busy), "the change queued a tick behind the one reading")
        h.runner.script { _, _ in try await gate.wait(); throw WeBeepAPIError.network(.offline) }
        gate.open()
        await h.untilRuns(3)
        #expect(network.subscriptionCount == 1)
    }

    @Test func aStreamThatEndsKeepsTheEpisodeToOneRetryAndOneSubscription() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let network = h.fakes.network
        network.yieldCurrentPathOnSubscribe(times: 40)
        network.endStreamsAfterInitialYield(true)
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(2)
        await network.waitForWatchers(0)
        await drain(h)
        try #require(h.runner.requests.count == 2 && network.subscriptionCount == 1)
        // The host's tick fails too: the same episode, no new subscription.
        await h.tick()
        await h.untilRuns(3)
        await drain(h)
        #expect(h.runner.requests.count == 3 && network.subscriptionCount == 1)
        // A success ends the episode, and the next failure watches again.
        network.yieldCurrentPathOnSubscribe(times: 0)
        h.runner.script { _, _ in FakeSyncRunner.progress() }
        await h.tick()
        await h.untilRuns(4)
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(5)
        #expect(network.subscriptionCount == 2)
    }

    @Test func aNewSignInEndsTheSchedulesWatch() async throws {
        let h = try await failingSchedule()
        defer { h.remove() }
        let network = h.fakes.network
        await signIn(h, "again", user: 1)
        await network.waitForWatchers(0)
        #expect(network.subscriptionCount == 1)
    }

    enum WatchEnd: CaseIterable, Sendable {
        case success, serverError, startSync, cancelSync, newInterval, automaticSyncOff, signOut, shutdown
    }

    @Test(arguments: WatchEnd.allCases)
    func theSchedulesWatchEnds(_ reason: WatchEnd) async throws {
        let h = try await failingSchedule()
        defer { h.remove() }
        let network = h.fakes.network
        switch reason {
        case .success, .serverError:
            h.runner.script { _, _ in
                if reason == .serverError { throw WeBeepAPIError.transport(503) }
                return FakeSyncRunner.progress()
            }
            network.update(reachable: true, constraint: .none)
            await h.untilRuns(2)
        case .startSync:
            h.runner.script { _, _ in FakeSyncRunner.progress() }
            await h.runToEnd(ends: 2)
        case .cancelSync: await h.run(.cancelSync)
        case .newInterval: await h.run(.updateSettings([.autoSyncInterval(3_600)]))
        case .automaticSyncOff: await h.run(.updateSettings([.autoSync(false)]))
        case .signOut: await h.run(.signOut)
        case .shutdown:
            h.engine.requestShutdown()
            await h.until { $0.isShutDown }
        }
        if reason != .shutdown { try #require(await !h.engine.watchesSchedule) }
        await network.waitForWatchers(0)
        #expect(network.subscriptionCount == 1)
    }

    @Test func aNewFolderEndsTheSchedulesWatch() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(1)
        await h.fakes.network.waitForWatchers(1)
        let other = h.install.root.appendingPathComponent("other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        await h.until { $0.settings.rootPath == other.path }
        // `publish` reconciles before the path can be seen.
        try #require(await !h.engine.watchesSchedule)
        await h.fakes.network.waitForWatchers(0)
    }

    // MARK: Reading the network

    @Test(arguments: [NetworkConstraint.hotspot, .lowDataMode])
    func aPathNoStreamReportedIsReadAfterTheFailure(constraint: NetworkConstraint) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        h.runner.script { _, _ in
            network.changeSilently(reachable: true, constraint: constraint)
            throw WeBeepAPIError.network(.offline)
        }
        await h.tick()
        await h.untilRuns(1)
        let cause: DataSaverPause = constraint == .hotspot ? .hotspot : .lowDataMode
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .pausedMidRun(.dataSaver(cause)))
        #expect(network.currentCount == 2, "one read before the tick's decision, one after the failure")
    }

    @Test func theNetworkIsReadOnlyForADataSaverDecision() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(1)
        #expect(h.fakes.network.currentCount == 0)
    }

    @Test func twoTicksTogetherStartOneRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let runGate = RunGate()
        h.runner.script { _, _ in try await runGate.wait(); return FakeSyncRunner.progress() }
        let read = h.fakes.network.holdNextRead()
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        #expect(h.engine.submit(.hostTick) == .ok)
        read.open()
        // Not `until { lastRejection == .busy }`: the run's next publication replaces the refusal.
        await drain(h)
        #expect(h.tap.rejections.contains(.busy))
        runGate.open()
        await h.untilRuns(1)
        #expect(h.runner.requests.count == 1)
    }

    @Test(arguments: MidReadChange.allCases)
    func aChangeWhileTheNetworkIsReadStopsTheTick(_ change: MidReadChange) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let read = h.fakes.network.holdNextRead()
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        await h.engine.changeWhileReading(change)
        await decided(h, opening: read)
        try #require(h.snapshot.lastRejection == .state)
        #expect(h.runner.requests.isEmpty && !h.snapshot.sync.isActive)
        #expect(h.fakes.network.subscriptionCount == 0)
        // A permission that moved with the schedule unchanged leaves a retry for the host.
        if change == .folderPermission { #expect(h.schedule.retryPending && h.next == nil) }
        if change == .newAccount { #expect(!h.schedule.isWanted, "the old account's permission went with it") }
    }

    @Test(arguments: [false, true])
    func aShutdownWhileTheNetworkIsReadStartsNothing(adapterIgnoresCancellation: Bool) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let read = h.fakes.network.holdNextRead(ignoringCancellation: adapterIgnoresCancellation)
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        h.engine.requestShutdown()
        if adapterIgnoresCancellation { read.open() }
        await h.until { $0.isShutDown }
        #expect(h.runner.requests.isEmpty && h.fakes.network.subscriptionCount == 0)
    }

    @Test func aShutdownWhileTheNetworkIsReadDecidesNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.network.changeSilently(reachable: true, constraint: .hotspot)
        let read = h.fakes.network.holdNextRead(ignoringCancellation: true)
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        h.engine.requestShutdown()
        read.open()
        await h.until { $0.isShutDown }
        #expect(!h.install.fakes.log.entries.contains { $0.1.contains("reason=data-saver") })
        #expect(h.schedule.pause == nil)
    }

    enum CancelledPath: CaseIterable, Sendable { case dataSaverOff, dataSaverOffNow, dataSaverHotspot }

    /// The runner answers a cancel with its connection error: the run was still cancelled.
    @Test(arguments: CancelledPath.allCases)
    func aCancelledRunThatLosesTheConnectionEndsCancelled(_ path: CancelledPath) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(path != .dataSaverOff)]))
        let gate = RunGate()
        h.runner.script { _, _ in
            try? await gate.wait()
            throw WeBeepAPIError.network(.offline)
        }
        await h.tick()
        await h.waitForRunnerToStart()
        if path == .dataSaverHotspot { h.fakes.network.changeSilently(reachable: true, constraint: .hotspot) }
        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.untilRuns(1)
        await drain(h)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .cancelled)
        #expect(h.schedule.pause == nil && h.snapshot.sync.failure == nil)
        #expect(h.fakes.network.subscriptionCount == 0)
    }

    @Test(arguments: [false, true])
    func stoppingARunWhileItReadsTheNetworkEndsIt(shutdown: Bool) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        let runGate = RunGate()
        h.runner.script { _, _ in try await runGate.wait(); throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.waitForRunnerToStart()
        _ = network.holdNextRead()
        runGate.open()
        await network.waitForReads(2)
        if shutdown {
            h.engine.requestShutdown()
            await h.until { $0.isShutDown }
        } else {
            #expect(h.engine.submit(.cancelSync) == .ok)
        }
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .cancelled)
        #expect(network.subscriptionCount == 0)
    }

    // MARK: The course list's watch

    private func failedRefresh(_ h: RunHarness, _ error: WeBeepAPIError) async {
        h.install.api.answer(RunHarness.token, .failure(error))
        let fetches = h.install.api.fetchCount
        // The watch exists only for a list on screen; showing it is itself the first request.
        let command: EngineCommand = await h.engine.listVisibility.visible ? .refreshCourses : .setCourseListVisible(true)
        #expect(h.engine.submit(command) == .ok)
        await h.until { [api = h.install.api] in api.fetchCount > fetches && !$0.courses.isLoading && $0.courses.loadError != nil }
    }

    @Test func aReachableNetworkAndAFailingPlatformGiveOneImmediateRefresh() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        let network = h.fakes.network
        network.yieldCurrentPathOnSubscribe(times: 25)
        let fetches = h.install.api.fetchCount
        await failedRefresh(h, offline())
        await h.until { [api = h.install.api] in api.fetchCount == fetches + 2 && !$0.courses.isLoading }
        await network.waitForPulls(2)
        #expect(h.install.api.fetchCount == fetches + 2 && network.subscriptionCount == 1 && network.watcherCount == 1)
    }

    @Test func aChangeDuringARetriedRefreshIsRetriedOnceItFails() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        let network = h.fakes.network
        await failedRefresh(h, offline())
        await network.waitForWatchers(1)
        let fetches = h.install.api.fetchCount
        h.install.api.answer(RunHarness.token, .failure(offline()), hold: true)
        network.update(reachable: true, constraint: .none)
        // Not its count: the request is counted after this is published, and nothing is published while it is held.
        await h.until { $0.courses.isLoading }
        network.update(reachable: true, constraint: .none)
        await network.waitForPulls(3)
        h.install.api.release(RunHarness.token)
        // The held answer's gate stays open, so the second retry fails at once.
        await h.until { [api = h.install.api] in api.fetchCount == fetches + 2 && !$0.courses.isLoading }
        #expect(network.subscriptionCount == 1 && network.watcherCount == 1)
    }

    @Test func aCourseStreamThatEndsKeepsTheEpisodeToOneRetryAndOneSubscription() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        let network = h.fakes.network
        network.yieldCurrentPathOnSubscribe(times: 40)
        network.endStreamsAfterInitialYield(true)
        let fetches = h.install.api.fetchCount
        await failedRefresh(h, offline())
        await h.until { [api = h.install.api] in api.fetchCount == fetches + 2 && !$0.courses.isLoading }
        await network.waitForWatchers(0)
        await drain(h)
        #expect(h.install.api.fetchCount == fetches + 2 && network.subscriptionCount == 1)
    }

    enum CourseWatchEnd: CaseIterable, Sendable { case serverError, userRefresh, expiredCredential, newSignIn, signOut, shutdown }

    @Test(arguments: CourseWatchEnd.allCases)
    func theCourseWatchEnds(_ reason: CourseWatchEnd) async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        let network = h.fakes.network
        await failedRefresh(h, offline())
        await network.waitForWatchers(1)
        switch reason {
        case .serverError:
            h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.transport(503)))
            network.update(reachable: true, constraint: .none)
        case .userRefresh:
            h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi")]), hold: true)
            await h.run(.refreshCourses)
        case .expiredCredential: await h.run(.expireCredential(epoch: h.snapshot.account.accountEpoch))
        case .newSignIn: await signIn(h, "again", user: 1)
        case .signOut: await h.run(.signOut)
        case .shutdown: h.engine.requestShutdown()
        }
        // The server error and the shutdown end it later; the others before their publish.
        if reason != .serverError, reason != .shutdown { try #require(await !h.engine.watchesCourses) }
        await network.waitForWatchers(0)
        #expect(network.subscriptionCount == 1)
    }

    /// 4.0.x keeps watching for the list when the folder changes: it belongs to the account. Also in
    /// onboarding, where the list has never loaded.
    @Test func aNewFolderKeepsTheCourseWatchAndTheReturnFetchesTheList() async throws {
        let h = try await RunHarness.make(confirm: false, withAccess: true)
        defer { h.remove() }
        let network = h.fakes.network
        await failedRefresh(h, offline())
        await network.waitForWatchers(1)
        #expect(h.snapshot.courses.freshness != .current)
        let other = h.install.root.appendingPathComponent("other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        await h.until { $0.settings.rootPath == other.path }
        await drain(h)
        try #require(network.watcherCount == 1)
        h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi")]))
        let fetches = h.install.api.fetchCount
        network.update(reachable: true, constraint: .none)
        await h.until { $0.courses.freshness == .current }
        await network.waitForWatchers(0)
        #expect(h.install.api.fetchCount == fetches + 1 && network.subscriptionCount == 1)
    }
}
