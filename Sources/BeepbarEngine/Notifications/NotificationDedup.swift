import BeepbarCore
import Foundation

/// `NotificationDeduplicationStore` over the engine's `SettingsStore` instead of `UserDefaults`
/// (#458): the same logic and the same keys and value types (`<prefix>.active.<condition>` a string,
/// `<prefix>.date.<condition>` a Double of `timeIntervalSince1970`), so a store written by 4.0.x reads
/// here and the other way round (`EngineNotificationDedupTests` pins them together).
/// DUPLICATION (#464): the Mac switch deletes the Core store or makes it generic over `SettingsStore`.
struct SettingsDeduplicationStore: Sendable {
    let settings: any SettingsStore
    let prefix: String

    func shouldNotify(condition: String, fingerprint: String, now: Date, cooldown: TimeInterval = 86_400) -> Bool {
        let activeKey = "\(prefix).active.\(condition)"
        let dateKey = "\(prefix).date.\(condition)"
        var activeFingerprint: String?
        if case .string(let v)? = settings.value(activeKey) { activeFingerprint = v }
        let timestamp: Double
        switch settings.value(dateKey) {
        case .double(let v)?: timestamp = v
        case .int(let v)?: timestamp = Double(v)  // a JSON file writes 5.0 as 5
        default: timestamp = 0
        }
        let lastDate = timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
        if activeFingerprint == fingerprint, let lastDate, now.timeIntervalSince(lastDate) < cooldown {
            return false
        }
        settings.set(.string(fingerprint), for: activeKey)
        settings.set(.double(now.timeIntervalSince1970), for: dateKey)
        return true
    }

    func resolve(condition: String) {
        let key = "\(prefix).active.\(condition)"
        if settings.value(key) != nil { settings.set(nil, for: key) }
    }
}
