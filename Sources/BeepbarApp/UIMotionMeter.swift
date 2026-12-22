#if DEBUG
import AppKit
import QuartzCore
import os

/// Pure accounting of one animated repetition, fed with display-link timestamps (no AppKit, no
/// clock of its own), so tests drive it with synthetic times. Call order: at least one `tick`
/// (the baseline), `action`, then `tick`s. Only intervals that end after the action are recorded:
/// the first one starts at the baseline tick, so a stall caused by the action falls inside it.
struct UIMotionRecorder {
    struct Repetition: Codable, Equatable {
        var intervalsMilliseconds: [Double] = []
        /// Action to the first display-link callback that follows it: a proxy (#529), not the time
        /// a frame reached the screen.
        var actionToCallbackProxyMilliseconds = 0.0
        /// Longest main run-loop turn from the action on, including its own.
        var longestRunLoopTurnMilliseconds = 0.0
        /// Baseline callback to last callback, on the callbacks' clock: what the intervals must cover.
        var meteredMilliseconds = 0.0
        /// Callbacks after the action whose timestamp did not advance: skipped, not intervals.
        var duplicateTimestamps = 0
    }

    private(set) var repetition = Repetition()
    private(set) var budgets: [Double] = []
    private var previous: CFTimeInterval?
    private var baselineCallback: CFTimeInterval = 0
    private var actionTime: CFTimeInterval?

    /// All values in seconds. `target - timestamp` is one frame of the display.
    mutating func tick(timestamp: CFTimeInterval, target: CFTimeInterval, now: CFTimeInterval) {
        guard let actionTime, let previous else {
            baselineCallback = now
            self.previous = timestamp
            return
        }
        if repetition.actionToCallbackProxyMilliseconds == 0 { repetition.actionToCallbackProxyMilliseconds = (now - actionTime) * 1000 }
        repetition.meteredMilliseconds = (now - baselineCallback) * 1000
        guard timestamp > previous else { repetition.duplicateTimestamps += 1; return }
        repetition.intervalsMilliseconds.append((timestamp - previous) * 1000)
        budgets.append((target - timestamp) * 1000)
        self.previous = timestamp
    }

    mutating func action(at now: CFTimeInterval) { actionTime = now }

    mutating func turns(_ milliseconds: [Double]) { repetition.longestRunLoopTurnMilliseconds = milliseconds.max() ?? 0 }
}

/// Per-frame motion metrics for the isolated UI fixture (`motion-session` scenario). Harness only:
/// nothing here is linked into a release build and no production view is touched.
///
/// Two quantities are recorded for each named phase, and neither is a compositor presentation
/// timestamp (keep Instruments' Hitches next to them, as scripts/motion-benchmark.py does):
///  - the interval between consecutive display-link callbacks, which grows past the frame budget
///    whenever the main thread could not take the next vsync (a dropped frame shows as a multiple
///    of the budget), normalised to the display's own budget so 60 and 120 Hz compare;
///  - the longest main-run-loop turn (wake to sleep), the main-thread stall that causes it.
@MainActor final class UIMotionMeter: NSObject {
    /// An interval above `2 * budget + skipTolerance` missed more than one frame. One of about two
    /// budgets is a single skip, counted apart. scripts/check-motion-runs.py uses the same value.
    nonisolated static let skipToleranceMilliseconds = 1.0

    struct PhaseReport: Encodable {
        let name: String
        let runs: Int
        let frames: Int
        let wallMilliseconds: Double
        /// The animation's declared length (0 for resize, where every step animates): the checker
        /// also computes percentiles over the frames inside it.
        let activeMilliseconds: Double
        let budgetMilliseconds: Double
        let intervalP50Milliseconds: Double
        let intervalP95Milliseconds: Double
        let intervalP99Milliseconds: Double
        let intervalMaxMilliseconds: Double
        /// Intervals longer than 1.5 budgets (a frame was late).
        let framesOver1_5: Int
        /// Intervals longer than two budgets plus the tolerance.
        let framesOver2: Int
        /// Intervals that round to two budgets and are not in `framesOver2`.
        let singleSkips: Int
        /// Frames skipped in total: the sum of (round(interval / budget) - 1) over late intervals.
        let skippedFrames: Int
        let longestRunLoopTurnMilliseconds: Double
        /// Run-loop turns longer than one frame budget.
        let turnsOverBudget: Int
        /// The raw data, so another rule can be applied to a report without measuring again.
        let repetitions: [UIMotionRecorder.Repetition]
    }

    struct Accumulator {
        var activeMilliseconds = 0.0
        var repetitions: [UIMotionRecorder.Repetition] = []
        var budgets: [Double] = []
        var turns: [Double] = []
    }

    private var accumulators: [String: Accumulator] = [:]
    private(set) var order: [String] = []
    private var recorder: UIMotionRecorder?
    private var step: (() -> Void)?
    private var waiter: CheckedContinuation<Bool, Never>?
    private var waitGeneration = 0
    private let turns = OSAllocatedUnfairLock(initialState: [Double]())
    private let turnStart = OSAllocatedUnfairLock(initialState: CFTimeInterval(0))

