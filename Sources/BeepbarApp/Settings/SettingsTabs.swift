import Foundation
import AppKit
import BeepbarCore

// Slice 3h (#345): the decisions behind the Settings tabs, kept out of the views so
// Swift Testing can cover them. Nothing here persists anything of its own: every value is read
// from, and every write goes to, the store that already owned it (see each model).

/// The mockup's six tabs: Generali, Aspetto (15 Dec revision), Sincronizzazione, Lezioni, Account, Avanzate;
/// and Agenti AI before Avanzate (#985).
enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, look, sync, lessons, account, agents, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: tr("Generali", "General")
        case .look: tr("Aspetto", "Appearance")
        case .sync: tr("Sincronizzazione", "Sync")
        case .lessons: tr("Lezioni", "Lessons")
        case .account: tr("Account", "Account")
        case .agents: tr("Agenti AI", "AI agents")
        case .advanced: tr("Avanzate", "Advanced")
        }
    }

    /// SF Symbols closest to the prototype's line icons.
    var symbol: String {
        switch self {
        case .general: "tab.general"
        case .look: "tab.look"
        case .sync: "arrow.triangle.2.circlepath"
        case .lessons: "tab.lessons"
        case .account: "tab.account"
        case .agents: "tab.agents"
        case .advanced: "tab.advanced"
        }
    }

    /// Where a request for one of today's sections lands (the app menus, the privacy item, the
    /// sidebar gear and the account menu still name `SettingsSection`).
    init(section: SettingsSection) {
        switch section {
        case .general: self = .general
        case .appearance: self = .look
        case .sync, .notifications: self = .sync
        case .recordings: self = .lessons
        case .account: self = .account
        case .privacy: self = .advanced
        // The terminal command is set up for agents, on their tab (#985).
        case .terminal: self = .agents
        }
    }
}

/// Every setting of today's single Settings page and where it lives in the new tabs (parity.md
/// rows 17–21 and decisions 1–7, 10, 16). The views tag each control with its `rawValue` as the
/// accessibility identifier, and a test lists them, so removing one is a failing test.
enum SettingsFeature: String, CaseIterable, Sendable {
    case language, materialsFolder, openAtLogin, backgroundActivityLink
    case theme, palette, courseColors
    case frequency, dataSaver, notifications, notificationsSystemSettingsLink
    case recordings, polimiSignIn, polimiEmail, audioEnhancement, forgetStudyData
    case moodleSite, accountStatus, verify, signOut, signIn
    case retryStudyDeletion, retrySessionDeletion
    case automaticUpdates, version, checkForUpdates
    case agentSetup, agentAccess, terminalCommand, copyCommand, agentInstructions, agentDownloads
    case privacyNotice

    var tab: SettingsTab {
        switch self {
        case .language, .materialsFolder, .openAtLogin, .backgroundActivityLink: .general
        case .theme, .palette, .courseColors: .look
        case .frequency, .dataSaver, .notifications, .notificationsSystemSettingsLink: .sync
        case .recordings, .audioEnhancement: .lessons
        case .polimiSignIn, .polimiEmail, .forgetStudyData, .moodleSite, .accountStatus, .verify, .signOut, .signIn,
             .retryStudyDeletion, .retrySessionDeletion: .account
        case .agentSetup, .agentAccess, .terminalCommand, .copyCommand, .agentInstructions, .agentDownloads: .agents
        case .automaticUpdates, .version, .checkForUpdates, .privacyNotice: .advanced
        }
    }
}

/// Sync tab: the frequency popup. «Solo manuale» (parity #10) stays as today: the «Sincronizzazione
/// automatica» switch off, not an extra interval.
nonisolated enum SyncSettingsModel {
    /// The popup's «Solo manuale» choice (no interval): automatic sync off.
    static let manualOnly = 0

    /// The intervals today's picker offers, in order, as `(seconds, title)`.
    @MainActor static var intervalChoices: [(seconds: Int, title: String)] {
        AutomaticSyncOption.allCases.map { ($0.rawValue, $0.title) }
    }

    /// What the popup shows: «Solo manuale» when automatic sync is off, else the stored interval
    /// (nearest choice). The popup replaced the former «Sincronizzazione automatica» switch (7 Dec
    /// mockup), so this is the only place that maps the two stored values to one selection.
    static func selection(automaticEnabled: Bool, storedInterval: Int, choices: [Int]) -> Int {
        automaticEnabled ? displayedInterval(stored: storedInterval, choices: choices) : manualOnly
    }

    /// What choosing `selection` writes: «Solo manuale» turns automatic sync off and keeps the
    /// stored interval (so choosing an interval again restores it); an interval sets itself and
    /// switches automatic sync on when it was off.
    static func change(selection: Int) -> (interval: Int?, automaticEnabled: Bool) {
        selection == manualOnly ? (nil, false) : (selection, true)
    }

    /// The popup's value: a stored interval outside the list (an old build's) shows the nearest
    /// choice, never an empty popup.
    static func displayedInterval(stored: Int, choices: [Int]) -> Int {
        guard !choices.contains(stored) else { return stored }
        return choices.min { abs($0 - stored) < abs($1 - stored) } ?? stored
    }
}

