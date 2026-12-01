import AppKit
import BeepbarCore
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
            // This scene adds a "Settings…" item with ⌘, to the app menu, which would open its
            // empty window. Settings is a destination of the configuration window instead
            // (`BeepbarShellView`), so the item goes and ⌘, belongs to the window.
            .commands { CommandGroup(replacing: .appSettings) {} }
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
        ConfigurationWindowController.shared.show(self.authentication, page: ShellPage(destination))
    }

    /// Set before launch finishes so a click on a notification that launched BeepBar is delivered.
    /// Not in a UI preview, which must not touch the installed app's notifications.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !PreviewMode.isActive else { return }
        UNUserNotificationCenter.current().delegate = notificationResponder
    }
    private var terminationPending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        BeepbarLog.lifecycle.notice("Application launched version=\(version, privacy: .public) build=\(build, privacy: .public)")
        _ = UpdaterController.shared
        // Once per launch, before anything else: clears the preferences the removed telemetry left
        // behind (#239). A no-op, with no write, once they are gone.
        if !PreviewMode.isActive { LegacyTelemetryCleanup.removeLeftovers(from: .standard) }
        // Once per install: on by default, never re-applied after the user turns it off.
        Task {
            await LaunchAtLoginController.shared.applyDefaultOnLaunch()
        }
        statusItemController = StatusItemController(authentication: authentication)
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
            ConfigurationWindowController.shared.show(authentication, page: ProcessInfo.processInfo.arguments.contains("--watchlist-preview") ? .recordings : .home)
            return
        }
