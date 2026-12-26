import Foundation
import Testing
import BeepbarCore
import SwiftUI
@testable import BeepbarApp

/// Fixture-only tests: no controller construction, filesystem validation or global language writes.
struct OnboardingModelTests {
    /// SwiftUI resets the local step when its ancestor identity changes. Both EN/IT directions
    /// must select the same onboarding branch; only the completed shell may change identity.
    /// No controller, persisted step, or process-global language write is needed for this policy.
    @Test func languageSwitchPreservesOnboardingIdentity() {
        let italian = BeepbarShellView.pageIdentity(needsOnboarding: true, language: .italian)
        let english = BeepbarShellView.pageIdentity(needsOnboarding: true, language: .english)
        #expect(italian == .onboarding)
        #expect(english == italian)
    }

    /// Shell rows receiving resolved strings still rebuild after onboarding, in either language.
    @Test func languageSwitchRebuildsOnlyCompletedShell() {
        let italian = BeepbarShellView.pageIdentity(needsOnboarding: false, language: .italian)
        let english = BeepbarShellView.pageIdentity(needsOnboarding: false, language: .english)
        #expect(italian == .shell(.italian, palette: 0))
        #expect(english == .shell(.english, palette: 0))
        #expect(italian != english)
        #expect(italian != .onboarding)
        #expect(english != .onboarding)
    }

    /// A palette change rebuilds the completed shell (tokens are read when a view is built, so the old
    /// views would keep the old colours) but never the onboarding, whose local step would reset.
    @Test func paletteChangeRebuildsOnlyCompletedShell() {
        #expect(BeepbarShellView.pageIdentity(needsOnboarding: false, language: .italian, palette: 0)
                != BeepbarShellView.pageIdentity(needsOnboarding: false, language: .italian, palette: 1))
        #expect(BeepbarShellView.pageIdentity(needsOnboarding: true, language: .italian, palette: 0)
                == BeepbarShellView.pageIdentity(needsOnboarding: true, language: .italian, palette: 1))
    }

    /// The pure policy must drive the actual ancestor identity, not just branch selection.
    /// This structural guard fails if a language-only .id is restored above onboarding,
    /// including when the pure pageIdentity tests would still pass.
    @Test func shellUsesPageIdentityAboveOnboarding() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/BeepbarApp/Shell/BeepbarShellView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "    var body: some View {"))
        let end = try #require(source.range(of: "    @ViewBuilder private var page: some View {"))
        let body = source[start.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
        #expect(body.contains("page.respectReducedMotion().environment(\\.locale,authentication.language.locale).id(Self.pageIdentity(needsOnboarding:authentication.needsOnboarding,language:authentication.language,palette:paletteController.generation))"))
    }

    /// Both directions preserve all three existing steps and stop at either end.
    @Test func stepOrderAndNavigation() {
        #expect(OnboardingModel.Step.allCases == [.welcome, .folder, .account])
        #expect(OnboardingModel.Step.welcome.previous == nil)
        #expect(OnboardingModel.Step.welcome.next == .folder)
        #expect(OnboardingModel.Step.folder.previous == .welcome)
        #expect(OnboardingModel.Step.folder.next == .account)
        #expect(OnboardingModel.Step.account.previous == .folder)
        #expect(OnboardingModel.Step.account.next == nil)
        #expect(!fixture(.welcome).canGoBack)
        #expect(fixture(.folder).canGoBack)
        #expect(fixture(.account).canGoBack)
    }

    /// English is a first-run fallback only; a saved Italian choice wins even on an English Mac.
    /// This test never changes the process-global AppLanguage.current.
    @Test func languageDefaultPreservesStoredChoice() {
        #expect(OnboardingModel.initialLanguage(stored: nil) == .english)
        #expect(OnboardingModel.initialLanguage(stored: "it") == .italian)
        #expect(OnboardingModel.initialLanguage(stored: "en") == .english)
        #expect(OnboardingModel.initialLanguage(stored: "invalid") == .english)
    }

    /// Every listed university leads to its own sites, picking it again retains the area, and
    /// rejects an invalid ID instead of silently turning it into the default Polimi site.
    @Test func moodleChoicePreservesAllAreasAndRejectsUnknownSites() {
        #expect(OnboardingModel.site(for: .unipd, current: .polimi) == MoodleSite.unipd[0])
        for university in OnboardingModel.otherUniversities {
            #expect(OnboardingModel.site(for: university, current: .polimi) == university.sites.first)
        }
        #expect(OnboardingModel.otherUniversities.count == MoodleUniversity.allCases.count - 1)
        for site in MoodleSite.all where site != .polimi {
            #expect(OnboardingModel.site(for: site.university, current: site) == site)
            #expect(OnboardingModel.validatedSite(id: site.id) == site)
            #expect(OnboardingModel.site(for: .polimi, current: site) == .polimi)
        }
        #expect(OnboardingModel.validatedSite(id: "https://unknown.example/moodle") == nil)
        #expect(OnboardingModel.validatedSite(id: "") == nil)
        #expect(OnboardingModel.validatedSite(id: "polimi") == .polimi)
    }

    /// Cancellation, missing root and a failed initial chooser all supply nil; none enable Next.
    /// An accepted controller root is sufficient without a second, racy filesystem read.
    @Test func folderRequiresAnAcceptedRoot() {
        #expect(fixture(.welcome).canGoNext)
        #expect(!fixture(.folder).canGoNext)
        #expect(fixture(.folder, root: root).canGoNext)
    }

    /// No earlier step can finish, and losing the root after reaching Account disables Finish.
    /// Authentication is intentionally absent: existing onboarding allows connecting later.
    @Test func completionMatchesExistingReadinessPolicy() {
        for step in OnboardingModel.Step.allCases {
            for acceptedRoot in [nil, root] as [URL?] {
                let model = fixture(step, root: acceptedRoot)
                let ready = !WeBeepAuthenticationController.resolveNeedsOnboarding(
                    existingRootURL: acceptedRoot, onboardingAlreadyCompleted: false)
                #expect(model.canComplete == (step == .account && ready))
            }
        }
        #expect(!fixture(.account).canComplete)
        #expect(fixture(.account, root: root).canComplete)
    }

    /// Busy validation and an already-linked account keep site switching disabled.
    @Test func busyFlowLocksSiteChoice() {
        var model = fixture(.welcome)
        #expect(model.canChooseSite)
        for authenticating in [false, true] {
            for verifying in [false, true] {
                for stored in [false, true] {
                    model.busy = OnboardingModel.isBusy(authenticating: authenticating, verifying: verifying,
                                                       hasStoredCredential: stored)
                    #expect(model.canChooseSite == (!authenticating && !verifying && !stored))
                }
            }
        }
    }

    private var root: URL { URL(fileURLWithPath: "/synthetic/Materials") }
    private func fixture(_ step: OnboardingModel.Step, root: URL? = nil) -> OnboardingModel {
        OnboardingModel(step: step, site: .polimi, rootURL: root)
    }
}

