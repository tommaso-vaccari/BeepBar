#if canImport(Foundation)
import BeepbarEngine
import Foundation
#endif

#if DEBUG
import AppKit
import SwiftUI
import Combine
import BeepbarEngine
import BeepbarCore

// The new shell's screenshot harness (issue #337), debug builds only. Literal sample data, the
// isolated preview defaults and database (`--ui-preview`), no account, network or notifications:
//
//   .build/debug/Beepbar --ui-preview --shell-preview [--gallery-scheme=dark]
//       [--sync-state=ok|syncing|pending|polimi|webeep|offline|saver|incomplete|nofolder|norec|caughtup]
//       [--tour=0..9]
//       [--page=home|watchlist|news|course|unsynced|lecture|lecture-window|player|onboarding-host] [--course=101..107 (with --page=course)] [--unsync[=104]] [--organize=1..4] [--materials-state=normal|quicklook|rename|context|trash|new|mine|excluded|empty] [--context-menu-at=x,y [--menu-snapshot=path.png]] [--language=it|en] [--course-selection=16-18] [--add-sheet (with --page=watchlist)] [--shortcuts] [--menus] [--width=W] [--height=H] [--min] [--fullscreen]
//
// Each window prints `shell-preview-window <number>` on stderr for `screencapture -l`.

/// Flags shared by every preview harness (`ShellPreview`, `MenuPanelPreview`, `OnboardingSample`), used by
/// `scripts/fidelity/capture-app*.sh`:
///   `--appearance=dark` (alias of `--gallery-scheme=dark`) forces `NSApp.appearance`;
///   `--sample-now=<ISO8601>` fixes preview samples and relative dates to that instant;
///   `--window-origin=x,y` fixes the window's top-left on screen;
///   `--trigger=<action>@<seconds>[,…]` runs a UI action after a delay, for motion capture
///     (actions: `organize-open`, `organize-next`, `organize-step-<1..4>`, `shortcuts-open`, `shortcuts-close`,
///      `unsync-open`, `add-sheet-open`, `add-sheet-close`, `go-home|go-watchlist|go-news|go-course-<id>`, `sync-state-<state>`,
///      `tour-start`, `tour-next`, `tour-back`, `tour-step-<0..8>`);
///   `--snapshot-delay=<seconds>` delays the offscreen snapshot for following longer motion scripts;
///   the line `shell-preview-ready` on stderr: printed once the window is up and the run loop has idled,
///     the capture scripts' cue to take a still.
@MainActor enum PreviewFlags {
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }
    /// `--palette=polimi|classica|carta|nebbia|nitido|aurora|custom[:calda|avviso]`: the palette a capture draws
    /// with (never saved). `custom` alone is the «calda» demo from the prototype's `customSaved`.
    static func applyPalette() {
        // `--palette-custom=calda`: a saved custom palette that is NOT the one in use (the AppSettingsAspettoCarta board).
        let saved = value("palette-custom").flatMap(CustomPaletteConfig.demo)
        guard let spec = value("palette") else {
            if let saved { PaletteController.shared.previewSavedCustom(saved) }
            return
        }
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard let id = AppPaletteID(rawValue: parts[0]) else { return }
        defer { if let saved, id != .custom { PaletteController.shared.previewSavedCustom(saved) } }
        if id == .custom {
            PaletteController.shared.previewSelect(.custom, custom: CustomPaletteConfig.demo(parts.count > 1 ? parts[1] : "calda"))
        } else {
            PaletteController.shared.previewSelect(id)
        }
    }

    /// `--palette-editor=new|calda|avviso`: Settings › Aspetto opens the custom palette editor (empty seed,
    /// the saved «calda» palette, or the «avviso» draft whose accent fails the checks).
    static var paletteEditor: String? { value("palette-editor") }

    private static func value(_ name: String) -> String? { arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) } }
    static var isDark: Bool { arguments.contains("--gallery-scheme=dark") || arguments.contains("--appearance=dark") }

    /// Synthetic lecture states only; never applied to a live controller.
    /// --lecture-menu-sim=speed|audio|zoom|keys|none
    /// --lecture-state=playing|pause|end|course-end; --lecture-done marks the synthetic lesson
    static var lectureMenu: String? {
        arguments.first { $0.hasPrefix("--lecture-menu-sim=") }.map { String($0.dropFirst("--lecture-menu-sim=".count)) }
    }
    static var lectureDone: Bool { arguments.contains("--lecture-done") }
    static var lectureState: String {
        arguments.first { $0.hasPrefix("--lecture-state=") }.map { String($0.dropFirst("--lecture-state=".count)) } ?? "playing"
    }

    /// Lets animations and the first layout settle, then prints the READY cue.
    static func announceReady() async {
        try? await Task.sleep(for: .milliseconds(1200))
        fputs("shell-preview-ready\n", stderr)
    }

    static func scheduleTriggers(router: ShellRouter, window: NSWindow) {
        guard let spec = arguments.first(where: { $0.hasPrefix("--trigger=") }) else { return }
        for item in spec.dropFirst("--trigger=".count).split(separator: ",") {
            let parts = item.split(separator: "@")
            guard parts.count == 2, let delay = Double(parts[1]) else { continue }
            let action = String(parts[0])
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
                run(action, router: router, window: window)
                fputs("shell-preview-trigger \(action) \(Date().timeIntervalSince1970)\n", stderr)
            }
        }
    }

    private static func run(_ action: String, router: ShellRouter, window: NSWindow) {
        // Window-local events only: no system cursor movement or interaction with other apps.
        let parts = action.split(separator: "-").map(String.init)
        if parts.count == 4, parts[0] == "pointer", let x = Double(parts[2]), let y = Double(parts[3]), let content = window.contentView {
            let type: NSEvent.EventType
            switch parts[1] {
            case "move": type = .mouseMoved
            case "down": type = .leftMouseDown
            case "up": type = .leftMouseUp
            default: return
            }
            if let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: content.bounds.height - y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0) {
                window.sendEvent(event)
            }
            return
        }
        if parts.count == 3, parts[0] == "resize", let width = Double(parts[1]), let height = Double(parts[2]), width >= 960, height >= 640 {
            var frame = window.frame
            frame.origin.y += frame.height - height
            frame.size = NSSize(width: width, height: height)
            window.setFrame(frame, display: true)
            return
        }
        switch action {
        case "organize-open": router.showOrganizeForPreview(ShellPreview.organizeFlow(step: 1))
        case "organize-next", "organize-step-2": router.showOrganizeForPreview(ShellPreview.organizeFlow(step: 2))
        case "organize-step-1": router.showOrganizeForPreview(ShellPreview.organizeFlow(step: 1))
        case "organize-step-3": router.showOrganizeForPreview(ShellPreview.organizeFlow(step: 3))
        case "organize-step-4": router.showOrganizeForPreview(ShellPreview.organizeFlow(step: 4))
        case "shortcuts-open": router.showsShortcuts = true
        case "shortcuts-close": router.showsShortcuts = false
        case "unsync-open": router.unsyncingCourseID = 104
        case "add-sheet-open": router.addingWebexLesson = true
        case "add-sheet-close": router.addingWebexLesson = false
        case "go-home": router.go(.home)
        case "go-watchlist": router.go(.watchlist)
        case "go-news": router.go(.news)
        case "tour-start": TourController.shared.start()
        case "tour-next": TourController.shared.next()
        case "tour-back": TourController.shared.back()
        default:
            if action.hasPrefix("tour-step-"), let step = Int(action.dropFirst("tour-step-".count)) { TourController.shared.go(step) }
            if action.hasPrefix("go-course-"), let id = Int64(action.dropFirst("go-course-".count)) { router.go(.course(id)) }
            if action.hasPrefix("sync-state-") { router.previewSyncState = ShellSyncState(rawValue: String(action.dropFirst("sync-state-".count))) }
        }
    }
}

