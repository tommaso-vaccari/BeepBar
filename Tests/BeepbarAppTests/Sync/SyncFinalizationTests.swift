import Foundation
import CryptoKit
import Testing
import SQLite3
@testable import BeepbarCore
@testable import BeepbarApp
@testable import BeepbarEngine

struct SyncFinalizationTests {
    private static let timeKeyPrefix = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1."
    private static let summaryKeyPrefix = "io.github.tvaccari.beepbar.last-successful-summary.v1."

    /// A launch over a prepared install: the engine reads the folder and shows its saved result.
    @MainActor private static func launch(
        _ root: URL, _ database: SyncDatabase, _ rootID: UUID, _ defaults: UserDefaults, account: FakeAccount = FakeAccount(courses: [(1, "Course")]),
        runner: ScriptedSyncRunner = ScriptedSyncRunner()
    ) async -> WeBeepAuthenticationController {
        let controller = WeBeepAuthenticationController(
            testRootURL: root, database: database, rootID: rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: account.vault, defaults: defaults, syncRunner: runner)
        await controller.loadEngineCoursesForTesting()
        await controller.settleRunsForTesting()
        return controller
    }

    /// A folder, a registered root and throwaway preferences, for a test that launches over them.
    private struct Install {
        let root: URL
        let database: SyncDatabase
        let rootID = UUID()
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        let defaults: CountingDefaults

