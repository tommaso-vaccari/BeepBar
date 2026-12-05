import AppKit
import BeepbarCore
import Combine
import SwiftUI
import UserNotifications
import os

enum BeepbarLog {
    static let lifecycle = Logger(subsystem: "io.github.tvaccari.beepbar", category: "lifecycle")
    static let scheduler = Logger(subsystem: "io.github.tvaccari.beepbar", category: "scheduler")
    static let sync = Logger(subsystem: "io.github.tvaccari.beepbar", category: "sync")
}

#if !UI_PERFORMANCE_HARNESS
@main
enum BeepbarEntryPoint {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        let command = URL(fileURLWithPath: arguments[0]).lastPathComponent
        if arguments.dropFirst().first == "--cli" {
            exit(TerminalClient.run(arguments: Array(arguments.dropFirst(2))))
        }
        if command == "beepbar" || arguments.dropFirst().first.map(TerminalCommand.names.contains) == true {
            exit(TerminalClient.run(arguments: Array(arguments.dropFirst())))
        }
        BeepbarApp.main()
    }
}

struct BeepbarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // No window-bearing scene: the status item and its menu are owned and driven
        // entirely by AppKit (see StatusItemController) to avoid the SwiftUI MenuBarExtra
        // Button→AppKit bridging path that crashed with SIGBUS in ButtonAction.callAsFunction()
        // when @Published state mutated during menu tracking (issue #30). `Settings` is the
        // lightest scene that satisfies `App`'s requirement without creating any UI on launch.
        Settings { EmptyView() }
            // The app menus of the new UI (issue #337), drawn from `ShellMenuCatalog`. They
            // replace this scene's own "Settings…" item, which would open its empty window:
            // Settings is its own AppKit window (`SettingsWindowController`). Every item only
            // hops to the main actor and hands its command to `ShellCommandCenter` (issue #30).
            .commands { BeepbarCommands(center: ShellCommandCenter.shared) }
    }
}

#endif

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    // Owned here, not by the SwiftUI App struct: for a window-less scene, SwiftUI doesn't
    // guarantee `body` runs before applicationDidFinishLaunching, so a reference handed over
    // from `body` can still be nil when this fires. AppKit does guarantee the delegate itself
    // is fully constructed and assigned before that call, so creating the controller here
    // removes the race entirely.
    let authentication = WeBeepAuthenticationController()
    private var statusItemController: StatusItemController?
    private var terminalServer: TerminalServer?
    /// Kept here because `UNUserNotificationCenter.delegate` is weak.
    private lazy var notificationResponder = NotificationResponder { [weak self] destination in
        guard let self else { return }
        ConfigurationWindowController.shared.show(self.authentication, route: ShellRoute(destination))
    }

    /// Set before launch finishes so a click on a notification that launched BeepBar is delivered.
    /// Not in a UI preview, which must not touch the installed app's notifications.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !PreviewMode.isActive else { return }
        // `UNUserNotificationCenter.current()` asserts when the process is not a proper app bundle
        // (e.g. the isolated UI harness binary); the real app always has both.
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current().delegate = notificationResponder
    }
    private var terminationPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        BeepbarLog.lifecycle.notice("Application launched version=\(version, privacy: .public) build=\(build, privacy: .public)")
        if !PreviewMode.isActive { SettingsAppearance.apply() }
        _ = UpdaterController.shared
        // Once per launch, before anything else: clears the preferences the removed telemetry left
        // behind (#239). A no-op, with no write, once they are gone.
        if !PreviewMode.isActive { LegacyTelemetryCleanup.removeLeftovers(from: .standard) }
        // Once per install: on by default, never re-applied after the user turns it off.
        Task {
            await LaunchAtLoginController.shared.applyDefaultOnLaunch()
        }
        statusItemController = StatusItemController(authentication: authentication)
        ShellCommandCenter.shared.attach(authentication)
        if !PreviewMode.isActive {
            terminalServer = TerminalServer { [weak self] arguments in
                guard let self, !self.terminationPending else {
                    return TerminalOutput.error("shutting_down", tr("Attendi la chiusura di BeepBar e riprova.", "Wait for BeepBar to quit and retry."))
                }
                return await self.authentication.terminalResponse(arguments)
            }
        }
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-preview") {
            // The new visual system's gallery (issue #336): literal sample data, no account or store.
            if ProcessInfo.processInfo.arguments.contains("--style-gallery") {
                StyleGalleryWindow.show()
                return
            }
            if MenuPanelPreview.start(authentication) { return }
            if ShellPreview.start(authentication) { return }
            ConfigurationWindowController.shared.show(authentication, route: ProcessInfo.processInfo.arguments.contains("--watchlist-preview") ? .recordings : .page(.home))
            return
        }
