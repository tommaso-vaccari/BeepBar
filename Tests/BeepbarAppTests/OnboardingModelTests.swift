import Foundation
import Testing
import BeepbarCore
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
        #expect(italian == .shell(.italian))
        #expect(english == .shell(.english))
        #expect(italian != english)
        #expect(italian != .onboarding)
        #expect(english != .onboarding)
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

    /// The other-site choice reaches every current Padova area, retains a previous area, and
    /// rejects an invalid ID instead of silently turning it into the default Polimi site.
    @Test func moodleChoicePreservesAllAreasAndRejectsUnknownSites() {
        #expect(OnboardingModel.site(for: .unipd, current: .polimi) == MoodleSite.unipd[0])
        for site in MoodleSite.unipd {
            #expect(OnboardingModel.site(for: .unipd, current: site) == site)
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
        model.busy = true
        #expect(!model.canChooseSite)
    }

    private var root: URL { URL(fileURLWithPath: "/synthetic/Materials") }
    private func fixture(_ step: OnboardingModel.Step, root: URL? = nil) -> OnboardingModel {
        OnboardingModel(step: step, site: .polimi, rootURL: root)
    }
}