/// Lessons tab: the rows whose value is today's fixed behaviour or a stored preference.
nonisolated enum LessonsSettingsModel {
    /// «Segna come fatta oltre il»: today's threshold (`RecordingWatchProgress`), shown as a value.
    static var completionPercent: Int { Int((RecordingWatchProgress.completionThreshold * 100).rounded()) }
    /// «Salti con ← →»: today's skip (`RecordingNowPlayingPolicy.skipInterval`, the player's arrows).
    static let skipSeconds = 10

    /// The audio popup's choices in the player's own order.
    enum AudioChoice: String, CaseIterable, Hashable, Sendable {
        case off, levelled, isolated

        init(preference: AudioEnhancementKind?) {
            switch preference {
            case nil: self = .off
            case .levelled?: self = .levelled
            case .isolated?: self = .isolated
            }
        }

        var preference: AudioEnhancementKind? {
            switch self {
            case .off: nil
            case .levelled: .levelled
            case .isolated: .isolated
            }
        }

        var title: String {
            switch self {
            case .off: tr("Spento", "Off")
            case .levelled: tr("Voce livellata", "Leveled voice")
            case .isolated: tr("Voce isolata", "Isolated voice")
            }
        }
    }

    /// The line under «Audio migliorato». With ffmpeg found it is the mockup's sentence; without,
    /// today's hint (decision 16) and the popup stays disabled.
    static func audioDetail(ffmpegFound: Bool) -> String {
        if ffmpegFound {
            return tr("Livella la voce del docente o la isola dal rumore dell'aula. Usa ffmpeg, già installato.",
                      "Levels the teacher's voice or isolates it from classroom noise. Uses ffmpeg, already installed.")
        }
        return RecordingPlayerPolicy.ffmpegHint()
    }

    /// Whether ffmpeg is where the audio pipeline looks for it (`AudioEnhancer`'s own lookup).
    static func ffmpegFound(bundledExecutable: URL? = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg"),
                            isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Bool {
        AudioEnhancement.locateFFmpeg(bundledExecutable: bundledExecutable, isExecutable: isExecutable) != nil
    }
}

/// Sync tab, last-sync line: «Ultima sincronizzazione oggi alle 10:42». Pure: the caller supplies
/// the clock, calendar and locale (the app language, not the system one).
nonisolated enum SyncLineModel {
    static func lastSync(_ completedAt: Date?, now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let completedAt else { return tr("Non ancora sincronizzato", "Not synced yet") }
        func style() -> Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone) }
        let time = ClockText.time(completedAt, calendar: calendar)
        if calendar.isDate(completedAt, inSameDayAs: now) {
            return tr("Ultima sincronizzazione oggi alle \(time).", "Last sync today at \(time).")
        }
        let day = completedAt.formatted(style().day().month(.abbreviated))
        return tr("Ultima sincronizzazione il \(day) alle \(time).", "Last sync on \(day) at \(time).")
    }

    /// «Elenco dei corsi»: how many courses sync, from what is already known (no request).
    static func courseCounts(total: Int, synced: Int) -> String {
        let off = max(0, total - synced)
        return tr("\(synced) sincronizzati, \(off) no. Togli o riattiva un corso con il tasto destro nella barra laterale.",
                  "\(synced) synced, \(off) not. Turn a course off or on with a right-click in the sidebar.")
    }
}

/// Lessons tab, «Velocità predefinita»: the player's remembered speed (`speedDefaultsKey`), the
/// same key `RecordingPlayerController.selectSpeed` writes.
nonisolated enum DefaultSpeedModel {
    static func current(_ defaults: UserDefaults) -> Float {
        RecordingPlayerPolicy.storedSpeed(defaults.object(forKey: RecordingPlayerPolicy.speedDefaultsKey))
    }

    /// Writes only a listed speed and only when it changes, as the player does.
    static func set(_ speed: Float, _ defaults: UserDefaults) {
        guard RecordingPlayerPolicy.speeds.contains(speed), current(defaults) != speed else { return }
        defaults.set(speed, forKey: RecordingPlayerPolicy.speedDefaultsKey)
    }
}

/// Shared by Settings and the View menu. Automatic clears the override so macOS can follow
/// system changes; explicit choices apply to all current and subsequently created windows.
@MainActor enum SettingsAppearance {
    nonisolated static let key = "io.github.tvaccari.beepbar.appearance.v1"
    nonisolated static var current: String { UserDefaults.standard.string(forKey: key) ?? "auto" }

    /// The theme change cross-fades like the palette change (`PaletteTransition`, the mockup's
    /// View Transition); under Reduce Motion it is applied at once.
    static func select(_ value: String, animated: Bool = true) {
        guard ["auto", "light", "dark"].contains(value) else { return }
        guard value != current else { return }
        let signpost = PerformanceTrace.shared.begin("appearance.apply", category: .ui)
        defer { PerformanceTrace.shared.end("appearance.apply", category: .ui, state: signpost) }
        PaletteTransition.run(animated: animated) {
            UserDefaults.standard.set(value, forKey: key)
            apply()
            ShellCommandCenter.shared.objectWillChange.send()
        }
    }

    static func apply() {
        switch current {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}
