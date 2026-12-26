import BeepbarCore
import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp

/// macOS only (BeepbarApp is not built elsewhere). The 4.0.x fixture is written with the same
/// `UserDefaults` calls and key strings as `WeBeepAuthenticationController` (literals, on purpose).
struct UserDefaultsSettingsStoreTests {
    private func isolatedDefaults() -> (UserDefaults, String) {
        let suite = "UserDefaultsSettingsStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test func loadsValuesWrittenBy4_0_xUnchanged() {
        let (d, suite) = isolatedDefaults()
        defer { d.removePersistentDomain(forName: suite) }
        let p = "io.github.tvaccari.beepbar."
        let root = UUID()
        d.set(true, forKey: p + "onboarding-completed.v1")
        d.set("/Users/a/Beepbar", forKey: p + "root-path.v1")
        d.set(root.uuidString, forKey: p + "root-id.v1")
        d.set(["10", "2"], forKey: p + "enabled-courses.v1")
        d.set(true, forKey: p + "auto-sync.v1")
        d.set(3_600, forKey: p + "auto-sync-interval.v1")
        d.set(true, forKey: p + "data-saver.v1")
        d.set(true, forKey: p + "credential-expired.v1")
        d.set("polimi", forKey: p + "moodle-site.v1")
        d.set("en", forKey: p + "language.v1")
        d.set(false, forKey: p + "notifications-enabled.v1")
        d.set(1234.5, forKey: p + "last-successful-reconciliation.v1." + root.uuidString)
        d.set(Data([1, 2, 3]), forKey: p + "last-successful-summary.v1." + root.uuidString)

        let store = UserDefaultsSettingsStore(d)
        let s = EngineSettings(reading: store)
        #expect(s.onboardingCompleted && s.autoSync && s.dataSaver && s.credentialExpired)
        #expect(s.rootPath == "/Users/a/Beepbar" && s.rootID == root && s.enabledCourses == [2, 10])
        #expect(s.autoSyncInterval == 3_600 && s.moodleSite == "polimi" && s.language == .english)
        #expect(!s.notificationsEnabled)
        #expect(!NotificationPolicy.isEnabled(storedValue: d.object(forKey: NotificationPolicy.enabledKey)))
        #expect(EngineSettings.lastSuccessfulReconciliation(in: store, root: root) == Date(timeIntervalSince1970: 1234.5))
        #expect(EngineSettings.lastSuccessfulSummary(in: store, root: root) == Data([1, 2, 3]))
    }

    /// The Bool/Int split is the one subtle step: 0 and 1 stored as Int must not read as Bool.
    @Test func distinguishesBoolFromIntegers() {
        let (d, suite) = isolatedDefaults()
        defer { d.removePersistentDomain(forName: suite) }
        d.set(true, forKey: "b")
        d.set(1, forKey: "one")
        d.set(0, forKey: "zero")
        d.set(0.5, forKey: "half")
        let store = UserDefaultsSettingsStore(d)
        #expect(store.value("b") == .bool(true))
        #expect(store.value("one") == .int(1) && store.value("zero") == .int(0))
        #expect(store.value("half") == .double(0.5))
        #expect(store.value("absent") == nil)
    }

    @Test func listsOnlyTheAppsOwnKeys() {
        let (d, suite) = isolatedDefaults()
        defer { d.removePersistentDomain(forName: suite) }
        let prefix = "beepbar-list-\(UUID().uuidString)."
        d.register(defaults: [prefix + "registered": 1])
        d.set(1, forKey: prefix + "own")
        d.set(1, forKey: "other." + prefix)
        let store = UserDefaultsSettingsStore(d)
        #expect(store.keys(withPrefix: prefix) == [prefix + "own"])
        #expect(store.keys(withPrefix: "Apple")?.contains("AppleLanguages") == false)  // the global domain's
    }

    @Test func writesTheTypes4_0_xWrites() {
        let (d, suite) = isolatedDefaults()
        defer { d.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(d)
        var s = EngineSettings()
        for change: SettingsChange in [.autoSyncInterval(7_200), .enabledCourses([5, 3]), .credentialExpired(true), .language(.italian)] {
            s.apply(change)
        }
        s.write(to: store, since: EngineSettings())
        let p = "io.github.tvaccari.beepbar."
        #expect(d.object(forKey: p + "auto-sync-interval.v1") as? Int == 7_200)
        #expect(d.stringArray(forKey: p + "enabled-courses.v1") == ["3", "5"])
        #expect(d.string(forKey: p + "language.v1") == "it")
        var cleared = s
        cleared.apply(.credentialExpired(false))
        cleared.write(to: store, since: s)
        #expect(d.object(forKey: p + "credential-expired.v1") == nil)
    }
}
