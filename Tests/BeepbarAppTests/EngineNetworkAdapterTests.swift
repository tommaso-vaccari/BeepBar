@testable import BeepbarApp
import BeepbarCore
import BeepbarEngine
import Foundation
import os
import Testing

/// A path source driven by hand: monitors are only closures, and a read answers what the test sets.
private final class FakePathSource: Sendable {
    private struct State {
        var receivers: [Int: @Sendable (NetworkPathConditions) -> Void] = [:]
        var started = 0
        var stopped = 0
        var reads = 0
        var answer: NetworkPathConditions?
        var duringRead: (@Sendable () -> Void)?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var started: Int { state.withLock { $0.started } }
    var stopped: Int { state.withLock { $0.stopped } }
    var reads: Int { state.withLock { $0.reads } }
    func answer(_ path: NetworkPathConditions?, duringRead: (@Sendable () -> Void)? = nil) {
        state.withLock {
            $0.answer = path
            $0.duringRead = duringRead
        }
    }

    func send(_ path: NetworkPathConditions) {
        for receive in state.withLock({ Array($0.receivers.values) }) { receive(path) }
    }

    var source: NetworkPathSource {
        NetworkPathSource(
            monitor: { [state] receive in
                let id = state.withLock { state -> Int in
                    state.started += 1
                    state.receivers[state.started] = receive
                    return state.started
                }
                return {
                    state.withLock {
                        $0.stopped += 1
                        $0.receivers[id] = nil
                    }
                }
            },
            current: { [state] in
                let (path, duringRead) = state.withLock { state in
                    state.reads += 1
                    return (state.answer, state.duringRead)
                }
                duringRead?()
                return path
            }
        )
    }
}

/// A missing or dropped event leaves a test waiting on the stream: the limit turns that hang into a failure.
@Suite(.timeLimit(.minutes(1)))
struct EngineNetworkAdapterTests {
    @Test func hotspotComesBeforeLowDataModeAndTheFlagsFollowThePath() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        let cases: [(NetworkPathConditions, Bool, Bool, NetworkConstraint)] = [
            (.unrestricted, true, false, .none),
            (.hotspot, true, true, .hotspot),
            (.lowDataMode, true, true, .lowDataMode),
            (NetworkPathConditions(isSatisfied: true, isExpensive: true, isConstrained: true), true, true, .hotspot),
            (.offline, false, false, .none),
        ]
        for (path, reachable, metered, constraint) in cases {
            fake.answer(path)
            await network.refresh()
            #expect(network.isReachable == reachable)
            #expect(network.isMetered == metered)
            #expect(network.constraint == constraint)
        }
    }

    @Test func nothingRunsUntilSomeoneSubscribes() {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        #expect(network.isReachable)
        #expect(network.constraint == .none)
        #expect(fake.started == 0)
        #expect(fake.reads == 0)
    }

    @Test func everyMonitorReportIsYieldedAndReadableAfterTheEvent() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        var events = network.changes().makeAsyncIterator()
        #expect(fake.started == 1)
        fake.send(.hotspot)  // what a real monitor reports on start
        #expect(await events.next() != nil)
        #expect(network.constraint == .hotspot)
        fake.send(.offline)
        #expect(await events.next() != nil)
        #expect(!network.isReachable)
    }

    @Test func unreadEventsCoalesceIntoOne() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        let events = network.changes()
        for path in [NetworkPathConditions.hotspot, .offline, .lowDataMode] { fake.send(path) }
        // Reading from a cancelled task ends the stream after what it had buffered.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var count = 0
            for await _ in events { count += 1 }
            return count
        }
        #expect(await task.value == 1)
        #expect(network.constraint == .lowDataMode)
    }

    @Test func cancellingTheReaderStopsTheMonitor() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        let events = network.changes()
        let (seen, gate) = AsyncStream.makeStream(of: Void.self)
        let reader = Task {
            for await _ in events { gate.yield() }
        }
        fake.send(.unrestricted)
        var iterator = seen.makeAsyncIterator()
        _ = await iterator.next()
        #expect(fake.stopped == 0)
        reader.cancel()
        await reader.value
        #expect(fake.stopped == 1)
    }

    @Test func droppingAStreamStopsOnlyItsMonitor() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        let kept = network.changes()
        do { _ = network.changes() }
        #expect(fake.started == 2)
        #expect(fake.stopped == 1)
        var events = kept.makeAsyncIterator()
        fake.send(.hotspot)
        #expect(await events.next() != nil)
    }

    @Test func aReadWithNoAnswerCountsAsUnrestricted() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        fake.answer(.hotspot)
        await network.refresh()
        fake.answer(nil)
        await network.refresh()
        #expect(network.isReachable)
        #expect(network.constraint == .none)
    }

    @Test func aMonitorUpdateDuringAReadWins() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        let events = network.changes()
        fake.answer(.unrestricted, duringRead: { fake.send(.hotspot) })
        await network.refresh()
        #expect(network.constraint == .hotspot)
        withExtendedLifetime(events) {}
    }

    @Test func aCancelledReadChangesNothing() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        fake.answer(.hotspot)
        await network.refresh()
        fake.answer(nil)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await network.refresh()
        }.value
        #expect(network.constraint == .hotspot)
    }
}
