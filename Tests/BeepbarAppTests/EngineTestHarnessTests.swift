import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp

/// The harness itself: what it claims to put in the engine is there.
@Suite(.timeLimit(.minutes(1))) @MainActor struct EngineTestHarnessTests {
    @Test func theEngineTakesTheControllersFolderSelectionAndCourses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "EngineHarness-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Analisi", localFolder: "Analisi I", enabled: true))
        let account = FakeAccount(courses: [(1, "Analisi"), (2, "Fisica")])
        defer { account.revoke() }
        let controller = WeBeepAuthenticationController(
            testRootURL: root, database: database, rootID: rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: account.vault)

        let snapshot = await controller.loadEngineCoursesForTesting()

        #expect(snapshot.root.state == .authorized)
        #expect(snapshot.root.path == root.path)
        #expect(snapshot.courses.freshness == .current)
        #expect(snapshot.courses.courses.map(\.id).sorted() == [1, 2])
        #expect(snapshot.courses.courses.first { $0.id == 1 }?.folder == "Analisi I")
        #expect(snapshot.courses.courses.filter(\.isEnabled).map(\.id) == [1])
        #expect(try await database.rootOwner(id: rootID) == SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 7))

        #expect(controller.engineHostForTesting.submit(.setCourseEnabled(id: 2, enabled: true)) == .ok)
        await controller.settleEngineForTesting()
        await controller.engineHostForTesting.engine.finishCourseWorkForTesting()
        #expect(try await database.scope(rootID: rootID, courseID: 2)?.enabled == true)
    }
}
