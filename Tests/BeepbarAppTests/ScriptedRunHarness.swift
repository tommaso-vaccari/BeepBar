import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing
import os
@testable import BeepbarApp

// Runs driven through the engine (#465): a test says what Core's run does (`ScriptedSyncRunner`) and
// waits for the engine's own tasks and the mirror, never for time. The run needs what 4.0.x needed:
// a `FakeAccount`, a database, a folder, and `loadEngineCoursesForTesting()` awaited first.

extension BeepbarEngine {
    /// The run in flight.
    var runTaskForTesting: Task<Void, Never>? { runtime.task }

    /// The run, a resolution or recovery, and the reads they queue. Never while a run is still held.
    func finishRunWorkForTesting() async {
        await runtime.task?.value
        await runtime.retiredTask?.value
        await choiceRuntime.task?.value
        await choiceRuntime.reload?.value
        await awaitScopeWrites()
    }
}

extension WeBeepAuthenticationController {
    /// Everything a finished run, choice or recovery leads to, shown by the controller.
    func settleRunsForTesting() async {
        let host = engineHostForTesting
        await host.settle()
        await host.engine.finishRunWorkForTesting()
        await host.settle()
        await drainMainQueue()
    }

    /// Submits `command` and returns once the engine has run it, with its refusal if it had one.
    @discardableResult
    func sendForTesting(_ command: EngineCommand) async -> EngineStatus {
        let status = engineHostForTesting.submit(command)
        guard status == .ok else { return status }
        await engineHostForTesting.settle()
        return engineHostForTesting.engine.snapshot().lastRejection ?? .ok
    }

    /// Starts a manual run and returns it held at Core's door; `nil` when the engine ended it, or
    /// refused it, before reaching Core (the snapshot says which).
    func startRunForTesting(_ runner: ScriptedSyncRunner, scope: SyncRunScope = .all) async -> ScriptedRun? {
        await runForTesting(.startSync(scope), runner)
    }

    /// The system scheduler firing: `nil` when no automatic run reached Core (deferred, paused, skipped).
    func startAutomaticRunForTesting(_ runner: ScriptedSyncRunner) async -> ScriptedRun? {
        await runForTesting(.hostTick, runner)
    }

    private func runForTesting(_ command: EngineCommand, _ runner: ScriptedSyncRunner) async -> ScriptedRun? {
        engineHostForTesting.submit(command)
        await engineHostForTesting.settle()
        guard let run = await engineHostForTesting.engine.runTaskForTesting else { return nil }
        let waiting = Task { await runner.nextRun() }
        Task { await run.value; waiting.cancel() }
        return await waiting.value
    }

    func finishRunForTesting(_ run: ScriptedRun, with result: SyncProgress = ScriptedSyncRunner.progress()) async {
        run.finish(result)
        await settleRunsForTesting()
    }

    func failRunForTesting(_ run: ScriptedRun, with error: any Error) async {
        run.fail(error)
        await settleRunsForTesting()
    }

    /// Cancels the held run and waits for it to unwind.
    func cancelRunForTesting() async {
        await sendForTesting(.cancelSync)
        await settleRunsForTesting()
    }

    /// A whole manual run ending with `result`. `false` when it never reached Core.
    @discardableResult
    func syncForTesting(_ runner: ScriptedSyncRunner, result: SyncProgress = ScriptedSyncRunner.progress(), scope: SyncRunScope = .all) async -> Bool {
        guard let run = await startRunForTesting(runner, scope: scope) else { await settleRunsForTesting(); return false }
        await finishRunForTesting(run, with: result)
        return true
    }

    /// A whole automatic run ending with `result`. `false` when the tick started none.
    @discardableResult
    func automaticSyncForTesting(_ runner: ScriptedSyncRunner, result: SyncProgress = ScriptedSyncRunner.progress()) async -> Bool {
        guard let run = await startAutomaticRunForTesting(runner) else { await settleRunsForTesting(); return false }
        await finishRunForTesting(run, with: result)
        return true
    }
}

/// Low Power Mode, set by the test.
final class ScriptedPower: PowerStatus {
    private let value = OSAllocatedUnfairLock(initialState: false)
    var isLowPower: Bool {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// The network a Data Saver test is on, with its constraint; `change(to:)` sends it to whoever watches.
final class ScriptedNetwork: NetworkStatus {
    private struct State {
        var network = NetworkSnapshot()
        var watchers: [UUID: AsyncStream<NetworkSnapshot>.Continuation] = [:]
        var subscriptions = 0
        var reads = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ network: NetworkSnapshot = NetworkSnapshot()) { state.withLock { $0.network = network } }

    func current() async -> NetworkSnapshot { state.withLock { $0.reads += 1; return $0.network } }

    func changes() -> AsyncStream<NetworkSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: NetworkSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [state] _ in _ = state.withLock { $0.watchers.removeValue(forKey: id) } }
        let network = state.withLock { state -> NetworkSnapshot in
            state.watchers[id] = continuation
            state.subscriptions += 1
            return state.network
        }
        continuation.yield(network)
        return stream
    }

    func change(to network: NetworkSnapshot) {
        let watchers = state.withLock { state in state.network = network; return Array(state.watchers.values) }
        for watcher in watchers { watcher.yield(network) }
    }

    var watcherCount: Int { state.withLock { $0.watchers.count } }
    var subscriptionCount: Int { state.withLock { $0.subscriptions } }
    var readCount: Int { state.withLock { $0.reads } }
}

/// A signed-in installation over a real folder and database whose runs the test scripts: the courses
/// are loaded, so «Sincronizza ora» reaches `runner`.
@MainActor struct ScriptedRunFixture {
    let controller: WeBeepAuthenticationController
    let runner: ScriptedSyncRunner
    let root: URL
    let database: SyncDatabase
    let rootID: UUID
    let account: FakeAccount

    static func make(
        courses: [(id: Int64, name: String)] = [(1, "Course")], runner: ScriptedSyncRunner = ScriptedSyncRunner(),
        clock: any EngineClock = SystemEngineClock(), defaults: UserDefaults? = nil,
        notificationCenter: NotificationCenterClient = InertNotificationCenter(),
        network: (any NetworkStatus)? = nil, power: (any PowerStatus)? = nil
    ) async throws -> ScriptedRunFixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "beepbar-run-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let account = FakeAccount(courses: courses)
        let controller = WeBeepAuthenticationController(
            testRootURL: root, database: database, rootID: rootID, notificationCenter: notificationCenter,
            apiClient: account.client, downloader: account.downloader, credentialVault: account.vault,
            defaults: defaults, network: network, clock: clock, syncRunner: runner, power: power)
        await controller.loadEngineCoursesForTesting()
        return ScriptedRunFixture(controller: controller, runner: runner, root: root, database: database, rootID: rootID, account: account)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
