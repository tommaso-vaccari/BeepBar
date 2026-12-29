import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// What `requestShutdown()` answers (#464): `false` only when nothing of the engine's is writing or about to.
/// Every held gate ignores cancellation, so the work is still going when the answer is taken.
@Suite(.timeLimit(.minutes(1)))
struct EngineShutdownPendingTests {
    private func settle(_ h: RunHarness) async {
        await h.engine.settleLaunch()
        await h.engine.courseRuntime.refreshTask?.value
        await h.engine.settleCourseListIO()
    }

    private func callback(_ token: String) -> URL {
        URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
    }

    /// Asks once, lets `release` end what was held, and waits for the shutdown.
    private func expectPending(_ h: RunHarness, release: () -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(h.engine.requestShutdown(), sourceLocation: sourceLocation)
        #expect(h.engine.requestShutdown(), "a second call changed the answer", sourceLocation: sourceLocation)
        release()
        await h.until { $0.isShutDown }
    }

    @Test(arguments: [false, true])
    func anEngineSettledAfterLaunchIsIdle(confirmedList: Bool) async throws {
        let h = try await RunHarness.make(confirm: confirmedList)
        defer { h.remove() }
        await settle(h)
        #expect(!h.engine.requestShutdown())
        #expect(!h.engine.requestShutdown())
        await h.until { $0.isShutDown }
    }

    @Test func anEngineWhoseWorkHasEndedIsIdle() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await settle(h)
        let gate = PlainGate()
        h.runner.script { _, _ in
            await gate.wait()
            return FakeSyncRunner.progress(added: 1)
        }
        await h.run(.startSync(.all))
        let run = await h.engine.runtime.task
        gate.open()
        await run?.value
        await h.run(.setCourseEnabled(id: 2, enabled: true))
        await h.engine.courseRuntime.scopeWriteTask?.value
        #expect(!h.engine.requestShutdown())
        await h.until { $0.isShutDown }
    }

    @Test func anAcceptedCommandIsPending() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await settle(h)
        // The clock never gets there: the command is running until the shutdown cancels it.
        #expect(h.engine.submit(.wait(until: .distantFuture)) == .ok)
        await expectPending(h) {}
    }

    @Test func aRunIsPending() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await settle(h)
        let gate = PlainGate()
        h.runner.script { _, _ in
            await gate.wait()
            return FakeSyncRunner.progress()
        }
        await h.run(.startSync(.all))
        await h.waitForRunnerToStart()
        await expectPending(h) { gate.open() }
    }

    @Test func aSignInStillValidatingIsPending() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await settle(h)
        h.install.fakes.validator.answer("NEW", .success(FakeAccountValidator.info(userID: 1)), hold: true)
        await h.run(.completeLogin(callbackURL: callback("NEW"), cookies: []))
        for await _ in h.install.fakes.validator.started { break }
        await expectPending(h) { h.install.fakes.validator.release("NEW") }
    }

    @Test func aCourseListStillLoadingIsPending() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await settle(h)
        h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi")]), hold: true)
        await h.run(.refreshCourses)
        await expectPending(h) { h.install.api.release(RunHarness.token) }
    }

    @Test func aScopeWriteIsPending() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await settle(h)
        h.install.scopes.holdNextUpserts(1)
        await h.run(.setCourseEnabled(id: 2, enabled: true))
        await expectPending(h) { h.install.scopes.releaseUpsert() }
    }

    @Test func aRenameIsPending() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await settle(h)
        let gate = PlainGate()
        h.install.scopes.holdNextRename(gate)
        await h.run(.renameCourseFolder(id: 1, name: "Analisi uno"))
        await expectPending(h) { gate.open() }
    }

    @Test func aFolderBeingAdoptedIsPending() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        await settle(h)
        let other = h.install.root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        h.install.access.hold(other.path)
        await h.run(.setRoot(other.path))
        await expectPending(h) { h.install.access.release(other.path) }
    }

    @Test func aResolutionIsPending() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let conflict = EngineChoicesTests.conflict(EngineChoicesTests.conflictA)
        h.runner.setChoices([conflict])
        await h.runToEnd(ends: 1)
        await h.until { !$0.choices.items.isEmpty }
        await settle(h)
        let gate = PlainGate()
        h.runner.holdResolve(gate)
        await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(EngineChoicesTests.conflictA), option: 0))
        for await _ in h.runner.resolveHeld { break }
        await expectPending(h) { gate.open() }
    }
}
