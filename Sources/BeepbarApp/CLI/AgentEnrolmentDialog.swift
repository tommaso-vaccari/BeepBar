import AppKit
import BeepbarCore
import BeepbarEngine
import os

/// The native dialog that asks the user to confirm an enrolment an agent requested (#602): a sheet on
/// the main window when it is visible, otherwise an alert of its own, like the folder prompt.
///
/// Only a press on its confirm button confirms, and that button never has a key. It stays disabled for
/// one second after the dialog appears, and again whenever its window becomes key or the app active, so
/// that a click already on its way cannot enrol; Cancel is always live. Cancel, Escape and
/// closing the window under the sheet refuse; a request the engine withdraws (ten minutes, account,
/// site or "Allow agents" changed) closes it unanswered.
///
/// Never `runModal` and no completion handler: the buttons target this object (issue #30).
@MainActor final class AgentEnrolmentDialog: NSObject, NSTextFieldDelegate {
    /// The engine's side of the confirmation. `confirm` and `deny` are reachable from nowhere else.
    struct Requests {
        var pending: @MainActor () async -> AgentCLIPendingEnrolment?
        var confirm: @MainActor (_ id: UUID, _ key: String?) async -> Void
        var deny: @MainActor (_ id: UUID) async -> Void
    }

    private struct Shown {
        let request: AgentCLIPendingEnrolment
        let alert: NSAlert
        let key: NSSecureTextField?
        /// `nil` for an alert of its own.
        let parent: NSWindow?
    }

    private let requests: Requests
    private let mainWindow: @MainActor () -> NSWindow?
    private let language: @MainActor () -> AppLanguage
    private let activate: @MainActor () -> Void
    private let screen: RootPromptDialog.Screen
    private let sleep: @Sendable (Duration) async throws -> Void
    private var shown: Shown?
    /// Counted as AppKit posts, without a hop: the click that activated the window comes right after.
    private nonisolated let activations = OSAllocatedUnfairLock(initialState: 0)
    /// The activation the confirm button has waited its second after.
    private var armedFor: Int?
    /// The second under way.
    private(set) var arming: Task<Void, Never>?
    /// Answered here: the engine may still report it until it has heard.
    private var answered: UUID?
    /// Only the newest `refresh` may change the screen.
    private var refreshes = 0
    /// The answer on its way to the engine.
    private(set) var answering: Task<Void, Never>?

    init(
        requests: Requests,
        mainWindow: @escaping @MainActor () -> NSWindow?,
        language: @escaping @MainActor () -> AppLanguage = { AppLanguage.current },
        activate: @escaping @MainActor () -> Void = { NSApp.activate() },
        screen: RootPromptDialog.Screen = .system,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.requests = requests
        self.mainWindow = mainWindow
        self.language = language
        self.activate = activate
        self.screen = screen
        self.sleep = sleep
        super.init()
    }

#if DEBUG
    var alertForTesting: NSAlert? { shown?.alert }
    var keyFieldForTesting: NSSecureTextField? { shown?.key }
#endif

    /// Makes the screen match what the engine asks for now.
    func refresh() async {
        refreshes += 1
        let turn = refreshes
        let pending = await requests.pending()
        guard turn == refreshes, pending?.id != shown?.request.id else { return }
        dismiss()
        if let pending, pending.id != answered { show(pending) }
    }

