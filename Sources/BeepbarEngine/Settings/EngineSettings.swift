import BeepbarCore
import Foundation

/// One change to one setting; `EngineCommand.updateSettings` carries a batch of them.
public enum SettingsChange: Sendable, Equatable {
    case onboardingCompleted(Bool)
    case rootPath(String?)
    case rootID(UUID?)
    case enabledCourses(Set<Int64>)
    case autoSync(Bool)
    /// Anything outside `EngineSettings.automaticIntervals` becomes the default, as 4.0.x does.
    case autoSyncInterval(Int)
    case dataSaver(Bool)
    case credentialExpired(Bool)
    case moodleSite(String?)
    case language(AppLanguage)
    case notificationsEnabled(Bool)
    /// "Allow agents": whether the agent CLI answers. Only a settings screen changes it.
    case agentAccess(Bool)
    /// Where agent downloads go; nil or empty is the host's default. Only a settings screen changes it.
    case agentDownloadsDir(String?)
}

/// The settings 4.0.x keeps in `UserDefaults`, typed. Key strings and stored formats are byte-for-byte
/// those of 4.0.x (no migration); this file is the only place that spells them. Recordings keys and
/// per-UI visual keys (palette, appearance, home layout, tour, window frame, player progress) are
/// not engine settings.
public struct EngineSettings: Sendable, Equatable {
    public enum Key {
        public static let prefix = "io.github.tvaccari.beepbar."
        public static let onboardingCompleted = prefix + "onboarding-completed.v1"
        public static let rootPath = prefix + "root-path.v1"
        public static let rootID = prefix + "root-id.v1"
        public static let enabledCourses = prefix + "enabled-courses.v1"
        /// #1064. "pending" asks for first selection. A string array opts into new courses,
        /// excluding everything already listed at opt-in. Absent means manual selection.
        public static func courseEnrollment(site: String, user: Int, root: UUID) -> String {
            prefix + "course-enrollment.v1.\(site).\(user).\(root.uuidString)"
        }
        public static let autoSync = prefix + "auto-sync.v1"
        public static let autoSyncInterval = prefix + "auto-sync-interval.v1"
        public static let dataSaver = prefix + "data-saver.v1"
        public static let credentialExpired = prefix + "credential-expired.v1"
        public static let moodleSite = prefix + "moodle-site.v1"
        /// Root ownership (#581): the configuration found at the upgrade, and the last validated sign-in.
        public static let legacyRootRecord = prefix + "legacy-root-record.v1"
        public static let verifiedIdentity = prefix + "verified-identity.v1"
        public static let language = prefix + "language.v1"
        /// Same string as `NotificationPolicy.enabledKey` (a test pins them together).
        public static let notificationsEnabled = prefix + "notifications-enabled.v1"
        /// "Allow agents" (#595): absent means off.
        public static let agentAccess = prefix + "agent-access.v1"
        /// The folder of agent downloads, a plain path, as the Mac app writes it: absent means the default.
        public static let agentDownloadsDir = prefix + "agent-export-folder.v1"
        /// Per-folder: the key is the prefix followed by the root folder's UUID string.
        public static let lastSuccessfulReconciliationPrefix = prefix + "last-successful-reconciliation.v1."
        public static let lastSuccessfulSummaryPrefix = prefix + "last-successful-summary.v1."
        /// The last sync when it was incomplete, apart from the complete one, which it never replaces
        /// (#896); absent once a complete sync is saved. Under the two prefixes above on purpose: 4.1.0 and
        /// earlier remove every key that starts with them when an account is retired, so after a downgrade
        /// these cannot outlive the account.
        public static let lastIncompleteReconciliationPrefix = lastSuccessfulReconciliationPrefix + "incomplete."
        public static let lastIncompleteSummaryPrefix = lastSuccessfulSummaryPrefix + "incomplete."
        /// Additive: the folders (root ids) that have a saved result, so retiring an account clears them all.
        public static let savedResultRoots = prefix + "saved-result-roots.v1"
        /// Per account and site: `<prefix><site id>.<user id>` (4.0.x `CourseColorStore`).
        public static let courseColorsPrefix = prefix + "course-colors.v1."
        /// Additive (#458): the pending notifications and the highest id ever assigned (one `.data` JSON document).
        public static let notificationQueue = prefix + "notification-queue.v1"
        /// 4.0.x `SyncNotificationCoordinator.prefix`: the deduplication records are `<prefix>.active.<condition>`
        /// and `<prefix>.date.<condition>`, byte for byte as `NotificationDeduplicationStore` writes them.
        public static let notificationDeduplicationPrefix = "io.github.tvaccari.beepbar.notification.v2"
    }

