import AppKit
import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp

extension ProbeHostedUI {
    @MainActor struct ShellGeometryTests {
        /// The toolbar action and shortcut reach the real split in either direction.
        @Test func nativeSidebarToggleAndShortcut() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            try await shell.settle { shell.toggle != nil && shell.sidebar != nil }
            let sidebar = try #require(shell.sidebar)
            let initial = try #require(shell.toggle)
            let frame = initial.convert(initial.bounds, to: nil)
            let column = sidebar.viewController.view.convert(sidebar.viewController.view.bounds, to: nil)
            let trafficLight = try #require(shell.window.standardWindowButton(.closeButton))
            #expect(frame.maxX <= column.maxX && frame.minX > column.midX)
            #expect(abs(frame.midY - trafficLight.convert(trafficLight.bounds, to: nil).midY) <= 2)
            #expect(!sidebar.isCollapsed)
            if #available(macOS 26, *) {
                let splitView = try #require(shell.split?.splitView)
                try await shell.settle { MeasuredShell.views(in: splitView).contains { $0 is NSGlassEffectView } }
                #expect(MeasuredShell.views(in: splitView).contains { $0 is NSGlassEffectView })
            }
            try shell.clickToggle()
            try await shell.settle { sidebar.isCollapsed }
            #expect(sidebar.isCollapsed)
            let restore = try #require(shell.toggle)
            #expect(!restore.isHiddenOrHasHiddenAncestor)
            try shell.clickToggle()
            try await shell.settle { !sidebar.isCollapsed }
            #expect(!sidebar.isCollapsed)