#endif
        guard authentication.needsOnboarding, !CommandLine.arguments.contains("--terminal-launch") else { return }
        ConfigurationWindowController.shared.show(authentication)
    }

    /// Reopening from the Dock/Finder must return to unfinished setup even after its window
    /// was closed and disposed. Read the live gate only after the AppKit-to-main-actor hop.
    nonisolated func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor [weak self] in
            guard let self, !PreviewMode.isActive, self.authentication.needsOnboarding else { return }
            ConfigurationWindowController.shared.show(self.authentication)
        }
        return true
    }

    /// Two ways in. A quit from outside (Sparkle's installer, logout, the Dock, `osascript`) arrives
    /// here first and may wait for a sync with `.terminateLater`: AppKit keeps running main-actor
    /// work during that wait. "Esci" arrives here only after `prepareForMenuQuit()` has already
    /// wound everything down, and must get `.terminateNow`: `.terminateLater` on that path hangs
    /// BeepBar for good (see `prepareForMenuQuit()` and `scripts/quit-probe`). The answer comes
    /// from `terminationReply`, which pins that rule.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let menuQuitDrained = authentication.menuQuitDrained
        let pendingSync = menuQuitDrained ? nil : authentication.prepareForTermination()
        let reply = WeBeepAuthenticationController.terminationReply(menuQuitDrained: menuQuitDrained, hasPendingSync: pendingSync != nil)
        guard reply == .terminateLater, let syncTask = pendingSync else {
            BeepbarLog.lifecycle.notice("Termination accepted immediately menuQuit=\(menuQuitDrained, privacy: .public)")
            return .terminateNow
        }
        guard !terminationPending else { return .terminateLater }
        BeepbarLog.lifecycle.notice("Termination waiting for active synchronization")
        terminationPending = true
        Task { [weak self] in
            await syncTask.value
            self?.finishTermination()
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.finishTermination()
        }
        return .terminateLater
    }

    private func finishTermination() {
        guard terminationPending else { return }
        terminationPending = false
        BeepbarLog.lifecycle.notice("Termination accepted after synchronization shutdown")
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}

