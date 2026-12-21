import Foundation

/// The phases of one Play, from the click to the first picture, in the order they happen.
/// Each is a signpost event (`PerformanceTrace`, category ui) so Instruments shows the Play's
/// timeline, and each is recorded here so the Play can log one line of durations.
public enum PlaybackPhase: Int, CaseIterable, Sendable {
    /// The student asked to play (`RecordingsController.open(_, .play)`).
    case request
    /// The Recman browser is open and the worker reached this Play (saved session read, web view
    /// created, cookies in). Immediate when the browser was already open.
    case browserOpen
    /// The stream address is known (archive player link, Webex stream API, any Webex sign-in).
    case streamLookup
    /// The player item is ready (`AVPlayerItem.status == .readyToPlay`), before any resume seek.
    case playerReady
    /// Playback moved for the first time (`timeControlStatus == .playing`), after the resume seek.
    case firstFrame

    public var name: String {
        switch self {
        case .request: "request"
        case .browserOpen: "browserOpen"
        case .streamLookup: "streamLookup"
        case .playerReady: "playerReady"
        case .firstFrame: "firstFrame"
        }
    }
}

/// Timestamps of the Play in flight. A new `begin` replaces whatever was running, so a Play
/// superseded by another never reports. Only the first mark of each phase counts.
///
/// Thread-safe and free of any identity: it never holds a title, an address or an id.
public final class PlaybackTimeline: @unchecked Sendable {
    public static let shared = PlaybackTimeline()

    private let lock = NSLock()
    private let clock: @Sendable () -> UInt64
    private var marks: [PlaybackPhase: UInt64] = [:]
    private var running = false
    /// Finer marks inside the stream lookup, in the order they happened (`detail`).
    private var details: [(name: String, at: UInt64)] = []
    /// How the Play found the lecture prepared ahead (`PreparedPlayStatus.rawValue`).
    private var prepared: String?
    /// The extra fields of the Play that just finished, for the one log line (`lastFinishedExtras`).
    private var lastExtras: [String] = []

    /// `clock` returns monotonic nanoseconds; tests pass a counter.
    public init(clock: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.clock = clock
    }

    public func begin() {
        lock.lock(); defer { lock.unlock() }
        marks = [.request: clock()]
        details = []
        prepared = nil
        running = true
        PerformanceTrace.shared.event("playback.request", category: .ui)
    }

    /// Marks `phase` of the Play in flight. Returns the finished timeline when `phase` is the
    /// last one (`firstFrame`), so the caller can log it once; nil otherwise. Marks with no Play
    /// in flight, or repeated, are ignored.
    @discardableResult
    public func mark(_ phase: PlaybackPhase) -> [(phase: PlaybackPhase, milliseconds: Double)]? {
        lock.lock(); defer { lock.unlock() }
        // In order only: a lecture that is already playing (a recovery, a re-ready item) must not
        // report a Play whose earlier phases never happened.
        guard running, marks[phase] == nil, PlaybackPhase.allCases.prefix(phase.rawValue).allSatisfy({ marks[$0] != nil }) else { return nil }
        marks[phase] = clock()
        switch phase {
        case .request: break
        case .browserOpen: PerformanceTrace.shared.event("playback.browserOpen", category: .ui)
        case .streamLookup: PerformanceTrace.shared.event("playback.streamLookup", category: .ui)
        case .playerReady: PerformanceTrace.shared.event("playback.playerReady", category: .ui)
        case .firstFrame: PerformanceTrace.shared.event("playback.firstFrame", category: .ui)
        }
        guard phase == .firstFrame else { return nil }
        running = false
        lastExtras = Self.extraFields(marks: marks, details: details, prepared: prepared)
        return Self.durations(marks)
    }

    /// The extra fields of the Play whose `firstFrame` was marked last.
    public func lastFinishedExtras() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return lastExtras
    }

    /// A finer mark inside the Play (`link`, `loader`, `api`), kept in order and reported after the
    /// phases by `summary`: milliseconds from the previous mark (the browser-open mark for the
    /// first). Only the first of each name counts; ignored with no Play in flight.
    public func detail(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        guard running, !details.contains(where: { $0.name == name }) else { return }
        details.append((name, clock()))
    }

    /// Records whether the Play used a lecture prepared ahead (`hit`, `miss`, `stale`).
    public func notePrepared(_ status: String) {
        lock.lock(); defer { lock.unlock() }
        guard running else { return }
        prepared = status
    }

    /// The finer marks and the prepared status of the Play in flight, as log fields.
    public func extras() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return Self.extraFields(marks: marks, details: details, prepared: prepared)
    }

    public static func extraFields(marks: [PlaybackPhase: UInt64], details: [(name: String, at: UInt64)], prepared: String?) -> [String] {
        var fields: [String] = []
        // Each mark is the time since the one before it; the first after the worker reached the
        // Play counts from that moment, the earlier ones (worker, browser) from the click.
        var previous = marks[.request]
        let reached = marks[.browserOpen]
        for detail in details {
            if let reached, detail.at >= reached, let before = previous, before < reached { previous = reached }
            if let start = previous { fields.append("\(detail.name)=\(Int((Double(detail.at &- start) / 1_000_000).rounded()))ms") }
            previous = detail.at
        }
        if let prepared { fields.append("prepared=\(prepared)") }
        return fields
    }

    /// Drops the Play in flight (it failed, or the student left): nothing is reported.
    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        running = false
        marks = [:]
        details = []
        prepared = nil
    }

    /// Milliseconds from the previous recorded phase to each recorded one, in phase order.
    public static func durations(_ marks: [PlaybackPhase: UInt64]) -> [(phase: PlaybackPhase, milliseconds: Double)] {
        var previous = marks[.request]
        var result: [(phase: PlaybackPhase, milliseconds: Double)] = []
        for phase in PlaybackPhase.allCases where phase != .request {
            guard let at = marks[phase], let start = previous else { continue }
            result.append((phase, Double(at &- start) / 1_000_000))
            previous = at
        }
        return result
    }

    /// One log line: `play: timing browserOpen=12ms streamLookup=340ms … total=900ms`. Durations only.
    public static func summary(_ durations: [(phase: PlaybackPhase, milliseconds: Double)], extras: [String] = []) -> String {
        let parts = durations.map { "\($0.phase.name)=\(Int($0.milliseconds.rounded()))ms" }
        let total = Int(durations.reduce(0) { $0 + $1.milliseconds }.rounded())
        return "play: timing " + (parts + ["total=\(total)ms"] + extras).joined(separator: " ")
    }
}
