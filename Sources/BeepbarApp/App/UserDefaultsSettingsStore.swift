import BeepbarEngine
import Foundation

/// The engine's `SettingsStore` over `UserDefaults`, with the 4.0.x keys and formats untouched (no
/// migration). Not wired into the controller yet (4.0.2 freeze; #464 does that).
final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {  // UserDefaults is thread-safe
    private let defaults: UserDefaults

    /// The persistent domain `defaults` writes to, which UserDefaults does not tell. `nil` when it is not known.
    let domain: String?

    init(_ defaults: UserDefaults = .standard, domain: String? = nil) {
        self.defaults = defaults
        self.domain = domain ?? (defaults === UserDefaults.standard ? Bundle.main.bundleIdentifier : nil)
    }

    func value(_ key: String) -> SettingValue? {
        guard let object = defaults.object(forKey: key) else { return nil }
        if let number = object as? NSNumber {
            // A stored Bool is an NSNumber too; the CF type tells it from the integers 0 and 1.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            return CFNumberIsFloatType(number as CFNumber) ? .double(number.doubleValue) : .int(number.intValue)
        }
        if let string = object as? String { return .string(string) }
        if let strings = object as? [String] { return .strings(strings) }
        if let data = object as? Data { return .data(data) }
        return nil
    }

    func keys(withPrefix prefix: String) -> [String]? {
        // The app's own domain only: a default of the same name, global or registered, does not make a stored value
        // somebody else's. Filtered out by name, it stayed behind when an account's data was deleted (#1049).
        if let domain { return (defaults.persistentDomain(forName: domain) ?? [:]).keys.filter { $0.hasPrefix(prefix) } }
        // A suite whose name was not given (previews, tests). `dictionaryRepresentation` is the whole search list, where
        // an owned value cannot be told from a default of the same name: left out, never listed as the app's.
        let global = defaults.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        let registered = defaults.volatileDomain(forName: UserDefaults.registrationDomain)
        return defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) && global[$0] == nil && registered[$0] == nil }
    }

    func set(_ value: SettingValue?, for key: String) {
        // UserDefaults drops a write equal to what it holds, and to it 1, 1.0 and true are equal: the old type would
        // stay, and a Bool stored over an integer would not read as one (#1049).
        if let value, let new = Self.number(value), let stored = self.value(key), stored != value, Self.number(stored) == new {
            defaults.removeObject(forKey: key)
        }
        switch value {
        case nil: defaults.removeObject(forKey: key)
        case .string(let v)?: defaults.set(v, forKey: key)
        case .bool(let v)?: defaults.set(v, forKey: key)
        case .int(let v)?: defaults.set(v, forKey: key)
        case .double(let v)?: defaults.set(v, forKey: key)
        case .data(let v)?: defaults.set(v, forKey: key)
        case .strings(let v)?: defaults.set(v, forKey: key)
        }
    }

    private static func number(_ value: SettingValue) -> NSNumber? {
        switch value {
        case .bool(let v): NSNumber(value: v)
        case .int(let v): NSNumber(value: v)
        case .double(let v): NSNumber(value: v)
        case .string, .data, .strings: nil
        }
    }
}
