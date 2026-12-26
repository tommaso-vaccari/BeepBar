import Foundation
import BeepbarCore

/// Value-only presentation policy for the existing welcome → folder → account flow (#346).
/// It never discovers sites, checks the filesystem, or changes the authentication policy.
nonisolated struct OnboardingModel: Equatable {
    enum Step: Int, CaseIterable, Identifiable {
        case welcome, folder, account
        var id: Int { rawValue }
        var previous: Step? { Step(rawValue: rawValue - 1) }
        var next: Step? { Step(rawValue: rawValue + 1) }
    }

    let step: Step
    let site: MoodleSite
    let rootURL: URL?
    var busy = false

    var canGoBack: Bool { step.previous != nil }
    /// A failed/cancelled chooser leaves the controller's last accepted URL alone. Only an
    /// accepted root enables progress; no second filesystem validation races chooseRoot().
    var canGoNext: Bool { step != .folder || rootURL != nil }
    /// Sign-in stays optional, as in today's onboarding. A root is the readiness condition;
    /// completion writes the existing flag, never a new persisted format.
    var canComplete: Bool {
        step == .account && !AppPreferences.resolveNeedsOnboarding(
            existingRootURL: rootURL, onboardingAlreadyCompleted: false)
    }
    var canChooseSite: Bool { !busy }
    var stepText: String { tr("Passo \(step.rawValue + 1) di 3", "Step \(step.rawValue + 1) of 3") }

    /// A linked account locks its site even when no sign-in request is running.
    static func isBusy(authenticating: Bool, verifying: Bool, hasStoredCredential: Bool) -> Bool {
        authenticating || verifying || hasStoredCredential
    }

    /// Owner decision #346: only the absence of a stored choice defaults to English.
    /// Kept separate from AppLanguage.preferred so other language callers retain their policy.
    static func initialLanguage(stored: String?) -> AppLanguage {
        stored.flatMap(AppLanguage.init(rawValue:)) ?? .english
    }

    /// The site a university starts on: the current one if it is already the university's, so a
    /// chosen area survives picking the same university again, otherwise its first.
    static func site(for university: MoodleUniversity, current: MoodleSite) -> MoodleSite {
        current.university == university ? current : university.sites.first ?? .polimi
    }

    /// The universities behind «Un altro ateneo con Moodle».
    static let otherUniversities = MoodleUniversity.allCases.filter { $0 != .polimi }

    /// Reject unknown IDs instead of MoodleSite.site(id:)'s Polimi fallback: an invalid choice
    /// must never silently sign the user into a different university.
    static func validatedSite(id: String) -> MoodleSite? { MoodleSite.all.first { $0.id == id } }
}
