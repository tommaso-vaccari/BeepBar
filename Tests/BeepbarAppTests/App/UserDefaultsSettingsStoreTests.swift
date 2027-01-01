import BeepbarCore
import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarApp

/// macOS only (BeepbarApp is not built elsewhere). The 4.0.x fixture is written with the same
/// `UserDefaults` calls and key strings as `WeBeepAuthenticationController` (literals, on purpose).
struct UserDefaultsSettingsStoreTests {
    private func isolatedDefaults() -> (UserDefaults, String) {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        return (UserDefaults(suiteName: suite)!, suite)
    }

    /// The suite's name is a path in a folder of its own.
    private func discard(_ defaults: UserDefaults, _ suite: String) {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: suite).deletingLastPathComponent())
    }

    @Test(arguments: SettingsStoreContract.allCases)
    func contract(_ rule: SettingsStoreContract) {
        let (d, suite) = isolatedDefaults()
        defer { discard(d, suite) }
        d.set(Date(timeIntervalSince1970: 0), forKey: SettingsStoreContract.foreignKey)
        rule.check { UserDefaultsSettingsStore(UserDefaults(suiteName: suite)!, domain: suite) }
    }

    @Test func theContractIsTheSameInBothTargets() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let copies = try ["BeepbarAppTests/Support", "BeepbarEngineTests/Fakes"].map {
            try Data(contentsOf: tests.appending(path: $0 + "/SettingsStoreContract.swift"))
        }
        #expect(copies[0] == copies[1])
    }

    @Test func loadsValuesWrittenBy4_0_xUnchanged() {
        let (d, suite) = isolatedDefaults()
        defer { discard(d, suite) }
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
        defer { discard(d, suite) }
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
        defer { discard(d, suite) }
        let prefix = "beepbar-list-\(UUID().uuidString)."
        d.register(defaults: [prefix + "registered": 1])
        d.set(1, forKey: prefix + "own")
        d.set(1, forKey: "other." + prefix)
        let store = UserDefaultsSettingsStore(d)
        #expect(store.keys(withPrefix: prefix) == [prefix + "own"])
        #expect(store.keys(withPrefix: "Apple")?.contains("AppleLanguages") == false)  // the global domain's
    }

    /// #1049: a default of the same name hid the app's own value from the cleanups that look for it by prefix.
    @Test func aDefaultOfTheSameNameNeitherHidesOwnedDataNorIsDeleted() throws {
        let (d, suite) = isolatedDefaults()
        defer { discard(d, suite) }
        // Any name the global domain holds on this Mac: read, never written.
        let global = try #require(d.persistentDomain(forName: UserDefaults.globalDomain))
        let name = try #require(global.keys.min())
        // The registration domain is the whole process's: names of this test's own.
        let same = "same-\(UUID().uuidString)"
        d.register(defaults: [same: 1, same + ".registered": 1])
        let store = UserDefaultsSettingsStore(d, domain: suite)
        #expect(store.keys(withPrefix: "") == [], "none is the app's")

        store.set(.int(1), for: same)  // also with the default's value
        store.set(.string("own"), for: name)
        let owned = try #require(store.keys(withPrefix: ""))
        #expect(Set(owned) == [same, name])

        for key in owned { store.set(nil, for: key) }
        #expect(store.keys(withPrefix: "") == [])
        // The defaults are untouched, and `value` answers them again: nil is not promised where one exists.
        #expect(store.value(same) == .int(1))
        #expect(d.persistentDomain(forName: UserDefaults.globalDomain)?[name] != nil)
    }

    /// Compares names only: the real domain is not read.
    @Test func theAppsOwnDomainNeedsNoName() {
        #expect(UserDefaultsSettingsStore(.standard).domain == Bundle.main.bundleIdentifier)
    }

    /// What `commit()` answers for on the Mac: another process reads it, with its type. Not that it survives a
    /// power cut, which UserDefaults does not say.
    @Test func anotherProcessReadsWhatWasAcknowledged() throws {
        let (d, suite) = isolatedDefaults()
        defer { discard(d, suite) }
        let store = UserDefaultsSettingsStore(d, domain: suite)
        store.set(.bool(true), for: "bool")
        store.set(.int(1), for: "int")
        store.set(.strings(["a"]), for: "deleted")
        store.set(nil, for: "deleted")
        #expect(store.commit())
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["export", suite, "-"]
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let read = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: NSNumber])
        #expect(read.count == 2 && read["int"] == 1)
        #expect(read["bool"].map { CFGetTypeID($0) } == CFBooleanGetTypeID())
        #expect(read["int"].map { CFGetTypeID($0) } == CFNumberGetTypeID())
    }

    @Test func writesTheTypes4_0_xWrites() {
        let (d, suite) = isolatedDefaults()
        defer { discard(d, suite) }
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
