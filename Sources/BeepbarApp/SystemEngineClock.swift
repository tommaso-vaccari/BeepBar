import BeepbarEngine
import Foundation

/// Adapts the engine's wall-clock deadlines without creating work between requests.
struct SystemEngineClock: EngineClock {
    private let currentDate: @Sendable () -> Date
    private let sleepFor: @Sendable (Duration) async throws -> Void

    init(
        currentDate: @escaping @Sendable () -> Date = { Date() },
        sleepFor: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.currentDate = currentDate
        self.sleepFor = sleepFor
    }

    func now() -> Date { currentDate() }

    func sleep(until deadline: Date) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSince(currentDate())
            guard remaining > 0 else { return }
            try await sleepFor(.seconds(remaining))
        }
    }
}