@MainActor enum ShellPreview {
    /// `--home-courses=N` (harness only): how many courses the sample syncs, 4 by default and 7 for
    /// the prototype's `courses: 7` boards.
    static var homeCourseCount: Int {
        ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--home-courses=") }).flatMap { Int($0.dropFirst("--home-courses=".count)) }.map { min(max($0, 4), 7) } ?? 4
    }

    /// The two further courses the seven-course state adds (ACA, ML), after the prototype's data.
    static let extraCourses: [RemoteCourseSummary] = [("Advanced Computer Architectures", 108), ("Machine Learning", 109)]
        .map { RemoteCourseSummary(id: $0.1, shortName: String($0.1), displayName: $0.0, isVisible: true, startDate: nil, endDate: nil) }

    /// The synced courses of the sample, in the prototype's order: NAML, AMSC, PC, NMPDE, then QP, ACA, ML.
    static func sampleCourses(count: Int) -> [RemoteCourseSummary] {
        let order = courses.prefix(5) + extraCourses
        return Array(order.prefix(max(4, min(count, 7))))
    }

    /// The prototype's courses: five synced, two not.
    static let courses: [RemoteCourseSummary] = [
        ("Numerical Analysis for Machine Learning", 101),
        ("Advanced Methods for Scientific Computing", 102),
        ("Parallel Computing", 103),
        ("Numerical Methods for Partial Differential Equations", 104),
        ("Quantum Physics", 105),
        ("Fisica Tecnica", 106),
        ("Economia e organizzazione aziendale", 107),
    ].map { RemoteCourseSummary(id: $0.1, shortName: String($0.1), displayName: $0.0, isVisible: true, startDate: nil, endDate: nil) }

