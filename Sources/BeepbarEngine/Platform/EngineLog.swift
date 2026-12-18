import Foundation

public enum LogLevel: Int, Sendable, Comparable {
    case debug, info, warning, error

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

public protocol EngineLog: Sendable {
    func log(_ level: LogLevel, _ message: String)
}
