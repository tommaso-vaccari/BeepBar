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
            try await requireSidebar(collapsed: true)
            let restore = try #require(shell.toggle)
            #expect(!restore.isHiddenOrHasHiddenAncestor)
            try shell.clickToggle()
            try await requireSidebar(collapsed: false)

            for collapsed in [true, false] {
                shell.window.makeKeyAndOrderFront(nil)
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command],
                                                         timestamp: 0, windowNumber: shell.window.windowNumber, context: nil,
                                                         characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
                try #require(shell.window.performKeyEquivalent(with: event))
                try await requireSidebar(collapsed: collapsed)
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

            func requireSidebar(collapsed: Bool) async throws {
                // AppKit updates the item and SwiftUI writes back its binding separately.
                // The next shortcut reads the binding, so wait for both before sending it.
                var routerIsCollapsed: Bool { shell.router.columnVisibility == .detailOnly }
                try await shell.settle { sidebar.isCollapsed == collapsed && routerIsCollapsed == collapsed }
                try #require(sidebar.isCollapsed == collapsed, "native sidebar should be \(collapsed ? "collapsed" : "expanded")")
                try #require(routerIsCollapsed == collapsed, "the router should agree with the native sidebar")
            }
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

        /// The Courses toolbar's labels give way before the search field does: pure rule at both
        /// sides of the threshold (the 820 pt window minimum leaves a 580 pt page, far below it).
        /// Guards against labels at narrow widths, which pushed "Cerca corsi" into the overflow.
        @Test func toolbarLabelsNeedRoom() {
            let limit = HomePage.toolbarLabelsMinimumWidth
            #expect(!HomePage.showsToolbarLabels(width: limit - 1))
            #expect(HomePage.showsToolbarLabels(width: limit))
            #expect(!HomePage.showsToolbarLabels(width: ConfigurationWindowController.contentMinSize.width - 240))
            #expect(HomePage.showsToolbarLabels(width: ConfigurationWindowController.defaultContentSize.width))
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
                shell.router.go(.resolveActivity)
                try await check("Attività")
                for section in SettingsSection.visible(isPolimi: true) {
                    shell.router.go(.settings, section: section)
                    try await check(section.title)
                }
                shell.router.closeSettings(showsRecordings: true)
                try await check("Attività")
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

        /// The Recordings table at the spec's geometry, on the real window: lesson rows are 32 pt
        /// (SwiftUI adds 4 pt around a cell's content, so a 32 pt cell gave 40 pt rows), the fixed
        /// Type and Length leave the table at the 820 pt minimum so the Title stays readable (no horizontal scroll),
        /// with the split view still filling the window. Mutation: size the cells at the
        /// row height again and the row check fails; let the Title column go below its minimum and
        /// the width check fails.
        @Test(.timeLimit(.minutes(2))) func courseTableKeepsItsRowsAndColumnsAtTheMinimumWidth() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            authentication.recordings.selectDestination(.course(course.id))
            shell.router.go(.recordings)
            shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
            try await shell.settle { shell.window.title == RecordingsPresentation.courseName(course) && shell.detailTable()?.numberOfRows ?? 0 > 3 }
            try await Task.sleep(for: .milliseconds(150))
            let table = try #require(shell.detailTable())
            let lessonRows = (0..<min(table.numberOfRows, 12)).map { table.rect(ofRow: $0).height }.filter { $0 > 0 && $0 != 28 }
            #expect(!lessonRows.isEmpty && lessonRows.allSatisfy { $0 == RecordingsTableMetrics.rowHeight }, "lesson rows \(lessonRows)")
            let widths = table.tableColumns.map(\.width)
            #expect(widths.count == 5, "Type and Length are left out of a narrow pane: \(widths)")
            #expect(table.tableColumns.map(\.title).contains { $0 == "Tipo" || $0 == "Durata" } == false)
            #expect(widths.first == RecordingsTableMetrics.checkbox && widths.last == RecordingsTableMetrics.bookmark, "columns \(widths)")
            // Every column fits the 820 pt window: the columns plus the system's space between them
            // are no wider than the detail pane, so the table never scrolls sideways. Titles give
            // way only for Type and Length, which a narrow pane leaves out so the Title stays readable.
            let scroll = try #require(table.enclosingScrollView)
            // The pane is the scroll view minus the inset the sidebar overlay occupies.
            let pane = scroll.contentSize.width - scroll.contentInsets.left - scroll.contentInsets.right
            let total = widths.reduce(0, +) + table.intercellSpacing.width * CGFloat(widths.count)
            #expect(total <= pane + 0.5, "columns \(widths) + spacing = \(total) pt in a \(pane) pt pane")
            #expect(widths[1] >= 220, "the title column is readable at 820 pt, \(widths[1])")
            let split = try #require(shell.split)
            let host = try #require(shell.window.contentView)
            #expect(split.splitView.convert(split.splitView.bounds, to: host) == host.bounds)
        }

        /// At the default window size the columns take the board's widths (Type and Length are
        /// only left out of narrow windows) and still fit the pane. Mutation: cap a column below its ideal
        /// width, or drop the ideal, and the width check fails.
        @Test(.timeLimit(.minutes(2))) func courseTableUsesTheBoardWidthsAtTheDefaultSize() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            authentication.recordings.selectDestination(.course(course.id))
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            shell.router.go(.recordings)
            try await shell.settle { shell.window.title == RecordingsPresentation.courseName(course) && shell.detailTable()?.numberOfRows ?? 0 > 3 }
            try await Task.sleep(for: .milliseconds(150))
            let table = try #require(shell.detailTable())
            let widths = table.tableColumns.map(\.width)
            let scroll = try #require(table.enclosingScrollView)
            let pane = scroll.contentSize.width - scroll.contentInsets.left - scroll.contentInsets.right
            let total = widths.reduce(0, +) + table.intercellSpacing.width * CGFloat(widths.count)
            #expect(Array(widths[2...5]) == [RecordingsTableMetrics.type, RecordingsTableMetrics.date, RecordingsTableMetrics.length, RecordingsTableMetrics.progress], "columns \(widths)")
            #expect(total <= pane + 0.5, "columns \(widths) + spacing = \(total) pt in a \(pane) pt pane")
            // Shrinking the same window to the minimum switches to the compact widths and still fits.
            shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
            try await shell.settle { shell.detailTable()?.tableColumns.count == 5 }
            let narrowTable = try #require(shell.detailTable())
            let narrow = narrowTable.tableColumns.map(\.width)
            let narrowTotal = narrow.reduce(0, +) + narrowTable.intercellSpacing.width * CGFloat(narrow.count)
            let narrowScroll = try #require(narrowTable.enclosingScrollView)
            let narrowPane = narrowScroll.contentSize.width - narrowScroll.contentInsets.left - narrowScroll.contentInsets.right
            #expect(narrowTotal <= narrowPane + 0.5, "columns \(narrow) + spacing = \(narrowTotal) pt in a \(narrowPane) pt pane")
        }

        /// The Watchlist is the same table: a Course column instead of Type, lesson rows of 32 pt,
        /// and the toolbar search of layer 1 still present.
        @Test(.timeLimit(.minutes(2))) func watchlistTableUsesTheSameRowsWithACourseColumn() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            authentication.recordings.selectDestination(.course(course.id))
            shell.router.go(.recordings)
            try await shell.settle { authentication.recordings.listing(for: key)?.recordings?.isEmpty == false }
            let lesson = try #require(authentication.recordings.listing(for: key)?.recordings?.first)
            authentication.recordings.toggleWatchlist(lesson, courseName: RecordingsPresentation.courseName(course))
            authentication.recordings.selectDestination(.watchlist)
            try await shell.settle { shell.window.title == "Watchlist" && shell.detailTable()?.numberOfRows ?? 0 >= 2 }
            try await Task.sleep(for: .milliseconds(150))
            let table = try #require(shell.detailTable())
            #expect(table.tableColumns.map { $0.title } .contains("Corso"), "titles \(table.tableColumns.map(\.title))")
            #expect(!table.tableColumns.map { $0.title }.contains("Tipo"))
            let lessonRows = (0..<table.numberOfRows).map { table.rect(ofRow: $0).height }.filter { $0 > 0 && $0 != 28 }
            #expect(!lessonRows.isEmpty && lessonRows.allSatisfy { $0 == RecordingsTableMetrics.rowHeight }, "rows \(lessonRows)")
            #expect(shell.search?.placeholderString == "Cerca lezioni o corsi")
        }

        /// A search with no match shows the system empty state in the detail, not an empty table,
        /// without pushing content under the title bar.
        @Test(.timeLimit(.minutes(2))) func searchWithoutResultsShowsTheEmptyState() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            authentication.recordings.selectDestination(.course(course.id))
            shell.router.go(.recordings)
            try await shell.settle { shell.detailTable()?.numberOfRows ?? 0 > 3 }
            let search = try #require(shell.search)
            try shell.type("zzzz", into: search)
            try await shell.settle { shell.detailTable() == nil }
            try await Task.sleep(for: .milliseconds(150))
            #expect(shell.detailTable() == nil, "the table is replaced by the empty state")
            let split = try #require(shell.split)
            let host = try #require(shell.window.contentView)
            #expect(split.splitView.convert(split.splitView.bounds, to: host) == host.bounds)
        }

        /// A banner above the table (the opening problem here) takes its own slim strip and leaves
        /// the table and the window chrome where they were: the table stays below the toolbar and
        /// the split view still fills the window.
        @Test(.timeLimit(.minutes(2))) func bannerSitsAboveTheTableWithoutBreakingTheChrome() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let recordings = shell.authentication.recordings
            let course = try #require(shell.authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            recordings.selectDestination(.course(course.id))
            shell.router.go(.recordings)
            try await shell.settle { recordings.listing(for: key)?.recordings?.isEmpty == false && shell.detailTable()?.numberOfRows ?? 0 > 3 }
            let beforeTable = try #require(shell.detailTable())
            let before = beforeTable.convert(beforeTable.bounds, to: nil).maxY
            let lesson = try #require(recordings.listing(for: key)?.recordings?.first)
            recordings.play(lesson)
            try await shell.settle { recordings.openingProblem != nil }
            #expect(recordings.openingProblem != nil, "the fixture's refused lookup raises the banner")
            try await Task.sleep(for: .milliseconds(200))
            let table = try #require(shell.detailTable())
            let after = table.convert(table.bounds, to: nil).maxY
            #expect(after < before, "the banner took room above the table (\(before) -> \(after))")
            #expect(before - after <= 60, "a slim strip, not a card: \(before - after) pt")
            #expect(table.numberOfRows > 3)
            let split = try #require(shell.split)
            let host = try #require(shell.window.contentView)
            #expect(split.splitView.convert(split.splitView.bounds, to: host) == host.bounds)
            let detail = try #require(split.splitViewItems.last?.viewController.view)
            let firstRow = try #require(MeasuredShell.firstRow(in: detail))
            #expect(firstRow.maxY <= shell.window.contentLayoutRect.maxY + 1)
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
            // The table's own column header (28 pt) sits between the toolbar and the first row.
            #expect((0...40).contains(gap), "the list starts directly below the toolbar, gap \(gap)")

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
    let fixture: UIFixture
    let window: ConfigurationWindow
    let router = ShellRouter()
    var authentication: WeBeepAuthenticationController { fixture.controller }

    /// `onboarding` builds the window the way a first launch does: hosting onboarding, with the
    /// shell appearing in the same hosting controller once it ends.
    init(appearance: NSAppearance? = nil, showcase: Bool = false, onboarding: Bool = false) async throws {
        _ = NSApplication.shared
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "recordings-1000", "--report", "/tmp/ui-fixture-unused-\(UUID().uuidString).json"])
        fixture = try await UIFixture.make(scenario, showcase: showcase)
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

    /// Types `text` into `field` through real key events, as the toolbar search receives them.
    func type(_ text: String, into field: NSSearchField) throws {
        window.makeKeyAndOrderFront(nil)
        #expect(window.makeFirstResponder(field))
        for character in text {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try #require(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                          windowNumber: window.windowNumber, context: nil, characters: String(character), charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 6))
                window.sendEvent(event)
            }
        }
    }

    /// The Recordings table of the detail pane (the sidebar's list is not a table).
    func detailTable() -> NSTableView? {
        guard let detail = split?.splitViewItems.last?.viewController.view else { return nil }
        return Self.views(in: detail).lazy.compactMap { $0 as? NSTableView }.first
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