    /// The board's last sync: Novità «9 dall'ultima sincronizzazione» (NAML 4 new + 1 updated, AMSC 2,
    /// NMPDE 2), the sidebar's blue badges 4 · 2 · 2, Home's «5 file nuovi». Sample data only.
    static var lastSync: SyncCompletionSummary {
        let calendar = PreviewClock.calendar
        let at = calendar.date(bySettingHour: 10, minute: 42, second: 0, of: PreviewClock.now) ?? PreviewClock.now
        func count(_ id: Int64, added: Int, updated: Int = 0) -> CourseSyncCount {
            CourseSyncCount(courseID: id, courseFolder: courses.first { $0.id == id }?.displayName ?? "", added: added, updated: updated,
                            items: (0..<added).map { SyncedItem(id: "a\(id)-\($0)", name: "Lecture \($0 + 1).pdf", kind: .added) }
                                + (0..<updated).map { SyncedItem(id: "u\(id)-\($0)", name: "Exam \($0 + 1).pdf", kind: .updated) })
        }
        return SyncCompletionSummary(completedAt: at, added: 5, updated: 1, unchanged: 140, preservedLocal: 0, conflicts: 0, failures: 0,
                                     perCourse: [count(101, added: 4, updated: 1), count(102, added: 2), count(104, added: 2)])
    }

    /// `true` while the screenshot harness runs, so sample-only counts (the sidebar's Watchlist «5»)
    /// can stand in for what the isolated controller has no data for.
    static var isRunning: Bool { arguments.contains("--shell-preview") }

    /// The board's three files to resolve (Novità's amber «3»): files Moodle no longer lists, which
    /// the user had edited. Shown only; nothing in the harness acts on them by itself.
    static var pendingChanges: [RemoteChange] {
        let root = UUID()
        return [(101, "Numerical Analysis for Machine Learning/Problem set 8.pdf"),
                (103, "Parallel Computing/Lab 06 - OpenMP.pdf"),
                (104, "Numerical Methods for Partial Differential Equations/Notes week 9.pdf")].compactMap { course, path in
            (try? RelativePath(path)).map {
                RemoteChange(rootID: root, courseID: Int64(course), remoteID: "pending-\(course)", kind: .removed, relativePath: $0,
                             localSHA256: "preview", isLocallyModified: true)
            }
        }
    }

    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    private static func value(_ name: String) -> String? {
        arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }

