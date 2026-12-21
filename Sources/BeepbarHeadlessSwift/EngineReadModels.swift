// JSON read models for the 0.2 shim (#463 slice 1). Contract: docs/windows-c-api.md, "Read models".
// Encoding rules: camelCase keys, schemaVersion first, generation second, enums as strings,
// absent values as null (never omitted).

import BeepbarEngine
import Foundation

/// SETTINGS (model 5), schemaVersion 1. Engine settings only; per-UI visual settings are not in the ABI.
struct SettingsReadModel: Encodable {
    let snapshot: EngineSnapshot

    private enum Key: String, CodingKey {
        case schemaVersion, generation, language, autoSync, dataSaver, notificationsEnabled
        case moodleSite, rootPath, onboardingCompleted
    }

    private enum AutoSyncKey: String, CodingKey {
        case enabled, intervalMinutes
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        let settings = snapshot.settings
        try container.encode(1, forKey: .schemaVersion)
        try container.encode(snapshot.generation, forKey: .generation)
        try container.encode(snapshot.language.rawValue, forKey: .language)
        // The engine stores the interval in seconds (4.0.x); the contract exposes minutes.
        var autoSync = container.nestedContainer(keyedBy: AutoSyncKey.self, forKey: .autoSync)
        try autoSync.encode(settings.autoSync, forKey: .enabled)
        try autoSync.encode(settings.autoSyncInterval / 60, forKey: .intervalMinutes)
        try container.encode(settings.dataSaver, forKey: .dataSaver)
        try container.encode(settings.notificationsEnabled, forKey: .notificationsEnabled)
        try container.encodeNullable(settings.moodleSite, forKey: .moodleSite)
        try container.encodeNullable(settings.rootPath, forKey: .rootPath)
        try container.encode(settings.onboardingCompleted, forKey: .onboardingCompleted)
    }
}

extension KeyedEncodingContainer {
    /// Writes `null` for a nil value. The synthesized encoder would omit the key instead.
    mutating func encodeNullable<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }
}
