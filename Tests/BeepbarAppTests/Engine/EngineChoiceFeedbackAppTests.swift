@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp

private extension BeepbarEngine {
    func markRenaming(_ courseID: Int64) {
        state.courses.renamingCourseID = courseID
        publish([.courses], rejection: nil)
    }
}

/// What the app says about a choice, a start and an expired sign-in that the engine does not take.
@Suite(.timeLimit(.minutes(1)))
struct EngineChoiceFeedbackAppTests {
    @MainActor private func seeded() async throws -> (ScriptedRunFixture, ConflictRecord) {
        let fixture = try await ScriptedRunFixture.make()
        let id = UUID()
        fixture.runner.setChoices([PendingChoice(
            id: PendingChoice.conflictID(id), kind: .conflict, courseID: 1, path: "Course/file.txt", detectedAt: .now,
            options: ["keepLocal", "useRemote"])])
        #expect(await fixture.controller.syncForTesting(fixture.runner))
        let conflict = ConflictRecord(
            id: id, rootID: fixture.rootID, remoteID: "file", relativePath: try RelativePath("Course/file.txt"),
            incomingPath: try RelativePath(internal: ".beepbar/conflicts/fixture/remote.txt"), baseSHA256: "base", localSHA256: "local",
            remoteSHA256: "remote", remoteRevision: "2", detectedAt: .now, status: .open)
        return (fixture, conflict)
    }

    /// The choice's own task starts after this turn: two rounds let it submit, settle and report.
    @MainActor private func finishChoice(_ controller: WeBeepAuthenticationController) async {
        for _ in 0..<2 {
            await controller.settleEngineForTesting()
            await drainMainQueue()
        }
    }

    @Test @MainActor func aChoiceRefusedDuringARenameIsNotAnnouncedAsDone() async throws {
        let (fixture, conflict) = try await seeded()
        defer { fixture.remove() }
        let controller = fixture.controller
        await controller.engineHostForTesting.engine.markRenaming(1)
        let shown = controller.syncState
        // Twice: the second refusal changes nothing in the engine and must still be shown.
        for _ in 0..<2 {
            controller.resolve(conflict, with: .keepLocal)
            await finishChoice(controller)
            #expect(controller.resolvingConflictID == nil)
            #expect(controller.conflictChoiceFeedback == WeBeepAuthenticationController.busyFolderMessage)
            #expect(controller.syncState == shown)
        }
        #expect(fixture.runner.resolutions.isEmpty)
    }

    @Test @MainActor func synchronizeNowDuringAChoiceSaysTheFolderIsBusy() async throws {
        let (fixture, conflict) = try await seeded()
        defer { fixture.remove() }
        let controller = fixture.controller
        let gate = PlainGate()
        fixture.runner.holdResolve(gate)
        controller.resolve(conflict, with: .keepLocal)
        controller.synchronizeNow()
        #expect(controller.syncState == .failed(.local(WeBeepAuthenticationController.busyFolderMessage)))
        #expect(fixture.runner.requests.count == 1)
        gate.open()
        await finishChoice(controller)
    }

    @Test @MainActor func waitingForARunThatFindsTheSignInExpiredSaysSo() async throws {
        let fixture = try await ScriptedRunFixture.make()
        defer { fixture.remove() }
        let controller = fixture.controller
        let waiter = Task { @MainActor in await controller.terminalResponse(["sync", "--wait"]) }
        let run = try #require(await fixture.runner.nextRun())
        await controller.failRunForTesting(run, with: WeBeepAPIError.invalidToken)
        let response = await waiter.value
        let fields = try #require(try JSONSerialization.jsonObject(with: response.json) as? [String: Any])
        #expect(response.exitCode == 1)
        #expect(fields["outcome"] as? String == "failed")
        #expect(fields["reason"] as? String == "sign_in_expired")

        // The history is read only signed in: one entry for the one run (#412).
        controller.accountState = .connected
        let history = await controller.terminalResponse(["runs"])
        let runs = try #require(try JSONSerialization.jsonObject(with: history.json) as? [String: Any])
        let runID = try #require(fields["runId"] as? String)
        #expect((runs["items"] as? [[String: Any]])?.compactMap { $0["runId"] as? String } == [runID])
    }
}