    /// Same table as 4.0.x `validatedAutomaticInterval`: 30 min, 1 h, 2 h, 4 h, 8 h.
    public static let automaticIntervals: Set<Int> = [1_800, 3_600, 7_200, 14_400, 28_800]
    public static let defaultAutomaticInterval = 28_800

    public static func validatedAutomaticInterval(_ value: Int?) -> Int {
        guard let value, automaticIntervals.contains(value) else { return defaultAutomaticInterval }
        return value
    }

    public private(set) var onboardingCompleted = false
    /// Never empty.
    public private(set) var rootPath: String?
    public private(set) var rootID: UUID?
    public private(set) var enabledCourses: Set<Int64> = []
    /// Absent means off; a new installation stores it when onboarding completes (`BeepbarEngine.updateSettings`).
    public private(set) var autoSync = false
    public private(set) var autoSyncInterval = defaultAutomaticInterval
    public private(set) var dataSaver = false
    public private(set) var credentialExpired = false
    /// A `MoodleSite` id; the engine does not interpret it.
    public private(set) var moodleSite: String?
    /// `nil` until chosen; the host decides the fallback (4.0.x depends on onboarding).
    public private(set) var language: AppLanguage?
    /// Absent means on (`NotificationPolicy`).
    public private(set) var notificationsEnabled = true
    /// Absent means off. It belongs to the installation, not to the account: it deliberately survives a
    /// sign-out and the sign-in of another account, so no account change may reset it (#594).
    public private(set) var agentAccess = false
    /// Never empty; nil is the host's default.
    public private(set) var agentDownloadsDir: String?

    public init() {}

    /// Reads every key from memory-backed `store`, validating as 4.0.x does: a value of the wrong
    /// type or outside its allowed set reads as the default.
    public init(reading store: any SettingsStore) {
        if case .bool(let v)? = store.value(Key.onboardingCompleted) { onboardingCompleted = v }
        if case .string(let v)? = store.value(Key.rootPath), !v.isEmpty { rootPath = v }
        if case .string(let v)? = store.value(Key.rootID) { rootID = UUID(uuidString: v) }
        if case .strings(let v)? = store.value(Key.enabledCourses) { enabledCourses = Set(v.compactMap(Int64.init)) }
        if case .bool(let v)? = store.value(Key.autoSync) { autoSync = v }
        if case .int(let v)? = store.value(Key.autoSyncInterval) { autoSyncInterval = Self.validatedAutomaticInterval(v) }
        if case .bool(let v)? = store.value(Key.dataSaver) { dataSaver = v }
        if case .bool(let v)? = store.value(Key.credentialExpired) { credentialExpired = v }
        if case .string(let v)? = store.value(Key.moodleSite) { moodleSite = v }
        if case .string(let v)? = store.value(Key.language) { language = AppLanguage(rawValue: v) }
        if case .bool(let v)? = store.value(Key.notificationsEnabled) { notificationsEnabled = v }
        if case .bool(let v)? = store.value(Key.agentAccess) { agentAccess = v }
        if case .string(let v)? = store.value(Key.agentDownloadsDir), !v.isEmpty { agentDownloadsDir = v }
    }

    public mutating func apply(_ change: SettingsChange) {
        switch change {
        case .onboardingCompleted(let v): onboardingCompleted = v
        case .rootPath(let v): rootPath = v?.isEmpty == true ? nil : v
        case .rootID(let v): rootID = v
        case .enabledCourses(let v): enabledCourses = v
        case .autoSync(let v): autoSync = v
        case .autoSyncInterval(let v): autoSyncInterval = Self.validatedAutomaticInterval(v)
        case .dataSaver(let v): dataSaver = v
        case .credentialExpired(let v): credentialExpired = v
        case .moodleSite(let v): moodleSite = v
        case .language(let v): language = v
        case .notificationsEnabled(let v): notificationsEnabled = v
        case .agentAccess(let v): agentAccess = v
        case .agentDownloadsDir(let v): agentDownloadsDir = v?.isEmpty == true ? nil : v
        }
    }

