import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp
import enum BeepbarApp.AccountState

/// `EngineHost` over a synthetic 4.0.2 installation (#464): no real data, network or account.
@Suite @MainActor struct EngineHostTests {
    /// What constructing the engine adds to a 4.0.2 installation. Nothing else may differ.
    static let newPreferences: Set<String> = [EngineSettings.Key.legacyRootRecord]

    private struct Harness {
        let install: Upgrade402Fixture
        let host: EngineHost
        let token: String

        @MainActor static func make(_ scenario: Upgrade402Fixture.Scenario, offline: Bool = false) throws -> (Harness, Upgrade402Fixture.Contents) {
            let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
            MoodleRecordingProtocol.setOffline(token: token, offline)
            let install = try Upgrade402Fixture.make(scenario, token: token)
            let before = try install.contents()
            var dependencies = EngineHost.Dependencies(
                defaults: install.defaults, applicationSupport: install.base.appending(path: "Application Support", directoryHint: .isDirectory))
            dependencies.network = MacNetworkStatus(source: NetworkPathSource(monitor: { _ in {} }, current: { nil }))
            dependencies.power = MacPowerStatus(lowPowerMode: { false })
            dependencies.log = MacEngineLog { _, _ in }
            dependencies.apiClient = { _ in MoodleRecordingProtocol.makeClient() }
            dependencies.downloader = { _ in MoodleRecordingProtocol.makeDownloader() }
            return (Harness(install: install, host: EngineHost(dependencies), token: token), before)
        }

        /// Waits for the host to publish a state that satisfies `condition`.
        @MainActor func wait(until condition: @escaping @MainActor (EngineViewState) -> Bool) async {
            if condition(host.viewState) { return }
            await withCheckedContinuation { continuation in
                host.onChange = { [weak host] _ in
                    guard let host, condition(host.viewState) else { return }
                    host.onChange = nil
                    continuation.resume()
                }
            }
        }

        @MainActor func remove() async {
            await host.stop().value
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

        await harness.host.stop().value

        try expectUntouched(harness.install, since: before)
        #expect(MoodleRecordingProtocol.requests(token: harness.token).isEmpty)
        harness.install.remove()
    }

    @Test(arguments: Upgrade402Fixture.Scenario.allCases)
    func stoppingAtOnceLosesNothing(_ scenario: Upgrade402Fixture.Scenario) async throws {
        let (harness, before) = try Harness.make(scenario)

        await harness.host.stop().value

        #expect(harness.host.engine.snapshot().isShutDown)
        try expectUntouched(harness.install, since: before)
        harness.install.remove()
    }

    @Test func aCommandAcceptedBeforeStoppingStillLands() async throws {
        let (harness, _) = try Harness.make(.signedIn)

        #expect(harness.host.submit(.updateSettings([.dataSaver(false)])) == .ok)
        let first = harness.host.stop()
        let second = harness.host.stop()

        #expect(harness.host.submit(.updateSettings([.dataSaver(true)])) != .ok)
        await first.value
        await second.value
        #expect(!harness.install.defaults.bool(forKey: harness.install.key("data-saver.v1")))
        harness.install.remove()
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

        await harness.host.stop().value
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
        await harness.host.stop().value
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
        let stopped = harness.host.stop()

        harness.host.apply(next)

        #expect(changes.isEmpty)
        await stopped.value
        harness.install.remove()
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