    /// Scrolls the leftmost scroll view (the sidebar's list) by `offset` points.
    private static func scrollSidebar(in window: NSWindow, by offset: CGFloat) {
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        guard let root = window.contentView,
              let list = scrollViews(root).min(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }) else { return }
        let clip = list.contentView
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y + offset))
        list.reflectScrolledClipView(clip)
    }

    /// `--unsync` or `--unsync=<id>`: the course whose «Non sincronizzare più» alert opens (NMPDE, 104, by default).
    private static var unsyncID: Int64? {
        if let id = value("unsync").flatMap(Int64.init) { return id }
        return arguments.contains("--unsync") ? 104 : nil
    }

    /// Shows the requested preview; `false` without `--shell-preview`.
    static func start(_ authentication: WeBeepAuthenticationController) -> Bool {
        guard arguments.contains("--shell-preview") else { return false }
        // `--language=it|en`: the preview controller resolves English when it starts in onboarding,
        // so captures compared with the Italian boards set the language explicitly. It writes only
        // the isolated preview defaults, as the EN/IT control does.
        if let language = value("language").flatMap(AppLanguage.init(rawValue:)) { authentication.setLanguage(language) }
        if LectureSample.startPreviewIfRequested() { return true }
        if value("page") == "onboarding-host" {
            showOnboardingHost(authentication)
            return true
        }
        if OnboardingSample.start(arguments: arguments) { return true }
        let dark = PreviewFlags.isDark
        // Home's prototype sample (no Polimi session here); `--home-marked` marks NAML's lesson in
        // progress once, for the AppMarked board.
        HomeSample.start(marked: arguments.contains("--home-marked"), noNewFiles: arguments.contains("--home-no-new"),
                         allDone: arguments.contains("--home-pari"), recordingsOff: arguments.contains("--home-norec"), courseCount: homeCourseCount)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if arguments.contains("--menus") {
            showMenus(authentication)
            return true
        }
        if value("page") == "settings" {
            showSettings(authentication)
            return true
        }
        CourseLessonsSample.active = CourseLessonsSample()
        let controller = ConfigurationWindowController.shared
        let page: ShellPage = switch value("page") {
        case "watchlist": .watchlist
        case "news": .news
        case "course": .course(value("course").flatMap(Int64.init) ?? 101)
        case "unsynced": .unsynced
        case "lecture": .lecture(LectureSample.route)
        default: .home
        }
        // The Watchlist page and the «Aggiungi» sheet draw the prototype's lessons (`WatchlistSample`).
        if page == .watchlist { WatchlistSample.start(addSheet: arguments.contains("--add-sheet")) }
        controller.show(authentication, route: .page(page))
        installSampleArtwork(authentication)
        controller.router.previewSyncState = value("sync-state").flatMap(ShellSyncState.init(rawValue:)) ?? .ok  // the boards are the prototype's default `sync: ok` (pending files show as a banner, not an amber dot)
        if arguments.contains("--shortcuts") { controller.router.showsShortcuts = true }
        // `--tour=0..9`: the first-launch Tour at that step's final frame, over whichever page the other flags show.
        if let step = value("tour").flatMap(Int.init) { TourController.shared.showForPreview(step: step) }
        if page == .watchlist, arguments.contains("--add-sheet") { controller.router.addingWebexLesson = true }
        if let step = value("organize").flatMap(Int.init) { controller.router.showOrganizeForPreview(organizeFlow(step: step)) }
        // `--unsync[=id]` (default NMPDE, AppUnsync) and `--rename[=id]` open the in-window alerts.
        if let id = unsyncID { controller.router.unsyncingCourseID = id }
        // Isolated fixture for the unsynced-course confirmation, without touching a real account.
        if let id = value("sync-course").flatMap(Int64.init) { controller.router.go(.course(id)) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            if let window = NSApp.windows.first(where: { $0 is ConfigurationWindow }) {
                // The default size (the mockup's 1280 × 820), `--width=` / `--height=` (`--min`
                // for `contentMinSize`), or `--fullscreen`.
                var size = arguments.contains("--min") ? ConfigurationWindowController.contentMinSize : ConfigurationWindowController.defaultContentSize
                if let width = value("width").flatMap(Double.init) { size.width = width }
                if let height = value("height").flatMap(Double.init) { size.height = height }
                window.setContentSize(size)
                if arguments.contains("--fullscreen") {
                    window.toggleFullScreen(nil)
                    try? await Task.sleep(for: .milliseconds(1500))
                }
                try? await Task.sleep(for: .milliseconds(300))
                // The window's real minimum (what a user's drag stops at), to check it against
                // `contentMinSize` in the screenshots' notes.
                fputs("shell-preview-minimum \(Int(window.contentMinSize.width))x\(Int(window.contentMinSize.height)) frame \(Int(window.frame.width))x\(Int(window.frame.height))\n", stderr)
                fputs("shell-preview-window \(window.windowNumber)\n", stderr)
                // `--window-origin=x,y` (screen points from the top-left): a fixed position, so runs line up.
                if let origin = value("window-origin")?.split(separator: ",").compactMap({ Double($0) }), origin.count == 2, let screen = window.screen {
                    window.setFrameTopLeftPoint(NSPoint(x: origin[0], y: screen.frame.maxY - origin[1]))
                }
                PreviewFlags.scheduleTriggers(router: controller.router, window: window)
                if let point = value("context-menu-at") { openContextMenu(in: window, at: point) }
                // `--click-at=x,y[;x,y…]` (points from the content's top-left): real mouse-down/up events
                // through `NSWindow.sendEvent`, then the router's state, to prove which control took each click.
                if let spec = value("click-at") { await clickProbe(in: window, spec: spec, router: controller.router) }
                // `--sidebar-scroll=N` (with a short `--height=`): scrolls the sidebar's list N pt,
                // to check that its rows clip below the traffic-light strip.
                if let offset = value("sidebar-scroll").flatMap(Double.init) { scrollSidebar(in: window, by: offset) }
                if value("tour") == "1", let panel = NSApp.windows.first(where: { $0 is MenuPanelWindow && $0.isVisible }) {
                    fputs("shell-preview-tour-panel \(panel.windowNumber) frame \(panel.frame)\n", stderr)
                }
                await PreviewFlags.announceReady()
                // `--shell-snapshot=<png>`: the window's views drawn offscreen (2x), for when the screen is
                // locked or asleep and `screencapture -l` cannot read the window. Layers with live blur
                // (glass) are approximated; layout, fonts, colours and sizes are exact.
                if let path = (value("shell-snapshot") ?? value("snapshot")) {
                    if let delay = value("snapshot-delay").flatMap(Double.init), delay.isFinite, delay > 0 {
                        try? await Task.sleep(for: .seconds(delay))
                    }
                    guard let view = window.contentView?.superview ?? window.contentView else { return }
                    let bounds = view.bounds
                    if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                        rep.size = bounds.size
                        view.cacheDisplay(in: bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        fputs("shell-preview-snapshot \(path)\n", stderr)
                    }
                }
            }
        }
        return true
    }

    /// `--artwork=tall|wide` (harness only): course pictures for 101 (the given shape) and 102 (the other),
    /// none for 103+, so the cover's picture can be compared with the plain hue. Drawn locally, no network.
    private static func installSampleArtwork(_ authentication: WeBeepAuthenticationController) {
        // `--artwork-courses=104,103`: a square picture for those courses only (the «Non sincronizzare più» alert's tile,
        // sidebar rows), independent of `--artwork`.
        if let list = value("artwork-courses") {
            let square = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
                NSColor.systemPink.setFill(); rect.fill()
                NSColor.white.withAlphaComponent(0.35).setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: rect.width * 0.25, dy: rect.height * 0.25)).fill()
                return true
            }
            for id in list.split(separator: ",").compactMap({ Int64($0) }) { authentication.courseArtwork.installPreviewImage(square, for: id) }
        }
        guard let shape = value("artwork") else { return }
        func picture(_ size: NSSize, _ colour: NSColor) -> NSImage {
            NSImage(size: size, flipped: false) { rect in
                colour.setFill(); rect.fill()
                NSColor.white.withAlphaComponent(0.4).setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: rect.width * 0.2, dy: rect.height * 0.2)).fill()
                return true
            }
        }
        let tall = picture(NSSize(width: 300, height: 1200), .systemOrange)
        let wide = picture(NSSize(width: 1600, height: 300), .systemTeal)
        authentication.courseArtwork.installPreviewImage(shape == "tall" ? tall : wide, for: 101)
        authentication.courseArtwork.installPreviewImage(shape == "tall" ? wide : tall, for: 102)
    }

    /// `--click-at=x,y[;x,y...]`: real mouse-down/up events through `NSWindow.sendEvent` at points from the
    /// content's top-left, then which router state changed, to prove which control took each click.
    private static func clickProbe(in window: NSWindow, spec: String, router: ShellRouter?) async {
        for item in spec.split(separator: ";") {
            let parts = item.split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2, let content = window.contentView else { continue }
            let location = NSPoint(x: parts[0], y: content.bounds.height - parts[1])
            let before = (router?.organizingCourseID, router?.showsShortcuts, router?.syncingCourseID, router?.unsyncingCourseID)
            window.makeKeyAndOrderFront(nil)
            // Hover first (as a real pointer does) so hover-only controls exist when the click lands.
            if let move = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                window.sendEvent(move)
            }
            try? await Task.sleep(for: .milliseconds(300))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    window.sendEvent(event)
                }
            }
            try? await Task.sleep(for: .milliseconds(400))
            let after = (router?.organizingCourseID, router?.showsShortcuts, router?.syncingCourseID, router?.unsyncingCourseID)
            fputs("shell-preview-click \(item) windows=\(NSApp.windows.filter(\.isVisible).map { String(describing: type(of: $0)) + ":" + $0.title }) organize=\(after.0 != before.0) shortcuts=\(after.1 != before.1) other=\(after.2 != before.2 || after.3 != before.3)\n", stderr)
            router?.showsShortcuts = false
            router?.organizingCourseID = nil
        }
    }

    /// `--context-menu-at=x,y` (points from the window's top-left): right-clicks there inside the
    /// harness window, so the real native context menu (e.g. `CourseOrganizeScreen.courseMenu` on a
    /// sidebar course) opens as AppKit draws it, for the AppCourseMenu board. Nothing is clicked
    /// outside this process. While the menu tracks, a common-mode timer prints the menu window's
    /// number and both windows' screen bounds (`shell-preview-menu <n> x y w h`,
    /// `shell-preview-frame x y w h`) so the two captures can be composed.
    /// Draws `window`'s own views into a PNG in this process (no screen capture): AppKit's menus
    /// cannot be captured with `screencapture -l`.
    private static func writeSnapshot(of window: NSWindow, to path: String) {
        guard let view = window.contentView?.superview ?? window.contentView else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func openContextMenu(in window: NSWindow, at spec: String) {
        let parts = spec.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2, let content = window.contentView else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        let windowNumber = window.windowNumber
        let timer = Timer(timeInterval: 1.5, repeats: false) { _ in
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == pid {
                guard let number = info[kCGWindowNumber as String] as? Int,
                      let bounds = info[kCGWindowBounds as String] as? [String: Double] else { continue }
                let rect = "\(Int(bounds["X"] ?? 0)) \(Int(bounds["Y"] ?? 0)) \(Int(bounds["Width"] ?? 0)) \(Int(bounds["Height"] ?? 0))"
                if number == windowNumber {
                    fputs("shell-preview-frame \(rect)\n", stderr)
                } else if (info[kCGWindowLayer as String] as? Int ?? 0) > 0 {
                    fputs("shell-preview-menu \(number) \(rect)\n", stderr)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let snapshot = Timer(timeInterval: 2, repeats: false) { _ in
            Task { @MainActor in
                for other in NSApp.windows where other !== window && other.isVisible {
                    fputs("shell-preview-appwindow \(type(of: other)) level \(other.level.rawValue) \(other.frame)\n", stderr)
                    // Only the popup menu itself: other visible windows would overwrite the file.
                    if let path = value("menu-snapshot"), other.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                        writeSnapshot(of: other, to: path)
                    }
                }
            }
        }
        RunLoop.main.add(snapshot, forMode: .common)
        let location = NSPoint(x: parts[0], y: content.bounds.height - parts[1])
        if let event = NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            // From the run loop, not from this main-actor job: the menu's tracking loop nests inside
            // whoever sends the click, and a main-actor job would hold back the snapshot's hop until
            // the menu closes (it used to need an `assumeIsolated` instead, #767).
            window.perform(#selector(NSWindow.sendEvent(_:)), with: event, afterDelay: 0, inModes: [.common])
        }
    }

    /// `--page=onboarding-host [--onboarding-step=1|2|3] [--connected] [--switch-language=en|it]`: the real
    /// onboarding in the real window (`ConfigurationWindowController`, `BeepbarShellView`), on the
    /// isolated preview controller. `--switch-language` changes the language 3 s after opening,
    /// as the EN/IT segment does, so a capture shows whether the step survives the switch (#346).
    private static func showOnboardingHost(_ authentication: WeBeepAuthenticationController) {
        NSApp.appearance = NSAppearance(named: PreviewFlags.isDark ? .darkAqua : .aqua)
        OnboardingView.previewInitialStep = value("onboarding-step").flatMap(Int.init).flatMap { OnboardingModel.Step(rawValue: $0 - 1) }
        authentication.setNeedsOnboardingForTesting(true)
        // Steps 1 and 2 are first-launch screens (no credential); step 3 is the board's connected WeBeep.
        if value("onboarding-step") != "3", !arguments.contains("--connected") { authentication.clearStoredCredentialForPreview() }
        if value("onboarding-step") == "3" { authentication.setPreviewAccountName("Fabio Zorloni") }
        let controller = ConfigurationWindowController.shared
        controller.show(authentication)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if let window = NSApp.windows.first(where: { $0 is ConfigurationWindow }) {
                fputs("shell-preview-window \(window.windowNumber)\n", stderr)
                await PreviewFlags.announceReady()
            }
            if let language = value("switch-language").flatMap(AppLanguage.init(rawValue:)) {
                try? await Task.sleep(for: .seconds(3))
                authentication.setLanguage(language)
                fputs("shell-preview-language \(language.rawValue)\n", stderr)
            }
        }
    }

    /// `--page=settings [--tab=general|look|sync|lessons|account|agents|advanced] [--forget] [--signed-out]`: the Settings window (3h).
    /// `--signed-out` shows the Account pane before the first sign-in, with the university picker (#1066).
    private static func showSettings(_ authentication: WeBeepAuthenticationController) {
        let tab = value("tab").flatMap(SettingsTab.init(rawValue:)) ?? .general
        let section: SettingsSection = switch tab {
        case .general: .general
        case .look: .appearance
        case .sync: .sync
        case .lessons: .recordings
        case .account: .account
        case .agents: .terminal
        case .advanced: .privacy
        }
        TerminalSettingsSection.previewBundlePath = "/Applications/BeepBar.app"
        // The boards' values: Polimi sign-in expiring in 7 days, player at 1,5x, levelled audio.
        authentication.recordings.setPreviewSessionExpiration(PreviewClock.now.addingTimeInterval(7 * 86_400 + 3_600))
        DefaultSpeedModel.set(1.5, .standard)
        authentication.recordings.setAudioPreference(.levelled)
        if let editor = PreviewFlags.paletteEditor { SettingsWindowController.shared.openEditorForPreview(editor) }
        if arguments.contains("--signed-out") { authentication.clearStoredCredentialForPreview() }
        SettingsWindowController.shared.show(authentication, section: section, previewForget: arguments.contains("--forget"))
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if let number = SettingsWindowController.shared.windowNumberForPreview {
                fputs("shell-preview-window \(number)\n", stderr)
                await PreviewFlags.announceReady()
            }
            // `--click-at=x,y[;x,y…]` (points from the content's top-left): real clicks into the
            // Settings window, e.g. the «Aspetto» segments, to prove the choice repaints live.
            if let spec = value("click-at"), let window = SettingsWindowController.shared.windowForPreview {
                await clickProbe(in: window, spec: spec, router: nil)
                try? await Task.sleep(for: .milliseconds(600))
                await PreviewFlags.announceReady()
            }
            // `--then-tab=<tab>`: switches pane after a delay and logs the window frame before and
            // after, to prove the window keeps the first pane's size.
            if let next = value("then-tab").flatMap(SettingsTab.init(rawValue:)) {
                fputs("shell-preview-frame-before \(SettingsWindowController.shared.frameForPreview)\n", stderr)
                try? await Task.sleep(for: .milliseconds(900))
                SettingsWindowController.shared.selectTabForPreview(next)
                try? await Task.sleep(for: .milliseconds(1200))
                fputs("shell-preview-frame-after \(SettingsWindowController.shared.frameForPreview)\n", stderr)
                fputs("shell-preview-window \(SettingsWindowController.shared.windowNumberForPreview ?? 0)\n", stderr)
            }
            // `--snapshot=<png>`: renders the window's views offscreen, for when the window cannot
            // be captured from the screen (it is on another Space, e.g. behind a full-screen app).
            if let path = value("snapshot") {
                try? await Task.sleep(for: .milliseconds(800))
                SettingsWindowController.shared.writePreviewSnapshot(to: path)
                fputs("shell-preview-snapshot \(path)\n", stderr)
            }
        }
    }

    /// The app menus as `ShellMenuCatalog` lists them, on a course page with the player open, so
    /// every menu shows its items and their enabled state side by side.
    private static func showMenus(_ authentication: WeBeepAuthenticationController) {
        let context = menuContext(authentication)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1260, height: 760), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = tr("Menu dell'app", "App menus")
        window.contentView = NSHostingView(rootView: MenusPreview(context: context))
        window.isReleasedWhenClosed = false
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        menusWindow = window
        fputs("shell-preview-window \(window.windowNumber)\n", stderr)
    }

    private static var menusWindow: NSWindow?

    /// A course page with the player open, so every menu shows its items and their enabled state.
    static func menuContext(_ authentication: WeBeepAuthenticationController) -> MenuCommandContext {
        MenuCommandContext(hasWindow: true, page: .course(101), courses: ShellLiveState.groups(authentication).synced, canSynchronize: true,
                           hasRoot: true, showsRecordings: true, canAddWebexLesson: true, isPlayerOpen: true, canGoBack: true)
    }

    /// An isolated controller with the prototype's sample, for the Xcode `#Preview`s: a throwaway
    /// root, defaults and Recordings folder (`init(testRootURL:)`), and a credential vault that
    /// reads and writes nothing, so a canvas render never sees the installed app's token or data.
    /// `--organize=1…4`: the Organize sheet at that step for NAML, from the synthetic plan of
    /// the boards (AppSheetOrganize, AppOrganize2–4). Nothing is read or moved.
    static func organizeFlow(step: Int) -> CourseOrganizeFlow {
        func move(_ from: String, _ to: String) -> OrganizePlan.Move { .init(from: from, to: to) }
        let svd = "1 · Algebra lineare e SVD", opt = "2 · Ottimizzazione", nn = "3 · Reti neurali"
        let plan = OrganizePlan(layout: .module, moveEditedFiles: true, moves: [
            move("Slide/Lecture 05 - Principal component analysis.pdf", "\(svd)/Lecture 05 - Principal component analysis.pdf"),
            move("Slide/Lecture 15 - Gradient descent.pdf", "\(opt)/Lecture 15 - Gradient descent.pdf"),
            move("Slide/Lecture 16 - Adam.pdf", "\(opt)/Lecture 16 - Adam.pdf"),
            move("Esercitazioni/Lab 06 - Gradient descent.ipynb", "\(opt)/Lab 06 - Gradient descent.ipynb"),
            move("Problem set/Problem set 8.pdf", "\(opt)/Problem set 8.pdf"),
            move("Problem set/Problem set 9.pdf", "\(opt)/Problem set 9.pdf"),
            move("Slide/Lecture 22 - Convolutional networks.pdf", "\(nn)/Lecture 22 - Convolutional networks.pdf"),
            move("Slide/Lecture 23 - Training in practice.pdf", "\(nn)/Lecture 23 - Training in practice.pdf"),
            move("Slide/Lecture 24 - Graph neural networks.pdf", "\(nn)/Lecture 24 - Graph neural networks.pdf"),
            move("Esercitazioni/Lab 07 - Autodiff.ipynb", "\(nn)/Lab 07 - Autodiff.ipynb"),
        ], unmoved: ["Esami/Exam 2025-06-16.pdf", "Esami/Exam rules 2025.pdf", "I tuoi file/Appunti L15.md", "I tuoi file/Homework 3.ipynb"],
           trackedCount: 14, waitingCount: 0, keptEditedCount: 0, datesDoNotSeparateWeeks: false)
        let organizeStep = OrganizeStep(rawValue: min(3, max(0, step - 1))) ?? .choose
        return CourseOrganizeFlow(previewCourseID: 101, abbreviation: "NAML", folderName: "NAML", service: PreviewOrganizeService(),
                                  step: organizeStep, current: organizeStep == .done ? .module : .webeep, target: .module,
                                  moduleNames: ["Algebra lineare e SVD", "Ottimizzazione", "Reti neurali"],
                                  plan: plan, progress: (6, 10))
    }

    static func sampleController() -> WeBeepAuthenticationController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-preview-\(UUID().uuidString)", isDirectory: true)
        let controller = WeBeepAuthenticationController(
            testRootURL: root,
            credentialVault: CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { _ in }))
        controller.loadShellPreviewSample()
        return controller
    }

    /// The window's content as a board shows it: the shell on `page` at the `.win` size.
    static func board(_ page: ShellPage, shortcuts: Bool = false, homeMarked: Bool = false) -> some View {
        HomeSample.start(marked: homeMarked)
        let controller = sampleController()
        // The board shows lessons 16–18 selected, with the selection bar.
        let sample = CourseLessonsSample()
        sample.preselected = 16...18
        CourseLessonsSample.active = sample
        let router = ShellRouter()
        router.go(page)
        router.showsShortcuts = shortcuts
        return BeepbarShellView(authentication: controller, recordings: controller.recordings, router: router)
            .frame(width: ShellMetrics.windowWidth, height: ShellMetrics.windowHeight)
    }

    /// One app menu as the board draws it.
    static func menuBoard(_ menu: ShellMenuID) -> some View {
        MenusPreview(context: menuContext(sampleController()), menus: [menu]).frame(width: 220)
    }
}

