import Foundation

/// The request limits of agent work (#594): 60 per minute and 600 per hour, counted over sliding
/// windows on the engine clock. A refused request is not counted and nothing waits: the caller is
/// told when to try again.
struct AgentCLIThrottle {
    static let perMinute = 60
    static let perHour = 600

    /// Instants of the requests of the last hour, oldest first: at most `perHour`.
    private var sent: [Date] = []

    mutating func record(at now: Date) throws {
        // A clock set backwards must not lock the CLI out until it catches up.
        sent.removeAll { $0 <= now.addingTimeInterval(-3_600) || $0 > now }
        if sent.count >= Self.perHour { throw Self.refusal(until: sent[sent.count - Self.perHour].addingTimeInterval(3_600), now: now) }
        let lastMinute = sent.count - (sent.firstIndex { $0 > now.addingTimeInterval(-60) } ?? sent.count)
        if lastMinute >= Self.perMinute { throw Self.refusal(until: sent[sent.count - Self.perMinute].addingTimeInterval(60), now: now) }
        sent.append(now)
    }

    private static func refusal(until date: Date, now: Date) -> AgentCLIError {
        .rateLimited(retryAfter: max(1, Int(date.timeIntervalSince(now).rounded(.up))))
    }
}
