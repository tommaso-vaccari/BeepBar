import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp
import enum BeepbarApp.AccountState

/// Waits for `task`, but gives up when the test is cancelled by its time limit.
private func ended(_ task: Task<Void, Never>, sourceLocation: SourceLocation = #_sourceLocation) async {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    Task {
        await task.value
        continuation.yield()
    }
    for await _ in stream { return }
    Issue.record("stopping never ended", sourceLocation: sourceLocation)
}

/// Stops `host` and waits for the engine's shutdown, also when `stop()` found nothing pending.
@MainActor private func stopped(_ host: EngineHost, sourceLocation: SourceLocation = #_sourceLocation) async {
    host.stop()
    guard let shutdown = host.shutdown else {
        Issue.record("stopping started no shutdown", sourceLocation: sourceLocation)
        return
    }
    await ended(shutdown, sourceLocation: sourceLocation)
}

/// Holds a `.wait` command whatever is cancelled, so shutting down cannot end before `release()`.
private final class HeldClock: EngineClock, @unchecked Sendable {
    static let deadline = Date.distantFuture
    let held: AsyncStream<Void>
    private let holding: AsyncStream<Void>.Continuation
    private let lock = NSLock()
    private var sleeper: CheckedContinuation<Void, Never>?

    init() { (held, holding) = AsyncStream.makeStream() }

    func now() -> Date { Date() }

    func sleep(until deadline: Date) async throws {
        guard deadline == Self.deadline else { return try await SystemEngineClock().sleep(until: deadline) }
        await withCheckedContinuation { continuation in
            lock.withLock { sleeper = continuation }
            holding.yield()
        }
    }

    func release() {
        let held = lock.withLock {
            defer { sleeper = nil }
            return sleeper
        }
        held?.resume()
    }
}

