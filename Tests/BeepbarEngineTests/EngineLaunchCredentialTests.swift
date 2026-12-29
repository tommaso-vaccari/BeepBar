@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// What a launch removes for a credential that is gone, and keeps for one it only cannot read
/// (4.0.x `credentialIsGone`, #464). Exclusions stay with the folder (#581).
@Suite(.timeLimit(.minutes(1))) struct EngineLaunchCredentialTests {
    private typealias Install = EngineCoursesTests.Install
    private let helpers = EngineCoursesTests()
    private let otherRoot = UUID()

    enum Gone: CaseIterable, Sendable { case absent, corrupt }

    private func install(_ gone: Gone?) async throws -> Install {
        let install = try await Install.make(token: gone == .absent ? nil : "A")
        if gone == .corrupt { install.fakes.credentials.failLoads(with: .corrupt) }
        return install
    }

    private func resultKeys(_ install: Install) -> [String] {
        [install.rootID, otherRoot].flatMap {
            [EngineSettings.Key.lastSuccessfulSummaryPrefix + $0.uuidString, EngineSettings.Key.lastSuccessfulReconciliationPrefix + $0.uuidString]
        }
    }

    /// Results of the folder in use and of another one, and a queued failure notification.
    private func seed(_ install: Install) throws {
        let settings = install.fakes.settings
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 100), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        for root in [install.rootID, otherRoot] {
            EngineSettings.setLastSuccessfulSummary(try JSONEncoder().encode(summary), in: settings, root: root)
            EngineSettings.setLastSuccessfulReconciliation(summary.completedAt, in: settings, root: root)
        }
        let queue = #"{"schemaVersion":1,"lastID":3,"items":[{"id":3,"kind":"partialSync","titleIt":"t","titleEn":"t","bodyIt":"b","bodyEn":"b","actionIds":["open"],"destination":"home","createdAt":0,"excluded":[]}]}"#
        settings.set(.data(Data(queue.utf8)), for: EngineSettings.Key.notificationQueue)
    }

    private func start(_ install: Install, cache: Bool = true) async -> (BeepbarEngine, EventRecorder) {
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in FakeSyncRunner() }
        if !cache { platform.courseListCache = nil }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()
        return (engine, recorder)
    }

    private func queuedIDs(_ install: Install) -> [Int64] {
        BeepbarEngine.loadNotifications(from: install.fakes.settings).items.map(\.id)
    }

    private func expectRemoved(_ install: Install, sourceLocation: SourceLocation = #_sourceLocation) {
        for key in resultKeys(install) { #expect(install.fakes.settings.value(key) == nil, "\(key)", sourceLocation: sourceLocation) }
        #expect(queuedIDs(install) == [], sourceLocation: sourceLocation)
        #expect(BeepbarEngine.loadNotifications(from: install.fakes.settings).lastID == 3, sourceLocation: sourceLocation)
    }

    @Test(arguments: Gone.allCases) func aGoneCredentialRemovesEveryFoldersResultAndKeepsTheExclusions(_ gone: Gone) async throws {
        let install = try await install(gone)
        defer { install.remove() }
        try seed(install)
        try await install.database.beginExclusion(rootID: install.rootID, ExcludedItem(
            remoteID: "excluded", courseID: 1, moduleID: 10, relativePath: try RelativePath("Analisi I/file.pdf"), baseSHA256: "sha",
            remoteRevision: "1", placement: nil, userPlacement: nil, localSHA256: "sha", isLocallyModified: false,
            identity: DirectoryIdentity(device: 1, inode: 1), trashLocation: nil, latestRemoteRevision: "1", remoteUpdatedAt: nil,
            notifiedRevision: nil, excludedAt: Date(timeIntervalSince1970: 100), phase: .trashing))
        try await install.database.completeExclusion(rootID: install.rootID, remoteID: "excluded", at: nil, trashLocation: nil)

        let (engine, _) = await start(install)

        #expect(engine.snapshot().account.state == .notConnected)
        #expect(engine.snapshot().sync.phase == .loginRequired)
        #expect(engine.snapshot().notifications.items.isEmpty)
        expectRemoved(install)
        #expect(try await install.database.excludedItems(rootID: install.rootID).map(\.remoteID) == ["excluded"])
    }

    /// No saved course list to delete, and a folder move that did not finish: the results go all the same.
    @Test func aGoneCredentialRemovesTheResultsWithoutACacheAndOverUnfinishedWork() async throws {
        let install = try await install(.absent)
        defer { install.remove() }
        try seed(install)
        try await install.database.beginScopeMove(PendingScopeMove(
            id: UUID(), rootID: install.rootID, courseID: 1, oldFolder: "Analisi I", newFolder: "Analisi II"))

        _ = await start(install, cache: false)

        expectRemoved(install)
        #expect(try await install.database.pendingScopeMoves(rootID: install.rootID).count == 1)
    }

    /// Submitted before the launch has settled: the same account signing in keeps saved results,
    /// which must be gone by then.
    @Test func aSignInRightAfterTheLaunchFindsNoOldResult() async throws {
        let install = try await install(.absent)
        defer { install.remove() }
        try seed(install)
        install.fakes.validator.answer("B", .success(FakeAccountValidator.info(userID: 1)))
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in FakeSyncRunner() }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }

        let url = try #require(URL(string: "moodlemobile://token=" + Data("x:::B:::y".utf8).base64EncodedString()))
        #expect(engine.submit(.completeLogin(callbackURL: url, cookies: [])) == .ok)
        await helpers.until(engine, recorder) { $0.account.state == .connected }
        await engine.settleLaunch()

        for key in resultKeys(install) { #expect(install.fakes.settings.value(key) == nil, "\(key)") }
    }

    @Test func anUnreadableCredentialKeepsTheResultsAndTheQueue() async throws {
        let install = try await install(nil)
        defer { install.remove() }
        try seed(install)
        install.fakes.credentials.failLoads(with: .write)
        let before = resultKeys(install).map { install.fakes.settings.value($0) }

        _ = await start(install)

        #expect(resultKeys(install).map { install.fakes.settings.value($0) } == before)
        #expect(queuedIDs(install) == [3])
    }

    @Test(arguments: Gone.allCases) func aGoneCredentialWithNothingSavedWritesNoResultOrQueue(_ gone: Gone) async throws {
        let install = try await install(gone)
        defer { install.remove() }
        let settings = install.fakes.settings
        let written = settings.writes.count

        _ = await start(install)

        let prefixes = [
            EngineSettings.Key.lastSuccessfulSummaryPrefix, EngineSettings.Key.lastSuccessfulReconciliationPrefix,
            EngineSettings.Key.savedResultRoots, EngineSettings.Key.notificationQueue,
        ]
        #expect(settings.writes.dropFirst(written).filter { key in prefixes.contains { key.hasPrefix($0) } } == [])
    }
}
