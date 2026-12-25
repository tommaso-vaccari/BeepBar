import SwiftUI
import BeepbarCore

/// The complete notice is bundled so it remains available before login and without network access.
enum PrivacyNotice {
    static var bundle: Bundle {
#if SWIFT_PACKAGE
        .module
#else
        .main
#endif
    }

    static func text(language: AppLanguage) throws -> String {
        guard let url = bundle.url(forResource: "privacy-notice", withExtension: "md") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let document = try String(contentsOf: url, encoding: .utf8)
        guard let italian = document.components(separatedBy: "## Italiano\n").dropFirst().first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let sections = italian.components(separatedBy: "## English\n")
        guard sections.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        let englishAndReferences = sections[1].components(separatedBy: "Provider documentation / documentazione del fornitore:")
        guard englishAndReferences.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        let localized = language == .italian ? sections[0] : englishAndReferences[0]
        return localized + "\nProvider documentation / documentazione del fornitore:" + englishAndReferences[1]
    }
}

struct PrivacyNoticeView: View {
    /// Onboarding keeps its identity across language changes; this input refreshes the sheet.
    var language: AppLanguage = .current
    private let dismiss = SheetDismiss()

    var body: some View {
        SheetBase(title: tr("Informativa privacy", "Privacy notice"), message: "", width: 560) {
            ScrollView {
                Text((try? PrivacyNotice.text(language: language)) ?? tr(
                    "Informativa non disponibile. Contatta tommaso.vaccari@mail.polimi.it.",
                    "Privacy notice unavailable. Contact tommaso.vaccari@mail.polimi.it."))
                    .font(.system(size: 13))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 340)
        } actions: {
            ComponentButton(title: tr("Chiudi", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }
}

/// The sign-out confirmation, one dialog for Settings' Account section and the sidebar's account
/// menu: same texts, same `signOut()`.
struct SignOutConfirmation: ViewModifier {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.overlayAlert(
            isPresented: $isPresented,
            title: tr("Disconnettere l'account \(authentication.selectedSite.platformName)?", "Sign out of the \(authentication.selectedSite.platformName) account?"),
            message: tr("Il token salvato viene eliminato da questo Mac. La cartella dei materiali, il database di sincronizzazione e le scelte di studio salvate restano sul Mac.", "The saved token is removed from this Mac. The materials folder, sync database and saved study choices remain on this Mac."),
            symbol: "rectangle.portrait.and.arrow.right",
            confirmTitle: tr("Disconnetti", "Sign Out"), destructive: true) { Task { await authentication.signOut() } }
    }
}

/// Settings > Advanced > Terminal: the one command that makes the app's built-in terminal API
/// available as `beepbar` (README, "Agent ready"). The rows are drawn by `SettingsScreen`; this
/// holds the command and the rule for where it is offered.
enum TerminalSettingsSection {
    /// The command for the app running now, wherever it is installed (`Bundle.main`, not a
    /// hard-coded /Applications). `ln -sf` so running it again after moving or updating the app
    /// replaces the old link instead of failing. The path is single-quoted for the shell.
    nonisolated static func command(bundlePath: String) -> String {
        let executable = bundlePath + "/Contents/MacOS/Beepbar"
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "mkdir -p ~/.local/bin && ln -sf \(quoted) ~/.local/bin/beepbar"
    }
    /// Installs the same per-user link as the copyable command, without a shell or privilege
    /// escalation. Existing unrelated files/links are preserved; the row reports the failure.
    static func installCommand(bundlePath: String) -> BilingualText {
        let manager = FileManager.default
        let directory = manager.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
        let link = directory.appendingPathComponent("beepbar")
        let executable = bundlePath + "/Contents/MacOS/Beepbar"
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if (try? manager.destinationOfSymbolicLink(atPath: link.path)) != executable {
                // createSymbolicLink refuses an occupied name, including a dangling link:
                // never remove a user's existing command without an explicit choice.
                try manager.createSymbolicLink(atPath: link.path, withDestinationPath: executable)
            }
            return BilingualText("Comando installato in ~/.local/bin/beepbar. Aggiungi ~/.local/bin al PATH se il Terminale non lo trova.",
                                 "Command installed at ~/.local/bin/beepbar. Add ~/.local/bin to PATH if Terminal cannot find it.")
        } catch {
            return BilingualText("Impossibile installare ~/.local/bin/beepbar: controlla i permessi o un comando già presente. Puoi copiare il comando per installarlo manualmente.",
                                 "Could not install ~/.local/bin/beepbar: check permissions or an existing command. You can copy the command to install it manually.")
        }
    }

    /// `--ui-preview` only (set by `ShellPreview`): a fixed sample path, so screenshots never show
    /// the developer's build folder. Production never sets it and keeps `Bundle.main.bundlePath`.
    nonisolated(unsafe) static var previewBundlePath: String?
    static var effectiveBundlePath: String { previewBundlePath ?? Bundle.main.bundlePath }
    static let documentation = URL(string: "https://github.com/tommaso-vaccari/BeepBar/blob/main/docs/cli.md")!

    /// Whether the running copy sits somewhere temporary, where a symlink to it would break: App
    /// Translocation (macOS runs a quarantined app from a random read-only path until it is
    /// moved), a read-only volume (a mounted disk image) or the Downloads folder, where the app is
    /// usually moved or deleted afterwards. A link to such a path would dangle (or point at a
    /// path that changes at every launch), so the command is not offered there. A writable
    /// volume (an external disk) is a lasting place.
    nonisolated static func isTemporaryLocation(bundlePath: String, isOnReadOnlyVolume: Bool) -> Bool {
        isOnReadOnlyVolume || bundlePath.contains("/AppTranslocation/") || bundlePath.contains("/Downloads/")
    }

    /// The command to show for `bundlePath`, or nil when the app must be moved first.
    nonisolated static func offeredCommand(bundlePath: String, isOnReadOnlyVolume: Bool) -> String? {
        isTemporaryLocation(bundlePath: bundlePath, isOnReadOnlyVolume: isOnReadOnlyVolume) ? nil : command(bundlePath: bundlePath)
    }

    /// Whether the running app's volume is read-only; false when that can't be read.
    static func runningFromReadOnlyVolume() -> Bool {
        let values = try? URL(fileURLWithPath: Bundle.main.bundlePath).resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly ?? false
    }
}
