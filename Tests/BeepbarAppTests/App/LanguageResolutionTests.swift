import Foundation
import BeepbarEngine
import Testing
import BeepbarCore
@testable import BeepbarApp

struct LanguageResolutionTests {
    /// Both saved choices survive on either launch path; system preferences are not an input.
    @Test(arguments: [false, true]) func storedChoiceAlwaysWins(needsOnboarding: Bool) {
        #expect(WeBeepAuthenticationController.resolveLanguage(stored: "en", needsOnboarding: needsOnboarding) == .english)
        #expect(WeBeepAuthenticationController.resolveLanguage(stored: "it", needsOnboarding: needsOnboarding) == .italian)
    }

    @Test func existingInstallWithoutAChoiceStaysItalian() {
        // Every install set up before the setting existed only ever had Italian copy.
        #expect(WeBeepAuthenticationController.resolveLanguage(stored: nil, needsOnboarding: false) == .italian)
    }

    /// First launch uses the board's English default independently of system preferences.
    /// Resolving values never changes the process-global AppLanguage.current.
    @Test func freshInstallWithoutAChoiceStartsInEnglish() {
        #expect(WeBeepAuthenticationController.resolveLanguage(stored: nil, needsOnboarding: true) == .english)
    }

    /// An unrecognized stored value follows the nil fallback on each launch path.
    @Test(arguments: [(false, AppLanguage.italian), (true, .english)])
    func unknownStoredValueFallsBackLikeNoChoice(needsOnboarding: Bool, expected: AppLanguage) {
        #expect(WeBeepAuthenticationController.resolveLanguage(stored: "fr", needsOnboarding: needsOnboarding) == expected)
        #expect(WeBeepAuthenticationController.resolveLanguage(stored: nil, needsOnboarding: needsOnboarding) == expected)
    }

    @Test func systemPreferenceWithNoLanguagesDefaultsToItalian() {
        #expect(AppLanguage.preferred(from: []) == .italian)
    }
}

struct PreferredLanguageTests {
    @Test(arguments: [
        (["it-CH"], AppLanguage.italian),
        (["IT"], .italian),
        (["it"], .italian),
        (["en-GB", "it-IT"], .english),
        (["fr-FR"], .english),
    ])
    func followsTheFirstPreferredLanguage(languages: [String], expected: AppLanguage) {
        #expect(AppLanguage.preferred(from: languages) == expected)
    }
}

struct MenuBarSymbolTests {
    private static let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 0), added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)

    private static func level(_ state: AppSyncState, pause: DataSaverPause? = nil) -> MenuBarIconState {
        MenuBarIconState.from(state, pause: pause, progress: nil, pendingChoices: false, recordingsSignInExpired: false)
    }

    /// Checking and syncing show the indeterminate sync level (no progress given); cancelling has its own.
    @Test(arguments: [AppSyncState.checking, .syncing])
    func activeSyncShowsTheSyncingLevel(state: AppSyncState) {
        #expect(Self.level(state) == .syncing(progress: nil))
    }

    @Test func cancellingHasItsOwnLevel() {
        #expect(Self.level(.cancelling) == .cancelling)
    }

    /// Proves the states that need the user keep the needs-you level, including every failure
    /// reason that is not a retry-by-itself or a lost connection. Guards against a state that only
    /// the user can fix looking calm.
    @Test(arguments: [
        AppSyncState.conflicts(1, nil), .recoveryBlocked, .loginRequired, .needsFolder,
        .failed(.authenticationExpired), .failed(.incompatibleResponse), .failed(.credentialUnavailable),
        .failed(.local(BilingualText("x", "x"))),
    ])
    func statesNeedingTheUserShowNeedsYou(state: AppSyncState) {
        #expect(Self.level(state) == .needsYou)
    }

    /// Proves a lost connection is calm (#271), instead of the warning it shared with everything
    /// else. Offline used to have its own "wifi.slash" glyph; it now shares `.dimmed` with a pause.
    @Test func noConnectionShowsTheDimmedLevel() {
        #expect(Self.level(.failed(.connectivity)) == .dimmed)
    }

    /// Proves the problems BeepBar retries by itself (platform unreachable, some materials not
    /// updated) show the retrying level, not the warning (#271).
    @Test(arguments: [AppSyncState.failed(.serviceUnavailable), .failed(.partialSync), .partial(summary)])
    func problemsRetriedByThemselvesShowRetrying(state: AppSyncState) {
        #expect(Self.level(state) == .retrying)
    }

    /// Proves the Data Saver pause wins over every state, whatever level the state would have.
    @Test(arguments: [
        AppSyncState.failed(.connectivity), .failed(.serviceUnavailable), .partial(summary), .conflicts(1, nil),
        .loginRequired, .synced(summary),
    ])
    func thePauseOverridesEveryState(state: AppSyncState) {
        #expect(Self.level(state, pause: .hotspot) == .dimmed)
    }

    @Test(arguments: [AppSyncState.starting, .readyUnchecked, .synced(summary)])
    func idleStatesKeepTheIdleLevel(state: AppSyncState) {
        #expect(Self.level(state) == .idle)
    }
}
