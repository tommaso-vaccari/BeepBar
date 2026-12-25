import AppKit
import BeepbarCore
import BeepbarEngine
import Foundation

/// What RootFolderActions reads and asks of the app.
@MainActor protocol RootFolderHost: AnyObject {
    var engineHost: EngineHost { get }
    var rootPrompt: RootPrompt? { get }
    var missingRootAtLaunch: URL? { get set }
    var isSyncActive: Bool { get }
    var organizeMoveInProgress: Bool { get }
    var recordingsIfCreated: RecordingsController? { get }
    func publishSyncState(_ newState: AppSyncState)
    func waitForBootstrap() async
    func startLogin()
    func retryRecovery()
}

/// Picking the materials folder and answering the engine's question about it.
@MainActor final class RootFolderActions {
    private unowned let host: any RootFolderHost
    private var dialog: RootPromptDialog?

    init(host: any RootFolderHost) {
        self.host = host
    }

    func refresh() { dialog?.refresh() }

    /// What `chooseRoot` does with the activation policy once its folder panel is closed.
    enum PanelPolicyOutcome: Equatable {
        /// Put `previous` back: the panel raised BeepBar and nothing else has since.
        case restore
        /// A lecture window is open: leave BeepBar regular and let the player restore `previous`
        /// when it closes.
        case handToPlayer
        /// Not ours to change: the panel didn't raise BeepBar, or someone else changed the policy
        /// since.
        case leave
    }

    /// Pure, so it is tested without a panel. Restores only if BeepBar is still `.regular` (the
    /// state `chooseRoot` itself set), never over a policy someone else chose meanwhile, and never
    /// under an open lecture window (#148).
    nonisolated static func panelPolicyOutcome(previous: NSApplication.ActivationPolicy, current: NSApplication.ActivationPolicy, playerOpen: Bool) -> PanelPolicyOutcome {
        guard previous != .regular, current == .regular else { return .leave }
        return playerOpen ? .handToPlayer : .restore
    }

    func chooseRoot() {
        guard !host.organizeMoveInProgress else { return }
        let panel = NSOpenPanel()
        panel.title = tr("Scegli la cartella dei materiali BeepBar", "Choose the BeepBar materials folder")
        panel.message = tr("BeepBar creerà una sottocartella per ogni corso abilitato.", "BeepBar will create a subfolder for each enabled course.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        // An accessory (menu-bar-only) app can show the panel without it owning keyboard focus, so
        // typing the name of a "New Folder" (or anywhere else in the panel) is silently swallowed.
        // Activating alone is not enough on recent macOS: while the panel is open Beepbar runs as a
        // regular app, then goes back to living in the menu bar.
        let previousPolicy = NSApp.activationPolicy()
        if previousPolicy != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        // `runModal` keeps servicing main-actor jobs, so a Lecture Play can open the native
        // player meanwhile. Putting `.accessory` back unconditionally would then drop the Dock
        // icon from under the lecture window (#148).
        let lectureOpen = host.recordingsIfCreated?.isPlayerOpen ?? false
        switch Self.panelPolicyOutcome(previous: previousPolicy, current: NSApp.activationPolicy(), playerOpen: lectureOpen) {
        case .restore:
            NSApp.setActivationPolicy(previousPolicy)
            NSApp.activate(ignoringOtherApps: true)
        case .handToPlayer:
            // The player restores it when the lecture closes.
            host.recordingsIfCreated?.keepPolicyAfterLecture(previousPolicy)
        case .leave:
            break
        }
        guard response == .OK, let url = panel.url else { return }
        let picked = url.standardizedFileURL
        Task { [weak self] in await self?.useRoot(picked) }
    }

    /// Hands the folder chosen in the open panel to the engine, which resolves, registers, recovers
    /// and decides whose it is. Its outcome arrives as changes of the snapshot.
    func useRoot(_ url: URL) async {
        // The controller owns this object: it stays alive across the await.
        let app = host
        defer { withExtendedLifetime(app) {} }
        await app.waitForBootstrap()
        // The engine cannot see the controller's runs: the folder never changes under one (#167).
        guard !host.isSyncActive, !host.organizeMoveInProgress else { return }
        dialog?.folderPicked()
        host.missingRootAtLaunch = nil
        guard host.engineHost.submit(.setRoot(url.path)) == .ok else {
            host.publishSyncState(.failed(.local(Self.unusableFolderMessage)))
            return
        }
    }

    /// The student's answer to the folder's question (#621), passed to the engine unchanged.
    func confirmRootOwnership(_ confirmation: RootConfirmation) {
        guard !host.isSyncActive, !host.organizeMoveInProgress,
              host.engineHost.submit(.confirmRootOwnership(confirmation)) == .ok else {
            host.publishSyncState(.failed(.local(Self.unusableFolderMessage)))
            return
        }
    }

    /// Production only: a test controller installs its own, with a screen that shows nothing.
    func makeDialog(screen: RootPromptDialog.Screen = .system) {
        dialog = RootPromptDialog(
            latest: { [weak self] in self?.host.rootPrompt },
            mainWindow: { ConfigurationWindowController.shared.promptWindow },
            actions: .init(
                confirm: { [weak self] in self?.confirmRootOwnership($0) },
                chooseFolder: { [weak self] in self?.chooseRoot() },
                signInWithOriginalAccount: { [weak self] in self?.host.startLogin() },
                other: { [weak self] action in
                    if case .retry = action { self?.host.retryRecovery() }
                }),
            screen: screen)
    }

    /// The folder's question, asked from the menu or the folder page.
    func openPrompt() { dialog?.open() }

    /// The main window came on screen: a question that waited for it is asked now.
    func mainWindowShown() { dialog?.windowShown() }

    private nonisolated static let unusableFolderMessage = BilingualText(
        "Non è stato possibile usare questa cartella. Scegline un'altra.", "This folder couldn't be used. Choose another one.")
}
