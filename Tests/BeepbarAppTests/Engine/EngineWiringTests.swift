import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarCore
@testable import BeepbarApp

/// What the controller forwards to the engine and shows back, for the paths no converted suite
/// reaches (#465): a choice's option index, recovery, and launches that are offline or blocked.
@Suite(.timeLimit(.minutes(2))) @MainActor struct EngineWiringTests {
    /// The engine takes the option as an index into the choice it listed, not into the app's enum.
    @Test(arguments: [ConflictResolution.keepLocal, .useRemote])
    func aPickedOptionReachesCoreAsTheOptionTheChoiceListed(_ picked: ConflictResolution) async throws {
        let fixture = try await ScriptedRunFixture.make()
        defer { fixture.remove() }
        let id = UUID()
        // Listed in an order of its own.
        fixture.runner.setChoices([PendingChoice(
            id: PendingChoice.conflictID(id), kind: .conflict, courseID: 1, path: "Course/file.txt", detectedAt: .now,
            options: [ConflictResolution.useRemote.rawValue, ConflictResolution.keepLocal.rawValue])])
        #expect(await fixture.controller.syncForTesting(fixture.runner))

        fixture.controller.resolve(try Self.conflict(id, rootID: fixture.rootID), with: picked)
        await fixture.controller.settleRunsForTesting()

        #expect(fixture.runner.resolutions == [.conflict(id, picked)])
    }

    /// A launch over unfinished work shows the folder blocked, starts no run, and «retry» or
    /// «abandon» reaches Core once and lifts the block.
    @Test(arguments: [false, true])
    func aBlockedLaunchRunsNothingUntilRecoveryLiftsIt(abandon: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "beepbar-blocked-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        try await leaveAnUnresolvedModuleMove(in: database, root: root, rootID: rootID)
        let account = FakeAccount(courses: [(1, "Course")])
        let runner = ScriptedSyncRunner()
        runner.setPendingModuleMoves(abandon)
        let controller = WeBeepAuthenticationController(
            testRootURL: root, database: database, rootID: rootID, apiClient: account.client, downloader: account.downloader,
            credentialVault: account.vault, syncRunner: runner)
        await controller.loadEngineCoursesForTesting()

        #expect(controller.recoveryBlocked)
        controller.synchronizeNow()
        await controller.settleRunsForTesting()
        #expect(controller.syncState == .recoveryBlocked)
        #expect(runner.requests.isEmpty)

        if abandon {
            #expect(controller.hasPendingModuleMoves)
            controller.abandonPendingModuleMoves()
        } else {
            controller.retryRecovery()
        }
        await controller.waitForRecoveryForTesting()
        await controller.settleRunsForTesting()

        #expect(!controller.recoveryBlocked)
        #expect(runner.abandonCount == (abandon ? 1 : 0))
        #expect(runner.recoverCount == 1)
    }

    /// Launched offline: the account stays signed in, the launch asks Moodle nothing, and a manual
    /// sync ends as a connection failure without reaching Core.
    @Test func anOfflineLaunchKeepsTheAccountAndASyncEndsAsAConnectionFailure() async throws {
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")])
        defer { MoodleRecordingProtocol.revoke(token: token) }
        MoodleRecordingProtocol.setOffline(token: token, true)
        let root = FileManager.default.temporaryDirectory.appending(path: "beepbar-offline-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let runner = ScriptedSyncRunner()
        let controller = WeBeepAuthenticationController(
            testRootURL: root, database: database, rootID: rootID, apiClient: MoodleRecordingProtocol.makeClient(),
            credentialVault: CredentialVault(read: { _ in token }, write: { _ in }), syncRunner: runner)
        await controller.settleCoursesForTesting()

        #expect(controller.accountState == .connected)
        #expect(MoodleRecordingProtocol.requests(token: token).isEmpty)
        controller.synchronizeNow()
        await controller.settleRunsForTesting()

        #expect(controller.accountState == .connected)
        #expect(controller.syncState == .failed(.connectivity))
        #expect(runner.requests.isEmpty)
    }

    private static func conflict(_ id: UUID, rootID: UUID) throws -> ConflictRecord {
        ConflictRecord(
            id: id, rootID: rootID, remoteID: "file", relativePath: try RelativePath("Course/file.txt"),
            incomingPath: try RelativePath(internal: ".beepbar/conflicts/fixture/remote.txt"), baseSHA256: "original",
            localSHA256: "local", remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open)
    }
}
