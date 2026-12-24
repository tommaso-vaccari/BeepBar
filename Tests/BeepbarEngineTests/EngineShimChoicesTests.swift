import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// Pending choices, recovery and the folder's question through the C functions (#582, #670).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimChoicesTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue
    private let state = EngineStatus.state.rawValue

    private func signedIn() async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: "fake")
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        // The folder is checked against a validated identity.
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        return (harness, engine, events)
    }

    private func ready() async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let (harness, engine, events) = try await signedIn()
        try #require(beepbarRootSet(engine, shimRoot) == ok)
        try await harness.until(engine, events, .root, on: .courses) { $0["state"] as? String == "authorized" }
        try #require(beepbarCourseSetEnabled(engine, 1, 1) == ok)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [1] }
        return (harness, engine, events)
    }

    private func prompt(_ document: [String: Any]?) -> [String: Any]? { document?["prompt"] as? [String: Any] }
    private func kinds(_ prompt: [String: Any]?) -> [String]? { (prompt?["actions"] as? [[String: Any]])?.compactMap { $0["kind"] as? String } }

    @Test func aChoiceIsResolvedAndAFailedOneSaysWhy() async throws {
        let (harness, engine, events) = try await ready()
        let id = PendingChoice.conflictID(EngineChoicesTests.conflictA)
        harness.runner.setChoices([EngineChoicesTests.conflict(EngineChoicesTests.conflictA)])
        try #require(beepbarEngineSyncStart(engine, 0, 0) == ok)
        try await harness.until(engine, events, .pendingChoices, on: .choices) { $0["count"] as? Int == 1 }
        try await harness.until(engine, events, .syncStatus) { $0["phase"] as? String == "conflicts" }

        #expect(beepbarChoiceResolve(nil, id, 0) == invalid)
        #expect(beepbarChoiceResolve(engine, nil, 0) == invalid)
        #expect(beepbarChoiceResolve(engine, id, 2) == invalid)
        #expect(beepbarChoiceResolve(engine, id, -1) == invalid)
        #expect(beepbarChoiceResolve(engine, "conflict-none", 0) == EngineStatus.notFound.rawValue)
        // A refresh of the list runs: accepted here, the engine would drop it without an event.
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]), hold: true)
        #expect(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["isLoading"] as? Bool == true }
        #expect(beepbarChoiceResolve(engine, id, 1) == EngineStatus.busy.rawValue)
        harness.api.release("fake")
        try await harness.until(engine, events, .courses) { $0["isLoading"] as? Bool == false }
        #expect(harness.runner.resolutions.isEmpty)

        harness.runner.setConflictResult(.success(false)) // the file changed meanwhile
        let gate = PlainGate()
        harness.runner.holdResolve(gate)
        #expect(beepbarChoiceResolve(engine, id, 1) == ok)
        try await harness.until(engine, events, .pendingChoices, on: .choices) { $0["resolvingId"] as? String == id }
        #expect(beepbarChoiceResolve(engine, id, 1) == EngineStatus.busy.rawValue)
        harness.runner.holdResolve(nil)
        gate.open()
        try await harness.until(engine, events, .pendingChoices, on: .choices) { $0["feedback"] is String && $0["resolvingId"] is NSNull }
        #expect(harness.runner.resolutions == [.conflict(EngineChoicesTests.conflictA, .useRemote)])
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func aBlockedRecoveryIsRetriedOrItsMovesAbandoned() async throws {
        let (harness, engine, events) = try await ready()
        #expect(beepbarRecoveryRetry(nil) == invalid && beepbarRecoveryAbandonMoves(nil) == invalid)
        #expect(beepbarRecoveryRetry(engine) == state && beepbarRecoveryAbandonMoves(engine) == state, "nothing is blocked")
        harness.runner.setPendingModuleMoves(true)
        harness.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        try #require(beepbarEngineSyncStart(engine, 0, 0) == ok)
        try await harness.until(engine, events, .pendingChoices, on: .choices) { $0["hasPendingModuleMoves"] as? Bool == true }
        try await harness.until(engine, events, .syncStatus) { $0["phase"] as? String == "recoveryBlocked" }

        harness.runner.failRecover([FakeSyncRunner.Injected()])
        let gate = PlainGate()
        harness.runner.holdRecover(gate)
        #expect(beepbarRecoveryRetry(engine) == ok)
        for await _ in harness.runner.recoverHeld { break }
        #expect(harness.read(engine, .pendingChoices)?["isRecovering"] as? Bool == true)
        #expect(beepbarRecoveryRetry(engine) == EngineStatus.busy.rawValue)
        harness.runner.holdRecover(nil)
        gate.open()
        try await harness.until(engine, events, .pendingChoices, on: .choices) { $0["isRecovering"] as? Bool == false }
        #expect(harness.read(engine, .syncStatus)?["phase"] as? String == "recoveryBlocked")

        #expect(beepbarRecoveryAbandonMoves(engine) == ok)
        try await harness.until(engine, events, .syncStatus) { !["recoveryBlocked", "starting"].contains($0["phase"] as? String) }
        #expect(harness.runner.abandonCount == 1)
        #expect(harness.read(engine, .pendingChoices)?["hasPendingModuleMoves"] as? Bool == false)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func aFolderWithFilesIsUsedOnlyAfterTheAnswer() async throws {
        let (harness, engine, events) = try await signedIn()
        harness.scopes.nonEmptyPaths = [shimRoot]
        #expect(harness.read(engine, .root)?["state"] as? String == "noRoot")
        #expect(beepbarRootConfirm(nil, 1) == invalid && beepbarRootConfirm(engine, 0) == invalid && beepbarRootConfirm(engine, -1) == invalid)
        #expect(beepbarRootConfirm(engine, 1) == state, "nothing was asked")

        try #require(beepbarRootSet(engine, shimRoot) == ok)
        try await harness.until(engine, events, .root, on: .courses) { prompt($0) != nil }
        let first = try #require(prompt(harness.read(engine, .root)))
        #expect(kinds(first) == ["confirm", "chooseAnotherFolder"])
        #expect((first["message"] as? String)?.contains(URL(fileURLWithPath: shimRoot).lastPathComponent) == true)
        #expect(harness.read(engine, .settings)?["rootPath"] is NSNull, "used before the answer")

        // Asked again: another id, the same question. The old answer does nothing.
        try #require(beepbarRootSet(engine, shimRoot) == ok)
        let old = try #require(first["confirmationId"] as? Int)
        try await harness.until(engine, events, .root, on: .courses) { (prompt($0)?["confirmationId"] as? Int ?? old) != old }
        let second = try #require(prompt(harness.read(engine, .root)))
        #expect(second["question"] as? String == first["question"] as? String)
        #expect(beepbarRootConfirm(engine, Int64(old)) == state)

        #expect(beepbarRootConfirm(engine, Int64(try #require(second["confirmationId"] as? Int))) == ok)
        try await harness.until(engine, events, .root, on: .courses) { $0["state"] as? String == "authorized" && $0["prompt"] is NSNull }
        #expect(harness.read(engine, .settings)?["rootPath"] as? String == shimRoot)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func aBlockedFolderIsNotRecoveredWhileSignedOut() async throws {
        let (harness, engine, events) = try await ready()
        harness.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        try #require(beepbarEngineSyncStart(engine, 0, 0) == ok)
        try await harness.until(engine, events, .syncStatus) { $0["phase"] as? String == "recoveryBlocked" }
        #expect(beepbarAccountSignOut(engine) == ok)
        try await harness.until(engine, events, .account) { $0["state"] as? String == "notConnected" }
        #expect(beepbarRecoveryRetry(engine) == state)
        #expect(harness.runner.recoverCount == 0)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// Each of these would be accepted without the shutdown.
    @Test func afterShutdownEveryCommandIsRefused() async throws {
        let (harness, engine, events) = try await ready()
        harness.runner.setPendingModuleMoves(true)
        harness.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        try #require(beepbarEngineSyncStart(engine, 0, 0) == ok)
        try await harness.until(engine, events, .pendingChoices, on: .choices) { $0["hasPendingModuleMoves"] as? Bool == true }
        try await harness.until(engine, events, .syncStatus) { $0["phase"] as? String == "recoveryBlocked" }
        let other = shimRoot + "-other"
        harness.scopes.nonEmptyPaths = [other]
        try #require(beepbarRootSet(engine, other) == ok)
        try await harness.until(engine, events, .root, on: .courses) { prompt($0)?["confirmationId"] is Int }
        let question = Int64(try #require(prompt(harness.read(engine, .root))?["confirmationId"] as? Int))
        #expect(beepbarEngineRequestShutdown(engine) == ok)
        #expect(beepbarRecoveryRetry(engine) == state && beepbarRecoveryAbandonMoves(engine) == state)
        #expect(beepbarRootConfirm(engine, question) == state)
        #expect(beepbarChoiceResolve(engine, "a", 0) == state)
        await harness.destroyAndWaitForRelease(engine)
        #expect(harness.runner.recoverCount == 0 && harness.runner.abandonCount == 0)
    }
}