/// Hand-built NSStatusItem/NSMenu replacement for the old SwiftUI `MenuBarExtra`.
/// Menu items are discarded and rebuilt from scratch in `menuNeedsUpdate(_:)` right before
/// each time the menu opens, instead of being bound to `@Published` state via SwiftUI.
///
/// Deliberately NOT `@MainActor`, and deliberately never calls into any `@MainActor`-isolated
/// member of `authentication` synchronously. AppKit invokes `NSMenuDelegate`/target-action
/// methods via Objective-C dispatch, and bridging that into `@MainActor`-isolated Swift code
/// (whether through a compiler-synthesized `@objc` thunk or an explicit `MainActor.assumeIsolated`)
/// makes the Swift runtime dynamically re-verify "is this actually the main executor?"
/// (`swift_task_isCurrentExecutorWithFlagsImpl` → `swift_getObjectType`). On this OS build that
/// verification itself crashes with SIGBUS at a fixed address inside `libswiftCore.dylib` — the
/// same instruction, same address, in five separate app builds, both before and after #31's
/// MenuBarExtra→NSStatusItem rewrite (`ButtonAction.callAsFunction()` pre-#31,
/// `menuNeedsUpdate(_:)` post-#31), always on the first status-item interaction after the Mac
/// wakes from sleep. #31 relocated which `@objc` call site triggered the check; it didn't remove
/// the check, so the crash reappeared. The delegate requirement itself is `@MainActor` in the
/// AppKit SDK, so its implementation must be explicitly `nonisolated`; otherwise its generated
/// Objective-C thunk performs the crashing check before the method body can read the snapshot.
/// The method reads only `authentication`'s `nonisolated(unsafe) menuBarSnapshot` — see its doc
/// comment — and the action methods hand off to the main actor via `Task`.
///
/// Since wave 4 (issue #347) a left click opens the SwiftUI panel (`MenuPanelController`) and the
/// icon is the «Tocco» mortarboard (`MenuBarIcon`). Today's menu is kept whole as the secondary
/// menu (right click or Control-click): same items, same `build(from:)`, same actions and hops.
/// The click handler `statusItemClicked(_:)` follows the same rule as the menu: `nonisolated`,
/// it reads only `NSEvent`'s class state, and reaches the panel only through
/// `Task { @MainActor in … }`.
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let authentication: WeBeepAuthenticationController
    /// The panel, `@MainActor` (so `Sendable`): the click handler only hands it to a hop.
    private let panel: MenuPanelController
    /// Today's menu, shown on a secondary click. Not `statusItem.menu`: a status item with a menu
    /// never sends its action, and the action is what opens the panel.
    private let secondaryMenu = NSMenu()
    /// Owned here so it outlives `init`; touched only on the main actor.
    private var iconAnimator: MenuBarIconAnimator?

    @MainActor init(authentication: WeBeepAuthenticationController) {
        self.authentication = authentication
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        panel = MenuPanelController(authentication: authentication)
        super.init()
        iconAnimator = MenuBarIconAnimator(button: statusItem.button)
        Self.setIcon(authentication.menuBarSnapshot, animated: false, animator: iconAnimator, on: statusItem)
        // Updates arrive from the main actor (see `onMenuBarIconChange`), never from an AppKit
        // callback into this class.
        // `authentication` owns this closure, so it is captured weakly (the snapshot is read on the
        // main actor, in the same turn that pushed the change).
        authentication.onMenuBarIconChange = { [weak authentication, statusItem, iconAnimator] _, _ in
            guard let authentication else { return }
            Self.setIcon(authentication.menuBarSnapshot, animated: true, animator: iconAnimator, on: statusItem)
        }
        authentication.onMenuPanelChange = { [panel] snapshot in panel.update(snapshot) }
#if !UI_PERFORMANCE_HARNESS
        secondaryMenu.delegate = self
        panel.button = statusItem.button
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked(_:))
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
#endif
        PerformanceTrace.shared.event("ui.iconReady", category: .ui)
    }

    /// Shows the snapshot's «Tocco» look through the animator (fill, fades and the finished-sync
    /// pulse; see `MenuBarIconAnimator`); the label is what VoiceOver and the tooltip say
    /// («BeepBar · sincronizzazione 40%»), so the state is never only a drawing.
    @MainActor private static func setIcon(_ snapshot: MenuBarSnapshot, animated: Bool, animator: MenuBarIconAnimator?, on statusItem: NSStatusItem) {
        animator?.apply(snapshot.iconState, fill: snapshot.iconFill, animated: animated)
        statusItem.button?.setAccessibilityLabel(snapshot.iconLabel)
        statusItem.button?.toolTip = snapshot.iconLabel
    }

    /// Whether a status item click asks for the secondary menu: the right button, or the left
    /// one with Control held, as everywhere in macOS. Pure, for tests.
    nonisolated static func isSecondaryClick(pressedButtons: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        pressedButtons & 0b10 != 0 || modifiers.contains(.control)
    }

    /// The status item's click. `nonisolated` for the reason in the type's comment. A secondary
    /// click pops today's menu up right here, synchronously: inside a main-actor hop the menu's
    /// tracking loop would run as a main-queue job and block every later hop until it closes.
    /// A primary click toggles the panel inside the `Task { @MainActor in … }` hop.
    @objc nonisolated func statusItemClicked(_ sender: Any?) {
        if Self.isSecondaryClick(pressedButtons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags) {
            BeepbarLog.lifecycle.notice("Menu bar secondary menu opened")
            secondaryMenu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        let panel = panel
        Task { @MainActor in panel.toggle() }
    }

    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        // Budget: 1 ms (AGENTS.md, Performance). The interval shows the build in Instruments.
        let trace = PerformanceTrace.shared.begin("ui.menuNeedsUpdate", category: .ui)
        defer { PerformanceTrace.shared.end("ui.menuNeedsUpdate", category: .ui, state: trace) }
        Self.build(from: authentication.menuBarSnapshot, into: menu, target: self)
    }

    /// The whole menu, from `snapshot` alone, replacing what `menu` held: status, detail, action,
    /// Open, separator, Quit. `nonisolated` and
    /// static for the same reason as `menuNeedsUpdate` (it runs inside that AppKit callback and
    /// must not touch main-actor state), and so tests can check the item order without a status
    /// item; `target` is nil there. The three actions keep their `Task { @MainActor in … }` hops.
    nonisolated static func build(from snapshot: MenuBarSnapshot, into menu: NSMenu, target: StatusItemController?) {
        menu.removeAllItems()

        let titleItem = NSMenuItem()
        titleItem.title = snapshot.title
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        let detailItem = NSMenuItem()
        detailItem.attributedTitle = NSAttributedString(
            string: snapshot.detail,
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]
        )
        detailItem.isEnabled = false
        menu.addItem(detailItem)

        let actionItem = NSMenuItem(title: snapshot.actionTitle, action: #selector(performAction), keyEquivalent: "")
        actionItem.target = target
        menu.addItem(actionItem)

        // Open sits right under the action (Sync now), not at the end of the menu.
        let openItem = NSMenuItem(title: snapshot.openTitle, action: #selector(openConfiguration), keyEquivalent: "")
        openItem.target = target
        menu.addItem(openItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: snapshot.quitTitle, action: #selector(quit), keyEquivalent: "")
        quitItem.target = target
        menu.addItem(quitItem)
    }

    /// Not called by `build` since issue #164: the icon popup shows no recordings section.
    /// Kept, with its tests, because the issue discussion proposes bringing the section back
    /// behind a Settings option; remove it together with `recordingLines` if that is dropped.
    ///
    /// The recordings section: nothing when `snapshot.recordingLines` is empty, otherwise a
    /// separator, the "Registrazioni" section header (`NSMenuItem.sectionHeader`, macOS 14, the
    /// deployment target) and one line per course. It reads the snapshot it is given and nothing
    /// else.
    /// - A line is clickable only when it has a target, which `recordingMenuLines` gives only with
    ///   a known account (owner) and a known next lecture that passes `validatedNext`. It gets
    ///   `target` (this `StatusItemController`, never `NSApp` or the account controller),
    ///   `playRecording(_:)`, the `RecordingMenuTarget` as `representedObject`, and the
    ///   "Riproduci: «…»" tooltip. Its only path to the main actor is that action's
    ///   `Task { @MainActor in … }` hop (issue #30).
    /// - A line without one (all done, no known or valid next, no account) stays grey:
    ///   disabled, no target, no action.
    /// Enabling relies on NSMenu's autoenabling (an item whose target answers its action is
    /// enabled, one without an action is not). `validateMenuItem(_:)` is deliberately not
    /// implemented: its protocol is `@MainActor`, a new AppKit-to-main-actor crossing.
    nonisolated static func addRecordingItems(from snapshot: MenuBarSnapshot, to menu: NSMenu, target: StatusItemController?) {
        guard !snapshot.recordingLines.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: snapshot.recordingsTitle))
        for line in snapshot.recordingLines {
            let item = NSMenuItem()
            item.title = line.title
            if let payload = line.target {
                item.target = target
                item.action = #selector(playRecording(_:))
                item.representedObject = payload
                item.toolTip = line.toolTip
            } else {
                item.isEnabled = false
            }
            menu.addItem(item)
        }
    }

    /// A click on a recordings line. `nonisolated` on purpose and kept minimal (a log line and the
    /// dispatch): it reads only the clicked item's `representedObject` (a plain `Sendable`
    /// value), no main-actor state, not even `menuBarSnapshot`, and hands it to
    /// `dispatchRecordingClick`, which hops. Never
    /// mark it `@MainActor` or point the item at a `@MainActor` method: AppKit's Objective-C call
    /// would then make the Swift runtime verify the executor, the check that crashed with SIGBUS
    /// after wake (issues #30, #31). `RecordingsMenuBarTests` calls it from a nonisolated
    /// context, so marking it `@MainActor` no longer compiles.
    @objc nonisolated func playRecording(_ sender: NSMenuItem) {
        BeepbarLog.lifecycle.notice("Menu recording line selected")
        Self.dispatchRecordingClick(sender.representedObject, to: authentication)
    }

    /// Hands a recordings click to the main actor: anything but a `RecordingMenuTarget` (or
    /// nothing) is ignored; the target is played by `playNextRecording` inside the
    /// `Task { @MainActor in … }` hop, the issue #30 fix, like the other actions. Reads no
    /// main-actor state. To change what a click does, change what runs inside the hop, never
    /// the hop itself (no `DispatchQueue.main.async`, `MainActor.assumeIsolated`,
    /// `RunLoop.main.perform`). Static so tests can prove the hop by behaviour without a status
    /// item.
    nonisolated static func dispatchRecordingClick(_ payload: Any?, to authentication: WeBeepAuthenticationController) {
        guard let target = payload as? RecordingMenuTarget else { return }
        Task { @MainActor in authentication.playNextRecording(target) }
    }

    @objc private func performAction() {
        BeepbarLog.lifecycle.notice("Menu primary action selected")
        let authentication = authentication
        Task { @MainActor in authentication.performMenuBarAction() }
    }

    @objc private func openConfiguration() {
        BeepbarLog.lifecycle.notice("Menu open selected")
        let authentication = authentication
        Task { @MainActor in ConfigurationWindowController.shared.show(authentication) }
    }

    /// "Esci". The `Task { @MainActor in … }` hop is the issue #30 fix: keep it exactly as it is.
    /// Inside it, the shutdown work comes first and `terminate` last, with nothing left pending.
    /// A bare `NSApp.terminate(nil)` here, while a sync is still winding down, hangs BeepBar for
    /// good (see `prepareForMenuQuit()`), and swapping the hop for `DispatchQueue.main.async`
    /// hangs the same way. Rerun `scripts/quit-probe` after touching anything on this path.
    @objc private func quit() {
        BeepbarLog.lifecycle.notice("Menu quit selected")
        let authentication = authentication
        Task { @MainActor in await authentication.performMenuQuit() }
    }
}