        init() async throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory).resolvingSymlinksInPath()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            defaults = CountingDefaults(suiteName: suite)!
        }

        var timeKey: String { SyncFinalizationTests.timeKeyPrefix + rootID.uuidString }
        var summaryKey: String { SyncFinalizationTests.summaryKeyPrefix + rootID.uuidString }
        /// The writes of the saved result; a launch also stores preferences and the index of folders.
        var resultWrites: [String] { defaults.writes.filter { $0.contains("last-successful-") } }

        func remove() {
            removeTestDefaults(suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static func oneConflict() -> Result<PendingChoiceCounts, any Error> {
        .success(PendingChoiceCounts(conflicts: 1, remoteChanges: 0))
    }

    /// A cold restore with conflicts retains the saved summary and its newer timestamp.
    @Test @MainActor func pendingColdRestoreShowsSavedSummary() async throws {
        let install = try await Install()
        defer { install.remove() }
        let item = SyncedItem(id: "new", name: "new.pdf", kind: .added)
        let course = CourseSyncCount(courseID: 1, courseFolder: "Course", added: 1, updated: 0, items: [item])
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 1, failures: 0, perCourse: [course])
        install.defaults.set(try JSONEncoder().encode(summary), forKey: install.summaryKey)
        install.defaults.set(200.0, forKey: install.timeKey)
        let runner = ScriptedSyncRunner()
        runner.setPending(Self.oneConflict())
        install.defaults.resetWrites()
        let controller = await Self.launch(install.root, install.database, install.rootID, install.defaults, runner: runner)
        #expect(controller.syncState == .conflicts(1, summary.withCompletionTime(atLeast: Date(timeIntervalSince1970: 200))))
        #expect(install.resultWrites.isEmpty)
        #expect(controller.lastSyncSummary?.perCourse.flatMap(\.items).map(\.name) == ["new.pdf"])
    }

    /// Successful sign-out removes every folder's saved result before the folder is reused.
    @Test @MainActor func signOutRetiresSavedResults() async throws {
        let install = try await Install()
        defer { install.remove() }
        let account = FakeAccount(courses: [(1, "Course")])
        let runner = ScriptedSyncRunner()
        let controller = await Self.launch(install.root, install.database, install.rootID, install.defaults, account: account, runner: runner)
        #expect(await controller.syncForTesting(runner, result: ScriptedSyncRunner.progress(added: 1)))
        #expect(controller.lastSyncSummary != nil)
        let secondKey = Self.summaryKeyPrefix + UUID().uuidString
        install.defaults.set(Data([1]), forKey: secondKey)
        await controller.signOut()
        await controller.settleRunsForTesting()
        #expect(controller.lastSyncSummary == nil)
        #expect(install.defaults.data(forKey: secondKey) == nil)
        let next = await Self.launch(install.root, install.database, install.rootID, install.defaults, account: account)
        #expect(next.syncState == .readyUnchecked)
    }

    /// Legacy timestamp-only state remains visible with conflicts without a restore write.
    @Test(arguments: [false, true]) @MainActor func pendingColdRestoreUsesLegacyTimestamp(_ corrupt: Bool) async throws {
        let install = try await Install()
        defer { install.remove() }
        install.defaults.set(123.0, forKey: install.timeKey)
        if corrupt { install.defaults.set(Data([1]), forKey: install.summaryKey) }
        let runner = ScriptedSyncRunner()
        runner.setPending(Self.oneConflict())
        install.defaults.resetWrites()
        let controller = await Self.launch(install.root, install.database, install.rootID, install.defaults, runner: runner)
        guard case .conflicts(1, let summary?) = controller.syncState else { Issue.record("Missing legacy result: \(controller.syncState)"); return }
        #expect(summary.completedAt == Date(timeIntervalSince1970: 123))
        #expect(install.resultWrites.isEmpty)
    }

    /// Repeating a conflict outcome updates only its timestamp, not its stored summary.
    @Test @MainActor func repeatedConflictResultWritesOnlyTime() async throws {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let clock = ManualEngineClock()
        let fixture = try await ScriptedRunFixture.make(clock: clock, defaults: defaults)
        defer { fixture.remove() }
        fixture.runner.setPending(Self.oneConflict())
        let progress = ScriptedSyncRunner.progress(added: 2, conflicts: 1)
        #expect(await fixture.controller.syncForTesting(fixture.runner, result: progress))
        defaults.resetWrites()
        clock.advance(by: 100)
        #expect(await fixture.controller.syncForTesting(fixture.runner, result: progress))
        let keys = defaults.writes.filter { $0.contains("last-successful-") }
        #expect(keys == [Self.timeKeyPrefix + fixture.rootID.uuidString])
    }

    /// Restoring a valid summary publishes every detail without writing the timestamp or JSON again.
    @Test @MainActor func restoredSummaryDoesNotPersistAgain() async throws {
        let install = try await Install()
        defer { install.remove() }
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 2, unchanged: 3, preservedLocal: 4, conflicts: 0, failures: 0)
        let bytes = try JSONEncoder().encode(summary)
        install.defaults.set(bytes, forKey: install.summaryKey)
        install.defaults.resetWrites()
        let controller = await Self.launch(install.root, install.database, install.rootID, install.defaults)
        #expect(controller.syncState == .synced(summary))
        #expect(install.resultWrites.isEmpty)
        #expect(install.defaults.data(forKey: install.summaryKey) == bytes)
    }

    /// #277: a launch that finds the language, the automatic-sync interval and the onboarding flag already stored
    /// writes none of them; the first launch, a changed value and an invalid stored interval still do.
    /// Fails on the code before #277, which wrote both keys at every launch.
    @Test func aLaunchWritesTheLanguageAndTheIntervalOnlyWhenTheyDiffer() {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        AppPreferences.persistLaunchPreferences(language: .italian, automaticInterval: 3_600, in: defaults)
        #expect(defaults.writes.count == 2, "the first launch stores both")
        defaults.resetWrites()
        AppPreferences.persistLaunchPreferences(language: .italian, automaticInterval: 3_600, in: defaults)
        #expect(defaults.writes.isEmpty, "an unchanged launch wrote preferences")
        AppPreferences.persistLaunchPreferences(language: .english, automaticInterval: 3_600, in: defaults)
        #expect(defaults.writes.count == 1)
        defaults.resetWrites()
        defaults.set(12_345, forKey: "io.github.tvaccari.beepbar.auto-sync-interval.v1")
        defaults.resetWrites()
        AppPreferences.persistLaunchPreferences(language: .english, automaticInterval: 28_800, in: defaults)
        #expect(defaults.writes.count == 1, "an invalid stored interval is corrected")
        #expect(defaults.object(forKey: "io.github.tvaccari.beepbar.auto-sync-interval.v1") as? Int == 28_800)

        // The onboarding flag: written once, then left alone at every launch.
        defaults.resetWrites()
        AppPreferences.markOnboardingCompletedAtLaunch(in: defaults)
        #expect(defaults.writes.count == 1)
        defaults.resetWrites()
        AppPreferences.markOnboardingCompletedAtLaunch(in: defaults)
        #expect(defaults.writes.isEmpty, "an already completed onboarding was written again")
    }

    /// Corrupt summaries fall back safely; timestamp-only installs migrate once, preserving old data.
    @Test(arguments: [false, true]) @MainActor func legacySummaryMigratesOnlyOnce(_ corrupt: Bool) async throws {
        let install = try await Install()
        defer { install.remove() }
        install.defaults.set(123.0, forKey: install.timeKey)
        if corrupt { install.defaults.set(Data("invalid".utf8), forKey: install.summaryKey) }
        let account = FakeAccount(courses: [(1, "Course")])
        install.defaults.resetWrites()
        let controller = await Self.launch(install.root, install.database, install.rootID, install.defaults, account: account)
        #expect(controller.lastSyncSummary?.completedAt == Date(timeIntervalSince1970: 123))
        // The timestamp is already what the migration would write, so only the new summary key is
        // written (#277: a key whose value did not change is not rewritten).
        #expect(install.resultWrites == [install.summaryKey])
        install.defaults.resetWrites()
        _ = await Self.launch(install.root, install.database, install.rootID, install.defaults, account: account)
        #expect(install.resultWrites.isEmpty)
    }

    /// A missing or corrupt summary without a legacy timestamp is not a successful reconciliation.
    @Test(arguments: [false, true]) @MainActor func missingSuccessfulStateDoesNotWrite(_ corrupt: Bool) async throws {
        let install = try await Install()
        defer { install.remove() }
        if corrupt { install.defaults.set(Data("invalid".utf8), forKey: install.summaryKey) }
        install.defaults.resetWrites()
        let controller = await Self.launch(install.root, install.database, install.rootID, install.defaults)
        #expect(controller.syncState == .readyUnchecked)
        #expect(install.resultWrites.isEmpty)
    }

    /// A newly completed sync persists all details, so the next launch has the same result.
    @Test @MainActor func completedSyncPersistsSummary() async throws {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let fixture = try await ScriptedRunFixture.make(defaults: defaults)
        defer { fixture.remove() }
        let item = SyncedItem(id: "new", name: "new.pdf", kind: .added)
        let course = CourseSyncCount(courseID: 1, courseFolder: "Course", added: 1, updated: 0, items: [item])
        #expect(await fixture.controller.syncForTesting(fixture.runner, result: ScriptedSyncRunner.progress(added: 1, perCourse: [course])))
        let bytes = try #require(defaults.data(forKey: Self.summaryKeyPrefix + fixture.rootID.uuidString))
        let summary = try JSONDecoder().decode(SyncCompletionSummary.self, from: bytes)
        #expect(summary == fixture.controller.lastSyncSummary)
        #expect(summary.perCourse == [course])
        #expect(defaults.double(forKey: Self.timeKeyPrefix + fixture.rootID.uuidString) == summary.completedAt.timeIntervalSince1970)
    }

    /// A sync with a failure is shown as partial and saves nothing: neither key is written and the
    /// previous result stays for the next launch (R01, #109). A failure takes precedence over a
    /// conflict.
    @Test(arguments: [(1, false), (1, true)]) @MainActor
    func syncWithFailuresOrConflictsSavesNothing(failures: Int, openConflict: Bool) async throws {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let rootID = UUID()
        let summaryKey = Self.summaryKeyPrefix + rootID.uuidString
        let timestampKey = Self.timeKeyPrefix + rootID.uuidString
        let previous = Self.syntheticSummary(details: 4, courses: 2, completedAt: Date(timeIntervalSince1970: 123))
        let previousBytes = try JSONEncoder().encode(previous)
        defaults.set(123.0, forKey: timestampKey)
        defaults.set(previousBytes, forKey: summaryKey)
        let fixture = try await ScriptedRunFixture.make(defaults: defaults, rootID: rootID)
        defer { fixture.remove() }
        if openConflict { fixture.runner.setPending(Self.oneConflict()) }
        await fixture.controller.settleRunsForTesting()
        defaults.resetWrites()
        let progress = ScriptedSyncRunner.progress(added: 2, conflicts: openConflict ? 1 : 0, failures: failures)
        #expect(await fixture.controller.syncForTesting(fixture.runner, result: progress))
        switch fixture.controller.syncState {
        case .partial(let summary) where failures > 0: #expect(summary.added == 2)
        case .conflicts(1, let summary?) where failures == 0: #expect(summary.added == 2)
        default: Issue.record("Unexpected state \(fixture.controller.syncState)")
        }
        #expect(defaults.writes.filter { [timestampKey, summaryKey].contains($0) }.isEmpty, "\(defaults.writes)")
        #expect(defaults.data(forKey: summaryKey) == previousBytes)
        #expect(defaults.double(forKey: timestampKey) == 123)
    }

    /// A first sync's result: `details` added files spread over `courses` courses, with ids of the
    /// coordinator's `course:module:/folder:name` form.
    private static func syntheticSummary(details: Int, courses: Int, completedAt: Date) -> SyncCompletionSummary {
        let perCourse = (0..<courses).map { index -> CourseSyncCount in
            let course = index + 1
            let items = stride(from: index, to: details, by: courses).map { SyncedItem(id: "\(course):100:/:file-\($0).pdf", name: "file-\($0).pdf", kind: .added) }
            return CourseSyncCount(courseID: Int64(course), courseFolder: "Course \(course)", added: items.count, updated: 0, items: items)
        }
        let progress = SyncProgress(completed: details, total: details, added: details, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0, perCourse: perCourse)
        return SyncCompletionSummary(progress: progress, completedAt: completedAt)
    }

    /// The account's choices are read by the controller on its own: a read that comes back after the
    /// account or the folder is gone publishes nothing.
    @Test(arguments: ["unchanged", "account", "root"]) @MainActor
    func delayedPendingChoicesCannotReplaceNewAccountOrSyncState(_ change: String) async throws {
        let fixture = try await ScriptedRunFixture.make()
        defer { fixture.remove() }
        try await fixture.database.insertConflict(Self.pendingConflict(fixture.rootID))
        let controller = fixture.controller
        await controller.settleEngineForTesting()
        let release = AsyncStream<Void>.makeStream()
        let read = try #require(controller.holdPendingChoicesReadForTesting {
            for await _ in release.stream { break }
        })
        // Changes of the app only, so that nothing starts a newer read: each is dropped by one check.
        if change == "account" { controller.forgetCourseListForTesting() }
        if change == "root" { controller.setRootIDForTesting(UUID()) }
        await controller.settleEngineForTesting()
        // A cancelled read would publish nothing whatever the account and the folder are.
        #expect(!read.isCancelled)
        release.continuation.yield()
        await read.value
        #expect(controller.conflicts.count == (change == "unchanged" ? 1 : 0))
    }

    private static func pendingConflict(_ rootID: UUID) throws -> ConflictRecord {
        ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending",
            relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"),
            baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open)
    }

    @Test(arguments: ["completion", "refresh"]) @MainActor
    func readFailurePreservesPendingChoicesWithoutRecordingSuccess(_ action: String) async throws {
        let center = SuspendedNotificationCenter(holding: .nothing)
        let fixture = try await ScriptedRunFixture.make(notificationCenter: center)
        defer { fixture.remove() }
        let change = RemoteChange(rootID: fixture.rootID, courseID: 1, remoteID: "old", kind: .removed,
            relativePath: try RelativePath("Course/old.pdf"), localSHA256: "local", isLocallyModified: false)
        _ = try await fixture.database.reconcileRemoteChanges(rootID: fixture.rootID, courseIDs: [1], desired: [change])
        try await fixture.database.insertConflict(Self.pendingConflict(fixture.rootID))
        let controller = fixture.controller
        await controller.reloadPendingChoicesForTesting()
        let beforeConflicts = controller.conflicts
        let beforeChanges = controller.remoteChanges
        #expect(beforeChanges.count == 1)
        #expect(beforeConflicts.count == 1)
        var connection: OpaquePointer?
        #expect(sqlite3_open(fixture.root.appending(path: "state.sqlite").path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        #expect(sqlite3_exec(connection, "UPDATE conflicts SET status = 'resolved'", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(connection, "DROP TABLE remote_changes", nil, nil, nil) == SQLITE_OK)
        fixture.runner.setPending(.failure(ScriptedSyncRunner.Injected()))
        if action == "completion" {
            #expect(await controller.syncForTesting(fixture.runner, result: ScriptedSyncRunner.progress(added: 1)))
        } else {
            await controller.reloadPendingChoicesForTesting()
        }
        #expect(controller.conflicts == beforeConflicts)
        #expect(controller.remoteChanges == beforeChanges)
        guard case .failed(.local) = controller.syncState else {
            Issue.record("A database read failure must be visible: \(controller.syncState)")
            return
        }
        #expect(!controller.isSyncActive)
        #expect(controller.lastSuccessfulTimestampForTesting() == 0)
        #expect(await center.sent.isEmpty)
    }

    @Test @MainActor func completedRunCannotBeCancelledWhileNotificationIsPending() async throws {
        let center = SuspendedNotificationCenter()
        let fixture = try await ScriptedRunFixture.make(notificationCenter: center)
        defer { fixture.remove() }
        let controller = fixture.controller
        #expect(await controller.syncForTesting(fixture.runner, result: ScriptedSyncRunner.progress(added: 1)))
        var started = center.started.stream.makeAsyncIterator()
        _ = await started.next()

        #expect(!controller.isSyncActive)
        #expect(controller.canSynchronize)
        let state = controller.syncState
        controller.cancelSynchronization()
        await controller.settleRunsForTesting()
        #expect(controller.syncState == state)

        center.release.continuation.yield()
    }

    @Test @MainActor func failedRunCannotBeCancelledWhileNotificationIsPending() async throws {
        let center = SuspendedNotificationCenter()
        let fixture = try await ScriptedRunFixture.make(notificationCenter: center)
        defer { fixture.remove() }
        let controller = fixture.controller
        controller.setAutomaticSync(enabled: true)
        await controller.settleEngineForTesting()
        let run = try #require(await controller.startAutomaticRunForTesting(fixture.runner))
        await controller.failRunForTesting(run, with: ScriptedSyncRunner.Injected())
        var started = center.started.stream.makeAsyncIterator()
        _ = await started.next()

        #expect(!controller.isSyncActive)
        #expect(controller.canSynchronize)
        #expect(controller.syncState == .failed(.partialSync))
        controller.cancelSynchronization()
        await controller.settleRunsForTesting()
        #expect(controller.syncState == .failed(.partialSync))

        center.release.continuation.yield()
    }

    // MARK: A result belongs to the folder it synced (#167)

    /// A folder picked while a sync of folder A runs leaves A in place, and A's result is saved
    /// under A only.
    @Test @MainActor func folderPickedWhileASyncStartsLeavesTheSyncedFolderInPlace() async throws {
        let fixture = try await TwoFolders()
        defer { fixture.remove() }
        let idB = UUID()
        try await fixture.database.registerRoot(id: idB, canonicalPath: fixture.folderB.path)
        let runner = ScriptedSyncRunner()
        let controller = await fixture.controller(runner)
        #expect(!controller.isSyncActive)
        let run = try #require(await controller.startRunForTesting(runner))

        await controller.useRootForTesting(fixture.folderB)

        #expect(controller.rootURL == fixture.folderA, "the folder changed under a running sync")
        #expect(controller.syncState == .syncing, "the picker replaced the running sync's state")
        #expect(controller.isSyncActive)

        await controller.finishRunForTesting(run, with: TwoFolders.progressA)
        #expect(controller.lastSyncSummary?.added == TwoFolders.progressA.added)
        #expect(fixture.savedSummary(for: fixture.idA)?.added == TwoFolders.progressA.added)
        #expect(fixture.savedSummary(for: idB) == nil, "folder B received folder A's result")
    }

    /// The same pick while the sync holds the folder lease: it must not replace the running sync's
    /// state with "Non è stato possibile usare questa cartella".
    @Test @MainActor func folderPickBlockedByTheSyncLeaseShowsNoErrorOverTheSync() async throws {
        let fixture = try await TwoFolders()
        defer { fixture.remove() }
        let runner = ScriptedSyncRunner()
        let controller = await fixture.controller(runner)
        let run = try #require(await controller.startRunForTesting(runner))
        let lease = try await controller.acquireOperationGateForTesting(.syncing(UUID()))

        await controller.useRootForTesting(fixture.folderB)

        #expect(controller.syncState == .syncing, "the picker's failure replaced the running sync's state")
        #expect(controller.rootURL == fixture.folderA)
        #expect(controller.isSyncActive)
        await lease.release()
        await controller.finishRunForTesting(run)
    }

    /// The folder cannot change under a run (the engine refuses it); a run whose account is retired
    /// anyway ends without publishing or saving anything, also when its pending choices cannot be read.
    @Test(arguments: [false, true]) @MainActor
    func syncWhoseAccountWentAwayEndsWithoutReporting(_ readFails: Bool) async throws {
        let fixture = try await TwoFolders()
        defer { fixture.remove() }
        let runner = ScriptedSyncRunner()
        let center = SuspendedNotificationCenter(holding: .nothing)
        let controller = await fixture.controller(runner, notificationCenter: center)
        if readFails { runner.setPending(.failure(ScriptedSyncRunner.Injected())) }
        let run = try #require(await controller.startRunForTesting(runner))
        await controller.useRootForTesting(fixture.folderB)
        #expect(controller.rootURL == fixture.folderA)

        controller.setDisconnectedForTesting()
        await controller.settleEngineForTesting()
        await controller.finishRunForTesting(run, with: TwoFolders.progressA)

        #expect(!controller.isSyncActive)
        #expect(controller.lastSyncSummary == nil)
        #expect(fixture.savedSummary(for: fixture.idA) == nil)
        #expect(controller.engineHostForTesting.engine.snapshot().sync.recentRuns.isEmpty, "a superseded run recorded an end")
        #expect(await center.sent.isEmpty)
    }
}