// One preview per board of the shell slice (#337), light and dark, with the prototype's sample.
// Compare each with `docs/new-ui/design/boards/<Board>.webp` (`design` branch) in the Xcode canvas. DEBUG only, so
// the Release build has none of this. The harness (`--shell-preview`) stays the screenshot source.
#Preview("AppHome") { ShellPreview.board(.home).preferredColorScheme(.light) }
#Preview("AppHomeDark") { ShellPreview.board(.home).preferredColorScheme(.dark) }
#Preview("AppMarked") { ShellPreview.board(.home, homeMarked: true).preferredColorScheme(.light) }
#Preview("AppMarkedDark") { ShellPreview.board(.home, homeMarked: true).preferredColorScheme(.dark) }
#Preview("AppCourse") { ShellPreview.board(.course(101)).preferredColorScheme(.light) }
#Preview("AppCourseDark") { ShellPreview.board(.course(101)).preferredColorScheme(.dark) }
#Preview("AppMenuLesson") { ShellPreview.menuBoard(.lesson).preferredColorScheme(.light) }
#Preview("AppMenuLesson dark") { ShellPreview.menuBoard(.lesson).preferredColorScheme(.dark) }
#Preview("AppMenuView") { ShellPreview.menuBoard(.view).preferredColorScheme(.light) }
#Preview("AppMenuView dark") { ShellPreview.menuBoard(.view).preferredColorScheme(.dark) }
#Preview("AppMenuFile") { ShellPreview.menuBoard(.file).preferredColorScheme(.light) }
#Preview("AppMenuFile dark") { ShellPreview.menuBoard(.file).preferredColorScheme(.dark) }
#Preview("AppShortcuts") { ShortcutsSheet().preferredColorScheme(.light) }
#Preview("AppShortcutsDark") { ShortcutsSheet().preferredColorScheme(.dark) }

