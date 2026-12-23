import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// The host's timer and OS signals through the C functions (#463).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimHostTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue
    private let state = EngineStatus.state.rawValue

    /// Signed in, with a folder, course 1 ticked and automatic sync on.
    private func ready() async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: "fake")
        harness.hostNetwork = HostNetworkStatus()
        harness.hostPower = HostPowerStatus()
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        try #require(beepbarRootSet(engine, shimRoot) == ok)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == shimRoot }
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        try #require(beepbarCourseSetEnabled(engine, 1, 1) == ok)
        try await harness.until(engine, events, .settings) { ($0["enabledCourseIds"] as? [Int]) == [1] }
        try #require(beepbarSettingsSetAutoSyncEnabled(engine, 1) == ok)
        try await harness.until(engine, events, .syncStatus) { schedule($0)?["isWanted"] as? Bool == true }
        return (harness, engine, events)
    }

    private func schedule(_ document: [String: Any]) -> [String: Any]? { document["schedule"] as? [String: Any] }

    private func waitForRunEnded(_ harness: ShimHarness) async throws {
        var iterator = harness.runsEnded.stream.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }

    @Test func aTickStartsAnAutomaticRun() async throws {
        let (harness, engine, events) = try await ready()
        #expect(beepbarHostTick(engine) == ok)
        try await waitForRunEnded(harness)
        try await harness.until(engine, events, .syncStatus) {
            ($0["recentRuns"] as? [[String: Any]])?.last?["trigger"] as? String == "automatic"
        }
        #expect(harness.runner.requests.count == 1)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func lowPowerModeDefersATick() async throws {
        let (harness, engine, events) = try await ready()
        #expect(beepbarHostSetPower(engine, 1) == ok)
        #expect(beepbarHostTick(engine) == ok)
        try await harness.until(engine, events, .syncStatus) { schedule($0)?["retryPending"] as? Bool == true }
        #expect(harness.runner.requests.isEmpty)

        #expect(beepbarHostSetPower(engine, 0) == ok)
        #expect(beepbarHostTick(engine) == ok)
        try await waitForRunEnded(harness)
        #expect(harness.runner.requests.count == 1)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func aMeteredNetworkPausesDataSaverUntilItIsReportedUnmetered() async throws {
        let (harness, engine, events) = try await ready()
        #expect(beepbarSettingsSetDataSaver(engine, 1) == ok)
        try await harness.until(engine, events, .settings) { $0["dataSaver"] as? Bool == true }
        #expect(beepbarHostSetNetwork(engine, 1, 1) == ok)
        #expect(beepbarHostTick(engine) == ok)
        try await harness.until(engine, events, .syncStatus) {
            (schedule($0)?["pause"] as? [String: Any])?["kind"] as? String == "metered"
        }
        #expect(harness.runner.requests.isEmpty)

        // No second tick: the report itself brings the run.
        #expect(beepbarHostSetNetwork(engine, 1, 0) == ok)
        try await waitForRunEnded(harness)
        #expect(harness.runner.requests.count == 1)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func invalidInputWrongStateAndShutdown() async throws {
        #expect(beepbarHostTick(nil) == invalid)
        #expect(beepbarHostSetNetwork(nil, 1, 0) == invalid)
        #expect(beepbarHostSetPower(nil, 0) == invalid)

        let harness = ShimHarness()
        harness.hostNetwork = HostNetworkStatus()
        harness.hostPower = HostPowerStatus()
        let engine = try harness.create()
        try await harness.settle(engine)
        // Signed out: no schedule is wanted.
        #expect(beepbarHostTick(engine) == state)
        #expect(beepbarHostSetNetwork(engine, 2, 0) == invalid)
        #expect(beepbarHostSetNetwork(engine, 1, -1) == invalid)
        #expect(beepbarHostSetPower(engine, 2) == invalid)

        #expect(beepbarEngineRequestShutdown(engine) == ok)
        #expect(beepbarHostTick(engine) == state)
        #expect(beepbarHostSetNetwork(engine, 1, 0) == state)
        #expect(beepbarHostSetPower(engine, 0) == state)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The adapter alone: the state at subscription, then each report; a dropped stream is forgotten.
    @Test func theNetworkStreamStartsFromTheLastReport() async {
        let network = HostNetworkStatus()
        #expect(await network.current() == NetworkSnapshot())
        network.report(NetworkSnapshot(isReachable: false))
        var changes = network.changes().makeAsyncIterator()
        #expect(await changes.next() == NetworkSnapshot(isReachable: false))
        network.report(NetworkSnapshot(constraint: .metered))
        #expect(await changes.next() == NetworkSnapshot(constraint: .metered))
        #expect(await network.current() == NetworkSnapshot(constraint: .metered))
    }
}