@MainActor final class ConfigurationWindowController: NSObject, NSWindowDelegate {
    static let shared = ConfigurationWindowController()
    private var window: NSWindow?
    private var presentation: Presentation?
    private var onboardingObservation: AnyCancellable?

    /// Closing is deliberately absent from this decision: an incomplete setup always reopens
    /// onboarding. Only the existing controller's completion flag admits the main shell.
    nonisolated enum Presentation: Equatable { case onboarding, main }
    nonisolated static func presentation(needsOnboarding: Bool) -> Presentation {
        needsOnboarding ? .onboarding : .main
    }

    private var appearanceTrace: OSSignpostIntervalState?
    /// The window's navigation. Read by `ShellCommandCenter` for the menus' context.
    let router = ShellRouter()
    /// The controller the window shows, to tell Recordings when the window is gone.
    private weak var authentication: WeBeepAuthenticationController?
    private let savesFrame: Bool

    /// Isolated lifecycle tests disable frame persistence so closing their synthetic main
    /// window cannot overwrite the installed app's remembered geometry.
    init(savesFrame: Bool = true) {
        self.savesFrame = savesFrame
        super.init()
    }

    private static let frameAutosaveName = "BeepbarConfigurationWindow"
    private static let savedFrameKey = "io.github.tvaccari.beepbar.main-window-frame.v1"

    /// Position Settings relative to the app window even while it is hidden or miniaturized.
    var settingsAnchor: (frame: NSRect?, visible: NSRect?) {
        let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        return (window?.isVisible == true && window?.isMiniaturized == false ? window?.frame : nil, screen?.visibleFrame)
    }

    /// Save during normal interaction, so relaunch restoration never depends on closing the
    /// window or adding work to termination. Full-screen and onboarding frames are not main frames.
    private func rememberFrame() {
        guard savesFrame, presentation == .main, let window, !window.isMiniaturized,
              !window.styleMask.contains(.fullScreen) else { return }
        let value = NSStringFromRect(window.frame)
        if UserDefaults.standard.string(forKey: Self.savedFrameKey) != value {
            UserDefaults.standard.set(value, forKey: Self.savedFrameKey)
        }
    }

