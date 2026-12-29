import BeepbarEngine
import os

/// The engine's log on the unified log, under the app's subsystem.
///
/// Messages are logged `.public`, as the app's own reason strings are: the engine writes fixed text with
/// command, outcome and type names (`EngineCommand.description` leaves out URLs and cookies). An engine
/// message must therefore never carry a token, a path, or a course or account name.
struct MacEngineLog: EngineLog {
    typealias Write = @Sendable (OSLogType, String) -> Void

    private let write: Write

    init(write: @escaping Write = MacEngineLog.unifiedLog) {
        self.write = write
    }

    func log(_ level: LogLevel, _ message: String) {
        // `.info` is kept in memory only, so the engine's `info` is written as a notice (`.default`),
        // the level 4.0.x uses for its deferrals. A warning is `.error`, what `Logger.warning` writes.
        let type: OSLogType = switch level {
        case .debug: .debug
        case .info: .default
        case .warning: .error
        case .error: .error
        }
        write(type, message)
    }

    private static let logger = Logger(subsystem: "io.github.tvaccari.beepbar", category: "engine")

    static let unifiedLog: Write = { type, message in
        logger.log(level: type, "\(message, privacy: .public)")
    }
}
