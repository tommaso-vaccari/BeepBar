@testable import BeepbarCore
import Foundation
import Testing
@testable import BeepbarEngine

/// What is on screen for a folder whose recovery could not run: what 4.0.2 showed when the launch
/// recovery threw, "Action required", until a retry repairs it.
@Suite(.timeLimit(.minutes(1))) struct EngineRecoveryPresentationTests {
    private let helpers = EngineCoursesTests()

    @Test func aRecoveryThatCannotRunAsksForActionUntilARetryRepairsIt() async throws {
        let install = try await EngineCoursesTests.Install.make()
        defer { install.remove() }
        install.api.answer("A", .success([remoteCourse(1, "Analisi")]))
        var platform = install.platform(withAccess: true)
        platform.syncRunner = { _ in FakeSyncRunner() }
        let engine = BeepbarEngine(config: EngineConfig(), platform: platform)
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        await engine.settleLaunch()

        install.scopes.failRecovery(true)
        await helpers.refreshed(engine, recorder)
        await engine.courseRuntime.rootTask?.value
        #expect(engine.snapshot().root.state == .unavailable(.recoveryFailed))
        #expect(engine.snapshot().sync.phase == .recoveryBlocked)

        await retry(engine, recorder)
        #expect(engine.snapshot().sync.phase == .recoveryBlocked)

        install.scopes.failRecovery(false)
        await retry(engine, recorder)
        #expect(engine.snapshot().root.state == .authorized)
        #expect(engine.snapshot().sync.phase == .readyUnchecked)
    }

    private func retry(_ engine: BeepbarEngine, _ recorder: EventRecorder) async {
        let waits = engine.snapshot().waitsCompleted
        #expect(engine.submit(.retryRecovery) == .ok)
        #expect(engine.submit(.wait(until: .distantPast)) == .ok)
        await helpers.until(engine, recorder) { $0.waitsCompleted > waits }
        await engine.choiceRuntime.task?.value
        await engine.choiceRuntime.reload?.value
    }
}
