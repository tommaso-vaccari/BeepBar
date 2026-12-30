import Foundation

public enum SettingValue: Sendable, Equatable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)
    case data(Data)
    case strings([String])
}

/// Synchronous and backed by memory (UserDefaults on macOS, a private JSON file on Windows, #454),
/// so the engine can read a setting without suspending.
public protocol SettingsStore: Sendable {
    func value(_ key: String) -> SettingValue?
    /// `nil` removes the key.
    func set(_ value: SettingValue?, for key: String)
    /// The stored keys that start with `prefix`, of the app's own settings only; `nil` when the store
    /// cannot list its keys.
    func keys(withPrefix prefix: String) -> [String]?
    /// Writes anything still pending to its backing storage. The engine calls it on shutdown.
    func flush()
    /// A buffered store must acknowledge the write before the app can report an erasure (#918).
    func flushForErasure() -> Bool
}

extension SettingsStore {
    public func keys(withPrefix prefix: String) -> [String]? { nil }
    public func flush() {}
    // Stores without an engine-managed write buffer have no queued replacement to acknowledge.
    public func flushForErasure() -> Bool { flush(); return true }
}
