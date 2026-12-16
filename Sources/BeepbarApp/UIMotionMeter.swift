#if DEBUG
import AppKit
import QuartzCore
import os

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
    struct PhaseReport: Encodable {
        let name: String
        let runs: Int
        let frames: Int
        let wallMilliseconds: Double
        let budgetMilliseconds: Double
        let intervalP50Milliseconds: Double
        let intervalP95Milliseconds: Double
        let intervalP99Milliseconds: Double
        let intervalMaxMilliseconds: Double
        /// Intervals longer than 1.5 and 2 frame budgets (a frame was late / at least one was skipped).
        let framesOver1_5: Int
        let framesOver2: Int
        /// Frames skipped in total: the sum of (round(interval / budget) - 1) over late intervals.
        let skippedFrames: Int
        let longestRunLoopTurnMilliseconds: Double
        /// Run-loop turns longer than one frame budget.
        let turnsOverBudget: Int
    }

    private struct Accumulator {
        var intervals: [Double] = []
        var budgets: [Double] = []
        var turns: [Double] = []
        var wall = 0.0
        var runs = 0
    }

    private var accumulators: [String: Accumulator] = [:]
    private(set) var order: [String] = []
    private var current: String?
    private var link: CADisplayLink?
    private var previous: CFTimeInterval?
    private var started: CFTimeInterval = 0
    private var step: ((Int) -> Void)?
    private var tickCount = 0
    private let turns = OSAllocatedUnfairLock(initialState: [Double]())
    private let turnStart = OSAllocatedUnfairLock(initialState: CFTimeInterval(0))
    private var observer: CFRunLoopObserver?

    /// `view` supplies the display (and its refresh rate) the link follows.
    func measure(_ name: String, in view: NSView, step: ((Int) -> Void)? = nil, _ body: () async throws -> Void) async throws {
        guard current == nil else { try await body(); return }  // phases never nest; run the body unmeasured
        if accumulators[name] == nil { accumulators[name] = Accumulator(); order.append(name) }
        current = name; previous = nil; tickCount = 0; self.step = step
        turns.withLock { $0 = [] }
        installObserver()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        started = CACurrentMediaTime()
        defer { finish(name) }
        try await body()
    }

    private func finish(_ name: String) {
        link?.invalidate(); link = nil
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
        accumulators[name]?.wall += (CACurrentMediaTime() - started) * 1000
        accumulators[name]?.runs += 1
        accumulators[name]?.turns += turns.withLock { $0 }
        current = nil; step = nil
    }

    /// Wake to sleep of the main run loop: `afterWaiting` starts a turn, `beforeWaiting` ends it.
    /// The handler runs on the main thread inside the loop itself; it only touches the locks.
    private func installObserver() {
        let turns = self.turns, start = self.turnStart
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, 0) { _, activity in
            let now = CACurrentMediaTime()
            if activity == .afterWaiting { start.withLock { $0 = now } }
            else { let began = start.withLock { $0 }; if began > 0 { turns.withLock { $0.append((now - began) * 1000) } } }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let name = current else { return }
        if let previous {
            accumulators[name]?.intervals.append((link.timestamp - previous) * 1000)
            accumulators[name]?.budgets.append((link.targetTimestamp - link.timestamp) * 1000)
        }
        previous = link.timestamp
        step?(tickCount)
        tickCount += 1
    }

    func reports() -> [PhaseReport] {
        order.compactMap { name in
            guard let value = accumulators[name], !value.intervals.isEmpty else { return nil }
            let budget = Self.percentile(value.budgets, 0.5)
            let sorted = value.intervals.sorted()
            let late = sorted.filter { $0 > budget * 1.5 }
            return PhaseReport(
                name: name, runs: value.runs, frames: sorted.count, wallMilliseconds: value.wall, budgetMilliseconds: budget,
                intervalP50Milliseconds: Self.percentile(sorted, 0.5), intervalP95Milliseconds: Self.percentile(sorted, 0.95),
                intervalP99Milliseconds: Self.percentile(sorted, 0.99), intervalMaxMilliseconds: sorted.last ?? 0,
                framesOver1_5: late.count, framesOver2: sorted.filter { $0 > budget * 2 }.count,
                skippedFrames: late.reduce(0) { $0 + max(0, Int(($1 / budget).rounded()) - 1) },
                longestRunLoopTurnMilliseconds: value.turns.max() ?? 0, turnsOverBudget: value.turns.filter { $0 > budget }.count)
        }
    }

    /// Nearest-rank percentile of a list in any order.
    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rank = Int((Double(sorted.count) * fraction).rounded(.up))
        return sorted[min(sorted.count - 1, max(0, rank - 1))]
    }
}
#endif
