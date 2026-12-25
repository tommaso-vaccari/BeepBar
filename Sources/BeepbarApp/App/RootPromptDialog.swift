import AppKit
import BeepbarCore
import BeepbarEngine

/// The native dialog for a `RootPrompt` (#621): a sheet on the main window when it is visible,
/// otherwise an alert of its own. `WeBeepAuthenticationController` owns it (#464).
///
/// Never `runModal` and no completion handler: the buttons target this object, so no modal loop can
/// hold the main actor and no AppKit callback enters it without a hop (issue #30).
@MainActor final class RootPromptDialog: NSObject {
    /// What an answer sends. Each runs on the main actor, after the dialog has closed.
    struct Actions {
        /// Send `.confirmRootOwnership` with this value, unchanged.
        var confirm: @MainActor (RootConfirmation) -> Void
        var chooseFolder: @MainActor () -> Void
        var signInWithOriginalAccount: @MainActor () -> Void
        /// An action `RootPrompt` gained after this dialog was written.
        var other: @MainActor (RootPrompt.Action) -> Void
    }

    /// How an alert's window gets on and off screen. Tests show nothing.
    struct Screen {
        var show: @MainActor (_ alert: NSWindow, _ parent: NSWindow?) -> Void
        var hide: @MainActor (_ alert: NSWindow, _ parent: NSWindow?) -> Void

        static let system = Screen(
            show: { alert, parent in
                if let parent {
                    parent.beginSheet(alert)
                } else {
                    alert.center()
                    alert.makeKeyAndOrderFront(nil)
                }
            },
            hide: { alert, parent in
                parent?.endSheet(alert)
                alert.orderOut(nil)
            })
    }

    private struct Shown {
        let id: UInt64
        let alert: NSAlert
        let actions: [RootPrompt.Action]
        /// `nil` for an alert of its own.
        let parent: NSWindow?
    }

    private let latest: @MainActor () -> RootPrompt?
    private let mainWindow: @MainActor () -> NSWindow?
    private let actions: Actions
    private let language: @MainActor () -> AppLanguage
    private let activate: @MainActor () -> Void
    private let screen: Screen
    private var presenter = RootPromptPresenter()
    private var shown: Shown?

    /// `latest` reads the newest snapshot (`RootPrompt(snapshot)`); it is read again at each answer.
    init(
        latest: @escaping @MainActor () -> RootPrompt?,
        mainWindow: @escaping @MainActor () -> NSWindow?,
        actions: Actions,
        language: @escaping @MainActor () -> AppLanguage = { AppLanguage.current },
        activate: @escaping @MainActor () -> Void = { NSApp.activate() },
        screen: Screen = .system
    ) {
        self.latest = latest
        self.mainWindow = mainWindow
        self.actions = actions
        self.language = language
        self.activate = activate
        self.screen = screen
        super.init()
    }

    /// The menu's line, for `MenuBarSnapshot`; `nil` while the folder in use works.
    var menuLine: String? { latest()?.menuLine?.text(for: language()) }

    /// The snapshot's root or account changed.
    func refresh() {
        presenter.refresh(latest(), windowVisible: visibleWindow != nil)
        sync()
    }

    /// Call when the main window is ordered in, deminiaturized, or the app is unhidden: a question,
    /// or a sheet that had to be closed while its window was out of sight, is offered then.
    func windowShown() {
        guard visibleWindow != nil else { return }
        presenter.windowShown(latest())
        sync()
    }

    /// The menu line or the folder page: shows the prompt, or brings the open one forward.
    func open() {
        presenter.open(latest())
        activate()
        sync(asked: true)
        guard let shown else { return }
        (shown.parent ?? shown.alert.window).makeKeyAndOrderFront(nil)
    }

    /// Call before sending `.setRoot`, from wherever the student picked the folder.
    func folderPicked() {
        presenter.folderPicked()
    }

#if DEBUG
    var alertForTesting: NSAlert? { shown?.alert }
#endif

    private var visibleWindow: NSWindow? {
        guard let window = mainWindow(), window.isVisible, !window.isMiniaturized else { return nil }
        return window
    }

    /// A replacement stays what it replaces unless the student asked for it: a standalone alert
    /// stays standalone, and a sheet never turns into an alert nobody asked for.
    private func sync(asked: Bool = false) {
        guard shown?.id != presenter.dialog?.id else { return }
        let replaced = shown
        dismiss()
        guard let dialog = presenter.dialog else { return }
        var parent = visibleWindow
        if let replaced, !asked {
            if replaced.parent == nil {
                parent = nil
            } else if parent == nil {
                presenter.postpone()
                return
            }
        }
        show(dialog, on: parent)
    }

    private func show(_ dialog: RootPromptPresenter.Dialog, on parent: NSWindow?) {
        let language = language()
        let alert = NSAlert()
        alert.messageText = dialog.prompt.title.text(for: language)
        alert.informativeText = dialog.prompt.message.text(for: language)
        for action in dialog.prompt.actions { alert.addButton(withTitle: action.title.text(for: language)) }
        alert.addButton(withTitle: BilingualText("Annulla", "Cancel").text(for: language))
        // `layout` first: it assigns the default key equivalents that are replaced below.
        alert.layout()
        for (index, button) in alert.buttons.enumerated() {
            button.target = self
            button.action = #selector(pressed(_:))
            if index == dialog.prompt.actions.count {
                button.keyEquivalent = "\u{1b}"
            } else {
                button.keyEquivalent = index == 0 && dialog.askedFor ? "\r" : ""
            }
        }
        // A sheet would otherwise refuse Quit, logout and Sparkle's relaunch.
        alert.window.preventsApplicationTerminationWhenModal = false
        shown = Shown(id: dialog.id, alert: alert, actions: dialog.prompt.actions, parent: parent)
        if let parent {
            NotificationCenter.default.addObserver(self, selector: #selector(parentWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: parent)
        }
        screen.show(alert.window, parent)
    }

    private func dismiss() {
        guard let shown else { return }
        self.shown = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        screen.hide(shown.alert.window, shown.parent)
    }

    /// The task holds the button, so a later dialog's button cannot take its identity.
    @objc nonisolated private func pressed(_ sender: NSButton) {
        Task { @MainActor [weak self] in self?.answer(sender) }
    }

    private func answer(_ button: NSButton) {
        guard let shown, let index = shown.alert.buttons.firstIndex(where: { $0 === button }) else { return }
        // The button after the last action is Cancel.
        let action = shown.actions.indices.contains(index) ? shown.actions[index] : nil
        let send = presenter.answer(shown.id, action, latest: latest(), windowVisible: visibleWindow != nil)
        sync()
        if let send { perform(send) }
    }

    /// Not an exhaustive switch: `RootPrompt` may gain actions.
    private func perform(_ action: RootPrompt.Action) {
        if case .confirm(let confirmation) = action {
            actions.confirm(confirmation)
        } else if action == .chooseAnotherFolder || action == .chooseFolder {
            actions.chooseFolder()
        } else if action == .signInWithOriginalAccount {
            actions.signInWithOriginalAccount()
        } else {
            actions.other(action)
        }
    }

    @objc nonisolated private func parentWillClose(_ notification: Notification) {
        let window = (notification.object as AnyObject?).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            guard let self, let shown = self.shown, let parent = shown.parent, ObjectIdentifier(parent) == window else { return }
            self.presenter.closed(shown.id)
            self.sync()
        }
    }
}
