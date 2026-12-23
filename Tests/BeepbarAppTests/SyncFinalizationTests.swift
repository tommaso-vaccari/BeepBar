import Foundation
import CryptoKit
import Testing
import SQLite3
@testable import BeepbarCore
@testable import BeepbarApp

struct SyncFinalizationTests {
    /// Refreshing pending choices must not replace a failed sync result.
    @Test @MainActor func pendingRefreshKeepsFailedState() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending", relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        controller.setSyncStateForTesting(.failed(.connectivity))
        await controller.reloadPendingChoicesForTesting()
        #expect(controller.conflicts.count == 1)
        #expect(controller.syncState == .failed(.connectivity))
    }

    /// A cold restore with conflicts retains the saved summary and its newer timestamp.
    @Test @MainActor func pendingColdRestoreShowsSavedSummary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending", relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let item = SyncedItem(id: "new", name: "new.pdf", kind: .added)
        let course = CourseSyncCount(courseID: 1, courseFolder: "Course", added: 1, updated: 0, items: [item])
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 1, failures: 0, perCourse: [course])
        defaults.set(try JSONEncoder().encode(summary), forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString)
        defaults.set(200.0, forKey: "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        defaults.resetWrites()
        await controller.restorePersistedSyncStateForTesting()
        #expect(controller.syncState == .conflicts(1, summary.withCompletionTime(atLeast: Date(timeIntervalSince1970: 200))))
        #expect(defaults.writes.isEmpty)
        #expect(controller.lastSyncSummary?.perCourse.flatMap(\.items).map(\.name) == ["new.pdf"])
    }

    /// A completed sync with pending conflicts saves its result for a later restore.
    @Test @MainActor func pendingCompletionPersistsNewSummary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending", relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        let operation = UUID()
        controller.setOperationForTesting(operation)
        await controller.completeSyncForTesting(operation, summary: SyncProgress(completed: 1, total: 1, added: 2, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 1, failures: 0))
        let data = try #require(defaults.data(forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString))
        #expect(try JSONDecoder().decode(SyncCompletionSummary.self, from: data) == controller.lastSyncSummary)
    }

    /// Passive refreshes cannot replace active, failed or partial states.
    @Test @MainActor func pendingRefreshStateMatrix() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        let states: [AppSyncState] = [.starting, .loginRequired, .needsFolder, .checking, .syncing, .cancelling, .partial(summary), .failed(.connectivity), .recoveryBlocked]
        for state in states {
            #expect(WeBeepAuthenticationController.pendingChoicesState(state, count: 0) == nil)
            #expect(WeBeepAuthenticationController.pendingChoicesState(state, count: 1) == nil)
            let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
            controller.setSyncStateForTesting(state)
            await controller.reloadPendingChoicesForTesting()
            #expect(controller.syncState == state)
        }
        #expect(WeBeepAuthenticationController.pendingChoicesState(.readyUnchecked, count: 1) == .conflicts(1, nil))
        #expect(WeBeepAuthenticationController.pendingChoicesState(.synced(summary), count: 1) == .conflicts(1, summary))
        #expect(WeBeepAuthenticationController.pendingChoicesState(.conflicts(2, summary), count: 1) == .conflicts(1, summary))
    }

    /// A refresh overlapping a cold decode cannot strand startup or publish the stale choices.
    @Test @MainActor func startupRestoreSurvivesOverlappingRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        defaults.set(try JSONEncoder().encode(summary), forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        controller.setSyncStateForTesting(.starting)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        controller.setBeforeRestoredSummaryPublicationForTesting {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        let restore = Task { await controller.restorePersistedSyncStateForTesting() }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        controller.setBeforeRestoredSummaryPublicationForTesting {}
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending", relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        await controller.reloadPendingChoicesForTesting()
        release.continuation.yield()
        await restore.value
        #expect(controller.syncState == .conflicts(1, summary))
        #expect(controller.conflicts.count == 1)
    }

    /// Successful sign-out removes every folder's saved result before the folder is reused.
    @Test @MainActor func signOutRetiresSavedResults() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, deleteCredential: {}, defaults: defaults)
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        controller.setSyncStateForTesting(synced: await EncodedSyncSummary.encode(summary))
        let secondKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + UUID().uuidString
        defaults.set(Data([1]), forKey: secondKey)
        await controller.signOut()
        #expect(defaults.data(forKey: secondKey) == nil)
        let next = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        await next.restorePersistedSyncStateForTesting()
        #expect(next.syncState == .readyUnchecked)
    }

    /// Resolving the last choice restores the result just completed, not an earlier sync.
    @Test @MainActor func resolvingLastConflictRestoresNewestResult() async throws {
        let fixture = try await ChoiceFixture()
        defer { fixture.remove() }
        try fixture.write("mine", path: "Course/file.txt")
        try fixture.write("remote", path: ".beepbar/conflicts/fixture/remote.txt")
        let conflict = ConflictRecord(id: UUID(), rootID: fixture.rootID, remoteID: "file", relativePath: try RelativePath("Course/file.txt"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/fixture/remote.txt"), baseSHA256: "original", localSHA256: try await fixture.hash("Course/file.txt"), remoteSHA256: try await fixture.hash(".beepbar/conflicts/fixture/remote.txt"), remoteRevision: "2", detectedAt: .now, status: .open)
        try await fixture.database.insertConflict(conflict)
        let controller = fixture.controller()
        let old = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 9, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        controller.setSyncStateForTesting(synced: await EncodedSyncSummary.encode(old))
        let operation = UUID()
        controller.setOperationForTesting(operation)
        await controller.completeSyncForTesting(operation, summary: SyncProgress(completed: 1, total: 1, added: 2, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 1, failures: 0))
        let newest = try #require(controller.lastSyncSummary)
        controller.resolve(conflict, with: .keepLocal)
        for _ in 0..<7_500 {
            if case .synced = controller.syncState { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(controller.resolvingConflictID == nil)
        guard case .synced(let restored) = controller.syncState else { Issue.record("Resolution did not restore the result"); return }
        #expect(restored.added == newest.added)
        #expect(abs(restored.completedAt.timeIntervalSince(newest.completedAt)) < 0.001)
        #expect(restored != old)
    }

    /// A refresh that started before a run cannot publish its old pending choices after it ends.
    @Test @MainActor func delayedRefreshCannotReplaceCompletedRun() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending", relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        controller.setBeforePendingChoicesForTesting {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        let refresh = Task { await controller.reloadPendingChoicesForTesting() }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        controller.setSyncStateForTesting(.syncing)
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        controller.setSyncStateForTesting(.synced(summary))
        release.continuation.yield()
        await refresh.value
        #expect(controller.syncState == .synced(summary))
        #expect(controller.conflicts.isEmpty)
    }

    /// Legacy timestamp-only state remains visible with conflicts without a restore write.
    @Test(arguments: [false, true]) @MainActor func pendingColdRestoreUsesLegacyTimestamp(_ corrupt: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending", relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        defaults.set(123.0, forKey: "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString)
        if corrupt { defaults.set(Data([1]), forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString) }
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        defaults.resetWrites()
        await controller.restorePersistedSyncStateForTesting()
        guard case .conflicts(1, let summary?) = controller.syncState else { Issue.record("Missing legacy result"); return }
        #expect(summary.completedAt == Date(timeIntervalSince1970: 123))
        #expect(defaults.writes.isEmpty)
    }

    /// Repeating a conflict outcome updates only its timestamp, not its stored summary.
    @Test @MainActor func repeatedConflictResultWritesOnlyTime() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending", relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"), baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        let progress = SyncProgress(completed: 1, total: 1, added: 2, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 1, failures: 0)
        let first = UUID()
        controller.setOperationForTesting(first)
        await controller.completeSyncForTesting(first, summary: progress)
        defaults.resetWrites()
        let second = UUID()
        controller.setOperationForTesting(second)
        await controller.completeSyncForTesting(second, summary: progress)
        let keys = defaults.writes.filter { $0.contains("last-successful-") }
        #expect(keys == ["io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString])
    }

    /// Restoring a valid summary publishes every detail without writing the timestamp or JSON again.
    @Test @MainActor func restoredSummaryDoesNotPersistAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 2, unchanged: 3, preservedLocal: 4, conflicts: 0, failures: 0)
        let key = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
        let bytes = try JSONEncoder().encode(summary)
        defaults.set(bytes, forKey: key)
        defaults.resetWrites()
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        defaults.resetWrites()
        await controller.restorePersistedSyncStateForTesting()
        #expect(controller.syncState == .synced(summary))
        #expect(defaults.writes.isEmpty)
        #expect(defaults.data(forKey: key) == bytes)
    }

    /// #277: a run with nothing new saves the last-sync time (written on purpose) and nothing else:
    /// the summary key is not rewritten for a summary that differs only by its time, a run that
    /// changed something still saves both, and a relaunch shows the time of the last run, not the
    /// older one left in the summary. Fails on the code before #277, which rewrote both keys at
    /// every successful run, and fails if the restore forgets the time key.
    @Test @MainActor func aRunWithNothingNewWritesOnlyTheLastSyncTime() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let timeKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString
        let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        func run(at time: Double, added: Int = 0) async -> EncodedSyncSummary {
            await EncodedSyncSummary.encode(SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: time), added: added, updated: 0, unchanged: 40, preservedLocal: 0, conflicts: 0, failures: 0))
        }

        // What building the controller's engine stores is not part of a result.
        await controller.settleEngineForTesting()
        defaults.resetWrites()
        controller.setSyncStateForTesting(synced: await run(at: 100))
        #expect(Set(defaults.writes) == [timeKey, summaryKey], "the first result saves both keys")
        defaults.resetWrites()

        controller.setSyncStateForTesting(synced: await run(at: 200))
        #expect(defaults.writes == [timeKey], "a run with nothing new rewrote more than the last-sync time")
        #expect(controller.lastSuccessfulTimestampForTesting() == 200)

        let relaunched = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        defaults.resetWrites()
        await relaunched.restorePersistedSyncStateForTesting()
        #expect(relaunched.lastSyncSummary?.completedAt == Date(timeIntervalSince1970: 200), "a relaunch showed the time of the summary key, not of the last run")
        #expect(defaults.writes.isEmpty)
        defaults.resetWrites()
        relaunched.setSyncStateForTesting(synced: await run(at: 300))
        #expect(defaults.writes == [timeKey], "after a restore the stored summary is known, so nothing new still writes only the time")

        defaults.resetWrites()
        relaunched.setSyncStateForTesting(synced: await run(at: 400, added: 2))
        #expect(Set(defaults.writes) == [timeKey, summaryKey], "a run that changed something must save its summary")
        let stored = try JSONDecoder().decode(SyncCompletionSummary.self, from: try #require(defaults.data(forKey: summaryKey)))
        #expect(stored.added == 2)
    }

    /// #277: a launch that finds the language, the automatic-sync interval and the onboarding flag already stored
    /// writes none of them; the first launch, a changed value and an invalid stored interval still do.
    /// Fails on the code before #277, which wrote both keys at every launch.
    @Test func aLaunchWritesTheLanguageAndTheIntervalOnlyWhenTheyDiffer() {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        WeBeepAuthenticationController.persistLaunchPreferences(language: .italian, automaticInterval: 3_600, in: defaults)
        #expect(defaults.writes.count == 2, "the first launch stores both")
        defaults.resetWrites()
        WeBeepAuthenticationController.persistLaunchPreferences(language: .italian, automaticInterval: 3_600, in: defaults)
        #expect(defaults.writes.isEmpty, "an unchanged launch wrote preferences")
        WeBeepAuthenticationController.persistLaunchPreferences(language: .english, automaticInterval: 3_600, in: defaults)
        #expect(defaults.writes.count == 1)
        defaults.resetWrites()
        defaults.set(12_345, forKey: "io.github.tvaccari.beepbar.auto-sync-interval.v1")
        defaults.resetWrites()
        WeBeepAuthenticationController.persistLaunchPreferences(language: .english, automaticInterval: 28_800, in: defaults)
        #expect(defaults.writes.count == 1, "an invalid stored interval is corrected")
        #expect(defaults.object(forKey: "io.github.tvaccari.beepbar.auto-sync-interval.v1") as? Int == 28_800)

        // The onboarding flag: written once, then left alone at every launch.
        defaults.resetWrites()
        WeBeepAuthenticationController.markOnboardingCompletedAtLaunch(in: defaults)
        #expect(defaults.writes.count == 1)
        defaults.resetWrites()
        WeBeepAuthenticationController.markOnboardingCompletedAtLaunch(in: defaults)
        #expect(defaults.writes.isEmpty, "an already completed onboarding was written again")
    }

    /// Corrupt summaries fall back safely; timestamp-only installs migrate once, preserving old data.
    @Test(arguments: [false, true]) @MainActor func legacySummaryMigratesOnlyOnce(_ corrupt: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let timestampKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString
        let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
        defaults.set(123.0, forKey: timestampKey)
        if corrupt { defaults.set(Data("invalid".utf8), forKey: summaryKey) }
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        defaults.resetWrites()
        await controller.restorePersistedSyncStateForTesting()
        #expect(controller.lastSyncSummary?.completedAt == Date(timeIntervalSince1970: 123))
        // The timestamp is already what the migration would write, so only the new summary key is
        // written (#277: a key whose value did not change is not rewritten).
        #expect(defaults.writes == [summaryKey])
        defaults.resetWrites()
        await controller.restorePersistedSyncStateForTesting()
        #expect(defaults.writes.isEmpty)
    }

    /// A missing or corrupt summary without a legacy timestamp is not a successful reconciliation.
    @Test(arguments: [false, true]) @MainActor func missingSuccessfulStateDoesNotWrite(_ corrupt: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        if corrupt { defaults.set(Data("invalid".utf8), forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString) }
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        defaults.resetWrites()
        await controller.restorePersistedSyncStateForTesting()
        #expect(controller.syncState == .readyUnchecked)
        #expect(defaults.writes.isEmpty)
    }

    /// A newly completed sync persists all details, so the next launch has the same result.
    @Test @MainActor func completedSyncPersistsSummary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        let operation = UUID()
        controller.setOperationForTesting(operation)
        let item = SyncedItem(id: "new", name: "new.pdf", kind: .added)
        let course = CourseSyncCount(courseID: 1, courseFolder: "Course", added: 1, updated: 0, items: [item])
        await controller.completeSyncForTesting(operation, summary: SyncProgress(completed: 1, total: 1, added: 1, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0, perCourse: [course]))
        let bytes = try #require(defaults.data(forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString))
        let summary = try JSONDecoder().decode(SyncCompletionSummary.self, from: bytes)
        #expect(summary == controller.lastSyncSummary)
        #expect(summary.perCourse == [course])
        #expect(defaults.double(forKey: "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString) == summary.completedAt.timeIntervalSince1970)
    }

    /// A decode finishing after a newer result, sign-out, root change or sync must not publish/save.
    @Test(arguments: ["sync", "signout", "root", "root-roundtrip", "replacement", "cancel"]) @MainActor
    func delayedSummaryCannotReplaceCurrentState(_ action: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let old = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        defaults.set(try JSONEncoder().encode(old), forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        controller.setBeforeRestoredSummaryPublicationForTesting {
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        let restore = Task { await controller.restorePersistedSyncStateForTesting() }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        switch action {
        case "sync": controller.setOperationForTesting(UUID()); controller.setSyncStateForTesting(.syncing)
        case "signout": controller.setDisconnectedForTesting()
            // The sign-out's own preference writes end here: only the late decode's are counted below.
            await controller.settleEngineForTesting()
        case "root": controller.setRootIDForTesting(UUID()); controller.setSyncStateForTesting(.needsFolder)
        case "root-roundtrip": controller.setRootIDForTesting(UUID()); controller.setRootIDForTesting(rootID)
        case "cancel": restore.cancel()
        default:
            let newer = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 456), added: 2, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
            controller.setSyncStateForTesting(.synced(newer))
        }
        let expected = controller.syncState
        defaults.resetWrites()
        release.continuation.yield()
        await restore.value
        #expect(controller.syncState == expected)
        #expect(defaults.writes.isEmpty)
    }

    /// A launch restore already decoding when Sync Now starts supplies the previous result even
    /// if the user cancels or there are no selected courses; it never replaces progress midway.
    @Test(arguments: [(true, true), (false, true), (true, false)]) @MainActor
    func earlyManualRunKeepsTheBootstrapResult(_ cancel: Bool, _ restoreStartsFirst: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let defaults = MemoryCountingDefaults.isolated()
        let previous = Self.syntheticSummary(details: 4, courses: 2, completedAt: Date(timeIntervalSince1970: 123))
        defaults.set(try JSONEncoder().encode(previous), forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString)
        defaults.resetWrites()
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        controller.setCoursesForTesting([RemoteCourseSummary(id: 2, shortName: "2", displayName: "Other", isVisible: true, startDate: nil, endDate: nil)])
        controller.setSyncStateForTesting(.starting)
        let decoding = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        controller.setBeforeRestoredSummaryPublicationForTesting {
            decoding.continuation.yield()
            for await _ in resume.stream { break }
        }
        let begin = AsyncStream<Void>.makeStream()
        let bootstrap = Task {
            defer { decoding.continuation.finish() }
            for await _ in begin.stream { break }
            await controller.applyLaunchBootstrapForTesting()
        }
        controller.holdLaunchBootstrapForTesting(bootstrap)
        var started = decoding.stream.makeAsyncIterator()
        if restoreStartsFirst {
            begin.continuation.yield()
            guard await started.next() != nil else { Issue.record("bootstrap did not decode the saved result"); return }
        }
        controller.synchronizeNow()
        if !restoreStartsFirst {
            begin.continuation.yield()
            guard await started.next() != nil else {
                Issue.record("bootstrap did not decode the saved result")
                await controller.waitForSyncForTesting()
                return
            }
        }
        if cancel { controller.cancelSynchronization(); controller.cancelSynchronization() }
        #expect(controller.syncState == (cancel ? .cancelling : .checking))
        resume.continuation.yield()
        await controller.waitForSyncForTesting()
        #expect(controller.syncState == .synced(previous))
        #expect(!controller.isSyncActive)
        #expect(!defaults.writes.contains("io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString))
        #expect(!defaults.writes.contains("io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString))
    }

    /// A launch recovery or sign-in problem remains visible when an early sync is cancelled.
    @Test(arguments: [true, false]) @MainActor
    func earlyCancellationKeepsBootstrapFailure(_ recoveryBlocked: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        controller.setSyncStateForTesting(.starting)
        let begin = AsyncStream<Void>.makeStream()
        let bootstrap = Task {
            for await _ in begin.stream { break }
            await controller.applyLaunchBootstrapForTesting(recoveryBlocked: recoveryBlocked, credentialPresent: false)
        }
        controller.holdLaunchBootstrapForTesting(bootstrap)
        controller.synchronizeNow()
        controller.cancelSynchronization()
        begin.continuation.yield()
        await controller.waitForSyncForTesting()
        #expect(controller.syncState == (recoveryBlocked ? .recoveryBlocked : .loginRequired))
        #expect(!controller.isSyncActive)
    }

    /// An early manual sync must stop after bootstrap blocks recovery, before course requests.
    @Test @MainActor func earlyManualRunStopsWhenBootstrapBlocksRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], files: [:])
        let vault = CredentialVault(read: { _ in token }, write: { _ in })
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault)
        controller.setSyncStateForTesting(.starting)
        let begin = AsyncStream<Void>.makeStream()
        let bootstrap = Task {
            for await _ in begin.stream { break }
            await controller.applyLaunchBootstrapForTesting(recoveryBlocked: true)
        }
        controller.holdLaunchBootstrapForTesting(bootstrap)
        controller.synchronizeNow()
        begin.continuation.yield()
        await controller.waitForSyncForTesting()
        #expect(controller.syncState == .recoveryBlocked)
        #expect(MoodleRecordingProtocol.requests(token: token).isEmpty)
        #expect(!controller.isSyncActive)
    }

    /// Two syncs in a row, each with a new successful result, then a third result published
    /// directly: as each returns, both keys already hold it, and the next launch shows the newest
    /// (R01, #109). The encode
    /// moved off the main actor; this guards what must not move with it. Fails if the save becomes
    /// a write that lands after the publication (fire-and-forget), if the encoded bytes are
    /// dropped, or if the newer result does not replace the older one, which the next launch would
    /// then show as the last sync.
    @Test @MainActor func newestCompletedResultIsSavedWithItsPublication() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
        let timestampKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        // A large result, then a small one: a background writer would finish the larger one last.
        for details in [2000, 3] {
            let progress = Self.syntheticProgress(details: details, courses: 10)
            let operation = UUID()
            controller.setOperationForTesting(operation)
            defaults.resetWrites()
            await controller.completeSyncForTesting(operation, summary: progress)
            let published = try #require(controller.lastSyncSummary)
            #expect(controller.syncState == .synced(published))
            #expect(published.perCourse == progress.perCourse)
            // Each key written once, the time first; the sync also saves unrelated keys.
            #expect(defaults.writes.filter { [timestampKey, summaryKey].contains($0) } == [timestampKey, summaryKey], "\(defaults.writes)")
            let bytes = try #require(defaults.data(forKey: summaryKey))
            #expect(try JSONDecoder().decode(SyncCompletionSummary.self, from: bytes) == published)
            #expect(defaults.double(forKey: timestampKey) == published.completedAt.timeIntervalSince1970)
        }
        // The same turn, with no suspension to let a deferred write catch up: once the result is
        // published, both keys already hold it. Fails if the save moves into a task.
        let direct = await EncodedSyncSummary.encode(Self.syntheticSummary(details: 3, courses: 1, completedAt: Date(timeIntervalSince1970: 456)))
        defaults.resetWrites()
        controller.setSyncStateForTesting(synced: direct)
        #expect(controller.syncState == .synced(direct.summary))
        #expect(defaults.writes == [timestampKey, summaryKey])
        #expect(defaults.data(forKey: summaryKey) == direct.data)
        #expect(defaults.double(forKey: timestampKey) == 456)
        let newest = controller.lastSyncSummary
        // The next launch: a new controller on a second handle of the same suite.
        // A separate `#require` so it checks a non-optional value (inline, the Optional parameter made it a no-op).
        let relaunchDefaults = try #require(UserDefaults(suiteName: suite))
        let relaunched = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: relaunchDefaults)
        await relaunched.restorePersistedSyncStateForTesting()
        #expect(relaunched.lastSyncSummary == newest)
        #expect(relaunched.lastSyncSummary?.completedAt == Date(timeIntervalSince1970: 456))
    }

    /// A sync's new result is encoded off the main thread (R01, #109): the encode of 15,000 file
    /// details takes longer than a frame. Fails if the completion path goes back to encoding
    /// inside the main-actor turn (`setSyncState(.synced)`), or if `EncodedSyncSummary.encode`
    /// runs on the main actor.
    @Test @MainActor func newResultIsEncodedOffTheMainThread() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: MemoryCountingDefaults.isolated())
        let operation = UUID()
        controller.setOperationForTesting(operation)
        await controller.completeSyncForTesting(operation, summary: Self.syntheticProgress(details: 50, courses: 3))
        #expect(controller.lastSyncSummary?.added == 50)
        #expect(controller.summaryEncodedOnMainThreadForTesting == false)
    }

    /// A sync cancelled, or replaced by a newer operation, while its result is being encoded
    /// publishes nothing and saves nothing: the previous result stays, whole, for the next launch
    /// (R01, #109). Cancelling is what "Esci" does before waiting for the sync. `signOut` is
    /// refused while a sync is active; the folder picker checks `isSyncActive` only when it
    /// starts, before its own awaits, a window that predates R01 and that this test does not
    /// cover. Fails if the new result is saved before the operation's guard, or if the guard stops
    /// covering the time spent encoding.
    @Test(arguments: ["cancel", "superseded"]) @MainActor
    func syncCancelledDuringTheEncodeKeepsThePreviousResult(_ invalidation: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
        let timestampKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString
        let previous = Self.syntheticSummary(details: 4, courses: 2, completedAt: Date(timeIntervalSince1970: 123))
        let previousBytes = try JSONEncoder().encode(previous)
        defaults.set(123.0, forKey: timestampKey)
        defaults.set(previousBytes, forKey: summaryKey)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        let operation = UUID()
        controller.setOperationForTesting(operation)
        controller.setSyncStateForTesting(.syncing)
        // The hook runs after the encode and before the operation's guard.
        let encoded = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        controller.setBeforeReconciliationStateForTesting {
            encoded.continuation.yield()
            for await _ in resume.stream { break }
        }
        defaults.resetWrites()
        let completion = Task { await controller.completeSyncForTesting(operation, summary: Self.syntheticProgress(details: 2000, courses: 10)) }
        controller.setOperationForTesting(operation, task: completion)
        var started = encoded.stream.makeAsyncIterator()
        _ = await started.next()
        // Set when the encode finished: proves the encode ran before the hook, so before the guard.
        #expect(controller.summaryEncodedOnMainThreadForTesting == false)
        if invalidation == "cancel" {
            controller.cancelSynchronization()
        } else {
            controller.setOperationForTesting(UUID())
            controller.setSyncStateForTesting(.syncing)
        }
        resume.continuation.yield()
        await completion.value
        #expect(controller.syncState == (invalidation == "cancel" ? .readyUnchecked : .syncing))
        #expect(defaults.writes.isEmpty)
        #expect(defaults.data(forKey: summaryKey) == previousBytes)
        #expect(defaults.double(forKey: timestampKey) == 123)
        // A separate `#require` so it checks a non-optional value (inline, the Optional parameter made it a no-op).
        let relaunchDefaults = try #require(UserDefaults(suiteName: suite))
        let relaunched = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: relaunchDefaults)
        await relaunched.restorePersistedSyncStateForTesting()
        #expect(relaunched.lastSyncSummary == previous)
    }

    /// A sync with a failure is shown as partial and saves nothing: neither key
    /// is written, the previous result stays for the next launch, and nothing is encoded (R01,
    /// #109). A failure takes precedence over a conflict, as before R01. Fails if the encode
    /// condition stops requiring no failures, which would end such a
    /// sync as "synced" and overwrite the last successful result.
    @Test(arguments: [(1, false), (1, true)]) @MainActor
    func syncWithFailuresOrConflictsSavesNothing(failures: Int, openConflict: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        if openConflict {
            try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending",
                relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"),
                baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        }
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
        let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
        let timestampKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString
        let previous = Self.syntheticSummary(details: 4, courses: 2, completedAt: Date(timeIntervalSince1970: 123))
        let previousBytes = try JSONEncoder().encode(previous)
        defaults.set(123.0, forKey: timestampKey)
        defaults.set(previousBytes, forKey: summaryKey)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        let operation = UUID()
        controller.setOperationForTesting(operation)
        defaults.resetWrites()
        let progress = SyncProgress(completed: 3, total: 3, added: 2, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: openConflict ? 1 : 0, failures: failures)
        await controller.completeSyncForTesting(operation, summary: progress)
        switch controller.syncState {
        case .partial(let summary) where failures > 0: #expect(summary.added == 2)
        case .conflicts(1, let summary?) where failures == 0: #expect(summary.added == 2)
        default: Issue.record("Unexpected state \(controller.syncState)")
        }
        #expect(defaults.writes.filter { [timestampKey, summaryKey].contains($0) }.isEmpty, "\(defaults.writes)")
        #expect(defaults.data(forKey: summaryKey) == previousBytes)
        #expect(defaults.double(forKey: timestampKey) == 123)
        #expect(controller.summaryEncodedOnMainThreadForTesting == nil)
    }

    /// A sync cancelled, or replaced, while its pending choices are read never encodes its result
    /// (R01, #109): the check before the encode spares a cancelled sync the work, about 19 ms at
    /// 15,000 details, which a quit would otherwise wait for. Nothing is published or saved.
    /// Fails if that check is removed, since the encode then runs and records where it ran.
    @Test(arguments: ["cancel", "superseded"]) @MainActor
    func syncCancelledBeforeTheEncodeSkipsIt(_ invalidation: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootID = UUID()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let defaults = MemoryCountingDefaults.isolated()
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
        let operation = UUID()
        controller.setOperationForTesting(operation)
        controller.setSyncStateForTesting(.syncing)
        let reading = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        controller.setBeforePendingChoicesForTesting {
            reading.continuation.yield()
            for await _ in resume.stream { break }
        }
        let completion = Task { await controller.completeSyncForTesting(operation, summary: Self.syntheticProgress(details: 2000, courses: 10)) }
        controller.setOperationForTesting(operation, task: completion)
        var started = reading.stream.makeAsyncIterator()
        _ = await started.next()
        if invalidation == "cancel" {
            controller.cancelSynchronization()
        } else {
            controller.setOperationForTesting(UUID())
            controller.setSyncStateForTesting(.syncing)
        }
        resume.continuation.yield()
        await completion.value
        #expect(controller.summaryEncodedOnMainThreadForTesting == nil)
        #expect(controller.syncState == (invalidation == "cancel" ? .readyUnchecked : .syncing))
        #expect(controller.lastSyncSummary == nil)
    }

    /// On-demand Release measurement of the save of a sync's new result (R01, #109), with
    /// synthetic details and a throwaway suite in a temporary folder (docs/benchmarks.md,
    /// "Persisted Activity summary save"). Per sample, each with its own `completedAt` as every
    /// real sync has, so no write repeats identical bytes:
    /// - `inline_turn`: `setSyncState(.synced)`, the main-actor turn that encodes and writes. This
    ///   was the completion path before R01 and stays the legacy-migration path;
    /// - `encode` and `writes`: its two parts alone;
    /// - `off_main_encode`: `EncodedSyncSummary.encode`, awaited from the main actor;
    /// - `turn`: `setSyncState(synced:)`, the main-actor turn of the completion path since R01,
    ///   which publishes and writes bytes already encoded.
    /// `details=0` has no course entries, as a sync with nothing new; it is the frequent case.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_PERSIST_BENCHMARK"] == "1")) @MainActor
    func benchmarkSummaryPersist() async throws {
        let runs = 5
        for details in [0, 1000, 5000, 15000] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let rootID = UUID()
            let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
            defer { removeTestDefaults(suite) }
            let defaults = CountingDefaults(suiteName: suite)!
            let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
            let summaryKey = "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString
            let timestampKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + rootID.uuidString
            let courses = details == 0 ? 0 : 10
            var samples: [String: [Double]] = [:]
            var bytes = 0
            /// Validity, outside the timed windows: two writes, holding every detail.
            func check(_ summary: SyncCompletionSummary) throws {
                #expect(defaults.writes == [timestampKey, summaryKey])
                let saved = try #require(defaults.data(forKey: summaryKey))
                #expect(try JSONDecoder().decode(SyncCompletionSummary.self, from: saved) == summary)
                #expect(controller.lastSyncSummary == summary)
                bytes = saved.count
            }
            // One warm-up, then `runs` samples.
            for run in 0...runs {
                let base = Double(run * 3 + 1)
                var timings: [String: Double] = [:]
                let inline = Self.syntheticSummary(details: details, courses: courses, completedAt: Date(timeIntervalSince1970: base))
                defaults.resetWrites()
                var start = ContinuousClock.now
                controller.setSyncStateForTesting(.synced(inline))
                timings["inline_turn"] = Self.milliseconds(ContinuousClock.now - start)
                try check(inline)

                let parts = Self.syntheticSummary(details: details, courses: courses, completedAt: Date(timeIntervalSince1970: base + 1))
                start = ContinuousClock.now
                let data = try JSONEncoder().encode(parts)
                let encodeEnd = ContinuousClock.now
                defaults.set(parts.completedAt.timeIntervalSince1970, forKey: timestampKey)
                defaults.set(data, forKey: summaryKey)
                timings["encode"] = Self.milliseconds(encodeEnd - start)
                timings["writes"] = Self.milliseconds(ContinuousClock.now - encodeEnd)

                let summary = Self.syntheticSummary(details: details, courses: courses, completedAt: Date(timeIntervalSince1970: base + 2))
                start = ContinuousClock.now
                let encoded = await EncodedSyncSummary.encode(summary)
                timings["off_main_encode"] = Self.milliseconds(ContinuousClock.now - start)
                #expect(!encoded.encodedOnMainThread)
                defaults.resetWrites()
                start = ContinuousClock.now
                controller.setSyncStateForTesting(synced: encoded)
                timings["turn"] = Self.milliseconds(ContinuousClock.now - start)
                try check(summary)
                guard run > 0 else { continue }
                for (name, value) in timings { samples[name, default: []].append(value) }
                print("PERSIST_BENCH details=\(details) bytes=\(bytes) " + timings.keys.sorted().map { "\($0)_ms=\(String(format: "%.3f", timings[$0]!))" }.joined(separator: " "))
            }
            func stats(_ values: [Double]) -> String {
                let sorted = values.sorted()
                // Nearest rank: with five samples the p95 is the maximum.
                let p95 = sorted[min(sorted.count - 1, Int((0.95 * Double(sorted.count)).rounded(.up)) - 1)]
                return String(format: "median=%.3f p95=%.3f", sorted[sorted.count / 2], p95)
            }
            print("PERSIST_SUMMARY details=\(details) bytes=\(bytes) runs=\(runs) " + ["inline_turn", "encode", "writes", "off_main_encode", "turn"].map { "\($0)_ms[\(stats(samples[$0]!))]" }.joined(separator: " "))
        }
    }

    /// A first sync's result: `details` added files spread over `courses` courses, with ids of the
    /// coordinator's `course:module:/folder:name` form, the shape the D05 restore benchmark uses.
    private static func syntheticSummary(details: Int, courses: Int, completedAt: Date) -> SyncCompletionSummary {
        SyncCompletionSummary(progress: syntheticProgress(details: details, courses: courses), completedAt: completedAt)
    }

    private static func syntheticProgress(details: Int, courses: Int) -> SyncProgress {
        let perCourse = (0..<courses).map { index -> CourseSyncCount in
            let course = index + 1
            let items = stride(from: index, to: details, by: courses).map { SyncedItem(id: "\(course):100:/:file-\($0).pdf", name: "file-\($0).pdf", kind: .added) }
            return CourseSyncCount(courseID: Int64(course), courseFolder: "Course \(course)", added: items.count, updated: 0, items: items)
        }
        return SyncProgress(completed: details, total: details, added: details, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0, perCourse: perCourse)
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    /// On-demand Release measurement of the actual controller restore, with synthetic file details.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_RESTORE_BENCHMARK"] == "1")) @MainActor
    func benchmarkSummaryRestore() async throws {
        for count in [1000, 15000] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let rootID = UUID()
            let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { removeTestDefaults(suite) }
        let defaults = CountingDefaults(suiteName: suite)!
            let items = (0..<count).map { SyncedItem(id: "1:100:/:file-\($0).pdf", name: "file-\($0).pdf", kind: .added) }
            let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 123), added: count, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [CourseSyncCount(courseID: 1, courseFolder: "Course", added: count, updated: 0, items: items)])
            let bytes = try JSONEncoder().encode(summary)
            defaults.set(bytes, forKey: "io.github.tvaccari.beepbar.last-successful-summary.v1." + rootID.uuidString)
            let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, defaults: defaults)
            for run in 0..<8 {
                defaults.resetWrites()
                let codecStart = ContinuousClock.now
                let decoded = try JSONDecoder().decode(SyncCompletionSummary.self, from: bytes)
                let decodeTime = ContinuousClock.now - codecStart
                let encodeStart = ContinuousClock.now
                _ = try JSONEncoder().encode(decoded)
                let encodeTime = ContinuousClock.now - encodeStart
                let start = ContinuousClock.now
                await controller.restorePersistedSyncStateForTesting()
                let elapsed = ContinuousClock.now - start
                #expect(controller.lastSyncSummary == summary)
                if run > 0 { print("RESTORE_BENCH files=\(count) bytes=\(bytes.count) ms=\(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15) writes=\(defaults.writes.count) decode_ms=\(Double(decodeTime.components.seconds) * 1000 + Double(decodeTime.components.attoseconds) / 1e15) encode_ms=\(Double(encodeTime.components.seconds) * 1000 + Double(encodeTime.components.attoseconds) / 1e15)") }
            }
        }
    }

    @Test(arguments: ["refresh-sync", "restore-sync", "refresh-signout", "restore-signout", "refresh-root", "restore-root"]) @MainActor
    func delayedPendingChoicesCannotReplaceNewAccountOrSyncState(_ action: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let conflict = ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending",
            relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"),
            baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open)
        try await database.insertConflict(conflict)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        let readStarted = AsyncStream<Void>.makeStream()
        let releaseRead = AsyncStream<Void>.makeStream()
        controller.setBeforePendingChoicesForTesting {
            readStarted.continuation.yield()
            for await _ in releaseRead.stream { break }
        }
        let read = Task {
            if action.hasPrefix("restore") { await controller.restorePersistedSyncStateForTesting() }
            else { await controller.reloadPendingChoicesForTesting() }
        }
        var started = readStarted.stream.makeAsyncIterator()
        _ = await started.next()
        let signingOut = action.hasSuffix("signout")
        let changingRoot = action.hasSuffix("root")
        if changingRoot {
            controller.setRootIDForTesting(UUID())
            controller.setSyncStateForTesting(.needsFolder)
        }
        else if signingOut { controller.setDisconnectedForTesting() }
        else {
            controller.setOperationForTesting(UUID())
            controller.setSyncStateForTesting(.syncing)
        }
        releaseRead.continuation.yield()
        await read.value
        #expect(controller.syncState == (changingRoot ? .needsFolder : signingOut ? .loginRequired : .syncing))
        #expect(controller.isSyncActive == (!signingOut && !changingRoot))
        #expect(controller.conflicts.isEmpty)
    }

    @Test(arguments: ["completion", "refresh", "restore"]) @MainActor
    func readFailurePreservesPendingChoicesWithoutRecordingSuccess(_ action: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "state.sqlite")
        let database = try SyncDatabase(url: url)
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let change = RemoteChange(rootID: rootID, courseID: 1, remoteID: "old", kind: .removed,
            relativePath: try RelativePath("Course/old.pdf"), localSHA256: "local", isLocallyModified: false)
        _ = try await database.reconcileRemoteChanges(rootID: rootID, courseIDs: [1], desired: [change])
        let conflict = ConflictRecord(id: UUID(), rootID: rootID, remoteID: "conflict",
            relativePath: try RelativePath("Course/conflict.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/conflict.pdf"),
            baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open)
        try await database.insertConflict(conflict)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        await controller.reloadPendingChoicesForTesting()
        let beforeConflicts = controller.conflicts
        let beforeChanges = controller.remoteChanges
        #expect(beforeChanges.count == 1)
        #expect(beforeConflicts.count == 1)
        var connection: OpaquePointer?
        #expect(sqlite3_open(url.path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        #expect(sqlite3_exec(connection, "UPDATE conflicts SET status = 'resolved'", nil, nil, nil) == SQLITE_OK)
        #expect(sqlite3_exec(connection, "DROP TABLE remote_changes", nil, nil, nil) == SQLITE_OK)
        var notificationSent = false
        controller.setBeforeNotificationForTesting { notificationSent = true }
        switch action {
        case "completion":
            let operationID = UUID()
            controller.setOperationForTesting(operationID)
            await controller.completeSyncForTesting(operationID, summary: SyncProgress(completed: 1, total: 1, added: 1, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
        case "refresh": await controller.reloadPendingChoicesForTesting()
        default: await controller.restorePersistedSyncStateForTesting()
        }
        #expect(controller.conflicts == beforeConflicts)
        #expect(controller.remoteChanges == beforeChanges)
        guard case .failed(.local) = controller.syncState else {
            Issue.record("A database read failure must be visible")
            return
        }
        #expect(!controller.isSyncActive)
        #expect(controller.lastSuccessfulTimestampForTesting() == 0)
        #expect(!notificationSent)
    }

    @Test @MainActor func cancellationDuringReconciliationDoesNotRestoreCompletedState() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        let operationID = UUID()
        controller.setOperationForTesting(operationID)
        controller.setSyncStateForTesting(.syncing)

        let reconciliationStarted = AsyncStream<Void>.makeStream()
        let resumeReconciliation = AsyncStream<Void>.makeStream()
        controller.setBeforeReconciliationStateForTesting {
            reconciliationStarted.continuation.yield()
            for await _ in resumeReconciliation.stream { break }
        }
        var notificationSent = false
        controller.setBeforeNotificationForTesting { notificationSent = true }
        let completion = Task {
            await controller.completeSyncForTesting(operationID, summary: SyncProgress(completed: 1, total: 1, added: 1, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
        }
        controller.setOperationForTesting(operationID, task: completion)
        var started = reconciliationStarted.stream.makeAsyncIterator()
        _ = await started.next()

        controller.setCourse(RemoteCourseSummary(id: 1, shortName: "1", displayName: "Course", isVisible: true, startDate: nil, endDate: nil), enabled: false)
        #expect(controller.enabledCourseIDs == [1])
        controller.cancelSynchronization()
        resumeReconciliation.continuation.yield()
        await completion.value

        #expect(controller.syncState == .readyUnchecked)
        #expect(!controller.isSyncActive)
        #expect(!notificationSent)
    }

    @Test @MainActor func completedRunCannotBeCancelledWhileNotificationIsPending() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        let operationID = UUID()
        controller.setOperationForTesting(operationID)

        let notificationStarted = AsyncStream<Void>.makeStream()
        let releaseNotification = AsyncStream<Void>.makeStream()
        controller.setBeforeNotificationForTesting {
            notificationStarted.continuation.yield()
            for await _ in releaseNotification.stream { break }
        }
        let completion = Task {
            await controller.completeSyncForTesting(operationID, summary: SyncProgress(completed: 1, total: 1, added: 1, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
        }
        var started = notificationStarted.stream.makeAsyncIterator()
        _ = await started.next()

        #expect(!controller.isSyncActive)
        #expect(controller.canSynchronize)
        let state = controller.syncState
        controller.cancelSynchronization()
        #expect(controller.syncState == state)

        releaseNotification.continuation.yield()
        await completion.value
    }

    @Test @MainActor func failedRunCannotBeCancelledWhileNotificationIsPending() async {
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory)
        let operationID = UUID()
        controller.setOperationForTesting(operationID)

        let notificationStarted = AsyncStream<Void>.makeStream()
        let releaseNotification = AsyncStream<Void>.makeStream()
        controller.setBeforeNotificationForTesting {
            notificationStarted.continuation.yield()
            for await _ in releaseNotification.stream { break }
        }
        let completion = Task { await controller.failSyncForTesting(operationID) }
        var started = notificationStarted.stream.makeAsyncIterator()
        _ = await started.next()

        #expect(!controller.isSyncActive)
        #expect(controller.canSynchronize)
        #expect(controller.syncState == .failed(.partialSync))
        controller.cancelSynchronization()
        #expect(controller.syncState == .failed(.partialSync))

        releaseNotification.continuation.yield()
        await completion.value
    }

    // MARK: A result belongs to the folder it synced (#167)

    /// The folder picker checked for a running sync before its awaits, and a sync of folder A
    /// started during them. The picker must leave A in place, and A's result must be saved
    /// under A only. Guards the re-check in `useRoot`: without it the folder becomes B mid-sync
    /// and A's result reaches B's keys or screen.
    @Test @MainActor func folderPickedWhileASyncStartsLeavesTheSyncedFolderInPlace() async throws {
        let fixture = try await TwoFolders()
        defer { fixture.remove() }
        let controller = fixture.controller()
        #expect(!controller.isSyncActive)
        // As `chooseRoot` does after its check: `useRoot` then waits (here, on the bootstrap).
        let (released, release) = AsyncStream<Void>.makeStream()
        controller.holdBootstrapForTesting(Task { for await _ in released {} })
        let pick = Task { await controller.useRootForTesting(fixture.folderB) }
        await Task.yield()

        let operation = UUID()
        controller.setOperationForTesting(operation)
        controller.setSyncStateForTesting(.syncing)
        release.finish()
        await pick.value

        #expect(controller.rootURL == fixture.folderA, "the folder changed under a running sync")
        #expect(controller.syncState == .syncing, "the picker replaced the running sync's state")
        #expect(controller.isSyncActive)

        await controller.completeSyncForTesting(operation, summary: TwoFolders.progressA)
        #expect(controller.lastSyncSummary?.added == TwoFolders.progressA.added)
        #expect(fixture.savedSummary(for: fixture.idA)?.added == TwoFolders.progressA.added)
        let idB = try await fixture.database.rootID(canonicalPath: fixture.folderB.resolvingSymlinksInPath().path)
        #expect(fixture.savedSummary(for: try #require(idB)) == nil, "folder B received folder A's result")
    }

    /// The same pick when the sync took the folder lease before the picker's recovery asked for
    /// it: the recovery fails as busy, and that failure must not replace the running sync's
    /// state with "Non è stato possibile usare questa cartella". Fails if `useRoot`'s catch
    /// reports failures of a folder it never adopted while a sync runs.
    @Test @MainActor func folderPickBlockedByTheSyncLeaseShowsNoErrorOverTheSync() async throws {
        let fixture = try await TwoFolders()
        defer { fixture.remove() }
        let controller = fixture.controller()
        let (released, release) = AsyncStream<Void>.makeStream()
        controller.holdBootstrapForTesting(Task { for await _ in released {} })
        let pick = Task { await controller.useRootForTesting(fixture.folderB) }
        await Task.yield()

        let operation = UUID()
        controller.setOperationForTesting(operation)
        controller.setSyncStateForTesting(.syncing)
        let lease = try await controller.acquireOperationGateForTesting(.syncing(operation))
        release.finish()
        await pick.value
        await lease.release()

        #expect(controller.syncState == .syncing, "the picker's failure replaced the running sync's state")
        #expect(controller.rootURL == fixture.folderA)
        #expect(controller.isSyncActive)
    }

    /// Defence in depth behind the picker: a run whose folder was replaced anyway, while it
    /// synced, while its pending choices were read, or while its result was encoded, ends as
    /// superseded. Nothing is published or saved, no recordings follow-up is recorded, the
    /// operation ends, and the new folder's own saved result is shown again. Fails if
    /// `completeSync`/`finishReconciliation` stop comparing the synced folder with the current
    /// one: A's result would then be shown over B (and saved under B before #167's save fix),
    /// and the run end recorded for a follow-up of the old folder.
    @Test(arguments: ["during-sync", "during-pending-choices", "during-encode"]) @MainActor
    func syncWhoseFolderChangedEndsWithoutReportingOverTheNewFolder(_ moment: String) async throws {
        let fixture = try await TwoFolders()
        defer { fixture.remove() }
        let controller = fixture.controller()
        let idB = UUID()
        try await fixture.database.registerRoot(id: idB, canonicalPath: fixture.folderB.path)
        let previousB = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 456), added: 2, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
        let previousBData = try JSONEncoder().encode(previousB)
        fixture.defaults.set(previousBData, forKey: TwoFolders.summaryKey + idB.uuidString)
        var notificationSent = false
        controller.setBeforeNotificationForTesting { notificationSent = true }

        let operation = UUID()
        controller.setOperationForTesting(operation)
        controller.setSyncStateForTesting(.checking)
        switch moment {
        case "during-sync": controller.setRootIDForTesting(idB)
        case "during-pending-choices": controller.setBeforePendingChoicesForTesting { controller.setRootIDForTesting(idB) }
        default: controller.setBeforeReconciliationStateForTesting { controller.setRootIDForTesting(idB) }
        }
        await controller.completeSyncForTesting(operation, summary: TwoFolders.progressA, syncedRootID: fixture.idA)

        #expect(!controller.isSyncActive)
        #expect(controller.lastSyncSummary == previousB, "B shows \(String(describing: controller.syncState)) instead of its own result")
        #expect(fixture.defaults.data(forKey: TwoFolders.summaryKey + idB.uuidString) == previousBData, "folder B received folder A's result")
        #expect(fixture.savedSummary(for: fixture.idA) == nil, "a result read against B's pending choices was saved")
        #expect(controller.takeRunEndForTesting(operation) == nil, "a superseded run recorded an end")
        #expect(!notificationSent)
    }

    /// The same superseded run when the pending choices read fails: the failure belongs to no
    /// run, so nothing is recorded for a recordings follow-up. Fails if the catch path of
    /// `completeSync` stops checking the folder (it would record `.pendingChoicesUnreadable`).
    @Test @MainActor func syncWhoseFolderChangedRecordsNoRunEndWhenTheReadFails() async throws {
        let fixture = try await TwoFolders()
        defer { fixture.remove() }
        let controller = fixture.controller()
        controller.setRootIDForTesting(UUID())
        var connection: OpaquePointer?
        #expect(sqlite3_open(fixture.databaseURL.path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        #expect(sqlite3_exec(connection, "DROP TABLE remote_changes", nil, nil, nil) == SQLITE_OK)

        let operation = UUID()
        controller.setOperationForTesting(operation)
        await controller.completeSyncForTesting(operation, summary: TwoFolders.progressA, syncedRootID: fixture.idA)

        #expect(!controller.isSyncActive)
        #expect(controller.takeRunEndForTesting(operation) == nil, "a superseded run recorded an end")
        #expect(fixture.savedSummary(for: fixture.idA) == nil)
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

    @MainActor func controller() -> WeBeepAuthenticationController {
        WeBeepAuthenticationController(testRootURL: folderA, database: database, rootID: idA, defaults: defaults)
    }

    func savedSummary(for rootID: UUID) -> SyncCompletionSummary? {
        defaults.data(forKey: Self.summaryKey + rootID.uuidString).flatMap { try? JSONDecoder().decode(SyncCompletionSummary.self, from: $0) }
    }

    func remove() {
        removeTestDefaults(suite)
        try? FileManager.default.removeItem(at: base)
    }
}

/// Holds the first real permission read while the controller can accept account/folder/run changes.
/// Subsequent reads proceed, so a later notification proves obsolete delivery did not poison deduplication.
private actor SuspendedNotificationCenter: NotificationCenterClient {
    nonisolated let started = AsyncStream<Void>.makeStream()
    nonisolated let release = AsyncStream<Void>.makeStream()
    private var held = false
    private let holdSend: Bool
    init(holdSend: Bool = false) { self.holdSend = holdSend }
    private(set) var sent: [NotificationDestination] = []

    func authorization() async -> NotificationAuthorization {
        if !held && !holdSend {
            held = true
            started.continuation.yield()
            for await _ in release.stream { break }
        }
        return .allowed
    }
    func requestAuthorization() async {}
    func send(identifier: String, title: String, body: String, destination: NotificationDestination) async {
        sent.append(destination)
        if holdSend && !held {
            held = true
            started.continuation.yield()
            for await _ in release.stream { break }
        }
    }
}

extension SyncFinalizationTests {
    /// Runs the actual coordinator after completion/failure, rather than the notification test hook.
    /// Old notices must be dropped after disconnect, folder changes, a newer run or its successful result;
    /// a discarded failure must also leave a subsequent genuine failure eligible for notification.
    @Test(arguments: [false, true], ["disconnect", "root", "new-run", "new-result"]) @MainActor
    func obsoleteNotificationsAreDroppedWithoutRecording(failed: Bool, replacement: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let center = SuspendedNotificationCenter()
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, notificationCenter: center)
        let operationID = UUID()
        controller.setOperationForTesting(operationID)
        let completion = Task {
            if failed { await controller.failSyncForTesting(operationID) }
            else {
                await controller.completeSyncForTesting(operationID, summary: SyncProgress(completed: 1, total: 1, added: 1, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
            }
        }
        var started = center.started.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(!controller.isSyncActive, "notification permission must not leave Cancel active")
        switch replacement {
        case "disconnect": controller.setDisconnectedForTesting()
        case "root": controller.setRootIDForTesting(UUID())
        case "new-run": controller.setOperationForTesting(UUID())
        default:
            let newer = UUID()
            controller.setOperationForTesting(newer)
            await controller.completeSyncForTesting(newer, summary: SyncProgress(completed: 0, total: 0, added: 0, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
        }
        center.release.continuation.yield()
        await completion.value
        #expect(await center.sent.isEmpty)
        if failed {
            let newerFailure = UUID()
            controller.setOperationForTesting(newerFailure)
            await controller.failSyncForTesting(newerFailure)
            #expect(await center.sent == [.home], "discarded failure must not suppress the next genuine failure")
        }
    }
}


extension SyncFinalizationTests {
    /// Real automatic completion keeps one validity snapshot for conflicts and its subsequent
    /// materials/failure notice, even when a disconnect or a new run occurs during the first send.
    @Test(arguments: [0, 1], ["disconnect", "new-run"]) @MainActor
    func automaticNotificationSequenceUsesOriginalResult(failures: Int, replacement: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.insertConflict(ConflictRecord(id: UUID(), rootID: rootID, remoteID: "pending",
            relativePath: try RelativePath("Course/pending.pdf"), incomingPath: try RelativePath(internal: ".beepbar/conflicts/pending.pdf"),
            baseSHA256: "base", localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open))
        let center = SuspendedNotificationCenter(holdSend: true)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, notificationCenter: center)
        let operationID = UUID()
        controller.setOperationForTesting(operationID)
        let completion = Task {
            await controller.completeSyncForTesting(operationID, summary: SyncProgress(completed: 2, total: 2, added: 1, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 1, failures: failures), automatic: true)
        }
        var started = center.started.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(!controller.isSyncActive)
        if replacement == "disconnect" { controller.setDisconnectedForTesting() }
        else { controller.setOperationForTesting(UUID()) }
        center.release.continuation.yield()
        await completion.value
        #expect(await center.sent == [.conflicts])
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
        let controller = fixture.controller()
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
        let controller = fixture.controller()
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
        let controller = fixture.controller()

        // "Tieni entrambi" touches no file, yet it is blocked too, as documented.
        controller.resolve(change, with: .keepBoth)
        try await waitForChoice(controller)

        #expect(controller.conflictChoiceFeedback == WeBeepAuthenticationController.unreadableMoveMessage(destination))
        #expect(try await fixture.database.remoteChange(rootID: fixture.rootID, id: change.id) != nil)
    }

    /// Proves that "Organizza cartelle" blocked by an interrupted move whose path cannot be read
    /// shows that path in the sheet: the real `ModulePathMigrator.preview` error goes through the
    /// sheet's own mapping (`moduleFolderErrorMessage`). Fails if the mapping drops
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
        catch { message = WeBeepAuthenticationController.moduleFolderErrorMessage(error) }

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
        catch { message = WeBeepAuthenticationController.moduleFolderErrorMessage(error) }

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
        let controller = fixture.controller()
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
        let controller = fixture.controller()
        controller.resolve(conflict, with: .useRemote)
        try await waitForChoice(controller)
        #expect(controller.conflictChoiceFeedback != nil)
        if disconnect { controller.setDisconnectedForTesting() }
        else { controller.setRootIDForTesting(UUID()) }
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

    @MainActor func controller() -> WeBeepAuthenticationController {
        WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
