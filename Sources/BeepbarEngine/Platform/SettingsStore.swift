import Foundation

public enum SettingValue: Sendable, Equatable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case strings([String])
}

/// Synchronous and backed by memory (UserDefaults on macOS, a private JSON file on Windows, #454),
/// so the engine can read a setting without suspending.
public protocol SettingsStore: Sendable {
    func value(_ key: String) -> SettingValue?
    /// `nil` removes the key.
    func set(_ value: SettingValue?, for key: String)
}