    /// Measures one repetition: waits for a callback, runs `action`, calls `step` at every later
    /// callback, waits for the first one and only then awaits `settle` (so a stall longer than the
    /// window it sleeps does not cut the animation off), then two more callbacks. `view` supplies the display (and its
    /// refresh rate) the link follows.
    func measure(_ name: String, activeMilliseconds: Double, in view: NSView, action: () -> Void,
                 step: (() -> Void)? = nil, settle: () async throws -> Void) async throws {
        guard recorder == nil else { throw UIFixtureError.missingContent }  // repetitions never nest
        recorder = UIMotionRecorder()
        let observers = installObservers()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        defer {
            link.invalidate()
            for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            recorder = nil; self.step = nil
        }
        try await nextTick()
        // Turns are counted from here, and this one has already started.
        turns.withLock { $0 = [] }
        let now = CACurrentMediaTime()
        turnStart.withLock { $0 = now }
        recorder?.action(at: now)
        action()
        self.step = step
        try await nextTick()
        try await settle()
        // Two: the first may be one that was already queued, with a timestamp from before a stall.
        try await nextTick()
        try await nextTick()
        guard var finished = recorder else { return }
        let seen = turns.withLock { $0 }
        finished.turns(seen)
        if accumulators[name] == nil { accumulators[name] = Accumulator(activeMilliseconds: activeMilliseconds); order.append(name) }
        accumulators[name]?.repetitions.append(finished.repetition)
        accumulators[name]?.budgets += finished.budgets
        accumulators[name]?.turns += seen
    }

    /// Throws when no callback arrives: a link that does not tick (display asleep) measures nothing.
    private func nextTick() async throws {
        waitGeneration += 1
        let generation = waitGeneration
        let deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.waitGeneration == generation else { return }
            self.resume(false)
        }
        defer { deadline.cancel() }
        guard await withCheckedContinuation({ waiter = $0 }) else { throw UIFixtureError.missingContent }
    }

    private func resume(_ ticked: Bool) {
        let waiting = waiter
        waiter = nil
        waiting?.resume(returning: ticked)
    }

    /// Wake to sleep of the main run loop. The first observer to run after waking starts a turn and
    /// the last one before sleeping ends it, so Core Animation's commit (itself a `beforeWaiting`
    /// observer) is inside the turn. The handlers run on the main thread and only touch the locks.
    private func installObservers() -> [CFRunLoopObserver] {
        let turns = self.turns, start = self.turnStart
        let begin = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { _, _ in
            let now = CACurrentMediaTime()
            start.withLock { $0 = now }
        }
        let end = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            let now = CACurrentMediaTime(), began = start.withLock { $0 }
            if began > 0 { turns.withLock { $0.append((now - began) * 1000) } }
        }
        let observers = [begin, end].compactMap { $0 }
        for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        return observers
    }

    @objc private func tick(_ link: CADisplayLink) {
        recorder?.tick(timestamp: link.timestamp, target: link.targetTimestamp, now: CACurrentMediaTime())
        step?()
        resume(true)
    }

    func reports() -> [PhaseReport] {
        order.compactMap { name in accumulators[name].flatMap { Self.report(name, $0) } }
    }

    nonisolated static func report(_ name: String, _ value: Accumulator) -> PhaseReport? {
        let sorted = value.repetitions.flatMap(\.intervalsMilliseconds).sorted()
        guard !sorted.isEmpty else { return nil }
        let budget = percentile(value.budgets, 0.5)
        let limit = 2 * budget + skipToleranceMilliseconds
        let late = sorted.filter { $0 > budget * 1.5 }
        func multiple(_ interval: Double) -> Int { Int((interval / budget).rounded()) }
        return PhaseReport(
            name: name, runs: value.repetitions.count, frames: sorted.count,
            wallMilliseconds: value.repetitions.reduce(0) { $0 + $1.meteredMilliseconds },
            activeMilliseconds: value.activeMilliseconds, budgetMilliseconds: budget,
            intervalP50Milliseconds: percentile(sorted, 0.5), intervalP95Milliseconds: percentile(sorted, 0.95),
            intervalP99Milliseconds: percentile(sorted, 0.99), intervalMaxMilliseconds: sorted.last ?? 0,
            framesOver1_5: late.count, framesOver2: sorted.filter { $0 > limit }.count,
            singleSkips: sorted.filter { $0 <= limit && multiple($0) == 2 }.count,
            skippedFrames: late.reduce(0) { $0 + max(0, multiple($1) - 1) },
            longestRunLoopTurnMilliseconds: value.repetitions.map(\.longestRunLoopTurnMilliseconds).max() ?? 0,
            turnsOverBudget: value.turns.filter { $0 > budget }.count, repetitions: value.repetitions)
    }

    /// Nearest-rank percentile of a list in any order.
    nonisolated static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((Double(sorted.count) * fraction).rounded(.up))
        return sorted[min(sorted.count - 1, max(0, rank - 1))]
    }
}
#endif
