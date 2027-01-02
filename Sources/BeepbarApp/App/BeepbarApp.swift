import AppKit
import BeepbarCore
import BeepbarEngine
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
        if command == "beepbar" || arguments.dropFirst().first.map(TerminalCommand.names.contains) == true
            || AgentCLI.isAgentOnly(Array(arguments.dropFirst())) {
            exit(TerminalClient.run(arguments: Array(arguments.dropFirst())))
        }
        ExceptionLog.install()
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
    private lazy var notificationResponder = NotificationResponder(
        accepts: { [weak self] in self?.authentication.notifications.accepts(identifier: $0) ?? false },
        open: { [weak self] destination in
            guard let self else { return }
            ConfigurationWindowController.shared.show(self.authentication, route: ShellRoute(destination))
        })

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
        // The saved palette is installed before any window or panel draws (tokens are read when a view is built).
        _ = PaletteController.shared
        _ = UpdaterController.shared
        // Once per launch, before anything else: clears the preferences the removed telemetry left
        // behind (#239). A no-op, with no write, once they are gone.
        if !PreviewMode.isActive { LegacyTelemetryCleanup.removeLeftovers(from: .standard) }
        // Enhanced audio's pieces that a quit or a crash left (#823). Only the bundled app: nothing else
        // has business in the folder it shares. A lecture playing elsewhere holds its folder's lock.
        if !PreviewMode.isActive, Bundle.main.bundleURL.pathExtension == "app" {
            let pieces = LiveAudioSession.defaultParent
            Task.detached(priority: .utility) { LiveAudioFolders.removeLeftovers(in: pieces) }
        }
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
            PreviewFlags.applyPalette()
            if MenuPanelPreview.start(authentication) { return }
            if ShellPreview.start(authentication) { return }
            ConfigurationWindowController.shared.show(authentication, route: ProcessInfo.processInfo.arguments.contains("--watchlist-preview") ? .recordings : .page(.home))
            return
        }
#endif
        // `--open-window` lets scripts/perf/perf-baseline.sh time a cold launch up to the main window.
        // The first launch after the update that brought the Tour opens the window too, to start it (`TourFlag`).
        // Scripted launches (perf baseline, Terminal) never start it, so their timings stay comparable.
        TourController.autoStartAllowed = !CommandLine.arguments.contains("--open-window") && !CommandLine.arguments.contains("--terminal-launch")
        let tourDue = TourController.autoStartAllowed && TourFlag.shouldAutoStart(seen: TourFlag.hasSeen(), needsOnboarding: authentication.needsOnboarding, isPreview: false, isActive: false)
        if authentication.needsOnboarding || CommandLine.arguments.contains("--open-window") || tourDue,
           !CommandLine.arguments.contains("--terminal-launch") {
            ConfigurationWindowController.shared.show(authentication)
        }
        startPerformanceCycleIfRequested()
    }

    /// Benchmark only, inert without `--perf-cycle <settle>,<hold>` (seconds): lets
    /// scripts/perf/perf-baseline.sh sample each window state unattended. With `--open-window` it holds the
    /// window open and then minimized (the close button only minimizes), without it the menu bar alone,
    /// and then quits the way the menu does. Each state is announced on stdout once it has settled.
    private func startPerformanceCycleIfRequested() {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--perf-cycle"), arguments.indices.contains(flag + 1) else { return }
        let seconds = arguments[flag + 1].split(separator: ",").compactMap { Int($0) }
        guard seconds.count == 2 else { return }
        let states = arguments.contains("--open-window") ? ["open", "minimized"] : ["closed"]
        let authentication = authentication
        Task { @MainActor in
            for state in states {
                if state == "minimized" { NSApp.windows.first { $0 is ConfigurationWindow }?.miniaturize(nil) }
                try? await Task.sleep(for: .seconds(seconds[0]))
                BeepbarLog.lifecycle.notice("perf-cycle state=\(state, privacy: .public)")
                FileHandle.standardOutput.write(Data("perf-cycle state=\(state)\n".utf8))
                try? await Task.sleep(for: .seconds(seconds[1]))
            }
            await authentication.performMenuQuit()
        }
    }

    nonisolated func applicationDidUnhide(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.authentication.mainWindowShown() }
    }

    /// Reopening from the Dock/Finder always brings the main window to the front: `show`
    /// deminiaturizes a minimized window and also covers a hidden or other-Space window, or
    /// Settings/the player being the only visible window. Read the live onboarding gate only after
    /// the AppKit-to-main-actor hop. Returning `false` stops AppKit's default handling, which would
    /// open nothing useful for this window-less app.
    nonisolated func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor [weak self] in
            guard let self, !PreviewMode.isActive else { return }
            ConfigurationWindowController.shared.show(self.authentication)
        }
        return false
    }

    /// Two ways in. A quit from outside (Sparkle's installer, logout, the Dock, `osascript`) arrives
    /// here first and may wait for a sync with `.terminateLater`: AppKit keeps running main-actor
    /// work during that wait. "Esci" arrives here only after `prepareForMenuQuit()` has already
    /// wound everything down, and must get `.terminateNow`: `.terminateLater` on that path hangs
    /// BeepBar for good (see `prepareForMenuQuit()` and `scripts/probes/quit-probe`). The answer comes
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

