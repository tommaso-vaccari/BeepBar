import SwiftUI
import BeepbarCore

/// Slice 3i (issue #337 skeleton): first launch. Until 3i lands it is today's onboarding, shown in
/// place of the shell while `needsOnboarding` holds; the app menus keep navigation disabled
/// meanwhile (`MenuCommandPolicy`).
struct OnboardingScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController

    var body: some View {
        OnboardingView(authentication: authentication)
    }
}
