import Foundation
import Testing
@testable import BeepbarCore
@testable import BeepbarApp

/// Slice 3h (#345): the five Settings tabs. These cover the decisions behind the views; the
/// values themselves live in the stores that already owned them. Never switches `AppLanguage.current`.
@MainActor struct SettingsTabsTests {
    private func isolatedDefaults() -> UserDefaults {
        let suite = "SettingsTabsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    /// Parity: every setting of the old single page has a tab, so removing one from the views
    /// without updating `SettingsFeature` is visible here, and no tab is left empty.
    @Test func everyFeatureLivesInATabAndNoTabIsEmpty() {
        for tab in SettingsTab.allCases {
            #expect(SettingsFeature.allCases.contains { $0.tab == tab }, "\(tab) has no setting")
        }
        #expect(SettingsFeature.allCases.count == Set(SettingsFeature.allCases.map(\.rawValue)).count)
        #expect(SettingsFeature.audioEnhancement.tab == .lessons && SettingsFeature.forgetStudyData.tab == .account)
        #expect(SettingsFeature.dataSaver.tab == .sync && SettingsFeature.copyCommand.tab == .agents)
        for feature in [SettingsFeature.agentSetup, .agentAccess, .terminalCommand, .agentInstructions, .agentDownloads] { #expect(feature.tab == .agents) }
        #expect(SettingsFeature.privacyNotice.tab == .advanced)
    }

    /// The app menus, privacy item and sidebar still ask for today's sections: each must land on
    /// the tab that now holds it.
    @Test func everyOldSectionOpensItsNewTab() {
        let expected: [SettingsSection: SettingsTab] = [.general: .general, .appearance: .look, .sync: .sync, .notifications: .sync,
                                                        .recordings: .lessons, .account: .account, .privacy: .advanced, .terminal: .agents]
        #expect(Set(SettingsSection.allCases) == Set(expected.keys))
        for (section, tab) in expected { #expect(SettingsTab(section: section) == tab) }
    }

    /// The sixth tab sits between Generali and Sincronizzazione (15 Dec revision), and the View menu's
    /// «Palette e colori…» opens it through `SettingsSection.appearance`.
    @Test func aspettoIsTheSecondTab() {
        #expect(SettingsTab.allCases == [.general, .look, .sync, .lessons, .account, .agents, .advanced])
        #expect(SettingsTab(section: .appearance) == .look)
        #expect(SettingsFeature.theme.tab == .look && SettingsFeature.palette.tab == .look && SettingsFeature.courseColors.tab == .look)
    }

    /// The frequency popup lists today's intervals and shows the nearest one for a stored value
    /// no longer offered, never an empty popup.
    @Test func frequencyPopupMatchesTodaysChoicesAndNeverShowsNothing() {
        let choices = SyncSettingsModel.intervalChoices.map(\.seconds)
        #expect(choices == AutomaticSyncOption.allCases.map(\.rawValue))
        for choice in choices { #expect(SyncSettingsModel.displayedInterval(stored: choice, choices: choices) == choice) }
        #expect(SyncSettingsModel.displayedInterval(stored: 1_000, choices: [900, 3_600, 28_800]) == 900)
        #expect(SyncSettingsModel.displayedInterval(stored: 10_000_000, choices: [900, 3_600, 28_800]) == 28_800)
    }

    /// The sync tab writes through the controller's own setters: the interval the popup sets is the
    /// one the controller schedules with, and the data saver survives a relaunch on the same defaults.
    /// (The test initialiser pins the interval at launch, so only the live value is checked.)
    @Test func syncControlsWriteThroughTheController() async {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory
        let first = WeBeepAuthenticationController(testRootURL: root, defaults: UserDefaults(suiteName: suite)!)
        first.setAutomaticSyncInterval(3_600)
        #expect(first.automaticSyncInterval == 3_600)
        first.setDataSaver(enabled: true)
        await first.settleEngineForTesting()
        let relaunched = WeBeepAuthenticationController(testRootURL: root, defaults: UserDefaults(suiteName: suite)!)
        #expect(relaunched.dataSaverEnabled)
    }

    /// Audio popup: the three choices map to the player's own preference and back.
    @Test func audioChoiceRoundTripsThePreference() {
        for choice in LessonsSettingsModel.AudioChoice.allCases {
            #expect(LessonsSettingsModel.AudioChoice(preference: choice.preference) == choice)
        }
        #expect(LessonsSettingsModel.AudioChoice.off.preference == nil)
        #expect(LessonsSettingsModel.AudioChoice(preference: .levelled) == .levelled)
    }

    /// Without ffmpeg the row shows today's hint (decision 16), with it the mockup's sentence; the
    /// lookup honours the bundled copy first.
    @Test func ffmpegLineFollowsWhetherItIsFound() {
        #expect(!LessonsSettingsModel.ffmpegFound(bundledExecutable: nil, isExecutable: { _ in false }))
        #expect(LessonsSettingsModel.ffmpegFound(bundledExecutable: URL(fileURLWithPath: "/bundle/ffmpeg"), isExecutable: { $0 == "/bundle/ffmpeg" }))
        #expect(LessonsSettingsModel.audioDetail(ffmpegFound: false) == RecordingPlayerPolicy.ffmpegHint())
        #expect(LessonsSettingsModel.audioDetail(ffmpegFound: true) != RecordingPlayerPolicy.ffmpegHint())
    }

    /// The default speed is the player's remembered speed: same key, only listed speeds, nothing
    /// written when unchanged.
    @Test func defaultSpeedUsesThePlayersKey() {
        let defaults = isolatedDefaults()
        #expect(DefaultSpeedModel.current(defaults) == 1)
        DefaultSpeedModel.set(1.5, defaults)
        #expect(defaults.float(forKey: RecordingPlayerPolicy.speedDefaultsKey) == 1.5)
        #expect(DefaultSpeedModel.current(defaults) == 1.5)
        DefaultSpeedModel.set(7.77, defaults)
        #expect(DefaultSpeedModel.current(defaults) == 1.5, "an unlisted speed was stored")
    }

    /// The last-sync line: today versus an earlier day versus never, in the given calendar.
    @Test func lastSyncLineSaysTodayEarlierOrNever() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SyncLineModel.lastSync(nil, now: now, calendar: calendar, locale: locale) == tr("Non ancora sincronizzato", "Not synced yet"))
        let today = SyncLineModel.lastSync(now.addingTimeInterval(-600), now: now, calendar: calendar, locale: locale)
        let earlier = SyncLineModel.lastSync(now.addingTimeInterval(-3 * 86_400), now: now, calendar: calendar, locale: locale)
        #expect(today.contains(tr("oggi", "today")))
        #expect(!earlier.contains(tr("oggi", "today")))
        #expect(today != earlier)
    }

    @Test func courseCountsNeverGoNegative() {
        #expect(SyncLineModel.courseCounts(total: 5, synced: 3).contains("3") && SyncLineModel.courseCounts(total: 5, synced: 3).contains("2"))
        #expect(SyncLineModel.courseCounts(total: 2, synced: 4).contains("0"))
    }

    /// Colours come from tokens only: a literal colour in the Settings views would escape dark
    /// mode and the parity tests.
    @Test func settingsViewsUseNoLiteralColours() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        for name in ["Settings/SettingsScreen.swift", "Settings/SettingsTabs.swift", "Settings/SettingsLookTab.swift", "Settings/SettingsAgentsTab.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            // Aspetto draws OTHER palettes' colours (previews, swatches, wallpapers) from data, and the
            // colour well converts hex: those need `Color(red` / `NSColor(` / `Color(hex`. Every
            // chrome colour there still comes from tokens, so the rest of the list applies to it too.
            let banned = name == "Settings/SettingsLookTab.swift"
                ? ["Color(white", "Color.red", "Color.blue", "#colorLiteral", ".foregroundColor(."]
                : ["Color(red", "Color(white", "Color.red", "Color.blue", "NSColor(", "#colorLiteral", "Color(hex", ".foregroundColor(."]
            for word in banned { #expect(!text.contains(word), "\(name) uses \(word)") }
        }
    }

    private func settingsSource(_ name: String = "Settings/SettingsScreen.swift") throws -> String {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        return try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
    }

    /// The Lessons popups must read the stores at render time. A `@State` copy of the speed or
    /// audio (the first version) goes stale when the player changes them while Settings is open.
    @Test func lessonsPopupsAreNotStateSnapshots() throws {
        let text = try settingsSource()
        #expect(!text.contains("@State private var speed") && !text.contains("@State private var audio"))
        #expect(text.contains("DefaultSpeedModel.current(.standard)") && text.contains("recordings.audioPreference"))
        #expect(text.contains("UserDefaults.didChangeNotification"), "nothing re-reads the preferences when the player writes them")
    }

    /// The speed the player stored is what the Settings model reports immediately (same key).
    @Test func speedChosenInThePlayerIsSeenWithoutReopening() {
        let defaults = isolatedDefaults()
        #expect(DefaultSpeedModel.current(defaults) == 1)
        defaults.set(Float(2), forKey: RecordingPlayerPolicy.speedDefaultsKey)
        #expect(DefaultSpeedModel.current(defaults) == 2)
    }

    /// Privacy is one link at the bottom of Advanced, with no misleading group copy.
    @Test func privacyNoticeLinkHasNoPrivacySection() throws {
        let text = try settingsSource()
        for removed in ["SettingsPrivacyCopy", "Dati salvati e collegamenti esterni", "Saved data and external connections", "Contatta per la privacy", "Privacy contact", "ComponentSettingsGroup(title: tr(\"Privacy\", \"Privacy\"))"] {
            #expect(!text.contains(removed), "the removed Privacy section remains: \(removed)")
        }
        #expect(text.contains("ComponentLink(title: tr(\"Informativa privacy\", \"Privacy notice\"))") && text.contains("showPrivacy = true"))
    }

    /// Connects the view to the model: every feature the model assigns to a tab is tagged in the
    /// view source, so a control dropped from the view (not only from the enum) fails here.
    @Test func everyFeatureIsInItsTabsView() throws {
        let text = try settingsSource() + settingsSource("Settings/SettingsLookTab.swift") + settingsSource("Settings/SettingsAgentsTab.swift")
        for feature in SettingsFeature.allCases {
            #expect(text.contains("SettingsFeature.\(feature.rawValue)") || text.contains("(.\(feature.rawValue),"),
                    "\(feature.rawValue) is no longer in the Settings view")
        }
    }
}