/// The status icon opens the new SwiftUI panel on either mouse button (#335).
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
/// Target-action callbacks stay nonisolated and reach the panel only through
/// `Task { @MainActor in … }`. Never add synchronous access to main-actor state here.
final class StatusItemController: NSObject {
    private let statusItem: NSStatusItem
    private let authentication: WeBeepAuthenticationController
    /// The panel, `@MainActor` (so `Sendable`): the click handler only hands it to a hop.
    private let panel: MenuPanelController
    /// Owned here so it outlives `init`; touched only on the main actor.
    private var iconAnimator: MenuBarIconAnimator?
    /// Wake, sleep, lock and clock notifications for the study timer (#951).
    private var timerEvents: StudyTimerSystemEvents?

    @MainActor init(authentication: WeBeepAuthenticationController) {
        self.authentication = authentication
        // Fixed template canvas, centered at native size even in taller notch menu bars (#335).
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        panel = MenuPanelController(authentication: authentication)
        super.init()
        statusItem.button?.imageScaling = .scaleNone
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.alignment = .center
        iconAnimator = MenuBarIconAnimator(button: statusItem.button)
        Self.setIcon(authentication.menuBarSnapshot, animated: false, animator: iconAnimator)
        // Updates arrive from the main actor (see `onMenuBarIconChange`), never from an AppKit
        // callback into this class.
        // `authentication` owns this closure, so it is captured weakly (the snapshot is read on the
        // main actor, in the same turn that pushed the change).
        authentication.onMenuBarIconChange = { [weak authentication, iconAnimator] _ in
            guard let authentication else { return }
            Self.setIcon(authentication.menuBarSnapshot, animated: true, animator: iconAnimator)
        }
        authentication.onMenuPanelChange = { [panel] snapshot in panel.update(snapshot) }
        authentication.onShowMenuPanel = { [panel] in panel.show() }
        TourController.shared.menuPanel = panel
        // The time beside the icon (#951): only the title changes on a tick, never the menu bar snapshot.
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        statusItem.button?.imageHugsTitle = true
        authentication.studyTimer.onStatusChange = { [statusItem, iconAnimator] item in
            Self.setTimer(item, button: statusItem.button, animator: iconAnimator)
        }
        if !PreviewMode.isActive {
            timerEvents = StudyTimerSystemEvents()
            timerEvents?.observe(authentication.studyTimer)
        }
#if !UI_PERFORMANCE_HARNESS
        panel.button = statusItem.button
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked(_:))
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
#endif
        PerformanceTrace.shared.event("ui.iconReady", category: .ui)
    }

    /// Only the main actor assigns the template image, state label and tooltip through the animator.
    @MainActor private static func setIcon(_ snapshot: MenuBarSnapshot, animated: Bool, animator: MenuBarIconAnimator?) {
        animator?.update(snapshot.iconState, successfulCompletion: snapshot.iconSyncSucceeded, animated: animated)
    }

    /// Without a timer the item is the icon alone, as before.
    @MainActor static func setTimer(_ item: StudyTimerStatusItem?, button: NSStatusBarButton?, animator: MenuBarIconAnimator?) {
        let title = item?.title ?? ""
        button?.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button?.title = title
        animator?.timerDescription = item?.spoken
    }

    /// Whether a status item click asks for the secondary menu: the right button, or the left
    /// one with Control held, as everywhere in macOS. Pure, for tests.
    nonisolated static func isSecondaryClick(pressedButtons: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        pressedButtons & 0b10 != 0 || modifiers.contains(.control)
    }

    /// Both primary and secondary clicks toggle the new panel (#335). AppKit callbacks stay
    /// nonisolated and reach the panel only through the main-actor hop (#30).
    @objc nonisolated func statusItemClicked(_ sender: Any?) {
        let panel = panel
        Task { @MainActor in panel.toggle() }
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

    /// "Esci". The `Task { @MainActor in … }` hop is the issue #30 fix: keep it exactly as it is.
    /// Inside it, the shutdown work comes first and `terminate` last, with nothing left pending.
    /// A bare `NSApp.terminate(nil)` here, while a sync is still winding down, hangs BeepBar for
    /// good (see `prepareForMenuQuit()`), and swapping the hop for `DispatchQueue.main.async`
    /// hangs the same way. Rerun `scripts/probes/quit-probe` after touching anything on this path.
    @objc private func quit() {
        BeepbarLog.lifecycle.notice("Menu quit selected")
        let authentication = authentication
        Task { @MainActor in await authentication.performMenuQuit() }
    }
}

