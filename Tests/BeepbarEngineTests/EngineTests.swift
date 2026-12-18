import BeepbarCore
@testable import BeepbarEngine  // the event-tap seam of `BeepbarEngine.init`
import Foundation
import Testing

/// Every test builds its own engine and fakes (no process-global state), and waits on the engine's
/// own events or on the fake clock, never on real time. The time limit only turns a regression
/// that would hang an await into a failure; nothing waits for it.
@Suite(.timeLimit(.minutes(1)))
struct EngineTests {
    private func makeEngine(_ fakes: FakePlatform, recorder: EventRecorder? = nil) -> BeepbarEngine {
        let engine = BeepbarEngine(config: EngineConfig(language: .italian), platform: fakes.platform)
        if let recorder { engine.setObserver { recorder.record($0, $1) } }
        return engine
    }

    /// A deadline `index` seconds after the reference date: the fake clock records it, so it
    /// identifies the command in the order the actor ran them.
    private func marker(submitter: Int, index: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: Double(submitter * 1000 + index))
    }

    // MARK: 1. Order

    @Test func concurrentSubmittersKeepTheirOrderAndTheStreamOrder() async {
        let submitters = 100, perSubmitter = 10
        for serialized in [false, true] {
            // The clock is far past every marker, so each wait is recorded and returns at once.
            let fakes = FakePlatform(now: .distantFuture)
            let recorder = EventRecorder()
            let engine = makeEngine(fakes, recorder: recorder)
            // Submissions made under this lock have a known total order: the order of `accepted`.
            let gate = NSLock()
            let accepted = AcceptedLog()

            await withTaskGroup(of: Void.self) { group in
                for submitter in 0..<submitters {
                    group.addTask {
                        for index in 0..<perSubmitter {
                            let command = EngineCommand.wait(until: self.marker(submitter: submitter, index: index))
                            if serialized {
                                gate.withLock {
                                    #expect(engine.submit(command) == .ok)
                                    accepted.append(self.marker(submitter: submitter, index: index))
                                }
                            } else {
                                #expect(engine.submit(command) == .ok)
                            }
                        }
                    }
                }
            }
            await recorder.waitForGeneration(UInt64(submitters * perSubmitter))

            let ran = fakes.clock.requestedDeadlines
            #expect(ran.count == submitters * perSubmitter)
            // Per submitter: indices ascend.
            var lastIndex = [Int: Int]()
            for deadline in ran {
                let value = Int(deadline.timeIntervalSinceReferenceDate)
                let (submitter, index) = (value / 1000, value % 1000)
                #expect(index == (lastIndex[submitter] ?? -1) + 1)
                lastIndex[submitter] = index
            }
            // Total: execution order is the submission order, when that order is observable.
            if serialized { #expect(ran == accepted.values) }
            #expect(engine.snapshot().waitsCompleted == submitters * perSubmitter)
            engine.requestShutdown()
        }
    }

    // MARK: 2. Reads never wait for the actor

    @Test func snapshotReturnsWhileACommandIsSuspendedOnTheClock() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder: recorder)
        #expect(engine.submit(.wait(until: fakes.clock.now().addingTimeInterval(60))) == .ok)
        await fakes.clock.waitForSleepers(1)  // the actor is now inside the command, suspended

        let during = engine.snapshot()
        #expect(during.generation == 0)
        #expect(during.waitsCompleted == 0)
        // Commands behind it queue up; reads still answer.
        #expect(engine.submit(.setLanguage("en")) == .ok)
        #expect(engine.snapshot().generation == 0)

        fakes.clock.advance(by: 60)
        await recorder.waitForGeneration(2)
        #expect(engine.snapshot().language == .english)
        engine.requestShutdown()
    }

    // MARK: 3. Observer generation

    @Test func theObserverNeverReadsAnOlderGenerationThanItWasTold() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        // The tap runs on the actor at the instant an event is queued and gets the snapshot a reader
        // would see then, so publishing after queueing fails here every time, not by chance.
        let stale = Counter()
        let engine = BeepbarEngine(config: EngineConfig(), platform: fakes.platform) { _, generation, snapshot in
            if snapshot.generation < generation { stale.increment() }
        }
        engine.setObserver { [weak engine] event, generation in
            // The same rule as seen by a real observer; ordering is the check here.
            if let engine, engine.snapshot().generation < generation { stale.increment() }
            recorder.record(event, generation)
        }
        let commands = 200
        await withTaskGroup(of: Void.self) { group in
            for task in 0..<4 {
                group.addTask {
                    for index in 0..<commands / 4 {
                        #expect(engine.submit(.setLanguage((task + index).isMultiple(of: 2) ? "it" : "en")) == .ok)
                    }
                }
            }
        }
        await recorder.waitForGeneration(UInt64(commands))
        #expect(stale.value == 0)
        // Serial delivery in generation order, none skipped.
        #expect(recorder.recorded.map(\.generation) == (1...UInt64(commands)).map { $0 })
        engine.setObserver(nil)
        engine.requestShutdown()
    }

    // MARK: 4. Synchronous validation

    @Test func aBadCommandIsRefusedBySubmitWithoutReachingTheActor() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder: recorder)
        #expect(engine.submit(.setLanguage("xx")) == .invalidArgument)
        #expect(engine.submit(.wait(until: Date(timeIntervalSinceReferenceDate: .nan))) == .invalidArgument)
        // A good command afterwards is the first the actor runs: nothing was queued before it.
        #expect(engine.submit(.setLanguage("en")) == .ok)
        await recorder.waitForGeneration(1)
        #expect(recorder.recorded.map(\.generation) == [1])
        #expect(engine.snapshot().lastRejection == nil)
        #expect(fakes.clock.requestedDeadlines.isEmpty)
        engine.requestShutdown()
    }

    // MARK: 5. Fake-clock pattern

    @Test func advancingTheFakeClockCompletesAWaitWithoutRealTime() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder: recorder)
        #expect(engine.submit(.wait(until: fakes.clock.now().addingTimeInterval(3600))) == .ok)
        await fakes.clock.waitForSleepers(1)
        fakes.clock.advance(by: 3599)  // an hour minus a second: still waiting
        #expect(engine.snapshot().waitsCompleted == 0)
        fakes.clock.advance(by: 1)
        await recorder.waitForGeneration(1)
        #expect(engine.snapshot().waitsCompleted == 1)
        engine.requestShutdown()
    }

    // MARK: Shutdown

    @Test func shutdownCancelsTheRunningWaitRefusesNewWorkAndSaysWhenReady() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder: recorder)
        #expect(engine.submit(.wait(until: fakes.clock.now().addingTimeInterval(60))) == .ok)
        await fakes.clock.waitForSleepers(1)
        engine.requestShutdown()
        #expect(engine.submit(.setLanguage("en")) == .state)
        #expect(engine.submit(.shutdown) == .state)
        await recorder.waitForGeneration(2)
        #expect(recorder.recorded.map(\.event) == [.status, .shutdownReady])
        let final = engine.snapshot()
        #expect(final.isShutDown)
        #expect(final.waitsCompleted == 0)
    }

    // MARK: 6. Performance (opt-in: timing never gates CI)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BEEPBAR_ENGINE_PERF"] == "1"))
    func submitAndSnapshotStayWithinBudget() async {
        let fakes = FakePlatform()
        let recorder = EventRecorder()
        let engine = makeEngine(fakes, recorder: recorder)
        let iterations = 10_000
        let clock = ContinuousClock()
        func median(_ samples: inout [Duration]) -> Duration { samples.sort(); return samples[samples.count / 2] }

        var submitSamples: [Duration] = []
        submitSamples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = clock.now
            _ = engine.submit(.setLanguage("en"))
            submitSamples.append(start.duration(to: clock.now))
        }
        var snapshotSamples: [Duration] = []
        snapshotSamples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let start = clock.now
            _ = engine.snapshot()
            snapshotSamples.append(start.duration(to: clock.now))
        }
        await recorder.waitForGeneration(UInt64(iterations))
        engine.requestShutdown()

        let submitMedian = median(&submitSamples), snapshotMedian = median(&snapshotSamples)
        print("BEEPBAR_ENGINE_PERF submit median \(submitMedian), snapshot median \(snapshotMedian) over \(iterations) iterations")
        #expect(submitMedian <= .microseconds(10))
        #expect(snapshotMedian <= .microseconds(50))
    }
}

/// Thread-safe test helpers, local to this file.
private final class AcceptedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Date] = []
    func append(_ date: Date) { lock.withLock { items.append(date) } }
    var values: [Date] { lock.withLock { items } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