/// Checks the production child values directly; no hosting, static Text accessibility walk,
/// controller language mutation or process-global language write is involved.
@MainActor struct OnboardingChildInputTests {
    /// The account row names WeBeep for Polimi (the board) and the selected site otherwise.
    @Test func accountRowNamesEveryMoodleArea() {
        for site in MoodleSite.all {
            let presentation = OnboardingPresentation(
                model: OnboardingModel(step: .account, site: site, rootURL: nil), language: .italian
            ) { EmptyView() }
            // Polimi's row is «WeBeep», as AppOnboarding3 draws it; every other site keeps its name.
            let expected = site.university == .polimi ? "WeBeep" : tr("Accedi a \(site.displayName)", "Sign in to \(site.displayName)")
            #expect(presentation.accountTitle == expected)
        }
    }

    /// A stable Recordings reference must still produce different child inputs in EN and IT.
    /// Privacy also resolves its own strings; all other onboarding rows receive resolved text
    /// from the language-bearing presentation (the brand's label is identical in EN and IT).
    @Test func languageSwitchUpdatesLocalizedChildInputs() {
        let authentication = WeBeepAuthenticationController(
            testRootURL: URL(fileURLWithPath: "/synthetic/Materials"), defaults: MemoryCountingDefaults.isolated())
        let view = OnboardingView(authentication: authentication)
        let italian = view.presentation(language: .italian)
        let english = view.presentation(language: .english)
        #expect(italian.language == .italian)
        #expect(english.language == .english)
        #expect(italian.recordings.recordings === english.recordings.recordings)
        #expect(italian.recordings.language == .italian)
        #expect(english.recordings.language == .english)
        #expect(italian.recordings.language != english.recordings.language)
        #expect(italian.privacyNotice.language == .italian)
        #expect(english.privacyNotice.language == .english)
        #expect(italian.privacyNotice.language != english.privacyNotice.language)
    }
}
