import Combine
import Foundation
import Testing
import SQLite3
import BeepbarCore
@testable import BeepbarApp

struct CourseSelectionDuringRefreshTests {
    private let course = RemoteCourseSummary(id: 1, shortName: "1", displayName: "Course", isVisible: true, startDate: nil, endDate: nil)

    @Test @MainActor func courseSelectionCannotChangeDuringRefresh() {
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory)
        controller.setLoadingCoursesForTesting(true)
        controller.setCourse(course, enabled: false)
        #expect(controller.enabledCourseIDs == [1])
    }

    /// Logout clears the cache after earlier scope work; later queries may populate it again.
    @Test @MainActor func logoutClearsPreparedStatementsAfterPendingScopeWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, deleteCredential: {})
        let release = AsyncStream<Void>.makeStream()
        let write = Task {
            for await _ in release.stream { break }
            try? await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        }
        controller.setScopeWriteTaskForTesting(write)
        await controller.signOut()
        #expect(await database.statementCacheCounters().cached > 0)
        release.continuation.yield()
        await controller.waitForScopeWritesForTesting()
        #expect(await database.statementCacheCounters().cached == 0)
        #expect(try await database.scope(rootID: rootID, courseID: 1)?.enabled == true)
        #expect(await database.statementCacheCounters().cached > 0)
    }

    /// Changing site turns the courses of the university being left off (the engine, which makes every
    /// selection write) and clears the statements after the work already queued.
    @Test @MainActor func changingSiteClearsPreparedStatementsAfterPendingScopeWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        // Only a folder of the university being left is written to.
        let owner = try #require(SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 7))
        _ = try await database.bindRoot(id: rootID, owner: owner)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID)
        controller.setDisconnectedForTesting()
        await controller.settleEngineForTesting()
        let release = AsyncStream<Void>.makeStream()
        let write = Task {
            for await _ in release.stream { break }
            _ = try? await database.scopes(rootID: rootID)
        }
        controller.setScopeWriteTaskForTesting(write)
        controller.selectSite(MoodleSite.unipd[0])
        #expect(controller.selectedSite == MoodleSite.unipd[0])
        await controller.waitForSiteChangeForTesting()
        #expect(try await database.scope(rootID: rootID, courseID: 1)?.enabled == false)
        #expect(await database.statementCacheCounters().cached > 0)
        release.continuation.yield()
        await controller.waitForScopeWritesForTesting()
        #expect(await database.statementCacheCounters().cached == 0)
    }

    /// An unchanged refresh must not publish folders or selection again. With many courses,
    /// redundant assignments send one invalidation and copy the folder dictionary per course.
    /// `refreshingChangedCoursesPublishesEachChangeOnce` guards changes still reaching the UI.
    @Test @MainActor func refreshingUnchangedCoursesPublishesNothing() async throws {
        let (controller, _, _, cleanup) = try await restoredController()
        defer { cleanup() }

        var folderUpdates = 0
        var selectionUpdates = 0
        let folders = controller.$courseFolders.dropFirst().sink { _ in folderUpdates += 1 }
        let selection = controller.$enabledCourseIDs.dropFirst().sink { _ in selectionUpdates += 1 }
        defer { folders.cancel(); selection.cancel() }
        await controller.loadEngineCoursesForTesting()

        #expect(controller.courseFolders == [1: "Course"])
        #expect(controller.enabledCourseIDs == [1])
        #expect(folderUpdates == 0)
        #expect(selectionUpdates == 0)
    }

    /// Proves that a refresh still publishes a folder and a selection that changed in the database
    /// since the last one, each exactly once with the new value. Guards against a fix for the test
    /// above that skips the restore whenever the course list itself is unchanged.
    @Test @MainActor func refreshingChangedCoursesPublishesEachChangeOnce() async throws {
        let (controller, database, rootID, cleanup) = try await restoredController()
        defer { cleanup() }
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course renamed", enabled: false))

        var folderValues: [[Int64: String]] = []
        var selectionValues: [Set<Int64>] = []
        let folders = controller.$courseFolders.dropFirst().sink { folderValues.append($0) }
        let selection = controller.$enabledCourseIDs.dropFirst().sink { selectionValues.append($0) }
        defer { folders.cancel(); selection.cancel() }
        await controller.loadEngineCoursesForTesting()

        #expect(folderValues == [[1: "Course renamed"]])
        #expect(selectionValues == [[]])
    }

    /// Exercises the real network refresh: equal ordered courses and canonical selection
    /// must not republish the list or write selection again after the initial restore.
    @Test @MainActor func identicalNetworkRefreshAvoidsPublicationsAndSelectionWrites() async throws {
        let (controller, defaults, token, root) = try await networkController()
        defer { MoodleRecordingProtocol.revoke(token: token); try? FileManager.default.removeItem(at: root) }
        var updates = 0
        let subscription = controller.$courses.dropFirst().sink { _ in updates += 1 }
        defer { subscription.cancel() }
        defaults.resetWrites()
        for _ in 0..<10 {
            controller.loadCourses()
            await controller.waitForCourseLoadForTesting()
            #expect(controller.courseLoadError == nil)
        }
        #expect(updates == 0)
        #expect(defaults.writes.filter { $0 == "io.github.tvaccari.beepbar.enabled-courses.v1" }.isEmpty)
        #expect(controller.courses.map(\.id) == [1, 2])
    }

    /// A reordered response is equivalent; a real rename/removal must still reach observers,
    /// restore selected IDs from the DB, and persist the changed selection exactly once.
    @Test @MainActor func networkRefreshPreservesRealChangesAndIgnoresResponseOrder() async throws {
        let (controller, defaults, token, root) = try await networkController()
        defer { MoodleRecordingProtocol.revoke(token: token); try? FileManager.default.removeItem(at: root) }
        var values: [[RemoteCourseSummary]] = []
        let subscription = controller.$courses.dropFirst().sink { values.append($0) }
        defer { subscription.cancel() }
        defaults.resetWrites()
        MoodleRecordingProtocol.setCourses(token: token, courses: [(2, "B"), (1, "A")])
        controller.loadCourses()
        await controller.waitForCourseLoadForTesting()
        #expect(values.isEmpty)
        MoodleRecordingProtocol.setCourses(token: token, courses: [(2, "Renamed")])
        controller.loadCourses()
        await controller.waitForCourseLoadForTesting()
        #expect(values.count == 1)
        #expect(controller.courses.map(\.displayName) == ["Renamed"])
        #expect(controller.enabledCourseIDs.isEmpty)
        #expect(defaults.stringArray(forKey: "io.github.tvaccari.beepbar.enabled-courses.v1") == [])
        #expect(defaults.writes.filter { $0 == "io.github.tvaccari.beepbar.enabled-courses.v1" }.count == 1)
        #expect(controller.courseLoadError == nil)
    }

    @MainActor private func networkController() async throws -> (WeBeepAuthenticationController, CountingDefaults, String, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = MemoryCountingDefaults.isolated()
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "A", localFolder: "A", enabled: true))
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 2, displayName: "B", localFolder: "B", enabled: false))
        let token = MoodleRecordingProtocol.register(courses: [(1, "A"), (2, "B")])
        let vault = CredentialVault(read: { _ in token }, write: { _ in })
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID,
            apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(),
            credentialVault: vault, defaults: defaults)
        controller.loadCourses()
        await controller.waitForCourseLoadForTesting()
        #expect(controller.courseLoadError == nil)
        return (controller, defaults, token, root)
    }

    /// A controller whose first refresh restored course 1's saved folder ("Course") and selection.
    @MainActor private func restoredController() async throws -> (WeBeepAuthenticationController, SyncDatabase, UUID, () -> Void) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        let account = FakeAccount(courses: [(1, "Course")])
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID,
            apiClient: account.client, downloader: account.downloader, credentialVault: account.vault,
            defaults: MemoryCountingDefaults.isolated())
        await controller.loadEngineCoursesForTesting()
        // The first refresh really restored the saved folder and selection.
        #expect(controller.courseFolders == [1: "Course"])
        #expect(controller.enabledCourseIDs == [1])
        return (controller, database, rootID, { try? FileManager.default.removeItem(at: root) })
    }
}
