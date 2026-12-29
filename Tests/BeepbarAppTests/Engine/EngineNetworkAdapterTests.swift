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
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var started: Int { state.withLock { $0.started } }
    var stopped: Int { state.withLock { $0.stopped } }
    var reads: Int { state.withLock { $0.reads } }
    func answer(_ path: NetworkPathConditions?) { state.withLock { $0.answer = path } }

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
                state.withLock {
                    $0.reads += 1
                    return $0.answer
                }
            }
        )
    }
}

/// A missing or dropped event leaves a test waiting on the stream: the limit turns that hang into a failure.
@Suite(.timeLimit(.minutes(1)))
struct EngineNetworkAdapterTests {
    private static let cases: [(NetworkPathConditions, NetworkSnapshot)] = [
        (.unrestricted, NetworkSnapshot()),
        (.hotspot, NetworkSnapshot(constraint: .hotspot)),
        (.lowDataMode, NetworkSnapshot(constraint: .lowDataMode)),
        (NetworkPathConditions(isSatisfied: true, isExpensive: true, isConstrained: true), NetworkSnapshot(constraint: .hotspot)),
        (.offline, NetworkSnapshot(isReachable: false)),
    ]

    @Test func eachReadIsFreshAndPutsHotspotBeforeLowDataMode() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        for (path, expected) in Self.cases {
            fake.answer(path)
            #expect(await network.current() == expected)
        }
        #expect(fake.reads == Self.cases.count)
        #expect(fake.started == 0)
    }

    @Test func aReadWithNoAnswerIsUnrestrictedNotTheLastOne() async {
        let fake = FakePathSource()
        let network = MacNetworkStatus(source: fake.source)
        fake.answer(.hotspot)
        _ = await network.current()
        fake.answer(nil)
        #expect(await network.current() == NetworkSnapshot())
    }

    @Test func nothingRunsUntilSomeoneSubscribes() {
        let fake = FakePathSource()
        _ = MacNetworkStatus(source: fake.source)
        #expect(fake.started == 0)
        #expect(fake.reads == 0)
    }

    @Test func everyUpdateIsAnElementAlsoWhenTheValuesAreEqual() async {
        let fake = FakePathSource()
        var events = MacNetworkStatus(source: fake.source).changes().makeAsyncIterator()
        #expect(fake.started == 1)
        for (path, expected) in Self.cases + [(.offline, NetworkSnapshot(isReachable: false))] {
            fake.send(path)  // the first is what a real monitor reports on start
            #expect(await events.next() == expected)
        }
        #expect(fake.reads == 0)
    }

    @Test func unreadUpdatesCoalesceIntoTheNewest() async {
        let fake = FakePathSource()
        let events = MacNetworkStatus(source: fake.source).changes()
        for path in [NetworkPathConditions.hotspot, .offline, .lowDataMode] { fake.send(path) }
        // Reading from a cancelled task ends the stream after what it had buffered.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var seen: [NetworkSnapshot] = []
            for await network in events { seen.append(network) }
            return seen
        }
        #expect(await task.value == [NetworkSnapshot(constraint: .lowDataMode)])
    }

    @Test func cancellingTheReaderStopsTheMonitor() async {
        let fake = FakePathSource()
        let events = MacNetworkStatus(source: fake.source).changes()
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
        #expect(await events.next() == NetworkSnapshot(constraint: .hotspot))
    }
}