    nonisolated func windowDidMove(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.rememberFrame() }
    }

    nonisolated func windowDidResize(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.rememberFrame() }
    }
    /// The mockup's window (`.win` in `docs/new-ui/design/app.css`: 1280 × 820 pt), used on the
    /// first launch and whenever no frame is saved (`initialFrame`).
    nonisolated static let defaultContentSize = NSSize(width: ShellMetrics.windowWidth, height: ShellMetrics.windowHeight)
    /// The smallest window in which the mockup's whole chrome fits with nothing dropped (owner
    /// decision of 3 Dec 2026, issue #337): the sidebar (`.side`, 232 pt plus 8 pt on each side,
    /// 248 pt) and, in the toolbar (`.tbar`, 12 + 16 pt padding, 8 pt gaps), «Indietro», the
    /// page title, the sync state with its words and its button (`.stt` + `.tbb`, about 190 pt
    /// with the longest Italian line), the 200 pt search field (`.srch`) and the shortcuts
    /// button. Those add up to about 650 pt beside the sidebar before the title gets any room
    /// (the title truncates, as `.ttl` does). Measured on the real `NSToolbar` with the longest
    /// sync line («WeBeep sign-in expired»): at 900 pt the system folds the search field into a
    /// magnifier, from 940 pt everything fits; 960 pt adds a margin for the Italian lines.
    /// `ShellGeometryTests.toolbarKeepsEveryControlAtTheMinimum` pins it on every page. The
    /// height keeps the toolbar, a page's action bar and a few rows of its list (the mockup
    /// sets no minimum).
    /// `docs/new-ui/screenshots/wave2/NOTES.md` records the same reasoning and the screenshots.
    ///
    /// Both sizes are the whole window: with `.fullSizeContentView` the content view fills the
    /// frame, title bar included (Codex round 2 P2). `BeepbarShellView` gives SwiftUI the height
    /// below the toolbar (`toolbarHeight`), so the hosting controller's minimum lands on 600.
    nonisolated static let contentMinSize = NSSize(width: 960, height: 600)
    /// The bare title bar (no toolbar: the mockup's bar is drawn in the content), which the hosting
    /// controller adds as a top safe area (32 pt on macOS 27, measured as `safeAreaInsets.top`).
    /// `ShellGeometryTests` checks that the window's real minimum is `contentMinSize`.
    nonisolated static let toolbarHeight: CGFloat = 32

    /// Where the window opens. Pure, so every case is tested (`WindowFrameTests`):
    /// - nothing saved (first launch, or a reset): the default size, centred on `mainVisible`
    ///   and never larger than it (a 13" screen is smaller than the mockup's window);
    /// - a saved frame that no screen shows any more (a display was unplugged): the same;
    /// - a saved frame below the minimum (saved by an older build, whose minimum was 820 × 520):
    ///   grown to the minimum keeping its top-left corner, then moved inside its screen;
    /// - any other saved frame, smaller or larger than the default: kept as the user left it,
    ///   so reopening the window always restores it.
    /// Sizes are frame sizes (the caller converts the content sizes).
    nonisolated static func initialFrame(saved: NSRect?, visibleScreens: [NSRect], mainVisible: NSRect?,
                                         minimum: NSSize, defaultSize: NSSize) -> NSRect {
        let screens = visibleScreens.isEmpty ? (mainVisible.map { [$0] } ?? []) : visibleScreens
        if let saved, let screen = Self.screen(showing: saved, among: screens) {
            let grown = enlarged(saved, toAtLeast: minimum)
            return constrained(grown, toVisible: screen)
        }
        guard let visible = mainVisible ?? screens.first else { return NSRect(origin: .zero, size: defaultSize) }
        let width = min(max(defaultSize.width, minimum.width), visible.width)
        let height = min(max(defaultSize.height, minimum.height), visible.height)
        return NSRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(), width: width, height: height)
    }

    /// The screen showing enough of `frame` to grab it again (100 × 50 pt of it), if any.
    nonisolated private static func screen(showing frame: NSRect, among screens: [NSRect]) -> NSRect? {
        guard frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0 else { return nil }
        return screens.max { lhs, rhs in
            let a = lhs.intersection(frame), b = rhs.intersection(frame)
            return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
        }.flatMap { $0.intersects(frame) ? $0 : nil }
    }

    /// `frame` grown to at least `minimum`, keeping its top-left corner (AppKit's origin is the
    /// bottom-left, so growing in height moves it down).
    nonisolated static func enlarged(_ frame: NSRect, toAtLeast minimum: NSSize) -> NSRect {
        let width = max(frame.width, minimum.width)
        let height = max(frame.height, minimum.height)
        return NSRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
    }

    /// `frame` moved (and, if it is larger than the screen, shrunk) to lie inside `visible`, the
    /// screen's usable area. Growing an old saved frame keeps its top-left corner, which can push
    /// its right or bottom edge past the screen; the title bar stays reachable this way.
    nonisolated static func constrained(_ frame: NSRect, toVisible visible: NSRect) -> NSRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let x = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y = min(max(frame.minY, visible.minY), visible.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

#if DEBUG
    /// Observes the real lifecycle in isolated tests without searching other app windows.
    var currentWindowForTesting: NSWindow? { window }
#endif

    /// Whether the window is on screen, for the menus' context.
    var isOpen: Bool { window?.isVisible == true }
    /// Whether the window is the key window, for the menus' context (`MenuCommandContext.keyWindow`).
    var isKey: Bool { window?.isKeyWindow == true }

    /// Publishes on every change of the router, so the menus' context follows the page.
    var routerChanges: AnyPublisher<Void, Never> { router.objectWillChange.map { _ in () }.eraseToAnyPublisher() }

    /// Opens the window on `route` (nil keeps the page). A Settings route opens the Settings
    /// window instead; a Recordings route opens the destination the student last chose.
    func show(_ authentication: WeBeepAuthenticationController, route: ShellRoute? = nil) {
        let recordings = authentication.recordingsIfCreated
        let target = route.map { ShellRouter.resolve($0, storedDestination: recordings?.study.destination, showsRecordings: recordings?.isEnabled ?? false) }
        if !authentication.needsOnboarding, case .settings(let section)? = target {
            SettingsWindowController.shared.show(authentication, section: section)
            return
        }
        BeepbarLog.lifecycle.notice("Configuration window requested")
        self.authentication = authentication
        // Subscribe only while hosted. @Published delivers before storing its new value; the
        // hop reads the committed flag, and never swaps the hierarchy on a language change.
        if onboardingObservation == nil {
            onboardingObservation = authentication.$needsOnboarding.removeDuplicates().sink { [weak self, weak authentication] _ in
                Task { @MainActor in
                    guard let self, let authentication, self.window?.isVisible == true,
                          self.presentation != Self.presentation(needsOnboarding: authentication.needsOnboarding) else { return }
                    self.window?.delegate = nil
                    self.window?.close()
                    self.window = nil
                    self.show(authentication)
                }
            }
        }
        // Before the router moves, so the Recordings page already shows the course (or the
        // Watchlist) the sidebar selects when it draws.
        router.didNavigate = { [weak authentication] page in
            guard let recordings = authentication?.recordingsIfCreated else { return }
            switch page {
            case .watchlist: recordings.selectDestination(.watchlist)
            case .course(let id): recordings.selectDestination(.course(id))
            default: break
            }
        }
        if window?.isKeyWindow != true {
            if let appearanceTrace {
                PerformanceTrace.shared.end("ui.configurationWindow", category: .ui, state: appearanceTrace)
            }
            appearanceTrace = PerformanceTrace.shared.begin("ui.configurationWindow", category: .ui)
        }
        // Onboarding ignores the page (it shows onboarding anyway), and keeping it would land the user
        // on, say, Activity once onboarding ends instead of Corsi.
        router.apply(target, needsOnboarding: authentication.needsOnboarding)
        // An Activity route owns its refresh, and window layout can consume it before we return.
        let refreshPendingChoices = router.activityScrollRequest == nil
        // Activate before ordering the window in: with macOS 14+ cooperative activation the
        // deprecated `activate(ignoringOtherApps:)` is ignored, which left the window open but
        // inactive, so the first click only activated the app and seemed to do nothing.
        // Regular while the window is open, so its menus and Dock icon exist (#337 P1-1).
        AppWindowActivation.shared.recordings = { [weak authentication] in authentication?.recordingsIfCreated }
        AppWindowActivation.shared.opened(.main)
        NSApp.activate()
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            let window = Self.makeWindow(authentication: authentication, router: router)
            window.delegate = self
            // The window object is rebuilt on every open (see windowWillClose), so let AppKit
            // remember where the user left it; `initialFrame` decides what to do with it.
            if !authentication.needsOnboarding {
                // Keep the AppKit autosave as a fallback for existing installs. Our explicit
                // frame is saved on move/resize and is not subject to AppKit's restore heuristics.
                let legacy: NSRect? = savesFrame && window.setFrameUsingName(Self.frameAutosaveName) ? window.frame : nil
                let saved = savesFrame ? UserDefaults.standard.string(forKey: Self.savedFrameKey).map { NSRectFromString($0) } ?? legacy : nil
                let minimum = Self.contentMinSize
                let defaultSize = Self.defaultContentSize
                let frame = Self.initialFrame(saved: saved, visibleScreens: NSScreen.screens.map(\.visibleFrame),
                                              mainVisible: (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame,
                                              minimum: minimum, defaultSize: defaultSize)
                if frame != window.frame { window.setFrame(frame, display: false) }
                if savesFrame { window.setFrameAutosaveName(Self.frameAutosaveName) }
            } else {
                window.center()
            }
            presentation = Self.presentation(needsOnboarding: authentication.needsOnboarding)
            self.window = window
            window.makeKeyAndOrderFront(nil)
        }
        authentication.refreshOnWindowOpen(refreshPendingChoices: refreshPendingChoices)
    }

    /// Builds the window `show` opens, apart from its delegate and saved frame, so tests can host
    /// the real shell in exactly this window.
    static func makeWindow(authentication: WeBeepAuthenticationController, router: ShellRouter) -> ConfigurationWindow {
        if presentation(needsOnboarding: authentication.needsOnboarding) == .onboarding {
            return makeOnboardingWindow(content: OnboardingScreen(authentication: authentication))
        }
        let window = makeWindow(content: BeepbarShellView(authentication: authentication, recordings: authentication.recordings, router: router))
        // SwiftUI bridges `.navigationTitle` to the window only once it has a change to apply (a
        // window that is not yet key keeps "Untitled"), so the first title is set here, the same
        // one the shell computes. The app name is never the title: the page's is.
        let page = ShellPage.shown(router.page, syncedCourseIDs: authentication.enabledCourseIDs, showsRecordings: authentication.recordings.isEnabled, lectureOwner: authentication.recordings.manualLessonOwner)
        let courseName: String? = if case .course(let id) = page { authentication.courses.first { $0.id == id }.map { CourseAbbreviation.make($0.displayName) } } else { nil }
        window.title = ShellRouter.windowTitle(page: page, courseName: courseName, needsOnboarding: authentication.needsOnboarding)
        return window
    }

    /// Dedicated fixed onboarding chrome, shared with the isolated board sample. Full-size
    /// content keeps the aura behind native traffic lights, with no extra title-bar safe area.
    static func makeOnboardingWindow<Content: View>(content: Content) -> ConfigurationWindow {
        let size = NSSize(width: OnboardingMetrics.width, height: OnboardingMetrics.height)
        let window = ConfigurationWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = tr("Benvenuto in BeepBar", "Welcome to BeepBar")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let host = NSHostingView(rootView: content.ignoresSafeArea())
        host.safeAreaRegions = []
        // The hosting view is a subview of a plain container, never the window's contentView: as
        // contentView, SwiftUI resizes the window to the content's ideal size from inside the
        // layout pass (`NSHostingView.updateAnimatedWindowSize`), which made the window grow
        // (592, later 1616 pt) and crashed with "more Update Constraints passes than views".
        // The window is a fixed 640 x 560 and nothing inside it may change that.
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        // Frame sizes, not content sizes: with `.fullSizeContentView` AppKit still counts the title
        // bar in `contentRect`, which made the window 592 pt tall around a 560 pt page.
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        window.minSize = size
        window.maxSize = size
        return window
    }

    /// Shared window chrome and hosting options for the real app and isolated performance shell.
    static func makeWindow<Content: View>(content: Content) -> ConfigurationWindow {
        let controller = NSHostingController(rootView: content)
        // Only let SwiftUI enforce the minimum size; otherwise the window keeps resizing
        // itself to the content's ideal size on every page switch.
        controller.sizingOptions = [.minSize]
        // SwiftUI's `.navigationTitle`, `.navigationSubtitle`, `.toolbar` and `.searchable` reach the
        // window through scene bridging: it creates the window's NSToolbar and sets its title.
        controller.sceneBridgingOptions = [.title]
        // Configure the full-size title bar before hosting so SwiftUI registers the sidebar toolbar items.
        let window = ConfigurationWindow(contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                         backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        // The title bar is drawn in the content (`ShellTitleBar`): no native title, no toolbar.
        window.titleVisibility = .hidden
        window.customTitleBar = true
        window.setContentSize(Self.defaultContentSize)
        // With `.fullSizeContentView` content and frame are the same size, title bar included.
        window.contentMinSize = Self.contentMinSize
        window.isReleasedWhenClosed = false
        // With no initial first responder, AppKit picks the first key view when the window is
        // ordered in, which in SwiftUI is its `KeyViewProxy`: once the window is key, that proxy
        // is presumably how SwiftUI hands focus to its first focusable view, on Corsi "Cerca
        // corsi". The hosting view refuses first responder, so this leaves the window itself
        // first responder, the same state a click outside a field leaves it in
        // (`ConfigurationWindow`).
        // Only checked in a window that isn't key, which tests can't make key.
        window.initialFirstResponder = controller.view
        return window
    }

    /// «Chiudi la finestra» (⌘W).
    func close() {
        window?.performClose(nil)
    }

    /// «Indietro» (⌘[): skips pages that can no longer be drawn.
    func goBack(_ authentication: WeBeepAuthenticationController) {
        let synced = authentication.enabledCourseIDs
        let showsRecordings = authentication.recordingsIfCreated?.isEnabled ?? false
        router.back { ShellPage.shown($0, syncedCourseIDs: synced, showsRecordings: showsRecordings, lectureOwner: authentication.recordingsIfCreated?.manualLessonOwner) == $0 }
    }

    /// ⌘F: opens the window if needed and puts the cursor in the toolbar's search field, the
    /// `NSSearchField` SwiftUI bridges for `.searchable`.
    func focusSearch(_ authentication: WeBeepAuthenticationController) {
        show(authentication)
        guard let window else { return }
        Self.focusSearchField(in: window)
    }

    /// The part of ⌘F that touches the window: the toolbar's search field takes the cursor. Static
    /// and separate from `show` so a test can run it on its own window (the command itself opens
    /// and activates the shared one). Returns whether a field was found.
    @discardableResult
    static func focusSearchField(in window: NSWindow) -> Bool {
        guard let field = window.contentView.flatMap(firstSearchField) else { return false }
        return window.makeFirstResponder(field)
    }

    private static func firstSearchField(_ view: NSView) -> NSSearchField? {
        if let field = view as? NSSearchField { return field }
        for subview in view.subviews { if let field = firstSearchField(subview) { return field } }
        return nil
    }

    /// `nonisolated` with the whole body behind the main-actor hop (#241, #30): this class is
    /// `@MainActor`, and an isolated delegate method's Objective-C thunk verifies the main
    /// executor before the body runs, the check that crashed with SIGBUS on the first AppKit
    /// callback after a wake from sleep (`StatusItemController`). The configuration window is
    /// often the one left open across sleep.
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let appearanceTrace {
                PerformanceTrace.shared.end("ui.configurationWindow", category: .ui, state: appearanceTrace)
            }
            appearanceTrace = nil
            // Drop the whole SwiftUI hierarchy once the window is gone, so that a closed window keeps
            // no view graph subscribed to the controller's @Published state: background syncs then
            // cost exactly what they cost without any UI. This hop is after AppKit finished closing
            // (the callback itself only schedules it); skipped if the window was reopened meanwhile.
            guard let window = self.window, !window.isVisible else { return }
            window.delegate = nil
            self.window = nil
            self.presentation = nil
            self.onboardingObservation = nil
            self.router.reset()
            // Back to the menu bar once no window is left (#337 P1-1).
            AppWindowActivation.shared.closed(.main)
            // Dropping the hierarchy doesn't reliably report the Recordings page as gone, and its
            // browser must not outlive the window (quiet at rest).
            self.authentication?.recordingsIfCreated?.windowClosed()
            // A course list load waiting for a sync to end is not wanted without a window (#98).
            self.authentication?.windowClosed()
        }
    }

    /// `nonisolated`, hop only: see `windowWillClose`.
    nonisolated func windowDidBecomeKey(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, let appearanceTrace else { return }
            PerformanceTrace.shared.end("ui.configurationWindow", category: .ui, state: appearanceTrace)
            self.appearanceTrace = nil
        }
    }
}

