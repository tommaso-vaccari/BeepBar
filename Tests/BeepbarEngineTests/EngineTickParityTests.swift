import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// What a user does around a tick and a manual start reaches them as in 4.0.x, for any host.
@Suite(.timeLimit(.minutes(1)))
struct EngineTickParityTests {
    private func dataSaver() async throws -> RunHarness {
        let h = try await RunHarness.make()
        await h.run(.updateSettings([.autoSync(true), .dataSaver(true)]))
        return h
    }

    /// Returns once a pending tick is decided: the engine holds the barrier until then.
    private func decided(_ h: RunHarness) async {
        let waits = h.snapshot.waitsCompleted
        #expect(h.engine.submit(.wait(until: .distantPast)) == .ok)
        await h.until { $0.waitsCompleted > waits }
    }

    enum PauseEnd: CaseIterable, Sendable { case selection, account, manualRun }

    @Test(arguments: PauseEnd.allCases)
    func aDataSaverPauseEnds(_ end: PauseEnd) async throws {
        let h = try await dataSaver()
        defer { h.remove() }
        h.fakes.network.changeSilently(reachable: true, constraint: .hotspot)
        await h.tick()
        try #require(h.schedule.pause != nil)
        let next = h.next
        switch end {
        case .selection: await h.run(.setCourseEnabled(id: 2, enabled: true))
        case .account: await h.engine.changeWhileReading(.newAccount)
        case .manualRun: await h.runToEnd(ends: 1)
        }
        #expect(h.schedule.pause == nil)
        if end == .selection { #expect(h.next == next, "the schedule was not rebuilt") }
    }

    @Test func aSettingAskedWhileTheNetworkIsReadIsTakenAtOnce() async throws {
        let h = try await dataSaver()
        defer { h.remove() }
        let read = h.fakes.network.holdNextRead()
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        #expect(h.engine.submit(.updateSettings([.autoSync(false)])) == .ok)
        await h.until { !$0.settings.autoSync }
        read.open()
        await decided(h)
        #expect(!h.tap.rejections.contains(.busy))
        #expect(h.runner.requests.isEmpty && h.next == nil && h.schedule.pause == nil)
    }

    @Test func aSelectionChangedWhileTheNetworkIsReadStartsNothingAndKeepsTheInterval() async throws {
        let h = try await dataSaver()
        defer { h.remove() }
        let read = h.fakes.network.holdNextRead()
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        await h.run(.setCourseEnabled(id: 2, enabled: true))
        // 4.0.x: the callback had started, so it ends `finished` and the next date is an interval from then.
        h.fakes.clock.advance(by: 60)
        read.open()
        await decided(h)
        #expect(h.runner.requests.isEmpty && !h.schedule.retryPending)
        #expect(h.next == h.fakes.clock.now().addingTimeInterval(TimeInterval(h.schedule.intervalSeconds)))
    }

    /// 4.0.x read every other input after the network answered: the run goes on, without the limit.
    @Test func dataSaverTurnedOffWhileTheNetworkIsReadRunsWithoutAPause() async throws {
        let h = try await dataSaver()
        defer { h.remove() }
        h.fakes.network.changeSilently(reachable: true, constraint: .hotspot)
        let read = h.fakes.network.holdNextRead()
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        await h.run(.updateSettings([.dataSaver(false)]))
        read.open()
        await h.untilRuns(1)
        #expect(h.runner.requests.count == 1 && h.schedule.pause == nil)
    }

    enum Withdrawal: CaseIterable, Sendable { case cancelSync, cancelHostTick }

    @Test(arguments: Withdrawal.allCases)
    func aTickWithdrawnWhileTheNetworkIsReadStartsNothing(_ withdrawal: Withdrawal) async throws {
        let h = try await dataSaver()
        defer { h.remove() }
        h.fakes.network.changeSilently(reachable: true, constraint: .hotspot)
        let read = h.fakes.network.holdNextRead(ignoringCancellation: true)
        #expect(h.engine.submit(.hostTick) == .ok)
        await h.fakes.network.waitForReads(1)
        #expect(h.engine.submit(withdrawal == .cancelSync ? .cancelSync : .cancelHostTick) == .ok)
        // Held behind the tick, and released by its withdrawal without the network answering.
        await decided(h)
        read.open()
        #expect(h.runner.requests.isEmpty && h.schedule.pause == nil && !h.schedule.retryPending && h.next != nil)
    }

    @Test func cancellingAHostTickLeavesARunningRunAlone() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await h.enableAutomaticSync()
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        await h.tick()
        await h.waitForRunnerToStart()
        await h.run(.cancelHostTick)
        #expect(h.snapshot.sync.isActive)
        gate.open()
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.first?.outcome != .cancelled)
    }

    @Test func aCancelSentRightBehindAStartCancelsThatRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in try await RunGate().wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        #expect(h.engine.submit(.cancelSync) == .ok)
        await h.untilRuns(1)
        #expect(h.snapshot.sync.recentRuns.map(\.outcome) == [.cancelled])
    }

    @Test func twoStartsSentTogetherStartOneRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress() }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        // The first may already be running when the second arrives: that one is then refused on the spot.
        let second = h.engine.submit(.startSync(.all))
        if second == .ok { await h.untilRefused(.busy) } else { #expect(second == .busy) }
        #expect(h.snapshot.sync.isActive)
        gate.open()
        await h.untilRuns(1)
        #expect(h.runner.requests.count == 1 && h.snapshot.sync.recentRuns.count == 1)
    }
}
