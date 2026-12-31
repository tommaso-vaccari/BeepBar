import AppKit
import SwiftUI
import BeepbarCore

/// Shows the menu bar panel (`MenuPanelView`) under the status item and carries its clicks to
/// the controller (wave 4, issue #347).
///
/// Isolation, the rule of issues #30 and #31 applied to the panel:
/// - It is reached only from inside `StatusItemController`'s `Task { @MainActor in … }` hops,
///   never directly from an AppKit callback.
/// - Every closure AppKit calls (event monitors, the resign-key observer) and the view's
///   `dispatch` are built in the `nonisolated static` factories below: they read no main-actor
///   state and only hop with `Task { @MainActor in … }`. A closure written inline here would
///   inherit the main actor and make AppKit's call verify the executor, the check that crashed.
///   Never replace a hop with `DispatchQueue.main.async`, `MainActor.assumeIsolated`,
///   `RunLoop.main.perform` or `perform(_:with:afterDelay:)`.
/// - Opening reads `menuBarSnapshot.panel`, already built on the main actor: no network, disk or
///   database work (AGENTS.md, «Instant when touched»).
@MainActor final class MenuPanelController {
    private let authentication: WeBeepAuthenticationController
    private var panel: MenuPanelWindow?
    private var host: NSHostingView<MenuPanelView>?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    /// Opening / closing motion state read by the view. Bumped on every opening and closing so a
    /// stale delayed step (end of the entrance, end of the close) never acts on a newer state.
    private let presentation = MenuPanelPresentation()
    private var motionToken = 0
    private var tourOwnsPanel = false
    /// Where the icon was when the panel opened. The status item widens and narrows with the study timer
    /// (#951), and a resize under an open panel must not follow it sideways.
    private var openingAnchor: NSRect?
    /// The status item's button, set once by `StatusItemController`: the panel hangs under it.
    weak var button: NSStatusBarButton?
    private lazy var dispatch: @Sendable (MenuPanelAction) -> Void = Self.makeDispatcher { [weak self] action in
        self?.handle(action)
    }

    init(authentication: WeBeepAuthenticationController) {
        self.authentication = authentication
    }

    var isShown: Bool { panel?.isVisible == true }

    /// Uptime of the last close caused by the outside-click monitors, the resign-key observer or
    /// Esc (not by the status item's own toggle). See `toggleDecision`.
    private var lastOutsideDismissal: TimeInterval?

    /// What a status item click does. Geometry alone (button frame in the monitors) is not enough:
    /// if any dismissal path closes the panel on the same mouse-down before this click's hop runs,
    /// the click would see a closed (or closing) panel and reopen it, so the icon never seemed
    /// to close it. A click right after such a dismissal is therefore the click that caused it
    /// and must not reopen.
    enum ToggleDecision: Equatable { case open, close, ignore }

    /// Window within which a status item click is attributed to a dismissal that just happened.
    nonisolated static let outsideDismissalWindow: TimeInterval = 0.35

    nonisolated static func toggleDecision(isShown: Bool, closing: Bool, sinceOutsideDismissal: TimeInterval?) -> ToggleDecision {
        if isShown, !closing { return .close }
        if let since = sinceOutsideDismissal, since >= 0, since < outsideDismissalWindow { return .ignore }
        return .open
    }

    /// The status item's click: opens the panel, or closes it when it is open.
    func toggle() {
        let since = lastOutsideDismissal.map { ProcessInfo.processInfo.systemUptime - $0 }
        switch Self.toggleDecision(isShown: isShown, closing: presentation.closing, sinceOutsideDismissal: since) {
        case .close: close()
        case .open: show()
        case .ignore: break
        }
    }

    /// Close requested by a monitor or the resign observer: remembers when, for `toggleDecision`.
    func closeFromOutside() {
        guard isShown, !presentation.closing else { return }
        lastOutsideDismissal = ProcessInfo.processInfo.systemUptime
        close()
    }