extension Notification.Name {
    /// The main window could not enter or leave full screen; `object` is the window.
    static let windowDidFailFullScreen = Notification.Name("io.github.tvaccari.beepbar.windowDidFailFullScreen")
}

@MainActor final class ConfigurationWindowController: NSObject, NSWindowDelegate {
    static let shared = ConfigurationWindowController()
    private var window: NSWindow?
    private var presentation: Presentation?
    private var onboardingObservation: AnyCancellable?
    /// The window the folder's question may be asked over (#621): the main shell, never onboarding.
    var promptWindow: NSWindow? { presentation == .main && suspended == nil ? window : nil }
    /// What a minimized main window keeps while its view tree is released (#387): nil means hosted.
    private var suspended: Suspension?
    private struct Suspension {
        let identity: UUID?
        /// Installing a content view controller resizes the window, so the frame is put back.
        let frame: NSRect
        /// Leaving this page ends its playback, which only the released view used to notice.
        let lecture: LectureRoute?
    }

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

    /// macOS refused to enter or leave full screen (#918 P2-5): no `didEnter` or `didExit`
    /// notification follows, so the lecture page would wait for one with its full-screen button
    /// dead. AppKit posts no notification of its own for this, only these delegate calls.
    /// `nonisolated`, hop only: see `windowWillClose`.
    nonisolated func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        Task { @MainActor in NotificationCenter.default.post(name: .windowDidFailFullScreen, object: window) }
    }

    nonisolated func windowDidFailToExitFullScreen(_ window: NSWindow) {
        Task { @MainActor in NotificationCenter.default.post(name: .windowDidFailFullScreen, object: window) }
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
    /// Test teardown: really closes the window. `close()` is the user's ⌘W, which minimizes the
    /// main window (`windowShouldClose`), so using it for cleanup leaked the window across tests.
    func closeForTesting() { window?.close() }
#endif

    /// Whether the window is on screen, for the menus' context.
    var isOpen: Bool { window?.isVisible == true }
    /// Whether the window is the key window, for the menus' context (`MenuCommandContext.keyWindow`).
    var isKey: Bool { window?.isKeyWindow == true }

    /// Publishes on every change of the router, so the menus' context follows the page.
    var routerChanges: AnyPublisher<Void, Never> { router.objectWillChange.map { _ in () }.merge(with: router.menuChanges).eraseToAnyPublisher() }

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
        let restoring = suspended
        if let restoring, let window {
            if restoring.identity != authentication.courseMaterialsIdentity { router.reset() }
            if authentication.needsOnboarding {
                window.delegate = nil
                window.close()
                self.window = nil
                presentation = nil
            } else {
                Self.installShell(in: window, authentication: authentication, router: router)
                window.setFrame(restoring.frame, display: false)
            }
            suspended = nil
            authentication.recordingsIfCreated?.setWindowMinimized(false)
        }
        // Subscribe only while hosted. @Published delivers before storing its new value; the
        // hop reads the committed flag, and never swaps the hierarchy on a language change.
        if onboardingObservation == nil {
            onboardingObservation = authentication.$needsOnboarding.removeDuplicates().sink { [weak self, weak authentication] _ in
                Task { @MainActor in
                    guard let self, let authentication, self.suspended == nil, self.window?.isVisible == true,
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
        router.courseConfirmationIdentity = { [weak authentication] in authentication?.courseMaterialsIdentity }
        router.courseNeedsSyncConfirmation = { [weak authentication] id in
            guard let authentication else { return false }
            return !authentication.enabledCourseIDs.contains(id) && authentication.courses.contains { $0.id == id }
        }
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
        if let lecture = restoring?.lecture { leaveLecture(lecture, unlessShownBy: authentication) }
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
        authentication.mainWindowShown()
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
        // one the shell computes. `NSWindow.title` stays \"BeepBar\" (the Dock menu lists it); the page's name is `pageTitle`.
        let page = ShellPage.shown(router.page, syncedCourseIDs: authentication.enabledCourseIDs, showsRecordings: authentication.recordings.isEnabled, lectureOwner: authentication.recordings.manualLessonOwner)
        let courseName: String? = if case .course(let id) = page { authentication.courses.first { $0.id == id }.map { CourseAbbreviation.make($0.displayName) } } else { nil }
        window.setPageTitle(ShellRouter.windowTitle(page: page, courseName: courseName, needsOnboarding: authentication.needsOnboarding))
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
        window.onboardingLights = true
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
        let controller = hostingController(content: content)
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
        window.closeMinimizes = true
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

    private static func installShell(in window: NSWindow, authentication: WeBeepAuthenticationController, router: ShellRouter) {
        let controller = hostingController(content: BeepbarShellView(authentication: authentication, recordings: authentication.recordings, router: router))
        window.contentViewController = controller
        window.initialFirstResponder = controller.view
    }

    private static func hostingController<Content: View>(content: Content) -> NSHostingController<Content> {
        let controller = NSHostingController(rootView: content)
        // Only let SwiftUI enforce the minimum size; otherwise the window keeps resizing
        // itself to the content's ideal size on every page switch.
        controller.sizingOptions = [.minSize]
        // SwiftUI's `.navigationTitle`, `.navigationSubtitle`, `.toolbar` and `.searchable` reach the
        // window through scene bridging: it creates the window's NSToolbar and sets its title.
        controller.sceneBridgingOptions = [.title]
        return controller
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

    func goForward(_ authentication: WeBeepAuthenticationController) {
        let synced = authentication.enabledCourseIDs
        let showsRecordings = authentication.recordingsIfCreated?.isEnabled ?? false
        router.forward { ShellPage.shown($0, syncedCourseIDs: synced, showsRecordings: showsRecordings, lectureOwner: authentication.recordingsIfCreated?.manualLessonOwner) == $0 }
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
        if let search = field as? ShellSearchField.Field { return search.focus() }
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
        let closingID = (notification.object as AnyObject?).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            guard let self, let window = self.window, ObjectIdentifier(window) == closingID else { return }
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
            if let lecture = self.suspended?.lecture { self.authentication?.recordingsIfCreated?.leaveInlineLecture(lecture) }
            self.suspended = nil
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

    /// The main shell window's close button and ⌘W minimize it to the Dock instead of closing, so the
    /// app keeps its Dock icon and `windowWillClose` (rebuild, `AppWindowActivation.closed`) does not
    /// run. Onboarding keeps closing as before. Terminate (`NSApp.terminate`, Dock Quit, Sparkle) does
    /// not ask windows `windowShouldClose`, so quitting is unaffected. Nonisolated and state-free for
    /// the same reason as `windowWillClose`: the answer must be synchronous, so it reads only the
    /// window's own flag, and the minimize is deferred to the main-actor hop.
    nonisolated static func closeLeavesFullScreen(styleMask: NSWindow.StyleMask) -> Bool {
        styleMask.contains(.fullScreen)
    }

    nonisolated func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let window = sender as? ConfigurationWindow, window.closeMinimizes else { return true }
        // AppKit won't minimize a full-screen window, so X/⌘W leave full screen instead.
        // Read through AppKitMainThread.swift: no isolation or executor check in a delegate
        // callback (crash after wake, #30, #241).
        let leavesFullScreen = Self.closeLeavesFullScreen(styleMask: window.onMainThread.styleMask)
        let target = window
        Task { @MainActor in
            if leavesFullScreen { target.toggleFullScreen(nil) } else { target.miniaturize(nil) }
        }
        return false
    }

    /// The shell's `onChange(of: shownPage)` ends a lecture's playback when the student leaves its
    /// page. A page changed while there was no view (or in the turn that built the new one) never
    /// reaches it, so restoring does the same here: otherwise the audio plays on with no page.
    private func leaveLecture(_ lecture: LectureRoute, unlessShownBy authentication: WeBeepAuthenticationController) {
        guard Self.leavesLecture(shownOn: router.page) else { return }
        authentication.recordingsIfCreated?.leaveInlineLecture(lecture)
    }

    /// Another lecture page keeps playback going, as in the shell's own `onChange`.
    nonisolated static func leavesLecture(shownOn page: ShellPage) -> Bool {
        if case .lecture = page { return false }
        return true
    }

    /// A minimized main window is as quiet as a closed one (#387): no view tree, no Recordings
    /// browser, no network watching. The window itself, the router and a playing lecture stay.
    private func suspendWindow() {
        guard let window, presentation == .main, suspended == nil else { return }
        let lecture: LectureRoute? = if case .lecture(let route) = router.page { route } else { nil }
        suspended = Suspension(identity: authentication?.courseMaterialsIdentity, frame: window.frame, lecture: lecture)
        onboardingObservation = nil
        router.suspendPresentation()
        authentication?.recordingsIfCreated?.shellLectureOpener = nil
        window.initialFirstResponder = nil
        window.contentViewController = nil
        window.contentView = nil
        authentication?.recordingsIfCreated?.windowClosed()
        authentication?.recordingsIfCreated?.setWindowMinimized(true)
        authentication?.windowClosed()
    }

    /// `nonisolated`, hop only: see `windowWillClose`.
    nonisolated func windowDidMiniaturize(_ notification: Notification) {
        updateMiniaturization(notification)
    }

    nonisolated func windowDidDeminiaturize(_ notification: Notification) {
        updateMiniaturization(notification)
    }

    nonisolated private func updateMiniaturization(_ notification: Notification) {
        let target = (notification.object as AnyObject?).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            guard let self, let window = self.window, ObjectIdentifier(window) == target else { return }
            if window.isMiniaturized {
                self.suspendWindow()
            } else if self.suspended != nil, let authentication = self.authentication, window.isVisible {
                self.show(authentication)
            } else {
                self.authentication?.mainWindowShown()
            }
        }
    }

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
    /// Set by the onboarding window: `.obw .lights` sits at left 14, top 14 (12 pt circles, centres 20 pt
    /// from the left and top), as in Settings; native sits 25.5 pt from the top.
    var onboardingLights = false
    /// Set by the shell window only (not onboarding): the close button minimizes it, see
    /// `ConfigurationWindowController.windowShouldClose`. Read from a nonisolated delegate callback.
    nonisolated(unsafe) var closeMinimizes = false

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
        if onboardingLights { placeOnboardingLights() }
    }

    /// Window chrome only, never controller state (hard rule on AppKit callbacks).
    func placeOnboardingLights() {
        TrafficLights.place(in: self, centre: CGPoint(x: 20, y: 20), barHeight: 30, width: 80)
    }

    /// The mockup's lights: 12 pt circles centred 28 pt from the top and 28 pt from the left, 20 pt
    /// apart (`.side` 8 + padding 10 + `.lights` 4 + 6; native sits at 25.5 pt). The title bar's
    /// container is made as tall as the board's `.tbar` so the buttons stay inside their parent
    /// (outside it they would not be clickable). Skipped in full screen, where the lights are hidden.
    func placeTrafficLights() {
        TrafficLights.place(in: self, centre: CGPoint(x: ShellTitleBarMetrics.lightsCentreX, y: ShellTitleBarMetrics.lightsCentreY),
                            barHeight: ShellTitleBarMetrics.height, width: ShellTitleBarMetrics.lightsClearance)
    }

    /// AppKit resets the title bar's frames when the window becomes key or main (the app coming
    /// back from the background) without a layout pass of ours: put the strip back right away.
    /// Window chrome only, as in `layoutIfNeeded`.
    override func becomeKey() {
        super.becomeKey()
        if customTitleBar { placeTrafficLights() }
        if onboardingLights { placeOnboardingLights() }
    }

    override func becomeMain() {
        super.becomeMain()
        if customTitleBar { placeTrafficLights() }
        if onboardingLights { placeOnboardingLights() }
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
