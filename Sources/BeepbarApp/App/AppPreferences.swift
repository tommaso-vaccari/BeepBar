import BeepbarCore
import BeepbarEngine
import Foundation

/// The preference keys the Mac app reads and writes, how a launch resolves them, and where the
/// installed app keeps its data. The keys and their formats are 4.0.x's: changing one loses data.
enum AppPreferences {
    nonisolated static let onboardingCompletedKey = "io.github.tvaccari.beepbar.onboarding-completed.v1"
    static let rootKey = "io.github.tvaccari.beepbar.root-path.v1"
    static let rootIDKey = "io.github.tvaccari.beepbar.root-id.v1"
    nonisolated static let autoSyncIntervalKey = "io.github.tvaccari.beepbar.auto-sync-interval.v1"
    nonisolated static let dataSaverKey = "io.github.tvaccari.beepbar.data-saver.v1"
    static let lastSuccessfulReconciliationKey = "io.github.tvaccari.beepbar.last-successful-reconciliation.v1."
    static let credentialExpiredKey = "io.github.tvaccari.beepbar.credential-expired.v1"
    static let selectedSiteKey = "io.github.tvaccari.beepbar.moodle-site.v1"
    nonisolated static let languageKey = "io.github.tvaccari.beepbar.language.v1"

    // Pure and independently testable: whether onboarding should show depends only on these two
    // inputs. An existing root always wins, regardless of the persisted flag — this is what makes
    // an update to an already-set-up install never retrigger onboarding, even before this feature
    // existed to ever set the flag in the first place.
    nonisolated static func resolveNeedsOnboarding(existingRootURL: URL?, onboardingAlreadyCompleted: Bool) -> Bool {
        existingRootURL == nil && !onboardingAlreadyCompleted
    }

    /// A stored choice always wins. Without one, installs set up before the setting existed stay
    /// Italian (the only language they ever had) instead of flipping to the system language on
    /// update; a fresh install starts in English, changeable in onboarding (#346).
    nonisolated static func resolveLanguage(stored: String?, needsOnboarding: Bool) -> AppLanguage {
        if let stored, let language = AppLanguage(rawValue: stored) { return language }
        return needsOnboarding ? OnboardingModel.initialLanguage(stored: stored) : .italian
    }

    /// "Risparmio dati" at launch: the stored choice, off when never set, so every existing user
    /// keeps automatic sync downloading on any network until they turn it on.
    nonisolated static func storedDataSaverEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: dataSaverKey)
    }

    /// What the switch shows at launch: the stored choice, on when never set.
    nonisolated static func storedNotificationsEnabled(in defaults: UserDefaults) -> Bool {
        NotificationPolicy.isEnabled(storedValue: defaults.object(forKey: NotificationPolicy.enabledKey))
    }

    static var isUIPreview: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-preview")
#else
        false
#endif
    }

    static var isUIPreviewOnboarding: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-preview-onboarding")
#else
        false
#endif
    }

    /// Every persisted setting goes through this instead of `defaults` directly:
    /// the raw `--ui-preview`/`--ui-preview-onboarding` binaries share the real app's bundle
    /// identifier (they're unsigned executables built from the same target), so writing straight
    /// to `.standard` during manual preview testing would silently overwrite the real installed
    /// app's settings (sync root, credentials-expired flag, etc). Preview runs get their own
    /// separate suite, wiped at launch except for the watchlist demo, which keeps choices
    /// so manual testing can verify restoration after relaunch.
    @MainActor static let defaults: UserDefaults = {
        guard isUIPreview || isUIPreviewOnboarding else {
            precondition(!InstalledData.isTestProcess, "A test must inject its own preferences")
            return .standard
        }
        let watchlistPreview = isUIPreview && ProcessInfo.processInfo.arguments.contains("--watchlist-preview")
        let suiteName = watchlistPreview ? "io.github.tvaccari.beepbar.preview.watchlist" : "io.github.tvaccari.beepbar.preview"
        let store = UserDefaults(suiteName: suiteName) ?? .standard
        if !watchlistPreview, let domain = store.persistentDomain(forName: suiteName) {
            for key in domain.keys { store.removeObject(forKey: key) }
        }
        return store
    }()

    /// The launch write of the onboarding flag when a sync folder exists: only if it is not
    /// already true (#277). Takes `defaults` so a test counts the writes.
    nonisolated static func markOnboardingCompletedAtLaunch(in defaults: UserDefaults) {
        if !defaults.bool(forKey: onboardingCompletedKey) { defaults.set(true, forKey: onboardingCompletedKey) }
    }

    /// The two preferences every launch resolves (language, automatic-sync interval), written back
    /// only when the stored value differs: a launch that changes nothing writes nothing (#277,
    /// principle 4). They are still written when absent or invalid, so the first launch, a stored
    /// interval that fell outside `automaticIntervals` and a language resolved from the system all
    /// persist exactly as before. Takes `defaults` so a test counts the writes.
    nonisolated static func persistLaunchPreferences(language: AppLanguage, automaticInterval: Int, in defaults: UserDefaults) {
        if defaults.string(forKey: languageKey) != language.rawValue {
            defaults.set(language.rawValue, forKey: languageKey)
        }
        if defaults.object(forKey: autoSyncIntervalKey) as? Int != automaticInterval {
            defaults.set(automaticInterval, forKey: autoSyncIntervalKey)
        }
    }

    static let automaticIntervals: Set<Int> = [1_800, 3_600, 7_200, 14_400, 28_800]

    static func validatedAutomaticInterval(_ value: Int?) -> Int {
        guard let value, automaticIntervals.contains(value) else { return 28_800 }
        return value
    }

    @MainActor static func storedRootURL() -> URL? {
        guard let path = defaults.string(forKey: rootKey), !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
    }

    @MainActor static func storedRootID() -> UUID? {
        defaults.string(forKey: rootIDKey).flatMap(UUID.init(uuidString:))
    }

    /// Where the saved course list lives (#98): next to `sync.sqlite` for the installed app, and in
    /// a throwaway folder for the `--ui-preview` builds, which share the installed app's identity
    /// and must never read or replace its file. `nil` when Application Support can't be found:
    /// then nothing is saved or restored and the window simply waits for the network, as before.
    static func courseListDirectory() -> URL? {
        guard !isUIPreview, !isUIPreviewOnboarding else {
            return FileManager.default.temporaryDirectory.appendingPathComponent("Beepbar-preview-course-list", isDirectory: true)
        }
        // Through `installedDatabaseDirectory(applicationSupport:)`, which `ProductNameTests` pins (#56).
        return try? installedDatabaseDirectory(applicationSupport: InstalledData.applicationSupport())
    }

    /// Where an installed BeepBar keeps `sync.sqlite`: the same Application Support folder as the
    /// token, under a name that must never change with the product's spelling (see
    /// `FileTokenStore.applicationSupportDirectoryName`).
    nonisolated static func installedDatabaseDirectory(applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent(FileTokenStore.applicationSupportDirectoryName, isDirectory: true)
    }
}
