import AppKit

/// Keeps BeepBar a regular app (Dock icon, ⌘-Tab entry, its own menu bar) while the main window
/// or Settings is open, and a menu-bar-only accessory app once none of its windows is open
/// (issue #337, Codex review P1-1).
///
/// Wave 2 gives the shell a full main menu (File, Edit, View, Go, Lesson…). An accessory app never
/// owns the menu bar, so without this the menus and their shortcuts were unreachable from the
/// window they describe, and the window had no Dock or ⌘-Tab entry to come back to.
///
/// Three parties change the policy, and they must not undo each other:
/// - this coordinator, for the main window and Settings;
/// - the native player (`RecordingPlayerController.promoteToRegularApp` / `restoreActivationPolicy`),
///   which raises BeepBar for a lecture and puts the previous policy back at close;
/// - `WeBeepAuthenticationController.chooseRoot`, around its folder panel (`panelPolicyOutcome`).
///
/// Invariants:
/// - While a shell window is open, nobody demotes BeepBar: the player's restore goes through
///   `ActivationPolicyControl.application`, which asks `allowsDemotion` first. The player then
///   holds nothing more to restore, so the last shell window to close demotes instead.
/// - When the last shell window closes under an open lecture, the player inherits the demotion
///   (`keepPolicyAfterLecture`) and performs it when the lecture closes, as for `chooseRoot`.
/// - Only window open and close drive it: never the quit path, which must stay cheap (AGENTS.md).
@MainActor final class AppWindowActivation {
    static let shared = AppWindowActivation()

    /// What to do after the set of open shell windows changed. Pure, see `outcome`.
    enum Outcome: Equatable {
        /// A shell window is open and BeepBar is not regular yet.
        case promote
        /// No window is left and BeepBar is still regular: back to the menu bar.
        case demote
        /// No shell window is left, but a lecture is playing in the player: it demotes at close.
        case handToPlayer
        /// Nothing to change.
        case leave
    }

    /// The decision, as a function of which of BeepBar's windows are open. `.player` in
    /// `openShellWindows` is ignored: the player is reported by `playerOpen`, and handles its own
    /// promotion.
    nonisolated static func outcome(openShellWindows: Set<ShellWindowRole>, playerOpen: Bool,
                                    current: NSApplication.ActivationPolicy) -> Outcome {
        let shellOpen = !openShellWindows.subtracting([.player]).isEmpty
        if shellOpen { return current == .regular ? .leave : .promote }
        guard current == .regular else { return .leave }
        return playerOpen ? .handToPlayer : .demote
    }

    /// Whether another party (the player at close) may take BeepBar out of `.regular`: never while
    /// the main window or Settings is open, or their menus would vanish under them.
    nonisolated static func allowsDemotion(openShellWindows: Set<ShellWindowRole>) -> Bool {
        openShellWindows.subtracting([.player]).isEmpty
    }

    private(set) var openShellWindows: Set<ShellWindowRole> = []
    private let control: @MainActor () -> ActivationPolicyControl
    /// The recordings controller, when one exists; read at each change, never retained.
    var recordings: @MainActor () -> RecordingsController? = { nil }

    /// `control` is the raw application policy (not `.application`, which itself consults this
    /// coordinator). Tests inject a fake so the test process never becomes a regular app.
    init(control: @escaping @MainActor () -> ActivationPolicyControl = { .raw }) {
        self.control = control
    }

    var allowsDemotion: Bool { Self.allowsDemotion(openShellWindows: openShellWindows) }

    /// Called by the main window and Settings as they order in, before `NSApp.activate()`, so the
    /// activation already finds a regular app.
    func opened(_ role: ShellWindowRole) {
        openShellWindows.insert(role)
        apply()
    }

    /// Called from the `windowWillClose` main-actor hop once the window is really gone.
    func closed(_ role: ShellWindowRole) {
        openShellWindows.remove(role)
        apply()
    }

    private func apply() {
        let control = control()
        let player = recordings()
        switch Self.outcome(openShellWindows: openShellWindows, playerOpen: player?.isPlayerOpen ?? false, current: control.current()) {
        case .promote: control.set(.regular)
        case .demote: control.set(.accessory)
        case .handToPlayer: player?.keepPolicyAfterLecture(.accessory)
        case .leave: break
        }
    }
}
