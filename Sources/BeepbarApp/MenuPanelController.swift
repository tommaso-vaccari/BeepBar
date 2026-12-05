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
    /// The status item's button, set once by `StatusItemController`: the panel hangs under it.
    weak var button: NSStatusBarButton?
    private lazy var dispatch: @Sendable (MenuPanelAction) -> Void = Self.makeDispatcher { [weak self] action in
        self?.handle(action)
    }

    init(authentication: WeBeepAuthenticationController) {
        self.authentication = authentication
    }

    var isShown: Bool { panel?.isVisible == true }

    /// The status item's click: opens the panel, or closes it when it is open.
    func toggle() {
        if isShown { close() } else { show() }
    }

    func show() {
        // Rebuilt from memory so «alle 10:42» and «riprovo alle» are current at every opening.
        authentication.refreshMenuPanel()
        let snapshot = authentication.menuBarSnapshot.panel
        let panel = panel ?? makePanel()
        host?.rootView = MenuPanelView(snapshot: snapshot, dispatch: dispatch, maxCardsHeight: maxCardsHeight(for: button), artwork: authentication.courseArtwork)
        resize(panel, anchoredTo: button)
        panel.orderFrontRegardless()
        panel.makeKey()
        button?.highlight(true)
        authentication.isMenuPanelShown = true
        installMonitors(panel: panel, button: button)
    }

    func close() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        removeMonitors()
        button?.highlight(false)
        authentication.isMenuPanelShown = false
        authentication.clearMenuPanelUndo()
    }

    /// A new snapshot while the panel is open (`onMenuPanelChange`): the view is replaced, never
    /// observed, and the panel keeps its top edge under the icon.
    func update(_ snapshot: MenuPanelSnapshot) {
        guard let panel, panel.isVisible else { return }
        host?.rootView = MenuPanelView(snapshot: snapshot, dispatch: dispatch, maxCardsHeight: maxCardsHeight(for: button), artwork: authentication.courseArtwork)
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
        case .synchronize, .stopSync, .setLayout, .markAttended, .undoAttended: false
        case .primary, .banner, .openCourse, .openCourseFiles, .play, .signInPolimi, .openApp, .openFolder, .openSettings, .quit: true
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
        case .play(let target): authentication.playNextRecording(target)
        case .signInPolimi: authentication.performMenuPanelBanner(.signInPolimi)
        case .markAttended(let courseID, let key):
            if !authentication.markAttendedFromMenuPanel(courseID: courseID, key: key) {
                window.show(authentication, route: .page(.course(courseID)))
            }
        case .undoAttended(let courseID): authentication.undoAttendedFromMenuPanel(courseID: courseID)
        case .openApp: window.show(authentication)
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
    nonisolated static func makeLocalMonitor(panel: Int, button: Int, close: @escaping @Sendable () -> Void) -> (NSEvent) -> NSEvent? {
        { event in
            if event.type == .keyDown {
                if event.keyCode == 53, event.windowNumber == panel { close(); return nil }
                return event
            }
            if event.windowNumber != panel, event.windowNumber != button { close() }
            return event
        }
    }

    /// The global monitor: a click in another app closes the panel.
    nonisolated static func makeGlobalMonitor(close: @escaping @Sendable () -> Void) -> (NSEvent) -> Void {
        { _ in close() }
    }

    nonisolated static func makeResignObserver(close: @escaping @Sendable () -> Void) -> @Sendable (Notification) -> Void {
        { _ in close() }
    }

    nonisolated static func makeClose(_ controller: MenuPanelController) -> @Sendable () -> Void {
        { [weak controller] in Task { @MainActor in controller?.close() } }
    }

    // MARK: Window

    private func makePanel() -> MenuPanelWindow {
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
        let host = NSHostingView(rootView: MenuPanelView(snapshot: authentication.menuBarSnapshot.panel, dispatch: dispatch, artwork: authentication.courseArtwork))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        self.panel = panel
        self.host = host
        return panel
    }

    /// The cards' scroll limit: what the screen leaves under the menu bar after the header, the
    /// label row and the footer (about 180 pt) and a margin.
    private func maxCardsHeight(for button: NSStatusBarButton?) -> CGFloat {
        let screen = button?.window?.screen ?? NSScreen.main
        return max(200, (screen?.visibleFrame.height ?? 800) - 240)
    }

    private func resize(_ panel: MenuPanelWindow, anchoredTo button: NSStatusBarButton?) {
        guard let host else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let anchor = button.flatMap { button in button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) } }
        let screen = (button?.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(Self.frame(size: size, anchor: anchor, screen: screen), display: true)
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
        let close = Self.makeClose(self)
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                        handler: Self.makeLocalMonitor(panel: panel.windowNumber, button: button?.window?.windowNumber ?? -1, close: close)) {
            monitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: Self.makeGlobalMonitor(close: close)) {
            monitors.append(global)
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: nil,
                                                                using: Self.makeResignObserver(close: close)))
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