    private func show(_ request: AgentCLIPendingEnrolment) {
        let language = language()
        func text(_ italian: String, _ english: String) -> String { BilingualText(italian, english).text(for: language) }
        // Names are written by others on the site: shown as plain text, and bounded.
        let name = String(request.courseName.prefix(200))
        let site = MoodleSite.site(id: request.siteID)
        let alert = NSAlert()
        alert.messageText = text("Iscriverti a “\(name)”?", "Enrol in “\(name)”?")
        var lines = [
            text("Lo ha chiesto un agente dal terminale.", "An agent asked for this from the terminal."),
            text("Sito: \(site.platformName) (\(site.displayName))", "Site: \(site.platformName) (\(site.displayName))"),
        ]
        if !request.teachers.isEmpty {
            let teachers = String(request.teachers.prefix(5).joined(separator: ", ").prefix(200))
            lines.append(text("Docenti: \(teachers)", "Teachers: \(teachers)"))
        }
        if request.onSite {
            lines.append(text(
                "BeepBar aprirà la pagina di iscrizione nel browser: completi tu l’iscrizione sul sito.",
                "BeepBar will open the enrolment page in your browser: you finish enrolling on the site."))
        }
        lines.append(text(
            "Il tuo nome comparirà tra i partecipanti del corso. BeepBar non può annullare l’iscrizione.",
            "Your name will appear among the course participants. BeepBar cannot undo the enrolment."))
        alert.informativeText = lines.joined(separator: "\n\n")
        let confirm = alert.addButton(withTitle: request.onSite
            ? text("Apri la pagina", "Open the page") : text("Iscrivimi", "Enrol"))
        let cancel = alert.addButton(withTitle: text("Annulla", "Cancel"))
        var key: NSSecureTextField?
        if request.keyRequired {
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.placeholderString = text("Chiave di iscrizione", "Enrolment key")
            field.delegate = self
            alert.accessoryView = field
            key = field
        }
        // `layout` first: it assigns the default key equivalents that are replaced below.
        alert.layout()
        for button in alert.buttons {
            button.target = self
            button.action = #selector(pressed(_:))
        }
        confirm.keyEquivalent = ""
        confirm.isEnabled = false
        cancel.keyEquivalent = "\u{1b}"
        // A sheet would otherwise refuse Quit, logout and Sparkle's relaunch.
        alert.window.preventsApplicationTerminationWhenModal = false

        var parent = mainWindow()
        // A window that is out of sight, or busy with another sheet, would hide the question.
        if let window = parent, !window.isVisible || window.isMiniaturized || window.attachedSheet != nil { parent = nil }
        shown = Shown(request: request, alert: alert, key: key, parent: parent)
        if let parent {
            NotificationCenter.default.addObserver(
                self, selector: #selector(parentWillClose(_:)), name: NSWindow.willCloseNotification, object: parent)
        } else {
            // Asked while the user is in a terminal: it must not open behind it.
            alert.window.level = .floating
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(activated(_:)), name: NSWindow.didBecomeKeyNotification, object: alert.window)
        NotificationCenter.default.addObserver(
            self, selector: #selector(activated(_:)), name: NSApplication.didBecomeActiveNotification, object: nil)
        activate()
        screen.show(alert.window, parent)
        arm()
    }

    private func arm() {
        guard shown != nil else { return }
        armedFor = nil
        arming?.cancel()
        let activation = activations.withLock { $0 }
        updateConfirm()
        let sleep = sleep
        arming = Task { [weak self] in
            do { try await sleep(.seconds(1)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.armedFor = activation
            self.updateConfirm()
        }
    }

    private var isArmed: Bool { armedFor == activations.withLock { $0 } }

    private func updateConfirm() {
        guard let shown else { return }
        shown.alert.buttons.first?.isEnabled = isArmed && shown.key?.stringValue.isEmpty != true
    }

    private func dismiss() {
        guard let shown else { return }
        self.shown = nil
        shown.key?.stringValue = ""
        arming?.cancel()
        armedFor = nil
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        screen.hide(shown.alert.window, shown.parent)
    }

    /// Takes the dialog down and tells the engine, once.
    private func answer(confirmed: Bool) {
        guard let shown, !confirmed || isArmed else { return }
        let key = shown.key?.stringValue
        if confirmed, shown.request.keyRequired, key?.isEmpty != false { return }
        let id = shown.request.id
        answered = id
        dismiss()
        let requests = requests
        answering = Task { [weak self] in
            if confirmed { await requests.confirm(id, key) } else { await requests.deny(id) }
            await self?.refresh()
        }
    }

    nonisolated func controlTextDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.updateConfirm() }
    }

    @objc nonisolated private func activated(_ notification: Notification) {
        activations.withLock { $0 += 1 }
        Task { @MainActor [weak self] in self?.arm() }
    }

    /// The task holds the button, so a later dialog's button cannot take its identity.
    @objc nonisolated private func pressed(_ sender: NSButton) {
        Task { @MainActor [weak self] in
            guard let self, let index = self.shown?.alert.buttons.firstIndex(where: { $0 === sender }) else { return }
            self.answer(confirmed: index == 0)
        }
    }

    @objc nonisolated private func parentWillClose(_ notification: Notification) {
        let window = (notification.object as AnyObject?).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            guard let self, let parent = self.shown?.parent, ObjectIdentifier(parent) == window else { return }
            self.answer(confirmed: false)
        }
    }
}