    /// The guiding Tour presents the actual status panel without starting a browser warm-up,
    /// taking keyboard focus or dismissing it on clicks in the Tour card. Only the Tour's own
    /// opening belongs to it; a panel already open by the user retains its normal lifecycle.
    func showForTour() {
        guard !isShown || presentation.closing else { return }
        show(demonstration: true)
    }

    func closeForTour() {
        guard tourOwnsPanel else { return }
        close()
    }

    var tourFrame: CGRect? { isShown ? panel?.frame : nil }

    func show() { show(demonstration: false) }

    private func show(demonstration: Bool) {
        tourOwnsPanel = demonstration
        // Rebuilt from memory so «alle 10:42» and «riprovo alle» are current at every opening.
        authentication.refreshMenuPanel()
        // Opening the panel predicts a Play from it: warm the Recordings browser (a no-op when the
        // feature is off or there is no saved session; see `RecordingsController.warmUp`).
        if !demonstration { authentication.recordingsIfCreated?.warmUp(.menuOpened) }
        let snapshot = authentication.menuBarSnapshot.panel
        let existingPanel = panel
        let wasVisible = existingPanel?.isVisible == true && !presentation.closing
        motionToken += 1
        let token = motionToken
        if !wasVisible { presentation.open() }
        let panel: MenuPanelWindow
        if let existingPanel {
            panel = existingPanel
            host?.rootView = makeView(snapshot)
        } else {
            panel = makePanel(snapshot)
        }
        if !wasVisible { openingAnchor = Self.buttonFrame(button) }
        resize(panel, anchoredTo: button)
        if !wasVisible { animateOpening(panel) }
        panel.ignoresMouseEvents = demonstration
        panel.orderFrontRegardless()
        if !demonstration { panel.makeKey() }
        if !wasVisible {
            // The entrance window closes after the last stagger (about 0.8 s), so cards that
            // scroll in later do not animate.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                if self?.motionToken == token { self?.presentation.endEntrance() }
            }
        }
        button?.highlight(true)
        keepButtonHighlightedAfterClick(token: token)
        authentication.isMenuPanelShown = true
        if demonstration { removeMonitors() } else { installMonitors(panel: panel, button: button) }
    }

    /// Keeps the status item's selected «halo» while the panel is open, as system menu bar items do
    /// (owner, #335). The click arrives on mouse-down (`sendAction(on:)`), so `show()` runs while
    /// the button is still tracking; when the mouse goes up the button cell clears its own
    /// highlight and the halo vanished. This waits, only while a button is held (bounded to ~3 s,
    /// nothing runs at rest), and re-applies the highlight if this same opening is still shown.
    private func keepButtonHighlightedAfterClick(token: Int) {
        guard NSEvent.pressedMouseButtons != 0 else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<180 where NSEvent.pressedMouseButtons != 0 {
                try? await Task.sleep(for: .milliseconds(16))
            }
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, self.motionToken == token, self.isShown, !self.presentation.closing else { return }
            self.button?.highlight(true)
        }
    }

    func close() {
        guard let panel, panel.isVisible, !presentation.closing else { return }
        // State and monitors change at once; only the window's removal waits for `bb-panel-out`
        // (0.14 s), so a click that follows already sees a closed panel.
        tourOwnsPanel = false
        removeMonitors()
        button?.highlight(false)
        authentication.isMenuPanelShown = false
        authentication.clearMenuPanelUndo()
        motionToken += 1
        let token = motionToken
        if Self.reduceMotion {
            panel.orderOut(nil)
            presentation.finishClose()
            return
        }
        presentation.beginClose()
        var frame = panel.frame
        frame.origin.y += 4
        NSAnimationContext.runAnimationGroup { context in
            context.duration = BeepbarStyle.Motion.panelOutDuration
            context.timingFunction = BeepbarStyle.Motion.Curve.easeIn.mediaTimingFunction
            panel.animator().alphaValue = 0
            panel.animator().setFrame(frame, display: true)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.motionToken == token else { return }
            self.panel?.orderOut(nil)
            self.panel?.alphaValue = 1
            self.presentation.finishClose()
        }
    }

    /// Whether the user asked for less motion; the panel then appears and disappears with no
    /// scale or slide.
    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `bb-panel`: the window fades in over 0.28 s while sliding down 6 pt into place (the scale is
    /// the view's, `PanelOpenEffect`). Reduce Motion keeps only a short fade.
    private func animateOpening(_ panel: MenuPanelWindow) {
        panel.alphaValue = 0
        let final = panel.frame
        if !Self.reduceMotion { panel.setFrame(final.offsetBy(dx: 0, dy: 6), display: false) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.reduceMotion ? 0 : BeepbarStyle.Motion.panelInDuration
            context.timingFunction = BeepbarStyle.Motion.Curve.ease.mediaTimingFunction
            panel.animator().alphaValue = 1
            if !Self.reduceMotion { panel.animator().setFrame(final, display: true) }
        }
    }

    private func makeView(_ snapshot: MenuPanelSnapshot) -> MenuPanelView {
        MenuPanelView(snapshot: snapshot, dispatch: dispatch, maxCardsHeight: maxCardsHeight(for: button, banner: snapshot.banner != nil), artwork: authentication.courseArtwork, presentation: presentation,
                      studyTimer: StudyTimerView(model: authentication.studyTimer, dispatch: StudyTimerModel.makeDispatcher(authentication.studyTimer), collapsible: true),
                      onResize: Self.makeResize(self))
    }

    /// The view's height changed by itself (the study timer's section).
    nonisolated static func makeResize(_ controller: MenuPanelController) -> @Sendable () -> Void {
        { [weak controller] in
            Task { @MainActor in
                guard let controller, let panel = controller.panel, panel.isVisible, !controller.presentation.closing else { return }
                controller.resize(panel, anchoredTo: controller.button)
            }
        }
    }

    /// A new snapshot while the panel is open (`onMenuPanelChange`): the view is replaced, never
    /// observed, and the panel keeps its top edge under the icon.
    func update(_ snapshot: MenuPanelSnapshot) {
        guard let panel, panel.isVisible, !presentation.closing else { return }
        host?.rootView = makeView(snapshot)
        resize(panel, anchoredTo: button)
    }

    // MARK: Actions

    /// One click, on the main actor after the dispatcher's hop.
    private func handle(_ action: MenuPanelAction) {
        if Self.closesPanel(action) { close() }
        Self.perform(action, authentication: authentication)
    }

    /// Whether `action` leaves the panel (opens a window, plays, quits). Sync, Stop, the layout
    /// switch and «In aula» / «Annulla» keep it open, so their effect shows in place.
    nonisolated static func closesPanel(_ action: MenuPanelAction) -> Bool {
        switch action {
        case .synchronize, .stopSync, .setLayout, .markAttended, .markRecordingDone, .undoAttended: false
        case .primary, .banner, .folderPrompt, .openCourse, .openCourseFiles, .openNews, .play, .signInPolimi, .openApp, .openFolder, .openSettings, .quit: true
        }
    }

    /// What each click does. Static so tests drive it with an isolated controller. The quit
    /// returns its task: it goes through `performMenuQuit` exactly like today's «Esci» (drain the
    /// sync first, then `terminate` with nothing pending; never a bare `NSApp.terminate`), and
    /// nothing is added to `prepareForTermination`.
    @discardableResult
    static func perform(_ action: MenuPanelAction, authentication: WeBeepAuthenticationController,
                        terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) -> Task<Void, Never>? {
        BeepbarLog.lifecycle.notice("Menu panel action selected")
        let window = ConfigurationWindowController.shared
        switch action {
        case .synchronize:
            if authentication.canSynchronize { authentication.synchronizeNow() }
        case .stopSync: authentication.cancelSynchronization()
        case .primary: authentication.performMenuBarAction()
        case .banner(let banner): authentication.performMenuPanelBanner(banner)
        case .openCourse(let id), .openCourseFiles(let id): window.show(authentication, route: .page(.course(id)))
        case .openNews: window.show(authentication, route: .page(.news))
        case .play(let target): authentication.playNextRecording(target)
        case .signInPolimi: authentication.performMenuPanelBanner(.signInPolimi)
        case .markAttended(let courseID, let key):
            if !authentication.markAttendedFromMenuPanel(courseID: courseID, key: key) {
                window.show(authentication, route: .page(.course(courseID)))
            }
        case .markRecordingDone(let courseID, let key, let recordingID):
            if !authentication.markRecordingDoneFromMenuPanel(courseID: courseID, key: key, recordingID: recordingID) {
                window.show(authentication, route: .page(.course(courseID)))
            }
        case .undoAttended(let courseID): authentication.undoAttendedFromMenuPanel(courseID: courseID)
        case .openApp: window.show(authentication)
        case .folderPrompt: authentication.openFolderPrompt()
        case .openFolder: if let root = authentication.rootURL { Finder.reveal(root) }
        case .openSettings: window.show(authentication, route: .settings(nil))
        case .quit: return Task { @MainActor in await authentication.performMenuQuit(terminate: terminate) }
        case .setLayout(let layout): authentication.setMenuPanelLayout(layout)
        }
        return nil
    }

    // MARK: Isolation-safe factories

    /// The view's `dispatch`: hops to the main actor and nothing else. `nonisolated` so the
    /// closure it returns has no isolation of its own (see the type's comment).
    nonisolated static func makeDispatcher(_ handler: @escaping @MainActor @Sendable (MenuPanelAction) -> Void) -> @Sendable (MenuPanelAction) -> Void {
        { action in Task { @MainActor in handler(action) } }
    }

    /// The local monitor: Esc in the panel closes it (and is consumed); a click in any other
    /// window of BeepBar except the status item's own (whose click toggles) closes it too.
    nonisolated static func makeLocalMonitor(panel: Int, button: Int, buttonFrame: NSRect? = nil, close: @escaping @Sendable () -> Void) -> (NSEvent) -> NSEvent? {
        { event in
            if event.type == .keyDown {
                if event.keyCode == 53, event.windowNumber == panel { close(); return nil }
                return event
            }
            // Some status-bar events arrive without the button's window number. The pushed
            // screen rect still identifies its mouse-down before the toggle hop runs.
            if event.windowNumber != panel, event.windowNumber != button,
               buttonFrame?.contains(NSEvent.mouseLocation) != true { close() }
            return event
        }
    }

    /// The global monitor: a click in another app closes the panel.
    nonisolated static func makeGlobalMonitor(buttonFrame: NSRect? = nil, close: @escaping @Sendable () -> Void) -> (NSEvent) -> Void {
        { _ in
            if buttonFrame?.contains(NSEvent.mouseLocation) == true { return }
            close()
        }
    }

    /// A status-button mouse-down can resign the panel before its target-action hop runs.
    /// Exclude that button using geometry pushed when opening, so only toggle owns this click
    /// (#335). Capture the pointer in the callback, before either asynchronous hop can run.
    nonisolated static func makeResignObserver(
        buttonFrame: NSRect? = nil,
        close: @escaping @Sendable () -> Void,
        mousePress: @escaping @Sendable () -> NSPoint? = {
            NSEvent.pressedMouseButtons & 0b11 != 0 ? NSEvent.mouseLocation : nil
        }
    ) -> @Sendable (Notification) -> Void {
        { _ in
            // A keyboard-driven focus change must still dismiss, even if the pointer was left
            // over the icon: only a press (target-action is sent on mouse-down) is excluded.
            if let buttonFrame, let point = mousePress(), buttonFrame.contains(point) { return }
            close()
        }
    }

    nonisolated static func makeClose(_ controller: MenuPanelController, motionToken: Int) -> @Sendable () -> Void {
        { [weak controller] in
            Task { @MainActor in
                guard let controller, controller.motionToken == motionToken else { return }
                controller.closeFromOutside()
            }
        }
    }

    // MARK: Window

    private func makePanel(_ snapshot: MenuPanelSnapshot) -> MenuPanelWindow {
        let panel = MenuPanelWindow(contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.panel.width, height: 200),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSHostingView(rootView: makeView(snapshot))
        host.sizingOptions = [.intrinsicContentSize]
        host.wantsLayer = true
        host.layer?.cornerRadius = PanelMetrics.panel.radius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        panel.contentView = host
        self.panel = panel
        self.host = host
        return panel
    }

    /// The compact panel reserves 284 pt for its header, two-line resume hero,
    /// label, footer, padding and four gaps, plus a 16 pt screen margin. A banner
    /// adds its 36 pt row and one 8 pt gap. The board's 440×516 is the canvas,
    /// not a fixed panel frame: short lists keep their intrinsic height.
    nonisolated static func cardsLimit(visibleHeight: CGFloat, banner: Bool) -> CGFloat {
        max(44, visibleHeight - 300 - (banner ? 44 : 0))
    }

    private func maxCardsHeight(for button: NSStatusBarButton?, banner: Bool) -> CGFloat {
        let screen = button?.window?.screen ?? NSScreen.main
        return Self.cardsLimit(visibleHeight: screen?.visibleFrame.height ?? 800, banner: banner)
    }

    private func resize(_ panel: MenuPanelWindow, anchoredTo button: NSStatusBarButton?) {
        guard let host else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let anchor = openingAnchor ?? Self.buttonFrame(button)
        let screen = (button?.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(Self.frame(size: size, anchor: anchor, screen: screen), display: true)
        panel.invalidateShadow()
    }

    private static func buttonFrame(_ button: NSStatusBarButton?) -> NSRect? {
        guard let button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// Where the panel goes: its top 6 pt under the icon, the icon 150 pt from the panel's right
    /// edge (the prototype's `transform-origin: calc(100% - 150px) 0`), kept inside the screen.
    nonisolated static func frame(size: NSSize, anchor: NSRect?, screen: NSRect) -> NSRect {
        let anchor = anchor ?? NSRect(x: screen.maxX - 160, y: screen.maxY, width: 24, height: 0)
        var x = anchor.midX - (size.width - 150)
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        let y = min(anchor.minY, screen.maxY) - 6 - size.height
        return NSRect(x: x, y: max(screen.minY, y), width: size.width, height: size.height)
    }

    private func installMonitors(panel: MenuPanelWindow, button: NSStatusBarButton?) {
        removeMonitors()
        let close = Self.makeClose(self, motionToken: motionToken)
        let buttonFrame = button.flatMap { button in
            button.window?.convertToScreen(button.convert(button.bounds, to: nil))
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                        handler: Self.makeLocalMonitor(panel: panel.windowNumber, button: button?.window?.windowNumber ?? -1, buttonFrame: buttonFrame, close: close)) {
            monitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: Self.makeGlobalMonitor(buttonFrame: buttonFrame, close: close)) {
            monitors.append(global)
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: nil,
                                                                using: Self.makeResignObserver(buttonFrame: buttonFrame, close: close)))
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }
}

/// The panel's window: borderless and non-activating, like a menu, but able to become key so
/// Esc and the keyboard reach its controls without bringing BeepBar's other windows forward.
// AppKit reads these getters directly, outside a main-actor hop (#347, #30).
final class MenuPanelWindow: NSPanel {
    nonisolated override var canBecomeKey: Bool { true }
    nonisolated override var canBecomeMain: Bool { false }
}
