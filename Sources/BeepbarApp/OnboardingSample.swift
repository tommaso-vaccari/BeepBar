#if DEBUG
import AppKit
import BeepbarCore
import SwiftUI

/// Synthetic board inputs only: no user files, controller, account, defaults or network.
/// The orchestrator can host board(_:) directly or call start(arguments:) from ShellPreview.
@MainActor enum OnboardingSample {
    enum Board: String, CaseIterable {
        case welcome, folder, account, dark
        var step: OnboardingModel.Step {
            switch self {
            case .welcome, .dark: .welcome
            case .folder: .folder
            case .account: .account
            }
        }
    }

    static func board(_ board: Board) -> some View {
        OnboardingPresentation(
            model: OnboardingModel(step: board.step, site: .polimi,
                                   rootURL: board.step == .welcome ? nil : URL(fileURLWithPath: "/Users/student/Documents/Polimi")),
            language: .italian,
            connected: board == .account,
            accountName: board == .account ? tr("Studente di esempio", "Sample student") : nil,
            folderDisplayPath: "~/Documents/Polimi"
        ) {
            ComponentOnboardingRow(
                title: tr("Registrazioni delle lezioni", "Lecture recordings"),
                subtitle: tr("Facoltativo: puoi farlo anche dopo, da Impostazioni › Account.", "Optional: you can do this later, from Settings › Account.")
            ) {
                OnboardingStatusDisc(connected: false)
            } actions: {
                ComponentButton(title: tr("Accedi con Polimi", "Sign in with Polimi"))
            }
        }
        .frame(width: OnboardingMetrics.width, height: OnboardingMetrics.height)
        .environment(\.colorScheme, board == .dark ? .dark : .light)
    }

    /// Isolated --page=onboarding[1|2|3|Dark] window. This entry point returns false for every
    /// other page and never constructs a production authentication controller.
    static func start(arguments: [String]) -> Bool {
        guard arguments.contains("--ui-preview"), arguments.contains("--shell-preview"),
              let page = arguments.first(where: { $0.hasPrefix("--page=onboarding") }) else { return false }
        guard page != "--page=onboarding-host" else { return false }
        let requested: Board
        switch page {
        case "--page=onboarding2": requested = .folder
        case "--page=onboarding3": requested = .account
        case "--page=onboardingDark": requested = .dark
        default: requested = PreviewFlags.isDark ? .dark : .welcome
        }
        // Board copy is Italian; this isolated DEBUG process changes no stored preference.
        // Tests never call this harness entry point or mutate the process-global language.
        AppLanguage.current = .italian
        let window = ConfigurationWindowController.makeOnboardingWindow(content: board(requested))
        window.appearance = NSAppearance(named: requested == .dark ? .darkAqua : .aqua)
        window.center()
        window.makeKeyAndOrderFront(nil)
        previewWindow = window
        fputs("onboarding-preview-window \(window.windowNumber)\n", stderr)
        fputs("shell-preview-window \(window.windowNumber)\n", stderr)
        Task { @MainActor in await PreviewFlags.announceReady() }
        return true
    }

    private static var previewWindow: NSWindow?
}

#Preview("AppOnboarding1") { OnboardingSample.board(.welcome) }
#Preview("AppOnboarding2") { OnboardingSample.board(.folder) }
#Preview("AppOnboarding3") { OnboardingSample.board(.account) }
#Preview("AppOnboardingDark") { OnboardingSample.board(.dark) }
#endif
