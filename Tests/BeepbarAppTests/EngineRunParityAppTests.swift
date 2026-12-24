import BeepbarCore
@testable import BeepbarEngine
import Foundation
import os
import Testing
@testable import BeepbarApp

/// Holds the engine's command queue on a `.wait(until: .distantFuture)`, so that commands a test sends
/// meanwhile are all accepted before any of them runs.
private final class QueueHold: EngineClock, Sendable {
    private let held = AsyncStream.makeStream(of: Void.self)
    private let released = AsyncStream.makeStream(of: Void.self)

    func now() -> Date { Date() }

    func sleep(until deadline: Date) async throws {
        guard deadline == .distantFuture else { return try await SystemEngineClock().sleep(until: deadline) }
        held.continuation.yield()
        for await _ in released.stream { break }
    }

    @MainActor func hold(_ host: EngineHost) async {
        #expect(host.submit(.wait(until: .distantFuture)) == .ok)
        for await _ in held.stream { break }
    }

    func release() { released.continuation.yield() }
}

/// A network whose answer waits for the test, cancelled or not.
private final class HeldNetwork: NetworkStatus {
    private let reading = AsyncStream.makeStream(of: Void.self)
    private let answer = AsyncStream.makeStream(of: Void.self)

    func current() async -> NetworkSnapshot {
        reading.continuation.yield()
        let released = answer.stream
        await Task { for await _ in released { break } }.value
        return NetworkSnapshot(constraint: .hotspot)
    }

    func changes() -> AsyncStream<NetworkSnapshot> { AsyncStream { $0.finish() } }

    func waitForRead() async { for await _ in reading.stream { break } }
    func release() { answer.continuation.yield() }
}

/// «Sincronizza ora», «Interrompi» and the scheduler's cancellation as in 4.0.x, through the controller.
@Suite(.timeLimit(.minutes(1)))
struct EngineRunParityAppTests {
    /// Read by reflection: the count is private, and a leftover would let «Interrompi» through at rest.
    @MainActor private func pendingStarts(_ controller: WeBeepAuthenticationController) -> Int? {
        Mirror(reflecting: controller).children.first { $0.label == "pendingManualStarts" }?.value as? Int
    }

    @Test @MainActor func aCancelRightAfterTheStartCancelsThatRun() async throws {
        let hold = QueueHold()
        let fixture = try await ScriptedRunFixture.make(clock: hold)
        defer { fixture.remove() }
        let controller = fixture.controller
        let host = controller.engineHostForTesting
        await hold.hold(host)
        controller.synchronizeNow()
        #expect(!controller.isSyncActive, "the engine has not said anything yet")
        controller.cancelSynchronization()
        hold.release()
        await host.settle()
        let sync = host.engine.snapshot().sync
        #expect(sync.activeOperationID == nil || sync.phase == .cancelling)
        // Ends the held run if the cancel was lost, so the test fails instead of waiting.
        await controller.cancelRunForTesting()
        #expect(host.engine.snapshot().sync.recentRuns.map(\.outcome) == [.cancelled])
        #expect(!controller.isSyncActive)
        #expect(pendingStarts(controller) == 0)
    }

    /// The engine takes both and refuses the second: one run, and nothing is left pending.
    @Test @MainActor func twoStartsStartOneRunAndLeaveNoneSendingCancels() async throws {
        let hold = QueueHold()
        let fixture = try await ScriptedRunFixture.make(clock: hold)
        defer { fixture.remove() }
        let controller = fixture.controller
        await hold.hold(controller.engineHostForTesting)
        controller.synchronizeNow()
        controller.synchronizeNow()
        #expect(pendingStarts(controller) == 2)
        hold.release()
        let run = try #require(await fixture.runner.nextRun())
        await controller.finishRunForTesting(run)
        #expect(fixture.runner.requests.count == 1)
        #expect(controller.engineHostForTesting.engine.snapshot().sync.recentRuns.count == 1)
        #expect(!controller.isSyncActive)
        #expect(pendingStarts(controller) == 0)
    }

    /// 4.0.x: a callback cancelled while the network is read starts nothing and ends `finished`.
    @Test @MainActor func cancellingTheSchedulerDuringTheNetworkReadStartsNothing() async throws {
        let network = HeldNetwork()
        let fixture = try await ScriptedRunFixture.make(network: network)
        defer { fixture.remove() }
        let controller = fixture.controller
        controller.setAutomaticSync(enabled: true)
        controller.setDataSaver(enabled: true)
        await controller.settleEngineForTesting()
        let tick = Task { @MainActor in await controller.runAutomaticSyncForTesting() }
        await network.waitForRead()
        tick.cancel()
        network.release()
        #expect(await tick.value == .finished)
        await controller.settleRunsForTesting()
        #expect(fixture.runner.requests.isEmpty && !controller.isSyncActive)
        #expect(controller.dataSaverPause == nil)
        #expect(controller.engineHostForTesting.engine.snapshot().sync.recentRuns.isEmpty)
    }
}
