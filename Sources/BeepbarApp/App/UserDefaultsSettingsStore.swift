import BeepbarEngine
import Foundation

/// The engine's `SettingsStore` over `UserDefaults`, with the 4.0.x keys and formats untouched (no
/// migration). Not wired into the controller yet (4.0.2 freeze; #464 does that).
final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {  // UserDefaults is thread-safe
    private let defaults: UserDefaults

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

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
        // `dictionaryRepresentation` is the whole search list: what the global or the registration
        // domain holds is not the app's.
        let global = defaults.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        let registered = defaults.volatileDomain(forName: UserDefaults.registrationDomain)
        return defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) && global[$0] == nil && registered[$0] == nil }
    }

    func set(_ value: SettingValue?, for key: String) {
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
}