            for collapsed in [true, false] {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command],
                                                         timestamp: 0, windowNumber: shell.window.windowNumber, context: nil,
                                                         characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
                #expect(shell.window.performKeyEquivalent(with: event))
                try await shell.settle { sidebar.isCollapsed == collapsed }
                #expect(sidebar.isCollapsed == collapsed)
            }

            // AppKit owns divider collapse. The same toolbar item must be able to reopen it.
            sidebar.isCollapsed = true
            try await shell.settle { sidebar.isCollapsed }
            try shell.clickToggle()
            try await shell.settle { !sidebar.isCollapsed }
            #expect(!sidebar.isCollapsed)

            shell.router.go(.activity)
            try await shell.settle { shell.window.title == "Attività" && shell.toggle != nil }
            #expect(shell.toggle != nil, "the toggle must survive a page without SwiftUI toolbar actions")
        }

        /// The first launch hosts onboarding in the window and the shell replaces it in the same
        /// hosting controller. The sidebar toggle and the toolbar search come from the SwiftUI
        /// toolbar the shell declares, so they must exist after that late switch exactly as when the
        /// shell is there from the start (the window is created with the full-size style mask).
        @Test func shellAfterOnboardingHasToggleSearchAndFullSizeSplit() async throws {
            let shell = try await MeasuredShell(onboarding: true)
            defer { shell.close() }
            try await shell.settle { shell.window.title == "BeepBar" }
            #expect(shell.window.title == "BeepBar")
            #expect(shell.split == nil, "onboarding shows no split view")
            shell.authentication.setNeedsOnboardingForTesting(false)
            try await shell.settle { shell.window.title == "Corsi" && shell.toggle != nil && shell.search?.placeholderString == "Cerca corsi" && shell.split != nil }
            try await Task.sleep(for: .milliseconds(150))
            #expect(shell.window.title == "Corsi")
            #expect(!shell.window.subtitle.isEmpty, "Courses' subtitle")
            #expect(shell.toggle != nil, "the system sidebar toggle must exist after onboarding")
            #expect(shell.search?.placeholderString == "Cerca corsi")
            let split = try #require(shell.split)
            let host = try #require(shell.window.contentView)
            #expect(split.splitView.convert(split.splitView.bounds, to: host) == host.bounds)
            // The toggle still works: it is the system item, not a leftover.
            let sidebar = try #require(shell.sidebar)
            try shell.clickToggle()
            try await shell.settle { sidebar.isCollapsed }
            #expect(sidebar.isCollapsed)
        }

        /// ⌃⌘S after SwiftUI itself changed the visibility: collapsing with the system toggle
        /// button makes SwiftUI write `.detailOnly` back into the router, so one press of the
        /// shortcut (which flips the router's value) must open the sidebar, not need two.
        @Test func shortcutOpensTheSidebarCollapsedByTheSystemToggle() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            try await shell.settle { shell.toggle != nil && shell.sidebar != nil }
            let sidebar = try #require(shell.sidebar)
            try shell.clickToggle()
            try await shell.settle { sidebar.isCollapsed }
            #expect(sidebar.isCollapsed)
            try await shell.settle { shell.router.columnVisibility == .detailOnly }
            #expect(shell.router.columnVisibility == .detailOnly, "SwiftUI writes the collapse back into the router")
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command],
                                                     timestamp: 0, windowNumber: shell.window.windowNumber, context: nil,
                                                     characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
            #expect(shell.window.performKeyEquivalent(with: event))
            try await shell.settle { !sidebar.isCollapsed }
            #expect(!sidebar.isCollapsed, "one press must reopen the sidebar")
        }

        /// The full navigation sequence exercises the window's chrome at its supported minimum.
        @Test func navigationKeepsContentBelowTitlebarAndSearchInsideWindow() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            let name = RecordingsPresentation.courseName(course)
            let widths = [ConfigurationWindowController.defaultContentSize, NSSize(width: 1000, height: 640),
                          ConfigurationWindowController.contentMinSize]
            for size in widths {
                shell.router.go(.home)
                shell.window.setContentSize(size)
                try await check("Corsi", search: "Cerca corsi")
                authentication.recordings.selectDestination(.course(course.id))
                shell.router.go(.recordings)
                try await shell.settle { authentication.recordings.listing(for: key)?.recordings?.isEmpty == false }
                try await check(name, search: "Cerca lezioni")
                let lesson = try #require(authentication.recordings.listing(for: key)?.recordings?.first)
                if !authentication.recordings.study.contains(lesson) {
                    authentication.recordings.toggleWatchlist(lesson, courseName: name)
                }
                authentication.recordings.selectDestination(.watchlist)
                try await check("Watchlist", search: "Cerca lezioni o corsi")
                shell.router.go(.activity)
                try await check("Attività")
                shell.router.go(.conflicts)
                try await check("Conflitti")
                for section in SettingsSection.visible(isPolimi: true) {
                    shell.router.go(.settings, section: section)
                    try await check(section.title)
                }
                shell.router.closeSettings(showsRecordings: true)
                try await check("Conflitti")
            }

            func check(_ title: String, search prompt: String? = nil) async throws {
                try await shell.settle { shell.window.title == title && shell.search?.placeholderString == prompt && shell.toggle != nil }
                try await Task.sleep(for: .milliseconds(150))
                #expect(shell.window.title == title)
                #expect(shell.window.toolbar?.allowsUserCustomization == false)
                #expect(shell.window.toolbar?.autosavesConfiguration == false)
                let split = try #require(shell.split)
                let sidebar = try #require(shell.sidebar?.viewController.view)
                let detail = try #require(split.splitViewItems.last?.viewController.view)
                let top = shell.window.contentLayoutRect.maxY
                let sidebarRow = try #require(MeasuredShell.firstRow(in: sidebar))
                #expect(sidebarRow.maxY <= top + 1, "\(title): sidebar row \(sidebarRow), title bar starts at \(top)")
                let detailBounds = detail.convert(detail.bounds, to: nil)
                #expect(detailBounds.maxY - detail.safeAreaInsets.top <= top + 1, "\(title): detail content starts above \(top)")
                if let row = MeasuredShell.firstRow(in: detail) {
                    #expect(row.maxY <= top + 1, "\(title): first detail row \(row), title bar starts at \(top)")
                }
                let host = try #require(shell.window.contentView)
                let splitFrame = split.splitView.convert(split.splitView.bounds, to: host)
                #expect(splitFrame == host.bounds, "\(title): split frame \(splitFrame), host bounds \(host.bounds)")
                #expect(shell.window.contentMinSize.width == ConfigurationWindowController.contentMinSize.width)
                #expect(shell.window.contentMinSize.height - host.safeAreaInsets.top == ConfigurationWindowController.contentMinSize.height)
                #expect(abs(host.frame.width - shell.window.frame.width) <= 1)
                if let prompt {
                    let search = try #require(shell.search, "\(title) should show \(prompt)")
                    let frame = search.convert(search.bounds, to: nil)
                    #expect(search.placeholderString == prompt)
                    #expect(frame.minX >= 0 && frame.maxX < shell.window.frame.width && frame.maxY <= shell.window.frame.height)
                } else {
                    #expect(shell.search == nil)
                }
            }
        }

        /// A loaded course presents its summary through the window's native metadata.
        @Test func courseHasWindowTitleAndLiveSubtitle() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            let name = RecordingsPresentation.courseName(course)
            authentication.recordings.selectDestination(.course(course.id))
            shell.router.go(.recordings)
            let summary = "2026 / 27 · 1000 registrazioni · 1000 h · 0/1000 fatte · ~1000 h rimanenti"
            try await shell.settle { shell.window.title == name && shell.window.subtitle == summary }
            #expect(shell.window.title == name)
            #expect(shell.window.subtitle == summary)
            let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
            // With the fixture's loaded rows and no banners, the list starts at the top of
            // the detail. The former title and summary would take up space above it.
            let firstRow = try #require(MeasuredShell.firstRow(in: detail))
            let gap = shell.window.contentLayoutRect.maxY - firstRow.maxY
            #expect((0...20).contains(gap), "the list starts directly below the toolbar")

            let progress = CourseWatchSummary(done: 3, total: 1_000, remainingMinutes: 600, unknownDurationCount: 0)
            let progressText = try #require(RecordingsPresentation.watchSummaryText(progress)).text
            let updated = "2026 / 27 · 1000 registrazioni · 1000 h · \(progressText)"
            authentication.recordings.watchProgress.setSummary(progress, for: key)
            try await shell.settle { shell.window.subtitle == updated }
            #expect(shell.window.subtitle == updated)
        }
    }
}