/// The configuration window. A click anywhere outside a text field ends text editing, as people
/// expect from a page: AppKit only moves the focus to views that accept it, and nothing on Corsi
/// does apart from other text fields, so once "Cerca corsi" had the cursor no click on a row, a
/// switch or the background could take it away.
///
/// This lives in the window rather than in a SwiftUI tap gesture because it has to work for
/// every kind of click, including those on AppKit-backed controls (switches, menus, scrollers)
/// that never reach SwiftUI gestures. It only touches the window's own responder chain, never
/// controller state, so it adds no AppKit→`@MainActor` state access (see the hard rule on
/// `StatusItemController`).
///
/// Any click outside text counts, including the one that brings the window back from another
/// app and a drag of the window by its header: both are clicks somewhere else. A field that
/// should keep the cursor after one of its own SwiftUI buttons (the search field's clear button)
/// takes it back in that button's action.
final class ConfigurationWindow: NSWindow {
    /// Set by the shell window: its title bar is drawn in the content (`ShellTitleBar`), so the
    /// traffic lights move to the mockup's position (`placeTrafficLights`).
    var customTitleBar = false

    /// AppKit lays the title bar out again on every resize, full screen change and activation, so
    /// the lights are put back after each layout pass. Only window chrome is touched here, never
    /// controller state (hard rule on AppKit callbacks).
    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        if customTitleBar {
            // SwiftUI's scene bridging writes the title back as visible; the bar draws its own.
            if titleVisibility != .hidden { titleVisibility = .hidden }
            placeTrafficLights()
        }
    }

    /// The mockup's lights: 12 pt circles centred 28 pt from the top and 28 pt from the left, 20 pt
    /// apart (`.side` 8 + padding 10 + `.lights` 4 + 6; native sits at 25.5 pt). The title bar's
    /// container is made as tall as the board's `.tbar` so the buttons stay inside their parent
    /// (outside it they would not be clickable). Skipped in full screen, where the lights are hidden.
    func placeTrafficLights() {
        guard !styleMask.contains(.fullScreen),
              let close = standardWindowButton(.closeButton),
              let bar = close.superview, let container = bar.superview, let frameView = container.superview else { return }
        let height = ShellTitleBarMetrics.height
        let wanted = NSRect(x: 0, y: frameView.bounds.height - height, width: frameView.bounds.width, height: height)
        if container.frame != wanted { container.frame = wanted }
        if bar.frame != container.bounds { bar.frame = container.bounds }
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = standardWindowButton(kind) else { continue }
            let x = ShellTitleBarMetrics.lightsCentreX + CGFloat(index) * ShellTitleBarMetrics.lightsSpacing - button.frame.width / 2
            let y = height - ShellTitleBarMetrics.lightsCentreY - button.frame.height / 2
            if button.frame.origin != NSPoint(x: x, y: y) { button.setFrameOrigin(NSPoint(x: x, y: y)) }
        }
    }

    override func sendEvent(_ event: NSEvent) {
        // Before dispatching, so the click still reaches its target: the switch still toggles,
        // the button still fires, and the field has already let go when it does.
        if event.type == .leftMouseDown,
           Self.clickEndsTextEditing(firstResponder: firstResponder, clickedView: hitView(at: event.locationInWindow)) {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }

    /// The view under `point`, searched from the theme frame so the toolbar's search field (outside
    /// the content view) counts as text: a click inside it must not end its editing.
    func hitView(at point: NSPoint) -> NSView? { contentView?.superview?.hitTest(point) }

    /// Whether `firstResponder` is the shared field editor, that is a text field is being edited.
    static func isEditingText(firstResponder: NSResponder?) -> Bool {
        (firstResponder as? NSTextView)?.isFieldEditor == true
    }

    /// Whether a click on `clickedView` should end the text editing going on in `firstResponder`.
    /// Editing shows as the shared field editor being first responder. A click on text (the
    /// field editor itself, or any text field, which AppKit then focuses on its own) keeps
    /// editing; any other click, or one that hits nothing, ends it.
    static func clickEndsTextEditing(firstResponder: NSResponder?, clickedView: NSView?) -> Bool {
        guard let editor = firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        return !(clickedView is NSText || clickedView is NSTextField)
    }
}