/// Folder A registered and current, folder B on disk and not yet registered, with throwaway
/// preferences: what #167's tests switch between.
private struct TwoFolders {
    static let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1."
    static let progressA = SyncProgress(completed: 7, total: 7, added: 7, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)
    let base: URL
    let folderA: URL
    let folderB: URL
    let databaseURL: URL
    let database: SyncDatabase
    let idA = UUID()
    let suite: String
    let defaults: UserDefaults

    init() async throws {
        base = FileManager.default.temporaryDirectory.appending(path: "two-folders-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        folderA = base.appending(path: "A", directoryHint: .isDirectory)
        folderB = base.appending(path: "B", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        databaseURL = base.appending(path: "state.sqlite")
        database = try SyncDatabase(url: databaseURL)
        try await database.registerRoot(id: idA, canonicalPath: folderA.path)
        suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defaults = UserDefaults(suiteName: suite)!
    }

    @MainActor func controller(_ runner: ScriptedSyncRunner, notificationCenter: NotificationCenterClient = InertNotificationCenter()) async -> WeBeepAuthenticationController {
        let account = FakeAccount(courses: [(1, "Course")])
        let controller = WeBeepAuthenticationController(
            testRootURL: folderA, database: database, rootID: idA, notificationCenter: notificationCenter, apiClient: account.client,
            downloader: account.downloader, credentialVault: account.vault, defaults: defaults, syncRunner: runner)
        await controller.loadEngineCoursesForTesting()
        return controller
    }

    func savedSummary(for rootID: UUID) -> SyncCompletionSummary? {
        defaults.data(forKey: Self.summaryKey + rootID.uuidString).flatMap { try? JSONDecoder().decode(SyncCompletionSummary.self, from: $0) }
    }

    func remove() {
        removeTestDefaults(suite)
        try? FileManager.default.removeItem(at: base)
    }
}

/// Holds the first permission read, the first send or nothing, while the test changes the account,
/// folder or run.
private actor SuspendedNotificationCenter: NotificationCenterClient {
    enum Holding { case authorization, send, nothing }
    nonisolated let started = AsyncStream<Void>.makeStream()
    nonisolated let release = AsyncStream<Void>.makeStream()
    private var held = false
    private let holding: Holding
    init(holding: Holding = .authorization) { self.holding = holding }
    private(set) var sent: [NotificationDestination] = []

    private func hold() async {
        held = true
        started.continuation.yield()
        for await _ in release.stream { break }
    }

    func authorization() async -> NotificationAuthorization {
        if !held && holding == .authorization { await hold() }
        return .allowed
    }
    func requestAuthorization() async {}
    func send(identifier: String, title: String, body: String, destination: NotificationDestination) async -> Bool {
        sent.append(destination)
        if holding == .send && !held { await hold() }
        return true
    }
    func identifiers() async -> [String] { [] }
    func withdraw(identifiers: [String]) async {}
}

extension SyncFinalizationTests {
    /// Old notices must be dropped after disconnect, folder changes, a newer run or its successful
    /// result; a discarded failure must also leave a subsequent genuine failure eligible.
    @Test(arguments: [false, true], ["disconnect", "root", "new-run", "new-result"]) @MainActor
    func obsoleteNotificationsAreDroppedWithoutRecording(failed: Bool, replacement: String) async throws {
        let center = SuspendedNotificationCenter()
        let fixture = try await ScriptedRunFixture.make(notificationCenter: center)
        defer { fixture.remove() }
        let controller = fixture.controller
        let runner = fixture.runner
        if failed {
            // Past the switch, whose own permission read would be the one held here instead of the delivery's.
            #expect(controller.engineHost.submit(.updateSettings([.autoSync(true)])) == .ok)
            await controller.settleEngineForTesting()
            let run = try #require(await controller.startAutomaticRunForTesting(runner))
            await controller.failRunForTesting(run, with: ScriptedSyncRunner.Injected())
        } else {
            #expect(await controller.syncForTesting(runner, result: ScriptedSyncRunner.progress(added: 1)))
        }
        var started = center.started.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(!controller.isSyncActive, "notification permission must not leave Cancel active")
        var newerRun: ScriptedRun?
        switch replacement {
        case "disconnect": controller.setDisconnectedForTesting()
        case "root": controller.setRootIDForTesting(UUID())
        case "new-run": newerRun = await controller.startRunForTesting(runner)
        default: #expect(await controller.syncForTesting(runner))
        }
        await controller.settleEngineForTesting()
        center.release.continuation.yield()
        await controller.waitForNotificationDeliveryForTesting()
        #expect(await center.sent.isEmpty)
        if newerRun != nil { await controller.cancelRunForTesting() }
        // After a disconnect or a folder change there is no run left to fail.
        if failed && (replacement == "new-run" || replacement == "new-result") {
            let run = try #require(await controller.startAutomaticRunForTesting(runner))
            await controller.failRunForTesting(run, with: ScriptedSyncRunner.Injected())
            await controller.settleEngineForTesting()
            await controller.waitForNotificationDeliveryForTesting()
            #expect(await center.sent == [.home], "discarded failure must not suppress the next genuine failure")
        }
    }
}


extension SyncFinalizationTests {
    /// Automatic completion keeps one validity snapshot for conflicts and its subsequent
    /// materials/failure notice, even when a disconnect or a new run occurs during the first send.
    @Test(arguments: [0, 1], ["disconnect", "new-run"]) @MainActor
    func automaticNotificationSequenceUsesOriginalResult(failures: Int, replacement: String) async throws {
        let center = SuspendedNotificationCenter(holding: .send)
        let fixture = try await ScriptedRunFixture.make(notificationCenter: center)
        defer { fixture.remove() }
        let controller = fixture.controller
        let runner = fixture.runner
        runner.setPending(.success(PendingChoiceCounts(conflicts: 1, remoteChanges: 0)))
        controller.setAutomaticSync(enabled: true)
        await controller.settleEngineForTesting()
        #expect(await controller.automaticSyncForTesting(runner, result: ScriptedSyncRunner.progress(added: 1, conflicts: 1, failures: failures)))
        var started = center.started.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(!controller.isSyncActive)
        var newerRun: ScriptedRun?
        if replacement == "disconnect" { controller.setDisconnectedForTesting() }
        else { newerRun = await controller.startRunForTesting(runner) }
        await controller.settleEngineForTesting()
        center.release.continuation.yield()
        await controller.waitForNotificationDeliveryForTesting()
        #expect(await center.sent == [.conflicts])
        if newerRun != nil { await controller.cancelRunForTesting() }
    }
}

/// Exercises actual resolver refusals and filesystem failures, rather than just their copy.
struct ConflictChoiceFeedbackTests {
    @Test(arguments: ["source-changed", "twin-changed", "io-error"]) @MainActor
    func remoteRefusalIsVisibleAndSuccessfulChoiceClearsIt(_ failure: String) async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        try fixture.write("mine", path: "Course/old.txt")
        try fixture.write("remote", path: "Course/new.txt")
        let oldHash = try await fixture.hash("Course/old.txt")
        let newHash = try await fixture.hash("Course/new.txt")
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: "old", relativePath: try RelativePath("Course/old.txt"), sha256: "original", remoteRevision: "1", courseID: 1, moduleID: 1))
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: "new", relativePath: try RelativePath("Course/new.txt"), sha256: newHash, remoteRevision: "1", courseID: 1, moduleID: 1))
        let change = RemoteChange(rootID: fixture.rootID, courseID: 1, remoteID: "old", kind: .reuploaded, relativePath: try RelativePath("Course/old.txt"), targetPath: try RelativePath("Course/new.txt"), newRemoteID: "new", localSHA256: oldHash, isLocallyModified: true)
        _ = try await fixture.database.reconcileRemoteChanges(rootID: fixture.rootID, courseIDs: [1], desired: [change])
        let controller = await fixture.controller()
        if failure == "source-changed" { try fixture.write("edited again", path: "Course/old.txt") }
        if failure == "twin-changed" { try fixture.write("edited new copy", path: "Course/new.txt") }
        if failure == "io-error" {
            // A blocked parent is a real traversal failure, not an injected result.
            try FileManager.default.removeItem(at: fixture.root.appending(path: "Course"))
            try fixture.write("blocked", path: "Course")
        }
        controller.resolve(change, with: .replaceNewCopy)
        try await waitForChoice(controller)
        let feedback = try #require(controller.conflictChoiceFeedback)
        if failure == "source-changed" { #expect(feedback.english.contains("changed in the meantime")) }
        else if failure == "twin-changed" { #expect(feedback.english.contains("was edited")) }
        else { #expect(feedback.english.contains("Couldn't carry out")) }
        #expect(!feedback.italian.isEmpty)
        #expect(try await fixture.database.remoteChange(rootID: fixture.rootID, id: change.id) != nil)
        controller.resolve(change, with: .keepBoth)
        try await waitForChoice(controller)
        #expect(controller.conflictChoiceFeedback == nil)
        #expect(try await fixture.database.remoteChange(rootID: fixture.rootID, id: change.id) == nil)
    }

    @Test(arguments: [false, true]) @MainActor
    func ordinaryConflictRefusalAndFailureAreVisible(_ missingArtifact: Bool) async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        try fixture.write("mine", path: "Course/file.txt")
        let shownHash = try await fixture.hash("Course/file.txt")
        try fixture.write("remote", path: ".beepbar/conflicts/fixture/remote.txt")
        let remoteHash = try await fixture.hash(".beepbar/conflicts/fixture/remote.txt")
        let conflict = ConflictRecord(id: UUID(), rootID: fixture.rootID, remoteID: "file", relativePath: try RelativePath("Course/file.txt"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/fixture/remote.txt"), baseSHA256: "original", localSHA256: shownHash, remoteSHA256: remoteHash, remoteRevision: "2", detectedAt: .now, status: .open)
        try await fixture.database.insertConflict(conflict)
        if missingArtifact { try FileManager.default.removeItem(at: fixture.root.appending(path: ".beepbar/conflicts/fixture/remote.txt")) }
        else { try fixture.write("edited again", path: "Course/file.txt") }
        let controller = await fixture.controller()
        controller.resolve(conflict, with: .useRemote)
        try await waitForChoice(controller)
        let feedback = try #require(controller.conflictChoiceFeedback)
        #expect(feedback.english.contains(missingArtifact ? "Couldn't finish resolving" : "changed in the meantime"))
        #expect(try String(contentsOf: fixture.root.appending(path: "Course/file.txt"), encoding: .utf8) == (missingArtifact ? "mine" : "edited again"))
        // The next successful choice clears the reason, even if the first conflict was superseded.
        let pending = try #require(try await fixture.database.conflicts(rootID: fixture.rootID).first)
        controller.resolve(pending, with: .keepLocal)
        try await waitForChoice(controller)
        #expect(controller.conflictChoiceFeedback == nil)
    }

    /// Proves that a choice in Conflicts about a file Moodle moved or uploaded again, blocked by an
    /// interrupted move whose path cannot be read, names that path (the same message a sync shows)
    /// instead of the generic "Impossibile completare la scelta", and leaves the choice open.
    /// docs/sync-behavior §4.1 promises "the window says which path". Fails if `resolve(_:with:)`
    /// stops catching `RemoteMoveRecoveryError` (#184).
    @Test @MainActor func aChoiceBlockedByAnUnreadableMoveNamesThePath() async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        try fixture.write("mine", path: "Course/old.txt")
        try fixture.write("remote", path: "Course/new.txt")
        let change = RemoteChange(rootID: fixture.rootID, courseID: 1, remoteID: "old", kind: .reuploaded, relativePath: try RelativePath("Course/old.txt"), targetPath: try RelativePath("Course/new.txt"), newRemoteID: "new", localSHA256: try await fixture.hash("Course/old.txt"), isLocallyModified: true)
        _ = try await fixture.database.reconcileRemoteChanges(rootID: fixture.rootID, courseIDs: [1], desired: [change])
        let destination = try RelativePath("Course/Moved/a.txt")
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [
            PendingRemoteMove(batchID: UUID(), remoteID: "interrupted", from: try RelativePath("Course/Lezioni/a.txt"), to: destination, sha256: String(repeating: "0", count: 64), placement: nil),
        ])
        // A Finder alias where the moved file's folder should be: recovery cannot read it.
        try FileManager.default.createSymbolicLink(at: fixture.root.appending(path: "Course/Moved"), withDestinationURL: fixture.root)
        let controller = await fixture.controller()

        // "Tieni entrambi" touches no file, yet it is blocked too, as documented.
        controller.resolve(change, with: .keepBoth)
        try await waitForChoice(controller)

        #expect(controller.conflictChoiceFeedback == WeBeepAuthenticationController.unreadableMoveMessage(destination))
        #expect(try await fixture.database.remoteChange(rootID: fixture.rootID, id: change.id) != nil)
    }

    /// Proves that "Organizza cartelle" blocked by an interrupted move whose path cannot be read
    /// shows that path in the sheet: the real `ModulePathMigrator.preview` error goes through the
    /// sheet's own mapping (`moduleFoldersMessage`). Fails if the mapping drops
    /// `RemoteMoveRecoveryError` back to "Operazione non riuscita" (#184).
    @Test @MainActor func organizingFoldersBlockedByAnUnreadableMoveNamesThePath() async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        let destination = try RelativePath("Course/Moved/a.txt")
        try await fixture.database.beginRemoteMoves(rootID: fixture.rootID, [
            PendingRemoteMove(batchID: UUID(), remoteID: "interrupted", from: try RelativePath("Course/Lezioni/a.txt"), to: destination, sha256: String(repeating: "0", count: 64), placement: nil),
        ])
        try FileManager.default.createDirectory(at: fixture.root.appending(path: "Course"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.root.appending(path: "Course/Moved"), withDestinationURL: fixture.root)
        let migrator = ModulePathMigrator(rootID: fixture.rootID, database: fixture.database, fileStore: try FileStore(root: fixture.root), gate: RootOperationGate(), apiClient: WeBeepAPIClient(session: URLSession(configuration: .ephemeral)))
        let contents = RemoteCourseContents(sections: [RemoteContentSection(id: 3, name: "Resources", modules: [RemoteContentModule(id: 7, name: "Slides", files: [])])], issueCount: 0)

        var message: String?
        do { _ = try await migrator.preview(courseID: 1, moduleID: 7, courseFolder: "Course", action: .set, folder: "Custom", contents: contents) }
        catch { message = engineModuleFolderMessage(error) }

        #expect(message == WeBeepAuthenticationController.unreadableMoveMessage(destination).text)
    }

    /// Proves that "Organizza cartelle" refuses while a course-folder rename is unfinished (#183)
    /// and says to restart BeepBar: the real `ModulePathMigrator.preview` error goes through the
    /// sheet's own mapping. The window still shows the old folder name then, so a plan built from
    /// it would create the old folder and split the course (RA-004 of PR #225). Fails if the
    /// migrator lets the preview run, or if the mapping falls back to a generic message.
    @Test @MainActor func organizingFoldersDuringAnUnfinishedCourseRenameSaysToRestart() async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        let store = try FileStore(root: fixture.root)
        let identity = try await store.ensureTopLevelDirectory("Course").identity
        try await fixture.database.upsertScope(SyncScope(rootID: fixture.rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true, managedDirectory: identity))
        // What a rename whose flush failed leaves: the folder renamed on disk, the row pending.
        try FileManager.default.moveItem(at: fixture.root.appending(path: "Course"), to: fixture.root.appending(path: "Renamed"))
        try await fixture.database.beginScopeMove(PendingScopeMove(id: UUID(), rootID: fixture.rootID, courseID: 1, oldFolder: "Course", newFolder: "Renamed"))
        let migrator = ModulePathMigrator(rootID: fixture.rootID, database: fixture.database, fileStore: store, gate: RootOperationGate(), apiClient: WeBeepAPIClient(session: URLSession(configuration: .ephemeral)))
        let contents = RemoteCourseContents(sections: [RemoteContentSection(id: 3, name: "Resources", modules: [RemoteContentModule(id: 7, name: "Slides", files: [])])], issueCount: 0)

        var message: String?
        do { _ = try await migrator.preview(courseID: 1, moduleID: 7, courseFolder: "Course", action: .set, folder: "Custom", contents: contents) }
        catch { message = engineModuleFolderMessage(error) }

        #expect(message == WeBeepAuthenticationController.pendingFolderRenameMessage.text)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "Course").path))
        #expect(try await fixture.database.pendingScopeMoves().count == 1)
    }

    @Test @MainActor func lateDatabaseFailureDoesNotPromiseLocalPreservation() async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        try fixture.write("mine", path: "Course/file.txt")
        try fixture.write("remote", path: ".beepbar/conflicts/fixture/remote.txt")
        let conflict = ConflictRecord(id: UUID(), rootID: fixture.rootID, remoteID: "file", relativePath: try RelativePath("Course/file.txt"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/fixture/remote.txt"), baseSHA256: "original", localSHA256: try await fixture.hash("Course/file.txt"), remoteSHA256: try await fixture.hash(".beepbar/conflicts/fixture/remote.txt"), remoteRevision: "2", detectedAt: .now, status: .open)
        try await fixture.database.insertConflict(conflict)
        var connection: OpaquePointer?
        #expect(sqlite3_open(fixture.root.appending(path: "state.sqlite").path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        #expect(sqlite3_exec(connection, "CREATE TRIGGER reject_resolution BEFORE UPDATE OF status ON conflicts BEGIN SELECT RAISE(ABORT, 'injected late failure'); END", nil, nil, nil) == SQLITE_OK)
        let controller = await fixture.controller()
        controller.resolve(conflict, with: .useRemote)
        try await waitForChoice(controller)
        #expect(try String(contentsOf: fixture.root.appending(path: "Course/file.txt"), encoding: .utf8) == "remote")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).count == 1)
        let feedback = try #require(controller.conflictChoiceFeedback)
        #expect(feedback.english == "Couldn't finish resolving this conflict. Check the file and refresh before retrying.")
        #expect(!feedback.italian.contains("nessun file locale"))
    }

    @Test(arguments: [false, true]) @MainActor
    func changedRootOrDisconnectClearsChoiceFeedback(_ disconnect: Bool) async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        let conflict = ConflictRecord(id: UUID(), rootID: fixture.rootID, remoteID: "missing", relativePath: try RelativePath("Course/missing.txt"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/missing.txt"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open)
        try await fixture.database.insertConflict(conflict)
        let controller = await fixture.controller()
        controller.resolve(conflict, with: .useRemote)
        try await waitForChoice(controller)
        #expect(controller.conflictChoiceFeedback != nil)
        if disconnect { controller.setDisconnectedForTesting() }
        else { controller.setRootIDForTesting(UUID()) }
        await controller.settleEngineForTesting()
        #expect(controller.conflictChoiceFeedback == nil)
    }

    /// Waits until the controller's resolve `Task` has finished.
    ///
    /// The old version spun on `Task.yield()` with a 5 s deadline and threw `CocoaError(.userCancelled)`
    /// (the "Code=3072 The operation was cancelled" seen in CI run 38532584874). Under the full parallel
    /// suite the whole process stalled for ~12 s (every test in that window reports ~12.3 s), so the
    /// resolve Task (database + file store hops) was starved, not stuck, and the short deadline fired.
    /// The yield loop also kept the main actor busy, competing with the Task it waited for. Now it
    /// sleeps between checks with a generous deadline; a real hang still fails, with a message that
    /// says what was waited for.
    @MainActor private func waitForChoice(_ controller: WeBeepAuthenticationController) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while controller.resolvingConflictID != nil || controller.resolvingRemoteChangeID != nil {
            guard ContinuousClock.now < deadline else {
                Issue.record("The conflict choice never finished (resolving flags still set after 60 s).")
                return
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}

private struct ChoiceFixture {
    let root: URL
    let database: SyncDatabase
    let rootID = UUID()

    init() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
    }

    func write(_ value: String, path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
    }

    func hash(_ path: String) async throws -> String {
        let data = try Data(contentsOf: root.appending(path: path))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A signed-in controller over the real folder and resolver, with the open choices read.
    @MainActor func controller() async -> WeBeepAuthenticationController {
        let account = FakeAccount(courses: [(1, "Course")])
        let controller = WeBeepAuthenticationController(
            testRootURL: root, database: database, rootID: rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: account.vault)
        await controller.loadEngineCoursesForTesting()
        await controller.settleRunsForTesting()
        return controller
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
