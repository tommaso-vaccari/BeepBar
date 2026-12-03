#if DEBUG
import AppKit
import SwiftUI
import BeepbarCore

// The new shell's screenshot harness (issue #337), debug builds only. Literal sample data, the
// isolated preview defaults and database (`--ui-preview`), no account, network or notifications:
//
//   .build/debug/Beepbar --ui-preview --shell-preview [--gallery-scheme=dark]
//       [--sync-state=ok|syncing|pending|polimi|webeep|offline|saver|incomplete|nofolder|norec|caughtup]
//       [--page=home|watchlist|news|course|unsynced] [--shortcuts] [--menus] [--width=W] [--height=H] [--min] [--fullscreen]
//
// Each window prints `shell-preview-window <number>` on stderr for `screencapture -l`.

@MainActor enum ShellPreview {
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

    static var lastSync: SyncCompletionSummary {
        let calendar = Calendar.current
        let at = calendar.date(bySettingHour: 10, minute: 42, second: 0, of: Date()) ?? Date()
        func count(_ id: Int64, _ added: Int, _ updated: Int) -> CourseSyncCount {
            CourseSyncCount(courseID: id, courseFolder: courses.first { $0.id == id }?.displayName ?? "", added: added, updated: updated,
                            items: (0..<added).map { SyncedItem(id: "a\(id)-\($0)", name: "Lecture \($0 + 1).pdf", kind: .added) })
        }
        return SyncCompletionSummary(completedAt: at, added: 6, updated: 1, unchanged: 140, preservedLocal: 0, conflicts: 0, failures: 0,
                                     perCourse: [count(101, 3, 1), count(103, 2, 0), count(105, 1, 0)])
    }

    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    private static func value(_ name: String) -> String? {
        arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }

    /// Shows the requested preview; `false` without `--shell-preview`.
    static func start(_ authentication: WeBeepAuthenticationController) -> Bool {
        guard arguments.contains("--shell-preview") else { return false }
        let dark = value("gallery-scheme") == "dark"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if arguments.contains("--menus") {
            showMenus(authentication)
            return true
        }
        let controller = ConfigurationWindowController.shared
        let page: ShellPage = switch value("page") {
        case "watchlist": .watchlist
        case "news": .news
        case "course": .course(101)
        case "unsynced": .unsynced
        default: .home
        }
        controller.show(authentication, route: .page(page))
        controller.router.previewSyncState = value("sync-state").flatMap(ShellSyncState.init(rawValue:))
        if arguments.contains("--shortcuts") { controller.router.showsShortcuts = true }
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
                fputs("shell-preview-window \(window.windowNumber)\n", stderr)
            }
        }
        return true
    }

    /// The app menus as `ShellMenuCatalog` lists them, on a course page with the player open, so
    /// every menu shows its items and their enabled state side by side.
    private static func showMenus(_ authentication: WeBeepAuthenticationController) {
        let synced = ShellLiveState.groups(authentication).synced
        let context = MenuCommandContext(hasWindow: true, page: .course(101), courses: synced, canSynchronize: true, hasRoot: true,
                                         showsRecordings: true, canAddWebexLesson: true, isPlayerOpen: true, canGoBack: true)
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
}

/// Every app menu as a column: titles, shortcuts, checkmarks, headers, disabled items greyed.
private struct MenusPreview: View {
    let context: MenuCommandContext

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(ShellMenuID.allCases) { menu in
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