#endif
        guard authentication.needsOnboarding, !CommandLine.arguments.contains("--terminal-launch") else { return }
        ConfigurationWindowController.shared.show(authentication)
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
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let authentication: WeBeepAuthenticationController

    @MainActor init(authentication: WeBeepAuthenticationController) {
        self.authentication = authentication
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        Self.setSymbol(authentication.menuBarSymbol, on: statusItem)
        // Updates arrive from the main actor (see `onMenuBarSymbolChange`), never from an AppKit
        // callback into this class.
        authentication.onMenuBarSymbolChange = { [statusItem] symbol in Self.setSymbol(symbol, on: statusItem) }
#if !UI_PERFORMANCE_HARNESS
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
#endif
        PerformanceTrace.shared.event("ui.iconReady", category: .ui)
    }

    @MainActor private static func setSymbol(_ symbol: String, on statusItem: NSStatusItem) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "BeepBar")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        // Budget: 1 ms (AGENTS.md, Performance). The interval shows the build in Instruments.
        let trace = PerformanceTrace.shared.begin("ui.menuNeedsUpdate", category: .ui)
        defer { PerformanceTrace.shared.end("ui.menuNeedsUpdate", category: .ui, state: trace) }
        Self.build(from: authentication.menuBarSnapshot, into: menu, target: self)
    }

    /// Builds the native menu inside AppKit's callback, using only precomputed snapshot values.
    /// Never touch main-actor state here. The actions keep their `Task { @MainActor in … }` hops
    /// so AppKit's callbacks can't trigger the executor check that crashed after wake (#30, #31).
    nonisolated static func build(from snapshot: MenuBarSnapshot, into menu: NSMenu, target: StatusItemController?) {
        menu.removeAllItems()

        let header = NSMenuItem(title: snapshot.title, action: nil, keyEquivalent: "")
        header.attributedTitle = twoLineTitle(snapshot.title, detail: snapshot.detail, bold: true)
        let color: NSColor = switch snapshot.tone {
        case .success: .systemGreen
        case .warning: .systemOrange
        case .error: .systemRed
        case .working, .neutral, .paused, .offline, .retrying: .secondaryLabelColor
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
            .applying(.init(paletteColors: [color]))
        header.image = NSImage(systemSymbolName: snapshot.tone.rawValue, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        header.isEnabled = false
        menu.addItem(header)

        func append(_ title: String, _ action: Selector, key: String = "",
                    modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            menu.addItem(item)
            return item
        }

        func command(_ title: String, _ payload: MenuBarCommand, key: String = "",
                     modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = append(title, #selector(selectMenuCommand(_:)), key: key, modifiers: modifiers)
            item.representedObject = payload
            return item
        }

        _ = append(snapshot.actionTitle, #selector(performAction), key: snapshot.syncShortcut ? "r" : "")
        menu.addItem(.separator())

        if !snapshot.files.isEmpty || snapshot.showAllTitle != nil {
            menu.addItem(.sectionHeader(title: snapshot.changesTitle))
            for file in snapshot.files {
                let item = command(file.name, file.command)
                if #available(macOS 14.4, *) {
                    item.subtitle = file.course
                } else {
                    item.attributedTitle = twoLineTitle(file.name, detail: file.course)
                }
            }
            if let title = snapshot.showAllTitle {
                _ = command(title, .activity)
            }
            menu.addItem(.separator())
        }

        if let title = snapshot.conflictsTitle {
            _ = command(title, .conflicts)
        }
        if let candidate = snapshot.continueWatching {
            let item = append(snapshot.continueTitle, #selector(playRecording(_:)))
            item.representedObject = candidate.target
            if #available(macOS 14.4, *) {
                item.subtitle = candidate.label
            } else {
                item.attributedTitle = twoLineTitle(snapshot.continueTitle, detail: candidate.label)
            }
        }
        if snapshot.conflictsTitle != nil || snapshot.continueWatching != nil {
            menu.addItem(.separator())
        }

        if let title = snapshot.folderTitle {
            _ = command(title, .coursesFolder, key: "o", modifiers: [.shift, .command])
        }
        _ = append(snapshot.openTitle, #selector(openConfiguration), key: "o")
        _ = command(snapshot.settingsTitle, .settings, key: ",")
        menu.addItem(.separator())
        _ = append(snapshot.quitTitle, #selector(quit), key: "q")
    }

    nonisolated private static func twoLineTitle(_ title: String, detail: String, bold: Bool = false) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: bold ? .bold : .regular)
        ]
        if bold { attributes[.foregroundColor] = NSColor.labelColor }
        let text = NSMutableAttributedString(string: title, attributes: attributes)
        var detailAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11)]
        if bold { detailAttributes[.foregroundColor] = NSColor.secondaryLabelColor }
        text.append(NSAttributedString(string: "\n" + detail, attributes: detailAttributes))
        return text
    }

    /// Reads only the item's Sendable payload in the AppKit callback. Never mark this
    /// `@MainActor` or replace the hop with `DispatchQueue.main.async` (#30, #31).
    @objc nonisolated func selectMenuCommand(_ sender: NSMenuItem) {
        let authentication = authentication
        Self.dispatchMenuCommand(sender.representedObject) { command in
            await authentication.performMenuBarCommand(command)
        }
    }

    /// Drops unrecognized payloads and delivers valid menu commands through the main-actor hop.
    /// Tests use the returned task to observe delivery without presenting a menu.
    @discardableResult
    nonisolated static func dispatchMenuCommand(
        _ payload: Any?, perform: @escaping @MainActor @Sendable (MenuBarCommand) async -> Void
    ) -> Task<Void, Never>? {
        guard let command = payload as? MenuBarCommand else { return nil }
        return Task { @MainActor in await perform(command) }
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
    private var appearanceTrace: OSSignpostIntervalState?
    private let router = ShellRouter()
    /// The controller the window shows, to tell Recordings when the window is gone.
    private weak var authentication: WeBeepAuthenticationController?
    private static let frameAutosaveName = "BeepbarConfigurationWindow"
    /// The sidebar plus the narrowest table must fit without overlap below the minimum.
    nonisolated static let defaultContentSize = NSSize(width: 1100, height: 700)
    nonisolated static let contentMinSize = NSSize(width: 820, height: 520)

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

    func show(_ authentication: WeBeepAuthenticationController, page: ShellPage? = nil, section: SettingsSection? = nil) {
        BeepbarLog.lifecycle.notice("Configuration window requested")
        self.authentication = authentication
        if window?.isKeyWindow != true {
            if let appearanceTrace {
                PerformanceTrace.shared.end("ui.configurationWindow", category: .ui, state: appearanceTrace)
            }
            appearanceTrace = PerformanceTrace.shared.begin("ui.configurationWindow", category: .ui)
        }
        // Onboarding ignores the page (it shows onboarding anyway), and keeping it would land the user
        // on, say, Activity once onboarding ends instead of Corsi.
        router.apply(page: page, section: section, needsOnboarding: authentication.needsOnboarding)
        // An Activity route owns its refresh, and window layout can consume it before we return.
        let refreshPendingChoices = router.activityScrollRequest == nil
        // Activate before ordering the window in: with macOS 14+ cooperative activation the
        // deprecated `activate(ignoringOtherApps:)` is ignored, which left the window open but
        // inactive, so the first click only activated the app and seemed to do nothing.
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
        } else {
            let window = Self.makeWindow(authentication: authentication, router: router)
            window.delegate = self
            // The window object is rebuilt on every open (see windowWillClose), so let AppKit
            // remember where the user left it.
            if window.setFrameUsingName(Self.frameAutosaveName) {
                // Saved by an older build with a narrower window (about 780 wide): the sidebar
                // needs more room, so a frame below the new minimum is enlarged, keeping its
                // top-left corner. The autosave name stays the same.
                let minimum = window.frameRect(forContentRect: NSRect(origin: .zero, size: Self.contentMinSize)).size
                var enlarged = Self.enlarged(window.frame, toAtLeast: minimum)
                if enlarged != window.frame {
                    // Growing may push an edge off the screen: only a frame that had to grow is
                    // moved, one that already fit stays where AppKit restored it.
                    if let visible = (window.screen ?? NSScreen.main)?.visibleFrame { enlarged = Self.constrained(enlarged, toVisible: visible) }
                    window.setFrame(enlarged, display: false)
                }
            } else {
                window.center()
            }
            window.setFrameAutosaveName(Self.frameAutosaveName)
            self.window = window
            window.makeKeyAndOrderFront(nil)
        }
        authentication.refreshOnWindowOpen(refreshPendingChoices: refreshPendingChoices)
    }

    /// Builds the window `show` opens, apart from its delegate and saved frame, so tests can host
    /// the real shell in exactly this window.
    static func makeWindow(authentication: WeBeepAuthenticationController, router: ShellRouter) -> ConfigurationWindow {
        let window = makeWindow(content: BeepbarShellView(authentication: authentication, recordings: authentication.recordings, router: router))
        // SwiftUI bridges `.navigationTitle` to the window only once it has a change to apply (a
        // window that is not yet key keeps "Untitled"), so the first title is set here, the same
        // one the shell computes. The app name is never the title: the page's is.
        let showsRecordings = authentication.recordings.isEnabled
        if !authentication.needsOnboarding && ShellPage.shown(router.page, showsRecordings: showsRecordings) == .recordings {
            window.title = RecordingsPage.initialWindowTitle(authentication: authentication)
        } else {
            window.title = router.windowTitle(isPolimi: authentication.selectedSite.university == .polimi,
                                              showsRecordings: showsRecordings, needsOnboarding: authentication.needsOnboarding)
        }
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
        controller.sceneBridgingOptions = [.title, .toolbars]
        // Configure the full-size title bar before hosting so SwiftUI registers the sidebar toolbar items.
        let window = ConfigurationWindow(contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                         backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.setContentSize(Self.defaultContentSize)
        // Content, not frame, size: the frame adds the title bar.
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
            self.router.reset()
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
