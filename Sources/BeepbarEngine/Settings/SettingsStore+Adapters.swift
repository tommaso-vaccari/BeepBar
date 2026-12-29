import Foundation

/// Memory only; for tests and hosts that persist nothing.
public final class InMemorySettingsStore: SettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: SettingValue]

    public init(_ values: [String: SettingValue] = [:]) { self.values = values }

    public func value(_ key: String) -> SettingValue? { lock.withLock { values[key] } }

    public func set(_ value: SettingValue?, for key: String) { lock.withLock { values[key] = value } }

    public func keys(withPrefix prefix: String) -> [String]? { lock.withLock { values.keys.filter { $0.hasPrefix(prefix) } } }
}
