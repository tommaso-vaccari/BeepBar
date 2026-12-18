import Foundation

/// The engine's only source of time. Engine code never calls `Date()` or `Task.sleep`: the host
/// passes a real clock, tests pass one they advance by hand (AGENTS.md, "Writing tests").
public protocol EngineClock: Sendable {
    func now() -> Date
    /// Returns when `now() >= deadline` (immediately if it already is) and throws
    /// `CancellationError` when the calling task is cancelled.
    func sleep(until deadline: Date) async throws
}