    /// Writes to `store` exactly the keys whose value differs from `old`, in 4.0.x's formats.
    public func write(to store: any SettingsStore, since old: EngineSettings) {
        if onboardingCompleted != old.onboardingCompleted { store.set(.bool(onboardingCompleted), for: Key.onboardingCompleted) }
        if rootPath != old.rootPath { store.set(rootPath.map(SettingValue.string), for: Key.rootPath) }
        if rootID != old.rootID { store.set(rootID.map { .string($0.uuidString) }, for: Key.rootID) }
        if enabledCourses != old.enabledCourses {
            store.set(.strings(enabledCourses.map(String.init).sorted()), for: Key.enabledCourses)
        }
        if autoSync != old.autoSync { store.set(.bool(autoSync), for: Key.autoSync) }
        if autoSyncInterval != old.autoSyncInterval { store.set(.int(autoSyncInterval), for: Key.autoSyncInterval) }
        if dataSaver != old.dataSaver { store.set(.bool(dataSaver), for: Key.dataSaver) }
        if credentialExpired != old.credentialExpired {
            // 4.0.x sets true and removes the key to clear it.
            store.set(credentialExpired ? .bool(true) : nil, for: Key.credentialExpired)
        }
        if moodleSite != old.moodleSite { store.set(moodleSite.map(SettingValue.string), for: Key.moodleSite) }
        if language != old.language { store.set(language.map { .string($0.rawValue) }, for: Key.language) }
        if notificationsEnabled != old.notificationsEnabled { store.set(.bool(notificationsEnabled), for: Key.notificationsEnabled) }
        if agentAccess != old.agentAccess { store.set(.bool(agentAccess), for: Key.agentAccess) }
        if agentDownloadsDir != old.agentDownloadsDir { store.set(agentDownloadsDir.map(SettingValue.string), for: Key.agentDownloadsDir) }
    }

    // MARK: Per-folder keys (not part of the snapshot)

    /// 4.0.x stores `timeIntervalSince1970` as a Double; `nil` when never (absent or <= 0, as 4.0.x).
    public static func lastSuccessfulReconciliation(in store: any SettingsStore, root: UUID) -> Date? {
        let seconds: Double
        switch store.value(Key.lastSuccessfulReconciliationPrefix + root.uuidString) {
        case .double(let v)?: seconds = v
        case .int(let v)?: seconds = Double(v)  // a JSON file writes 5.0 as 5
        default: return nil
        }
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    public static func setLastSuccessfulReconciliation(_ date: Date, in store: any SettingsStore, root: UUID) {
        store.set(.double(date.timeIntervalSince1970), for: Key.lastSuccessfulReconciliationPrefix + root.uuidString)
    }

    /// The encoded summary blob (opaque to the engine); `nil` when absent.
    public static func lastSuccessfulSummary(in store: any SettingsStore, root: UUID) -> Data? {
        if case .data(let v)? = store.value(Key.lastSuccessfulSummaryPrefix + root.uuidString) { return v }
        return nil
    }

    public static func setLastSuccessfulSummary(_ data: Data?, in store: any SettingsStore, root: UUID) {
        store.set(data.map(SettingValue.data), for: Key.lastSuccessfulSummaryPrefix + root.uuidString)
    }

    public static func lastIncompleteReconciliation(in store: any SettingsStore, root: UUID) -> Date? {
        guard case .double(let seconds)? = store.value(Key.lastIncompleteReconciliationPrefix + root.uuidString), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    public static func setLastIncompleteReconciliation(_ date: Date, in store: any SettingsStore, root: UUID) {
        store.set(.double(date.timeIntervalSince1970), for: Key.lastIncompleteReconciliationPrefix + root.uuidString)
    }

    public static func lastIncompleteSummary(in store: any SettingsStore, root: UUID) -> Data? {
        if case .data(let v)? = store.value(Key.lastIncompleteSummaryPrefix + root.uuidString) { return v }
        return nil
    }

    public static func setLastIncompleteSummary(_ data: Data, in store: any SettingsStore, root: UUID) {
        store.set(.data(data), for: Key.lastIncompleteSummaryPrefix + root.uuidString)
    }

    /// Removes only what is there: a run with nothing to clear writes nothing (#277).
    public static func clearLastIncomplete(in store: any SettingsStore, root: UUID) {
        for prefix in [Key.lastIncompleteReconciliationPrefix, Key.lastIncompleteSummaryPrefix] where store.value(prefix + root.uuidString) != nil {
            store.set(nil, for: prefix + root.uuidString)
        }
    }
}
