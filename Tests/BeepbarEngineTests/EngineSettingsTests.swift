import BeepbarCore
import BeepbarEngine
import Foundation
import Testing

/// Key names and stored types are the 4.0.x ones (no migration), so the literals here are the
/// contract: they are deliberately not built from `EngineSettings.Key`.
struct EngineSettingsTests {
    /// Oracle: a copy of 4.0.x `WeBeepAuthenticationController.automaticIntervals` and
    /// `validatedAutomaticInterval`.
    private static let oracleIntervals: Set<Int> = [1_800, 3_600, 7_200, 14_400, 28_800]
    private static func oracle(_ value: Int?) -> Int {
        guard let value, oracleIntervals.contains(value) else { return 28_800 }
        return value
    }

    @Test func keysAreTheFourZeroXStrings() {
        typealias K = EngineSettings.Key
        let p = "io.github.tvaccari.beepbar."
        #expect(K.onboardingCompleted == p + "onboarding-completed.v1")
        #expect(K.rootPath == p + "root-path.v1")
        #expect(K.rootID == p + "root-id.v1")
        #expect(K.enabledCourses == p + "enabled-courses.v1")
        #expect(K.autoSync == p + "auto-sync.v1")
        #expect(K.autoSyncInterval == p + "auto-sync-interval.v1")
        #expect(K.dataSaver == p + "data-saver.v1")
        #expect(K.credentialExpired == p + "credential-expired.v1")
        #expect(K.moodleSite == p + "moodle-site.v1")
        #expect(K.language == p + "language.v1")
        #expect(K.notificationsEnabled == p + "notifications-enabled.v1")
        #expect(K.notificationsEnabled == NotificationPolicy.enabledKey)
        #expect(K.lastSuccessfulReconciliationPrefix == p + "last-successful-reconciliation.v1.")
        #expect(K.lastSuccessfulSummaryPrefix == p + "last-successful-summary.v1.")
    }

    @Test func emptyStoreReadsAsDefaults() {
        let s = EngineSettings(reading: InMemorySettingsStore())
        #expect(s == EngineSettings())
        #expect(!s.onboardingCompleted && !s.autoSync && !s.dataSaver && !s.credentialExpired)
        #expect(s.rootPath == nil && s.rootID == nil && s.moodleSite == nil && s.language == nil)
        #expect(s.enabledCourses.isEmpty)
        #expect(s.autoSyncInterval == 28_800)
        #expect(s.notificationsEnabled, "absent means enabled")
        #expect(NotificationPolicy.isEnabled(storedValue: nil))
    }

    @Test func intervalMatchesTheOracleEverywhere() {
        for value in [nil] + Array(-5...40_000).map(Optional.some) + [Optional(Int.max), Optional(Int.min)] {
            #expect(EngineSettings.validatedAutomaticInterval(value) == Self.oracle(value))
        }
        for v in Self.oracleIntervals {
            var s = EngineSettings()
            s.apply(.autoSyncInterval(v))
            #expect(s.autoSyncInterval == v)
        }
        var s = EngineSettings()
        s.apply(.autoSyncInterval(3_600))
        s.apply(.autoSyncInterval(1_234))
        #expect(s.autoSyncInterval == 28_800)
        #expect(EngineSettings(reading: InMemorySettingsStore([EngineSettings.Key.autoSyncInterval: .int(99)])).autoSyncInterval == 28_800)
    }

    @Test func readsValidateEachKey() {
        let id = UUID()
        let store = InMemorySettingsStore([
            EngineSettings.Key.rootPath: .string(""),  // empty is absent (4.0.x storedRootURL)
            EngineSettings.Key.rootID: .string("not a uuid"),
            EngineSettings.Key.enabledCourses: .strings(["7", "x", "42"]),
            EngineSettings.Key.language: .string("fr"),
            EngineSettings.Key.autoSync: .string("yes"),  // wrong type
            EngineSettings.Key.notificationsEnabled: .int(0),  // not a Bool: reads as the default (on)
        ])
        let s = EngineSettings(reading: store)
        #expect(s.rootPath == nil && s.rootID == nil && s.language == nil && !s.autoSync)
        #expect(s.enabledCourses == [7, 42])
        #expect(s.notificationsEnabled)
        store.set(.string(id.uuidString), for: EngineSettings.Key.rootID)
        #expect(EngineSettings(reading: store).rootID == id)
    }

    @Test func applyThenWriteRoundTripsInFourZeroXFormats() {
        let id = UUID()
        var s = EngineSettings()
        for change: SettingsChange in [
            .onboardingCompleted(true), .rootPath("/Users/a/Beepbar"), .rootID(id), .enabledCourses([10, 2]),
            .autoSync(true), .autoSyncInterval(3_600), .dataSaver(true), .credentialExpired(true),
            .moodleSite("polimi"), .language(.english), .notificationsEnabled(false),
        ] { s.apply(change) }
        let store = InMemorySettingsStore()
        s.write(to: store, since: EngineSettings())
        #expect(store.value("io.github.tvaccari.beepbar.enabled-courses.v1") == .strings(["10", "2"]))  // string sort, as 4.0.x
        #expect(store.value("io.github.tvaccari.beepbar.root-id.v1") == .string(id.uuidString))
        #expect(store.value("io.github.tvaccari.beepbar.auto-sync-interval.v1") == .int(3_600))
        #expect(store.value("io.github.tvaccari.beepbar.language.v1") == .string("en"))
        #expect(EngineSettings(reading: store) == s)

        var cleared = s
        cleared.apply(.credentialExpired(false))
        cleared.write(to: store, since: s)
        #expect(store.value("io.github.tvaccari.beepbar.credential-expired.v1") == nil, "4.0.x removes the key to clear it")
    }

    @Test func perFolderKeysUseTheRootUUIDSuffix() {
        let root = UUID()
        let store = InMemorySettingsStore()
        #expect(EngineSettings.lastSuccessfulReconciliation(in: store, root: root) == nil)
        EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 1_700_000_000.5), in: store, root: root)
        EngineSettings.setLastSuccessfulSummary(Data([1, 2]), in: store, root: root)
        #expect(store.value("io.github.tvaccari.beepbar.last-successful-reconciliation.v1." + root.uuidString) == .double(1_700_000_000.5))  // timeIntervalSince1970, as 4.0.x
        #expect(EngineSettings.lastSuccessfulReconciliation(in: store, root: root) == Date(timeIntervalSince1970: 1_700_000_000.5))
        #expect(EngineSettings.lastSuccessfulSummary(in: store, root: root) == Data([1, 2]))
        #expect(EngineSettings.lastSuccessfulSummary(in: store, root: UUID()) == nil)
    }
}
