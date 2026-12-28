import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

extension RunHarness {
    var fakes: FakePlatform { install.fakes }
    var schedule: ScheduleSnapshot { snapshot.sync.schedule }
    var next: Date? { snapshot.sync.nextAutomaticRun }

    func enableAutomaticSync() async { await run(.updateSettings([.autoSync(true)])) }

    /// One `.hostTick`; returns once the actor published for it.
    @discardableResult func tick() async -> EngineStatus { await run(.hostTick) }

    /// Returns once `count` runs recorded their end and none is active.
    func untilRuns(_ count: Int) async { await until { $0.sync.recentRuns.count >= count && !$0.sync.isActive } }
}

/// The automatic schedule (#458): what the engine decides when the host's timer fires. Time is a fake
/// clock moved by hand and the network and power seams are fakes; nothing waits for real time.
@Suite(.timeLimit(.minutes(1)))
struct EngineScheduleTests {
    // MARK: The schedule follows its inputs

    @Test func theScheduleFollowsEachInput() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let clock = h.fakes.clock
        #expect(!h.schedule.isWanted && h.next == nil, "automatic sync is off by default")

        await h.enableAutomaticSync()
        #expect(h.schedule.isWanted && h.schedule.intervalSeconds == 28_800)
        #expect(h.next == clock.now().addingTimeInterval(28_800))

        clock.advance(by: 60)
        await h.run(.updateSettings([.autoSyncInterval(3_600)]))
        #expect(h.schedule.intervalSeconds == 3_600 && h.next == clock.now().addingTimeInterval(3_600), "a new interval rebuilds the estimate")
        let estimate = h.next
        clock.advance(by: 60)
        await h.run(.updateSettings([.autoSyncInterval(3_600)]))
        await h.run(.updateSettings([.dataSaver(true)]))
        #expect(h.next == estimate, "an input that did not change must not move the estimate")

        await h.run(.updateSettings([.autoSync(false)]))
        #expect(!h.schedule.isWanted && h.next == nil)
        await h.enableAutomaticSync()
        #expect(h.schedule.isWanted)

        await h.run(.setCourseEnabled(id: 1, enabled: false))
        #expect(!h.schedule.isWanted && h.next == nil, "no enabled course, no schedule")
        await h.run(.setCourseEnabled(id: 1, enabled: true))
        #expect(h.schedule.isWanted)

