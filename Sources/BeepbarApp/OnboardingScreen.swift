import SwiftUI
import BeepbarCore

/// First-launch page (#346), shown while today's resolveNeedsOnboarding holds. It adapts the
/// existing controller without adding authentication work or changing the shell's menu policy.
struct OnboardingScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController

    var body: some View {
        OnboardingView(authentication: authentication)
            .environment(\.locale, authentication.language.locale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(DropdownHost())
    }
}