@MainActor final class MeasuredShell {
    private let fixture: UIFixture
    let window: ConfigurationWindow
    let router = ShellRouter()
    var authentication: WeBeepAuthenticationController { fixture.controller }

    /// `onboarding` builds the window the way a first launch does: hosting onboarding, with the
    /// shell appearing in the same hosting controller once it ends.
    init(appearance: NSAppearance? = nil, onboarding: Bool = false) async throws {
        _ = NSApplication.shared
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "recordings-1000", "--report", "/tmp/ui-fixture-unused-\(UUID().uuidString).json"])
        fixture = try await UIFixture.make(scenario)
        if onboarding { fixture.controller.setNeedsOnboardingForTesting(true) }
        window = ConfigurationWindowController.makeWindow(authentication: fixture.controller, router: router)
        window.appearance = appearance
        window.alphaValue = 0
        window.orderFront(nil)
    }

    func close() {
        window.close()
        fixture.dispose()
    }

    func settle(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            try await Task.sleep(for: .milliseconds(25))
            window.contentView?.superview?.layoutSubtreeIfNeeded()
        } while !condition() && ContinuousClock.now < deadline
    }

    var split: NSSplitViewController? {
        guard let content = window.contentView else { return nil }
        return Self.views(in: content).lazy.compactMap { ($0 as? NSSplitView)?.delegate as? NSSplitViewController }.first
    }

    var sidebar: NSSplitViewItem? { split?.splitViewItems.first }
    var toggle: NSView? {
        window.toolbar?.items.first {
            $0.itemIdentifier == .toggleSidebar || $0.itemIdentifier.rawValue == "com.apple.SwiftUI.navigationSplitView.toggleSidebar"
        }?.view
    }

    func clickToggle() throws {
        let view = try #require(toggle)
        let frame = view.convert(view.bounds, to: nil)
        let point = NSPoint(x: frame.midX, y: frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    var search: NSSearchField? {
        guard let theme = window.contentView?.superview else { return nil }
        return Self.views(in: theme).lazy.compactMap { $0 as? NSSearchField }.first { !$0.isHiddenOrHasHiddenAncestor }
    }

    static func firstRow(in view: NSView) -> NSRect? {
        guard let table = views(in: view).lazy.compactMap({ $0 as? NSTableView }).first, table.numberOfRows > 0 else { return nil }
        for index in 0..<table.numberOfRows {
            let row = table.rect(ofRow: index)
            if row.height > 0 { return table.convert(row, to: nil) }
        }
        return nil
    }

    static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }
}