/// `EngineHost` over a synthetic 4.0.2 installation (#464): no real data, network or account.
/// The time limit turns a state that is never published into a failure.
@Suite(.timeLimit(.minutes(1))) @MainActor struct EngineHostTests {
    /// What constructing the engine adds to a 4.0.2 installation. Nothing else may differ.
    static let newPreferences: Set<String> = [EngineSettings.Key.legacyRootRecord]

    private struct Harness {
        let install: Upgrade402Fixture
        let host: EngineHost
        let token: String

        @MainActor static func make(
            _ scenario: Upgrade402Fixture.Scenario, offline: Bool = false, clock: (any EngineClock)? = nil,
            prepare: (Upgrade402Fixture) -> Void = { _ in }
        ) throws -> (Harness, Upgrade402Fixture.Contents) {
            let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
            MoodleRecordingProtocol.setOffline(token: token, offline)
            let install = try Upgrade402Fixture.make(scenario, token: token)
            prepare(install)
            let before = try install.contents()
            var dependencies = EngineHost.Dependencies(
                defaults: install.defaults, applicationSupport: install.base.appending(path: "Application Support", directoryHint: .isDirectory),
                credentialVault: CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { _ in }))
            if let clock { dependencies.clock = clock }
            dependencies.network = MacNetworkStatus(source: NetworkPathSource(monitor: { _ in {} }, current: { nil }))
            dependencies.power = MacPowerStatus(lowPowerMode: { false })
            dependencies.log = MacEngineLog { _, _ in }
            dependencies.apiClient = { _ in MoodleRecordingProtocol.makeClient() }
            dependencies.downloader = { _ in MoodleRecordingProtocol.makeDownloader() }
            return (Harness(install: install, host: EngineHost(dependencies), token: token), before)
        }

        /// Waits for the host to publish a state that satisfies `condition`.
        @MainActor func wait(until condition: @escaping @MainActor (EngineViewState) -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
            let (published, continuation) = AsyncStream.makeStream(of: Void.self)
            host.onChange = { _ in continuation.yield() }
            defer { host.onChange = nil }
            continuation.yield()
            for await _ in published where condition(host.viewState) { return }
            Issue.record("the state was never published", sourceLocation: sourceLocation)
        }

        @MainActor func remove() async {
            await stopped(host)
            install.remove()
        }
    }

    /// The installation as it was, plus the listed new preferences.
    private func expectUntouched(
        _ install: Upgrade402Fixture, since before: Upgrade402Fixture.Contents, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let after = try install.contents()
        #expect(Set(after.preferences.keys).subtracting(before.preferences.keys) == Self.newPreferences, sourceLocation: sourceLocation)
        for (key, value) in before.preferences {
            #expect(after.preferences[key] == value, "\(key)", sourceLocation: sourceLocation)
        }
        #expect(after.files == before.files, sourceLocation: sourceLocation)
        #expect(after.schema == before.schema, sourceLocation: sourceLocation)
    }

    // MARK: Stored data

    @Test(arguments: Upgrade402Fixture.Scenario.allCases)
    func launchingChangesNothingStored(_ scenario: Upgrade402Fixture.Scenario) async throws {
        let (harness, before) = try Harness.make(scenario)
        await harness.host.engine.settleLaunch()
        try expectUntouched(harness.install, since: before)

        await stopped(harness.host)

        try expectUntouched(harness.install, since: before)
        #expect(MoodleRecordingProtocol.requests(token: harness.token).isEmpty)
        harness.install.remove()
    }

    @Test(arguments: Upgrade402Fixture.Scenario.allCases)
    func stoppingAtOnceLosesNothing(_ scenario: Upgrade402Fixture.Scenario) async throws {
        let (harness, before) = try Harness.make(scenario)

        await stopped(harness.host)

        #expect(harness.host.engine.snapshot().isShutDown)
        try expectUntouched(harness.install, since: before)
        harness.install.remove()
    }

    @Test func aCommandAcceptedBeforeStoppingStillLands() async throws {
        let (harness, _) = try Harness.make(.signedIn)

        #expect(harness.host.submit(.updateSettings([.dataSaver(false)])) == .ok)
        let first = try #require(harness.host.stop())
        let second = try #require(harness.host.stop())

        #expect(harness.host.submit(.updateSettings([.dataSaver(true)])) != .ok)
        await ended(first)
        await ended(second)
        #expect(!harness.install.defaults.bool(forKey: harness.install.key("data-saver.v1")))
        harness.install.remove()
    }

    @Test func stoppingEndsOnlyWhenTheEngineHasShutDown() async throws {
        let clock = HeldClock()
        let (harness, _) = try Harness.make(.signedIn, clock: clock)
        #expect(harness.host.submit(.wait(until: HeldClock.deadline)) == .ok)
        for await _ in clock.held { break }
        #expect(harness.host.submit(.updateSettings([.dataSaver(false)])) == .ok)

        let drain = try #require(harness.host.stop())
        var hasEnded = false
        let watcher = Task {
            await drain.value
            hasEnded = true
        }
        // Turns for a task that waits for nothing to run; no passing run depends on their number.
        for _ in 0..<200 {
            await Task.detached {}.value
            await Task.yield()
        }
        #expect(!hasEnded)

        clock.release()
        await ended(watcher)
        #expect(harness.host.engine.snapshot().isShutDown)
        #expect(!harness.install.defaults.bool(forKey: harness.install.key("data-saver.v1")))
        harness.install.remove()
    }

    /// A Mac quit with an idle engine is answered `.terminateNow` (#464).
    @Test func stoppingAnIdleEngineAsksForNoWait() async throws {
        let (harness, before) = try Harness.make(.signedIn)
        await harness.host.engine.settleLaunch()

        #expect(harness.host.stop() == nil)
        #expect(harness.host.stop() == nil)

        await stopped(harness.host)
        #expect(harness.host.engine.snapshot().isShutDown)
        try expectUntouched(harness.install, since: before)
        harness.install.remove()
    }

    // MARK: Values the app changed itself (#464)

    /// The engine's run status is relayed apart from the mirrored values, also while one is held: it
    /// moves the schedule and the next run, which no local choice sets.
    private func settingValues(_ changes: [EngineViewChange]) -> [EngineViewChange] {
        changes.filter { if case .sync = $0 { false } else { true } }
    }

    /// The engine has run the older choice and not the newer one (held behind it): its older value
    /// must not replace the newer local one.
    @Test func anOlderValueDoesNotReplaceANewerLocalChoice() async throws {
        let clock = HeldClock()
        let (harness, _) = try Harness.make(.signedIn, clock: clock)
        await harness.host.settle()
        var delivered: [EngineViewChange] = []
        harness.host.onChange = { delivered.append($0) }
        let older: [SettingsChange] = [.dataSaver(false), .autoSync(false), .autoSyncInterval(3_600), .notificationsEnabled(false)]
        let newer: [SettingsChange] = [.dataSaver(true), .autoSync(true), .autoSyncInterval(14_400), .notificationsEnabled(true)]

        #expect(harness.host.submit(.updateSettings(older)) == .ok)
        #expect(harness.host.submit(.wait(until: HeldClock.deadline)) == .ok)
        #expect(harness.host.submit(.updateSettings(newer)) == .ok)
        for await _ in clock.held { break }
        #expect(!harness.host.engine.snapshot().settings.dataSaver)
        harness.host.apply(harness.host.engine.snapshot())
        #expect(settingValues(delivered) == [])

        clock.release()
        await harness.host.settle()
        #expect(settingValues(delivered) == [.automaticSyncEnabled(true), .automaticSyncInterval(14_400), .dataSaverEnabled(true), .notificationsEnabled(true)])
        await harness.remove()
    }

    /// Accepted by `submit` and refused when run (a site change while signed in refuses the whole
    /// batch): the engine's value, unchanged, is delivered again to correct the local one.
    @Test func aRefusedChangeIsCorrectedWithTheEnginesValue() async throws {
        let (harness, _) = try Harness.make(.signedIn)
        await harness.host.settle()
        let before = harness.host.viewState
        var delivered: [EngineViewChange] = []
        harness.host.onChange = { delivered.append($0) }
        let other = try #require(MoodleSite.all.first { $0.id != before.selectedSite.id })

        #expect(harness.host.submit(.updateSettings([
            .moodleSite(other.id), .dataSaver(!before.dataSaverEnabled), .autoSync(!before.automaticSyncEnabled),
            .autoSyncInterval(3_600), .notificationsEnabled(!before.notificationsEnabled),
        ])) == .ok)
        await harness.host.settle()

        #expect(delivered == [
            .selectedSite(before.selectedSite), .automaticSyncEnabled(before.automaticSyncEnabled),
            .automaticSyncInterval(before.automaticSyncInterval), .dataSaverEnabled(before.dataSaverEnabled),
            .notificationsEnabled(before.notificationsEnabled),
            // The selection goes with the university, so it is held and delivered again with it.
            .enabledCourseIDs(before.enabledCourseIDs),
        ])
        await harness.remove()
    }

    /// A value nobody changed locally arrives at once, also while another one is being held.
    @Test func otherValuesArriveWhileOneIsHeld() async throws {
        let clock = HeldClock()
        let (harness, _) = try Harness.make(.signedIn, clock: clock)
        await harness.host.settle()
        var delivered: [EngineViewChange] = []
        harness.host.onChange = { delivered.append($0) }
        let interval = harness.host.viewState.automaticSyncInterval == 3_600 ? 14_400 : 3_600

        // Past the host, as a change the engine makes by itself would be.
        #expect(harness.host.engine.submit(.updateSettings([.autoSyncInterval(interval)])) == .ok)
        #expect(harness.host.submit(.wait(until: HeldClock.deadline)) == .ok)
        #expect(harness.host.submit(.updateSettings([.dataSaver(true)])) == .ok)
        for await _ in clock.held { break }
        harness.host.apply(harness.host.engine.snapshot())
        #expect(settingValues(delivered) == [.automaticSyncInterval(interval)])

        clock.release()
        await harness.host.settle()
        await harness.remove()
    }

    // MARK: What launching records

    /// #581 binds a folder without asking only from what this record holds.
    @Test(arguments: Upgrade402Fixture.Scenario.allCases)
    func theFirstLaunchRecordsWhatMayBeBound(_ scenario: Upgrade402Fixture.Scenario) async throws {
        let (harness, _) = try Harness.make(scenario)

        let data = try #require(harness.install.defaults.data(forKey: EngineSettings.Key.legacyRootRecord))
        let record = try JSONDecoder().decode(LegacyRootRecord.self, from: data)

        #expect(record == LegacyRootRecord(
            siteID: Upgrade402Fixture.siteID, rootID: Upgrade402Fixture.rootID.uuidString,
            fingerprint: scenario == .signedOut
                ? nil : CourseListSnapshot.credentialFingerprint(token: harness.token, siteID: Upgrade402Fixture.siteID),
            priorSiteID: Upgrade402Fixture.siteID, priorAccountID: Int64(Upgrade402Fixture.accountID)))
        await harness.remove()
    }

    @Test(arguments: [nil, 5] as [Int?])
    func launchingWritesBackThePreferencesFourPointZeroResolves(_ storedInterval: Int?) async throws {
        let (harness, _) = try Harness.make(.signedIn) { install in
            install.defaults.removeObject(forKey: install.key("language.v1"))
            install.defaults.removeObject(forKey: install.key("onboarding-completed.v1"))
            install.defaults.set(storedInterval, forKey: install.key("auto-sync-interval.v1"))
        }
        let defaults = harness.install.defaults

        // A folder set up before these were recorded: Italian, not onboarding again.
        #expect(defaults.string(forKey: harness.install.key("language.v1")) == "it")
        #expect(defaults.bool(forKey: harness.install.key("onboarding-completed.v1")))
        #expect(defaults.integer(forKey: harness.install.key("auto-sync-interval.v1")) == 28_800)
        #expect(!harness.host.viewState.needsOnboarding)
        #expect(harness.host.viewState.language == .italian)
        await harness.remove()
    }

    // MARK: What a launch shows

    @Test(arguments: Upgrade402Fixture.Scenario.allCases)
    func theFirstStateHoldsTheStoredSettingsAndAccount(_ scenario: Upgrade402Fixture.Scenario) async throws {
        let (harness, _) = try Harness.make(scenario)
        let state = harness.host.viewState

        #expect(state.language == .italian)
        #expect(!state.needsOnboarding)
        #expect(state.selectedSite.id == Upgrade402Fixture.siteID)
        #expect(state.automaticSyncEnabled)
        #expect(state.automaticSyncInterval == 3_600)
        #expect(state.dataSaverEnabled)
        #expect(!state.notificationsEnabled)
        #expect(state.enabledCourseIDs == Upgrade402Fixture.enabledCourseIDs)
        #expect(state.rootID == Upgrade402Fixture.rootID)
        #expect(!state.credentialUnavailable)
        #expect(!state.credentialUnreadable)
        // The saved list is read only when the window opens.
        #expect(state.courses.isEmpty)
        #expect(state.courseListFreshness == .unknown)
        switch scenario {
        case .signedIn, .folderMissing:
            #expect(state.accountState == .connected)
            #expect(state.hasStoredCredential)
        case .signedOut:
            #expect(state.accountState == .notConnected)
            #expect(!state.hasStoredCredential)
        case .expiredCredential:
            #expect(state.accountState == .expired)
            #expect(state.hasStoredCredential)
        }
        await harness.remove()
    }

    /// As 4.0.x: the account shows as not connected and the sync state says why.
    @Test func anUnreadableCredentialIsNotShownAsSignedOutAlone() async throws {
        // A directory where the token file should be exists and cannot be read.
        let (harness, before) = try Harness.make(.signedIn) { install in
            try? FileManager.default.removeItem(at: install.tokenFile)
            try? FileManager.default.createDirectory(at: install.tokenFile, withIntermediateDirectories: false)
        }
        #expect(harness.host.viewState.accountState == .notConnected)
        #expect(!harness.host.viewState.hasStoredCredential)
        #expect(harness.host.viewState.credentialUnavailable)
        #expect(harness.host.viewState.credentialUnreadable)

        _ = harness.host.submit(.updateSettings([.dataSaver(false)]))
        await harness.wait { !$0.dataSaverEnabled }
        #expect(harness.host.viewState.credentialUnavailable, "a later publish hid the problem")

        await stopped(harness.host)
        let after = try harness.install.contents()
        #expect(after.files == before.files)
        #expect(Set(after.preferences.keys) == Set(before.preferences.keys))
        harness.install.remove()
    }

    @Test func offlineTheSavedListIsShownAndKept() async throws {
        let (harness, before) = try Harness.make(.signedIn, offline: true)

        _ = harness.host.submit(.loadSavedCourses)
        await harness.wait { $0.courses.count == 3 }
        let saved = harness.host.viewState
        #expect(saved.courses.map(\.id).sorted() == [1, 2, 3])
        // Differs from 4.0.2: until Moodle has confirmed this token once, the engine does not read the
        // folder's records (#581), so the renamed course 2 shows its default name.
        #expect(saved.courseFolders == [1: "analisi-matematica", 2: "fisica-tecnica", 3: "chimica"])
        #expect(saved.enabledCourseIDs == Upgrade402Fixture.enabledCourseIDs)
        guard case .saved = saved.courseListFreshness else {
            Issue.record("freshness \(saved.courseListFreshness)")
            return
        }

        _ = harness.host.submit(.refreshCourses)
        await harness.wait { $0.courseLoadError != nil && !$0.isLoadingCourses }

        #expect(harness.host.viewState.courses == saved.courses)
        #expect(harness.host.viewState.courseListFreshness == saved.courseListFreshness)
        #expect(harness.host.viewState.accountState == .connected)

        await stopped(harness.host)
        // Nothing read the database either.
        try expectUntouched(harness.install, since: before)
        harness.install.remove()
    }

    @Test func onceConfirmedTheListHasTheStoredFolders() async throws {
        let (harness, before) = try Harness.make(.signedIn)

        _ = harness.host.submit(.refreshCourses)
        await harness.wait { $0.courseListFreshness == .current && !$0.isLoadingCourses }

        #expect(harness.host.viewState.courses.map(\.id).sorted() == [1, 2, 3])
        #expect(harness.host.viewState.courseFolders == Upgrade402Fixture.folders)
        await stopped(harness.host)
        let synced = { (files: [String: String]) in files.filter { $0.key.hasPrefix("Materiali/") } }
        #expect(synced(try harness.install.contents().files) == synced(before.files))
        harness.install.remove()
    }

    @Test func aMissingFolderShowsAsNoFolderOnceItIsTried() async throws {
        let (harness, _) = try Harness.make(.folderMissing)

        _ = harness.host.submit(.refreshCourses)
        await harness.wait { $0.rootPrompt != nil }

        #expect(harness.host.viewState.rootURL == nil)
        #expect(harness.host.viewState.rootID == Upgrade402Fixture.rootID)
        #expect(harness.host.viewState.rootPrompt?.actions.first == .retry(.folderNotReachable))
        await harness.remove()
    }

    // MARK: Publishing only what changed

    @Test func anUnchangedSnapshotPublishesNothing() async throws {
        let (harness, _) = try Harness.make(.signedIn)
        await harness.host.engine.settleLaunch()
        var changes: [EngineViewChange] = []
        harness.host.onChange = { changes.append($0) }
        harness.host.apply(harness.host.engine.snapshot())
        changes = []

        var next = harness.host.engine.snapshot()
        next.generation += 1
        next.waitsCompleted += 1
        harness.host.apply(next)
        #expect(changes.isEmpty)

        next.settings.apply(.dataSaver(false))
        harness.host.apply(next)
        #expect(changes == [.dataSaverEnabled(false)])

        changes = []
        next.sync.phase = .failed(.credentialUnavailable)
        harness.host.apply(next)
        #expect(changes == [.credentialUnavailable(true), .sync(next.sync)])

        changes = []
        // Read by the mapping, published by nothing.
        next.account.accountEpoch += 1
        harness.host.apply(next)
        #expect(changes.isEmpty)
        harness.host.onChange = nil
        await harness.remove()
    }

    @Test func nothingIsPublishedAfterStopping() async throws {
        let (harness, _) = try Harness.make(.signedIn)
        var next = harness.host.engine.snapshot()
        next.settings.apply(.dataSaver(false))
        var changes: [EngineViewChange] = []
        harness.host.onChange = { changes.append($0) }
        harness.host.stop()

        harness.host.apply(next)

        #expect(changes.isEmpty)
        await stopped(harness.host)
        harness.install.remove()
    }

    @Test func everyFieldThatDiffersIsOneChangeInAssignmentOrder() {
        let old = EngineViewState(snapshot(), needsOnboardingAtLaunch: false)
        var new = old
        let course = RemoteCourseSummary(id: 1, shortName: "A", displayName: "A", isVisible: true, startDate: nil, endDate: nil)
        let text = BilingualText("prova", "test")
        let site = MoodleSite.all.first { $0.id != old.selectedSite.id }!
        let url = URL(fileURLWithPath: "/finto/Materiali")
        let prompt = RootPrompt(snapshot { $0.root.state = .unusable })
        new.language = .english
        new.selectedSite = site
        new.needsOnboarding = true
        new.automaticSyncEnabled = true
        new.automaticSyncInterval = 1_800
        new.dataSaverEnabled = true
        new.notificationsEnabled = false
        new.hasStoredCredential = true
        new.accountState = .connected
        new.credentialUnavailable = true
        new.credentialUnreadable = true
        new.isAuthenticating = true
        new.authenticationFeedback = text
        new.accountFullName = "Nome Finto"
        new.rootID = Upgrade402Fixture.rootID
        new.rootURL = url
        new.rootAuthorization = .authorized
        new.rootMessage = text
        new.rootPrompt = prompt
        new.rootError = text
        new.recoveryBlocked = true
        new.enabledCourseIDs = [1]
        new.courseFolders = [1: "a"]
        new.courses = [course]
        new.courseListFreshness = .current
        new.isLoadingCourses = true
        new.courseLoadError = text
        new.courseRenameErrors = [1: text]
        new.renamingCourseID = 1
        new.courseHues = [1: 3]

        #expect(prompt != nil)
        #expect(new.changes(from: old) == [
            .language(.english), .selectedSite(site), .needsOnboarding(true), .automaticSyncEnabled(true),
            .automaticSyncInterval(1_800), .dataSaverEnabled(true), .notificationsEnabled(false), .hasStoredCredential(true),
            .accountState(.connected), .credentialUnavailable(true), .credentialUnreadable(true), .isAuthenticating(true), .authenticationFeedback(text), .accountFullName("Nome Finto"),
            .root(id: Upgrade402Fixture.rootID, url: url, authorization: .authorized), .rootMessage(text), .rootPrompt(prompt), .rootError(text), .recoveryBlocked(true),
            .enabledCourseIDs([1]), .courseFolders([1: "a"]), .courses([course]), .courseListFreshness(.current),
            .isLoadingCourses(true), .courseLoadError(text), .courseRenameErrors([1: text]), .renamingCourseID(1), .courseHues([1: 3]),
        ])
        #expect(new.changes(from: new).isEmpty)
    }

    // MARK: Mapping

    private func snapshot(_ configure: (inout EngineSnapshot) -> Void = { _ in }) -> EngineSnapshot {
        var snapshot = EngineSnapshot(
            generation: 1, language: .italian, settings: EngineSettings(),
            account: AccountSnapshot(state: .notConnected, feedback: nil, isAuthenticating: false, userID: nil, accountEpoch: 0),
            courses: CoursesSnapshot(), sync: SyncStatusSnapshot(), notifications: NotificationsSnapshot(),
            waitsCompleted: 0, lastRejection: nil, isShutDown: false)
        configure(&snapshot)
        return snapshot
    }

    @Test func theAccountIsMappedForEveryState() {
        let cases: [((inout AccountSnapshot) -> Void, AccountState, Bool)] = [
            ({ $0.state = .notConnected }, .notConnected, false), ({ $0.state = .connected }, .connected, true),
            ({ $0.state = .expired }, .expired, true),
        ]
        for (set, app, stored) in cases {
            let state = EngineViewState(snapshot {
                set(&$0.account)
                $0.account.displayName = "Nome Finto"
                $0.account.isAuthenticating = true
                $0.account.feedback = BilingualText("prova", "test")
            }, needsOnboardingAtLaunch: false)
            #expect(state.accountState == app)
            #expect(state.hasStoredCredential == stored)
            #expect(state.accountFullName == "Nome Finto")
            #expect(state.isAuthenticating)
            #expect(state.authenticationFeedback == BilingualText("prova", "test"))
        }
    }

    @Test(arguments: [
        RootAuthorization.noRoot, .unverified, .authorized, .needsConfirmation(.folderNotEmpty), .needsConfirmation(.unownedRecords),
        .differentOwner, .conflictingEvidence, .unusable, .unavailable(.folderNotReachable), .unavailable(.recoveryFailed),
        .unavailable(.databaseUnavailable),
    ])
    func theFolderIsMappedForEveryState(_ authorization: RootAuthorization) {
        let value = snapshot {
            $0.account.state = .connected
            $0.settings.apply(.rootPath(authorization == .noRoot ? nil : "/finto/Materiali"))
            $0.root.state = authorization
            $0.courses.recoveryBlocked = true
            $0.courses.rootError = BilingualText("errore", "error")
        }
        let state = EngineViewState(value, needsOnboardingAtLaunch: false)

        let hidden = authorization == .noRoot || authorization == .unavailable(.folderNotReachable)
        #expect(state.rootURL?.path == (hidden ? nil : "/finto/Materiali"))
        #expect(state.rootPrompt == RootPrompt(value))
        #expect(state.recoveryBlocked)
        #expect(state.rootError == BilingualText("errore", "error"))
    }

    @Test func onboardingLastsUntilItIsCompleted() {
        let open = snapshot()
        let completed = snapshot { $0.settings.apply(.onboardingCompleted(true)) }

        #expect(EngineViewState(open, needsOnboardingAtLaunch: true).needsOnboarding)
        #expect(!EngineViewState(completed, needsOnboardingAtLaunch: true).needsOnboarding)
        #expect(!EngineViewState(open, needsOnboardingAtLaunch: false).needsOnboarding)
    }
}
