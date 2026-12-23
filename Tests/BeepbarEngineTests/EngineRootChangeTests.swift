import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// While a root change is pending nothing starts on the old folder, and every way out of the change
/// releases it (#463): a way out that did not would refuse every later sync.
@Suite(.timeLimit(.minutes(1)))
struct EngineRootChangeTests {
    private func folder(_ h: RunHarness, _ name: String) throws -> String {
        let url = h.install.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    @Test func aSyncIsRefusedWhileTheFolderChangesAndRunsOnTheNewOne() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let other = try folder(h, "other")
        h.install.access.hold(other)

        try #require(h.engine.submit(.setRoot(other)) == .ok)
        #expect(h.engine.submit(.startSync(.all)) == .busy)
        #expect(h.runner.requests.isEmpty)
        h.install.access.release(other)
        await h.until { $0.settings.rootPath == other }
        // Released before the publish that shows the new folder.
        try #require(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        #expect(h.runner.requests.first?.rootPath == other)
        await h.untilRuns(1)
    }

    @Test func aFolderThatCannotBeUsedReleases() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }

        try #require(h.engine.submit(.setRoot(h.install.root.appendingPathComponent("missing").path)) == .ok)
        await h.until { $0.courses.rootError != nil }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.untilRuns(1)
        #expect(h.runner.requests.first?.rootPath == h.install.root.path)
    }

    @Test func aSupersededChangeReleasesToo() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let first = try folder(h, "first")
        let second = try folder(h, "second")
        h.install.access.hold(first)

        try #require(h.engine.submit(.setRoot(first)) == .ok)
        try #require(h.engine.submit(.setRoot(second)) == .ok)
        #expect(h.engine.submit(.startSync(.all)) == .busy)
        h.install.access.release(first)
        await h.until { $0.settings.rootPath == second }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.untilRuns(1)
    }

    @Test func aQuestionAboutTheFolderReleasesAndItsAnswerHoldsAgain() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let other = try folder(h, "not-empty")
        try Data("x".utf8).write(to: URL(fileURLWithPath: other).appendingPathComponent("notes.txt"))

        try #require(h.engine.submit(.setRoot(other)) == .ok)
        await h.until { $0.root.confirmation != nil }
        let confirmation = try #require(h.snapshot.root.confirmation)
        h.install.access.hold(other)
        try #require(h.engine.submit(.confirmRootOwnership(confirmation)) == .ok)
        #expect(h.engine.submit(.startSync(.all)) == .busy)
        h.install.access.release(other)
        await h.until { $0.settings.rootPath == other }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.untilRuns(1)
    }

    /// The run starts between the command's acceptance and its turn: the change is refused and says why.
    @Test func aChangeRefusedByTheActorSaysSoAndReleases() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        let other = try folder(h, "other")
        let gate = PlainGate()
        h.runner.script { _, _ in
            await gate.wait()
            return FakeSyncRunner.progress()
        }
        // Holds the queue, so both commands are accepted before either runs.
        let deadline = h.fakes.clock.now().addingTimeInterval(1)
        try #require(h.engine.submit(.wait(until: deadline)) == .ok)
        try #require(h.engine.submit(.startSync(.all)) == .ok)
        try #require(h.engine.submit(.setRoot(other)) == .ok)
        h.fakes.clock.advance(by: 2)
        await h.until { $0.courses.rootError == SyncCopy.folderBusy }
        #expect(h.snapshot.settings.rootPath == h.install.root.path)
        gate.open()
        await h.untilRuns(1)
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.untilRuns(2)
    }

    @Test func anAutomaticRunIsDeferredWhileTheFolderChanges() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        await h.enableAutomaticSync()
        let other = try folder(h, "other")
        h.install.access.hold(other)

        try #require(h.engine.submit(.setRoot(other)) == .ok)
        try #require(h.engine.submit(.hostTick) == .ok)
        await h.until { $0.sync.schedule.retryPending }
        #expect(h.runner.requests.isEmpty)
        h.install.access.release(other)
        await h.until { $0.settings.rootPath == other }
    }
}