        await h.run(.signOut)
        #expect(!h.schedule.isWanted && h.next == nil, "not connected, no schedule")
    }

    @Test func anAutomaticRunAsksForTheEnrolmentsEvenOverAConfirmedList() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let asked = h.install.api.fetchCount
        await h.tick()
        await h.untilRuns(1)
        #expect(h.install.api.fetchCount == asked + 1)
    }

    @Test func aPlatformThatWatchesNothingRetriesOnlyFromItsOwnTimer() async throws {
        let h = try await RunHarness.make(watchesNetwork: false)
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(1)
        #expect(h.schedule.retryPending)
        #expect(await !h.engine.watchesSchedule && h.fakes.network.subscriptionCount == 0)
    }

    @Test func aLaunchWithoutAFolderHasNoSchedule() async throws {
        let h = try await RunHarness.make(confirm: false, prepare: {
            $0.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync)
            $0.fakes.settings.set(nil, for: EngineSettings.Key.rootPath)
        })
        defer { h.remove() }
        #expect(!h.schedule.isWanted && h.next == nil)
    }

    @Test func aLaunchWithEverythingInPlaceStartsWithAnEstimate() async throws {
        let h = try await RunHarness.make(confirm: false, prepare: { $0.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync) })
        defer { h.remove() }
        #expect(h.schedule.isWanted && h.next == h.fakes.clock.now().addingTimeInterval(28_800))
    }

    @Test func blockedRecoveryDropsTheSchedule() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: 1)
        #expect(h.snapshot.courses.recoveryBlocked)
        #expect(!h.schedule.isWanted && h.next == nil)
        #expect(h.engine.submit(.hostTick) == .state, "a tick without a schedule is refused at submit")
    }

    // MARK: The tick

    @Test func aTickStartsAnAutomaticRunAndEstimatesTheNextOne() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        // Held, so no later publish of a fast run can land before the assertion.
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress(unchanged: 3) }
        h.fakes.clock.advance(by: 100)
        #expect(await h.tick() == .ok)
        #expect(h.next == nil && h.snapshot.sync.isActive, "the estimate is gone while the run goes (4.0.x panelNextAttempt)")
        gate.open()
        await h.untilRuns(1)

        let request = try #require(h.runner.requests.first)
        #expect(request.mode == .automatic && request.networkAccess == .unrestricted)
        let end = try #require(h.snapshot.sync.recentRuns.first)
        #expect(end.trigger == .automatic && end.outcome == .completed(conflicts: 0, failures: 0))
        #expect(!h.schedule.retryPending)
        #expect(h.next == h.fakes.clock.now().addingTimeInterval(28_800))
    }

    @Test func aManualRunDoesNotMoveTheEstimate() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let estimate = h.next
        h.fakes.clock.advance(by: 500)
        await h.runToEnd(ends: 1)
        #expect(h.next == estimate)
        #expect(h.runner.requests.first?.mode == .manual)
    }

    @Test func dataSaverLimitsTheAutomaticRunButNeverTheManualOne() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        await h.tick()
        await h.untilRuns(1)
        await h.runToEnd(ends: 2)
        #expect(h.runner.requests.map(\.networkAccess) == [.dataSaver, .unrestricted])
        #expect(h.runner.requests.map(\.mode) == [.automatic, .manual])
    }

    // MARK: Deferral

    @Test func lowPowerDefersWithoutRunningAndWithoutWatching() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.fakes.power.set(lowPower: true)
        await h.tick()
        #expect(h.runner.requests.isEmpty && h.snapshot.sync.recentRuns.isEmpty)
        #expect(h.schedule.retryPending && h.next == nil, "a deferral has no estimate (#347)")
        #expect(h.fakes.network.subscriptionCount == 0, "a low-power deferral waits for the host, not for the network")

        h.fakes.power.set(lowPower: false)
        await h.tick()
        await h.untilRuns(1)
        #expect(!h.schedule.retryPending && h.next != nil)
    }

    @Test func aTickWhileAManualRunIsActiveIsDeferredAsIn4_0() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        // Waits for the deferral itself: the run's own start can publish between the command and a read.
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.until { $0.sync.schedule.retryPending }
        #expect(h.next == nil)
        #expect(h.runner.requests.count == 1, "the tick started nothing")
        gate.open()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.map(\.trigger) == [.manual])
        #expect(h.schedule.retryPending, "the manual run's end does not clear the deferral")
    }

    @Test func anAutomaticRunShowsItsProgressOnceASecondAsIn4_0() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let clock = h.fakes.clock
        let engine = h.engine
        let accepted = LockedValue(0)
        h.runner.script { _, progress in
            let before = engine.snapshot().generation
            for done in 1...3_000 {
                clock.advance(by: 0.001)
                await progress(SyncProgress(completed: done, total: 3_000, installed: done, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
            }
            accepted.set(Int(engine.snapshot().generation - before))
            return FakeSyncRunner.progress(added: 3_000)
        }
        await h.tick()
        await h.untilRuns(1)
        // Three simulated seconds: the first update, one a second and the final one.
        #expect((2...5).contains(accepted.get), "\(accepted.get) progress publishes in three simulated seconds")
    }

    @Test func aSecondTickWhileAnAutomaticRunGoesIsRefusedAsBusy() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        await h.tick()
        await h.waitForRunnerToStart()
        // Waits for the refusal itself, not for any publish: the run started by the first tick publishes too.
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.untilRefused(.busy)
        #expect(h.snapshot.sync.isActive && !h.schedule.retryPending)
        gate.open()
        await h.untilRuns(1)
        #expect(h.runner.requests.count == 1)
    }

    @Test func aBusyFolderDefersTheAutomaticRunQuietly() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw RootOperationGateError.busy(.renaming(1)) }
        await h.tick()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .deferredWhileBusy)
        #expect(h.phase == .readyUnchecked, "no failure is shown: the state from before the run is back")
        #expect(h.schedule.retryPending && h.next == nil)
        #expect(h.fakes.network.subscriptionCount == 0)
    }

    @Test func lowPowerComesBeforeDataSaver() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.power.set(lowPower: true)
        h.fakes.network.update(reachable: true, constraint: .hotspot)
        await h.tick()
        #expect(h.schedule.pause == nil, "low power defers before Data Saver looks at the network")
        #expect(h.schedule.retryPending && h.runner.requests.isEmpty)
        #expect(h.fakes.network.subscriptionCount == 0, "a low-power deferral waits for the host, not for the network")
    }

    @Test func aRefreshMadeByAnAutomaticRunIsRetriedByTheSchedulesWatchOnly() async throws {
        let h = try await RunHarness.make(confirm: false)
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.network(.offline)))
        await h.tick()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .serviceFailure(.connectivity))
        await h.fakes.network.waitForWatchers(1)
        #expect(h.fakes.network.subscriptionCount == 1, "a second watch would race the first: the course watch's refresh makes the tick defer as busy")

        h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
        h.fakes.network.update(reachable: true, metered: false)
        await h.untilRuns(2)
        #expect(h.snapshot.sync.recentRuns.map(\.trigger) == [.automatic, .automatic])
        #expect(h.snapshot.sync.recentRuns.last?.outcome == .completed(conflicts: 0, failures: 0))
        #expect(h.snapshot.courses.freshness == .current && !h.schedule.retryPending)
    }

    // MARK: Data Saver

    @Test func dataSaverOnAHotspotPausesAndShowsWhy() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.network.update(reachable: true, metered: true)
        let before = h.phase
        await h.tick()
        #expect(h.runner.requests.isEmpty && h.snapshot.sync.recentRuns.isEmpty)
        #expect(h.schedule.pause == .metered && h.schedule.retryPending && h.next == nil)
        #expect(h.phase == before, "the pause is shown over the last state, which is left alone")
        #expect(h.schedule.pauseTitle?.italian == "In pausa per Risparmio dati" && h.schedule.pauseTitle?.english == "Paused by Data Saver")
        #expect(h.schedule.pauseCompactDetail?.english == "Waiting for an unmetered network")
        #expect(h.schedule.pauseDetail?.english == "The connection is metered: automatic sync resumes on an unmetered network.")
    }

    @Test(arguments: [
        (NetworkConstraint.hotspot, SchedulePause.dataSaver(.hotspot), "In attesa del Wi-Fi", "Il Mac usa l'hotspot del telefono: BeepBar riprende da sola quando torni sul Wi-Fi, così non consuma i tuoi dati. «Sincronizza ora» scarica subito."),
        (.lowDataMode, .dataSaver(.lowDataMode), "Modalità dati ridotti attiva", "Su questa rete è attiva la Modalità dati ridotti: BeepBar riprende da sola quando passi a un'altra rete o la disattivi. «Sincronizza ora» scarica subito."),
        (.metered, .metered, "In attesa di una rete non a consumo", "La connessione è a consumo: la sincronizzazione automatica riprende su una rete non a consumo."),
    ])
    func eachConstraintGivesItsPauseAndItsText(constraint: NetworkConstraint, pause: SchedulePause, compact: String, detail: String) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.network.update(reachable: true, constraint: constraint)
        await h.tick()
        #expect(h.runner.requests.isEmpty && h.schedule.pause == pause && h.schedule.retryPending)
        #expect(h.schedule.pauseCompactDetail?.italian == compact && h.schedule.pauseDetail?.italian == detail)
    }

    @Test func theMacTextsAreTheCoreCausesOf4_0() {
        // The same pairs as the app's `DataSaverPause` extension (SyncCopy-style copy, #464 deletes the app's).
        #expect(SchedulePauseCopy.compactDetail(.dataSaver(.hotspot)) == BilingualText("In attesa del Wi-Fi", "Waiting for Wi-Fi"))
        #expect(SchedulePauseCopy.compactDetail(.dataSaver(.lowDataMode)) == BilingualText("Modalità dati ridotti attiva", "Low Data Mode is on"))
        #expect(SchedulePauseCopy.detail(.dataSaver(.hotspot)).english == "Your Mac is using your phone's hotspot: BeepBar picks up again by itself once you're back on Wi-Fi, so it doesn't use up your data. “Sync now” downloads right away.")
        #expect(SchedulePauseCopy.detail(.dataSaver(.lowDataMode)).english == "Low Data Mode is on for this network: BeepBar picks up again by itself when you switch to another network or turn Low Data Mode off. “Sync now” downloads right away.")
        #expect(SchedulePauseCopy.title == BilingualText("In pausa per Risparmio dati", "Paused by Data Saver"))
    }

    @Test func theMeteredTextIsNeutral() {
        for text in [SchedulePauseCopy.detail(.metered), SchedulePauseCopy.compactDetail(.metered)] {
            #expect(!text.italian.contains("Mac") && !text.english.contains("Mac") && !text.english.lowercased().contains("hotspot"))
        }
    }

    @Test func anUnknownPathIsReachableAndUnconstrained() {
        #expect(NetworkSnapshot() == NetworkSnapshot(isReachable: true, constraint: .none))
    }

    @Test func aMeteredNetworkDoesNotPauseWhileDataSaverIsOff() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.fakes.network.update(reachable: true, metered: true)
        await h.tick()
        await h.untilRuns(1)
        #expect(h.schedule.pause == nil && h.runner.requests.count == 1)
    }

    @Test func anOfflineNetworkNeverCountsAsAPause() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.network.update(reachable: false, metered: true)
        await h.tick()
        await h.untilRuns(1)
        #expect(h.schedule.pause == nil && h.runner.requests.count == 1, "a real outage must show as one, not as a pause")
    }

    @Test func turningDataSaverOffClearsThePause() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.network.update(reachable: true, metered: true)
        await h.tick()
        #expect(h.schedule.pause != nil)
        await h.run(.updateSettings([.dataSaver(false)]))
        #expect(h.schedule.pause == nil)
    }

    @Test func rebuildingTheScheduleClearsThePauseAndTheRetry() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.network.update(reachable: true, metered: true)
        await h.tick()
        await h.run(.updateSettings([.autoSyncInterval(3_600)]))
        #expect(h.schedule.pause == nil && !h.schedule.retryPending && h.next != nil)
        await h.fakes.network.waitForWatchers(0)  // the watch belonged to the schedule just dropped
    }

    @Test(arguments: [DataSaverPause.hotspot, .lowDataMode])
    func aRunStoppedMidwayByDataSaverIsAPauseNotAnOutage(cause: DataSaverPause) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        h.runner.script { _, _ in
            network.update(reachable: true, constraint: cause == .hotspot ? .hotspot : .lowDataMode)
            throw WeBeepAPIError.network(.offline)
        }
        let before = h.phase
        await h.tick()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .pausedMidRun(.dataSaver(cause)))
        #expect(h.phase == before && h.snapshot.sync.failure == nil, "nothing is reported as failed")
        #expect(h.schedule.pause == .dataSaver(cause) && h.schedule.retryPending && h.next == nil)
    }

    @Test func aMeteredConnectionMidwayIsARealOutage() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        h.runner.script { _, _ in
            // The Windows URLSession never refuses a request for being metered: this error is a real outage.
            network.update(reachable: true, constraint: .metered)
            throw WeBeepAPIError.network(.offline)
        }
        await h.tick()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .serviceFailure(.connectivity))
        #expect(h.snapshot.sync.failure == .connectivity && h.schedule.pause == nil)
        #expect(h.schedule.retryPending && h.next == nil, "still a deferral")
    }

    @Test func aRealOutageMidwayIsStillAnOutage() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome == .serviceFailure(.connectivity))
        #expect(h.snapshot.sync.failure == .connectivity && h.schedule.pause == nil)
        #expect(h.schedule.retryPending && h.next == nil, "a connection failure is retried soon, not after a whole interval")
    }

    // MARK: Network return

    @Test func theNetworkComingBackRetriesADeferredRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.update(reachable: true, metered: true)
        await h.tick()
        await network.waitForPulls(1)
        #expect(h.runner.requests.isEmpty)

        // Same cause on the new event: no decision, no publish, and the same watch keeps listening.
        let generation = h.snapshot.generation
        network.update(reachable: true, metered: true)
        await network.waitForPulls(2)
        #expect(h.snapshot.generation == generation && network.subscriptionCount == 1 && network.watcherCount == 1)
        #expect(h.runner.requests.isEmpty && h.schedule.pause == .metered)
    }

    @Test func aNetworkNoLongerMeteredRetriesADeferredRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.update(reachable: true, metered: true)
        await h.tick()
        await network.waitForWatchers(1)

        network.update(reachable: true, metered: false)
        await h.untilRuns(1)
        #expect(h.runner.requests.count == 1 && h.runner.requests.first?.mode == .automatic)
        #expect(h.schedule.pause == nil && !h.schedule.retryPending && h.next != nil)
        await network.waitForWatchers(0)
    }

    /// A monitor that reports the current path to every new subscriber must not re-decide on it (#464).
    @Test(arguments: [NetworkConstraint.hotspot, .lowDataMode, .metered])
    func theInitialPathOfAnUnchangedPauseKeepsOneWatch(constraint: NetworkConstraint) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.yieldCurrentPathOnSubscribe(times: 3)
        network.update(reachable: true, constraint: constraint)
        await h.tick()
        let generation = h.snapshot.generation
        // The second pull is the watch going back to listen after reading the initial path.
        await network.waitForPulls(2)
        #expect(network.subscriptionCount == 1 && network.watcherCount == 1)
        #expect(h.snapshot.generation == generation && h.runner.requests.isEmpty && h.schedule.retryPending)
        // A tick the initial path queued would run before this one, and read the network again.
        await h.run(.acknowledgeNotifications(upToID: 0))
        #expect(network.currentCount == 1)

        h.engine.requestShutdown()
        await h.until { $0.isShutDown }
        await network.waitForWatchers(0)
    }

    @Test func aPauseWithAnotherCauseRefreshesItAndKeepsTheSameWatch() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.yieldCurrentPathOnSubscribe(times: 3)
        network.update(reachable: true, constraint: .hotspot)
        await h.tick()
        await network.waitForPulls(2)

        network.update(reachable: true, constraint: .lowDataMode)
        await h.until { $0.sync.schedule.pause == .dataSaver(.lowDataMode) }
        await network.waitForPulls(3)
        #expect(network.subscriptionCount == 1 && network.watcherCount == 1)
        #expect(h.runner.requests.isEmpty && h.schedule.retryPending)
    }

    @Test(arguments: [NetworkConstraint.none, .lowDataMode])
    func aChangeBetweenTheReadAndTheSubscriptionIsSeen(after: NetworkConstraint) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.update(reachable: true, constraint: .hotspot)
        network.yieldCurrentPathOnSubscribe(times: 2)
        network.changeBeforeNextSubscribe(reachable: true, constraint: after)
        await h.tick()
        if after == .none {
            await h.untilRuns(1)
            #expect(h.runner.requests.count == 1 && h.schedule.pause == nil)
            await network.waitForWatchers(0)
        } else {
            await h.until { $0.sync.schedule.pause == .dataSaver(.lowDataMode) }
            await network.waitForPulls(2)
            #expect(h.runner.requests.isEmpty && network.watcherCount == 1 && network.subscriptionCount == 1)
        }
    }

    @Test func aPauseThatStartsMidRunKeepsOneWatchToo() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.yieldCurrentPathOnSubscribe(times: 3)
        h.runner.script { _, _ in
            network.update(reachable: true, constraint: .hotspot)
            throw WeBeepAPIError.network(.offline)
        }
        await h.tick()
        await h.untilRuns(1)
        await network.waitForPulls(2)
        #expect(network.subscriptionCount == 1 && network.watcherCount == 1)
        #expect(h.runner.requests.count == 1 && h.schedule.pause == .dataSaver(.hotspot))
    }

    @Test(arguments: [false, true])
    func turningDataSaverOffEndsThePausesWatch(afterAManualRun: Bool) async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.update(reachable: true, constraint: .hotspot)
        await h.tick()
        await network.waitForWatchers(1)
        // A manual sync clears the pause on screen and leaves the watch.
        if afterAManualRun { await h.runToEnd(ends: 1) }

        await h.run(.updateSettings([.dataSaver(false)]))
        #expect(h.schedule.pause == nil)
        await network.waitForWatchers(0)
    }

    @Test func aConnectionFailureIsRetriedWhenTheNetworkReturns() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.network(.offline) }
        await h.tick()
        await h.untilRuns(1)
        await h.fakes.network.waitForWatchers(1)

        h.runner.script { _, _ in FakeSyncRunner.progress(unchanged: 1) }
        // The same flags as before: after a connection failure any event can mean the network is back.
        h.fakes.network.update(reachable: true, metered: false)
        await h.untilRuns(2)
        #expect(h.snapshot.sync.recentRuns.map(\.trigger) == [.automatic, .automatic])
        #expect(h.snapshot.sync.recentRuns.last?.outcome == .completed(conflicts: 0, failures: 0))
        #expect(!h.schedule.retryPending && h.next != nil)
        await h.fakes.network.waitForWatchers(0)
    }

    @Test func twoQuickNetworkChangesGiveExactlyOneTick() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        let network = h.fakes.network
        network.update(reachable: true, metered: true)
        await h.tick()
        await network.waitForWatchers(1)
        // Both changes are in the stream before the watch reads either: only the first may tick.
        network.update(reachable: true, metered: false)
        network.update(reachable: true, metered: false)
        await h.untilRuns(1)
        await network.waitForWatchers(0)
        #expect(h.runner.requests.count == 1 && h.snapshot.sync.recentRuns.count == 1)
        #expect(h.snapshot.lastRejection == nil, "a second tick would have been refused as busy")
    }

    @Test func shuttingDownEndsTheWatch() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        h.fakes.network.update(reachable: true, metered: true)
        await h.tick()
        await h.fakes.network.waitForWatchers(1)
        h.engine.requestShutdown()
        await h.until { $0.isShutDown }
        await h.fakes.network.waitForWatchers(0)
    }

    // MARK: B2: nothing at rest

    // MARK: A server that asks for fewer requests (#866)

    @Test func theWaitDoublesUpToTheLongestIntervalAndNeverUndercutsRetryAfter() {
        let now = Date(timeIntervalSince1970: 1_000)
        func backoff(_ refusals: Int, retryAfter: TimeInterval? = nil, jitter: Double = 0) -> ServerBackoff {
            (1...refusals).reduce(nil) { previous, _ in
                ServerBackoff(after: previous, retryAfter: retryAfter, interval: 3_600, jitter: jitter, now: now)
            }!
        }
        #expect((1...6).map { backoff($0).due.timeIntervalSince(now) } == [3_600, 7_200, 14_400, 28_800, 28_800, 28_800])
        #expect(backoff(2_000).due.timeIntervalSince(now) == 28_800, "a power too large for a Double is still the limit")
        #expect(backoff(1, jitter: 1).due.timeIntervalSince(now) == 4_320)
        #expect(backoff(1, retryAfter: 60).due.timeIntervalSince(now) == 3_600)
        #expect(backoff(1, retryAfter: 60).asked.timeIntervalSince(now) == 60)
        #expect(backoff(1, retryAfter: 86_400, jitter: 1).due.timeIntervalSince(now) == 103_680)
        #expect(backoff(1, retryAfter: 0.5, jitter: 0.3331).due.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) == 0)
        let later = ServerBackoff(after: backoff(1, retryAfter: 36_000), retryAfter: nil, interval: 1_800, jitter: 0, now: now.addingTimeInterval(60))
        #expect(later.asked == now.addingTimeInterval(36_000) && later.due >= later.asked, "a second refusal does not cut the first one's Retry-After short")
        // Refusals in a row with a long Retry-After do not add the random extra on top of itself.
        let again = ServerBackoff(after: backoff(1, retryAfter: 86_400, jitter: 1), retryAfter: nil, interval: 3_600, jitter: 1, now: now)
        #expect(again.due.timeIntervalSince(now) == 103_680)
        let held = backoff(1)
        #expect(held.holds(at: now.addingTimeInterval(3_599)) && !held.holds(at: now.addingTimeInterval(3_600)), "one refusal holds until the run is due")
        #expect(!held.holds(at: now.addingTimeInterval(-1)), "a clock set back ends the wait")
    }

    @Test func aThrottledAutomaticRunWaitsQuietlyAndNeverHoldsAManualOne() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        await h.run(.updateSettings([.autoSyncInterval(3_600)]))
        let clock = h.fakes.clock
        h.runner.script { _, _ in throw WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: 36_000)) }
        await h.tick()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.phase == .failed(.serviceUnavailable))
        #expect(h.snapshot.notifications.items.isEmpty, "nothing for the user to do: BeepBar comes back by itself")
        let due = try #require(h.next)
        #expect((36_000...43_201).contains(due.timeIntervalSince(clock.now())) && !h.schedule.retryPending)

        // A tick before then starts nothing and keeps the date.
        clock.advance(by: 35_999)
        #expect(await h.tick() == .ok)
        #expect(h.next == due && !h.snapshot.sync.isActive && h.runner.requests.count == 1)
        // Nor does a schedule rebuilt meanwhile bring it forward.
        await h.run(.updateSettings([.autoSyncInterval(1_800)]))
        #expect(h.next == max(due, clock.now().addingTimeInterval(1_800)))

        // The user's own sync always runs, and one the server serves ends the wait.
        h.runner.script { _, _ in FakeSyncRunner.progress(unchanged: 3) }
        await h.runToEnd(ends: 2)
        #expect(h.runner.requests.count == 2)
        #expect(h.next == clock.now().addingTimeInterval(1_800), "a host that waits for the date must not wait for the old one")
        clock.advance(by: 1_800)
        #expect(await h.tick() == .ok)
        await h.untilRuns(3)
        #expect(h.next == clock.now().addingTimeInterval(1_800))
    }

    @Test func refusalsInARowMakeAutomaticRunsRarer() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        await h.run(.updateSettings([.autoSyncInterval(3_600)]))
        let clock = h.fakes.clock
        h.runner.script { _, _ in throw WeBeepAPIError.transport(503) }
        for (run, wait) in [3_600.0, 7_200, 14_400, 28_800, 28_800].enumerated() {
            await h.tick()
            await h.untilRuns(run + 1)
            let next = try #require(h.next).timeIntervalSince(clock.now())
            #expect((wait...(wait * 1.2 + 1)).contains(next), "\(run): \(next)")
            clock.advance(by: next)
        }
    }

    @Test func aRefusedManualRunAlsoMovesTheNextAutomaticOne() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        h.runner.script { _, _ in throw WeBeepAPIError.throttled(ServerThrottle(status: 503, retryAfter: 80_000)) }
        await h.runToEnd(ends: 1)
        #expect(try #require(h.next) >= h.fakes.clock.now().addingTimeInterval(80_000))
        // Another account's server owes nothing to this one's.
        await h.run(.signOut)
        #expect(await h.engine.scheduleRuntime.backoff == nil)
    }

    /// The Mac timer repeats and is a little early: the refusal by «Sincronizza ora» one second before it
    /// must not let it start a run. The date to come back at is published instead.
    @Test func aTickRightAfterARefusalStartsNothingAndSaysWhenToComeBack() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        await h.run(.updateSettings([.autoSyncInterval(3_600)]))
        let clock = h.fakes.clock
        clock.advance(by: 3_599)
        h.runner.script { _, _ in throw WeBeepAPIError.throttled(ServerThrottle(status: 429, retryAfter: nil)) }
        await h.runToEnd(ends: 1)
        let due = try #require(h.schedule.heldUntil)
        #expect(due >= clock.now().addingTimeInterval(3_600) && h.next == due)

        clock.advance(by: 1)
        #expect(await h.tick() == .ok)
        #expect(!h.snapshot.sync.isActive && h.runner.requests.count == 1 && h.next == due && h.schedule.heldUntil == due)
        // A rebuilt schedule keeps the wait.
        await h.run(.updateSettings([.autoSyncInterval(1_800)]))
        #expect(h.schedule.heldUntil == due)
        // Turned off and on again, the server is still left alone.
        await h.run(.updateSettings([.autoSync(false)]))
        #expect(h.schedule.heldUntil == nil)
        await h.enableAutomaticSync()
        #expect(h.schedule.heldUntil == due && h.next == due)

        // At the date, the run starts and, once served, nothing is held.
        h.runner.script { _, _ in FakeSyncRunner.progress(unchanged: 3) }
        clock.advance(by: due.timeIntervalSince(clock.now()))
        await h.tick()
        await h.untilRuns(2)
        #expect(h.runner.requests.count == 2 && h.schedule.heldUntil == nil)
    }

    @Test func nothingIsScheduledAtRest() async throws {
        let h = try await RunHarness.make(prepare: { $0.fakes.settings.set(.bool(true), for: EngineSettings.Key.autoSync) })
        defer { h.remove() }
        let clock = h.fakes.clock
        func expectIdle(_ when: String) {
            #expect(clock.requestedDeadlines.isEmpty, "a timer was asked of the clock \(when)")
            #expect(h.fakes.network.subscriptionCount == 0, "the network was watched \(when)")
        }
        // A wanted schedule at launch: a date, no timer and no watch.
        #expect(h.schedule.isWanted && h.next != nil)
        expectIdle("at launch")
        // After an automatic run that completed.
        await h.tick()
        await h.untilRuns(1)
        expectIdle("after an automatic run")
        // After the clock moved a whole day: nothing wakes the engine, so nothing is published (a generation
        // moves only with a command; this checks that the clock itself publishes nothing).
        let generation = h.snapshot.generation
        clock.advance(by: 86_400)
        #expect(h.snapshot.generation == generation)
        expectIdle("after a day")
        // A deferral that needs the network holds one watch and releases it; the clock is still never asked.
        h.fakes.power.set(lowPower: true)
        await h.tick()
        expectIdle("after a low-power deferral")
        h.fakes.power.set(lowPower: false)
        await h.run(.updateSettings([.dataSaver(true)]))
        h.fakes.network.update(reachable: true, metered: true)
        await h.tick()
        await h.fakes.network.waitForWatchers(1)
        #expect(clock.requestedDeadlines.isEmpty, "waiting for the network must not wait on the clock")
        await h.run(.updateSettings([.autoSync(false)]))
        await h.fakes.network.waitForWatchers(0)
        #expect(clock.requestedDeadlines.isEmpty && h.fakes.network.watcherCount == 0, "something is still waiting with the schedule off")
    }
}
