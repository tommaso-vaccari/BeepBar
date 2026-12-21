// Production adapters for the engine's platform ports (#463 slice 1). The engine has only test fakes
// for these today. Each default is a stated placeholder until the host reports the real OS state
// (beepbar_host_* are E_UNSUPPORTED in slice 1). Nothing here decides sync policy.

import BeepbarEngine
import Foundation

/// Wall clock. `sleep` honours cancellation through Task.sleep and returns at once for a past deadline.
struct SystemEngineClock: EngineClock {
    func now() -> Date { Date() }

    func sleep(until deadline: Date) async throws {
        let seconds = deadline.timeIntervalSinceNow
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Placeholder: reachable and unmetered until beepbar_host_set_network exists (slice with host commands).
struct StaticNetworkStatus: NetworkStatus {
    var isReachable: Bool { true }
    var isMetered: Bool { false }

    /// Never yields: the value above never changes in this slice, so there is nothing to announce.
    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        continuation.finish()
        return stream
    }
}

/// Placeholder: not in low-power mode until beepbar_host_set_power exists.
struct StaticPowerStatus: PowerStatus {
    var isLowPower: Bool { false }
}

/// Drops every notification. Safe only because no slice emits one yet; the NOTIFICATIONS model (#461)
/// replaces this with a store that keeps pending items until they are acknowledged.
struct DiscardingNotificationSink: NotificationSink {
    func deliver(_ notification: EngineNotification) {}
}

/// Appends `engine.log` in the configured log directory, one line per entry. A failed write is dropped
/// rather than stopping the engine. Rotation, size cap and redaction are not in slice 1.
final class EngineFileLog: EngineLog, @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("engine.log", isDirectory: false)
    }

    func log(_ level: LogLevel, _ message: String) {
        guard let data = "\(Date().timeIntervalSince1970) \(level) \(message)\n".data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
