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
        #expect(SettingsFeature.dataSaver.tab == .sync && SettingsFeature.copyCommand.tab == .advanced)
    }

    /// The app menus, privacy item and sidebar still ask for today's sections: each must land on
    /// the tab that now holds it.
    @Test func everyOldSectionOpensItsNewTab() {
        let expected: [SettingsSection: SettingsTab] = [.general: .general, .sync: .sync, .notifications: .sync,
                                                        .recordings: .lessons, .account: .account, .privacy: .advanced, .terminal: .advanced]
        #expect(Set(SettingsSection.allCases) == Set(expected.keys))
        for (section, tab) in expected { #expect(SettingsTab(section: section) == tab) }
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
    @Test func syncControlsWriteThroughTheController() {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory
        let first = WeBeepAuthenticationController(testRootURL: root, defaults: UserDefaults(suiteName: suite)!)
        first.setAutomaticSyncInterval(3_600)
        #expect(first.automaticSyncInterval == 3_600)
        first.setDataSaver(enabled: true)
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
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        for name in ["SettingsScreen.swift", "SettingsTabs.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            for banned in ["Color(red", "Color(white", "Color.red", "Color.blue", "NSColor(", "#colorLiteral", "Color(hex", ".foregroundColor(."] {
                #expect(!text.contains(banned), "\(name) uses \(banned)")
            }
        }
    }
}