/// Every app menu as a column: titles, shortcuts, checkmarks, headers, disabled items greyed.
private struct MenusPreview: View {
    let context: MenuCommandContext
    /// All menus side by side (the harness), or the one a board shows (the `#Preview`s).
    var menus: [ShellMenuID] = ShellMenuID.allCases

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(menus) { menu in
                VStack(alignment: .leading, spacing: 3) {
                    Text(menu.title).font(.system(size: 13, weight: .bold)).padding(.bottom, 4)
                    ForEach(ShellMenuCatalog.entries(menu, context: context)) { entry in
                        switch entry {
                        case .separator: Divider().padding(.vertical, 2)
                        case .header(let title): Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 2)
                        case .item(let item):
                            HStack(spacing: 4) {
                                Text(item.isChecked ? "✓" : " ").frame(width: 10)
                                Text(item.title).lineLimit(1)
                                Spacer(minLength: 6)
                                Text(item.shortcut?.menuGlyph ?? "").foregroundStyle(.secondary)
                            }
                            .font(.system(size: 12))
                            .opacity(item.isEnabled ? 1 : 0.4)
                        }
                    }
                }
                .frame(width: 166, alignment: .topLeading)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
#endif

/// The fidelity harness can freeze its sample data without affecting a normal app launch. The
/// flag is deliberately accepted only by DEBUG `--ui-preview` processes; every other path keeps
/// reading the wall clock.
enum PreviewClock {
    private static let sampleNow: Date? = {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--ui-preview"),
              let value = arguments.first(where: { $0.hasPrefix("--sample-now=") }) else { return nil }
        return ISO8601DateFormatter().date(from: String(value.dropFirst("--sample-now=".count)))
#else
        nil
#endif
    }()

    static var now: Date { sampleNow ?? Date() }

    /// Fidelity boards are specified in Europe/Rome. The regular app still formats using the
    /// user's current calendar and time zone because `sampleNow` is nil outside the harness.
    static var calendar: Calendar {
        var calendar = Calendar.current
        if sampleNow != nil { calendar.timeZone = TimeZone(identifier: "Europe/Rome") ?? calendar.timeZone }
        return calendar
    }
}

#if DEBUG
/// The harness's Organize service: answers nothing and moves nothing.
@MainActor final class PreviewOrganizeService: CourseOrganizeService {
    var platformName: String { "WeBeep" }
    var organizeSheet: OrganizeSnapshot? { nil }
    var organizeSheets: AnyPublisher<OrganizeSnapshot?, Never> { Empty().eraseToAnyPublisher() }
    func submitFolders(_ command: EngineCommand) -> EngineStatus { .state }
    func settleFolders() async {}
}
#endif
