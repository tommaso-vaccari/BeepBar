import AppKit
import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp

extension ProbeHostedUI {
    @MainActor struct ShellGeometryTests {
        /// The board has no sidebar button, so the toolbar has none (owner, #337); the Vista menu's
        /// ⌃⌘S still collapses and reopens the real split, including after AppKit collapsed it by
        /// the divider. Fails if the system toggle comes back or the shortcut stops reaching the split.
        @Test func noSidebarToggleAndTheShortcutCollapsesTheSplit() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            try await shell.settle { shell.sidebar != nil && shell.search != nil }
            let sidebar = try #require(shell.sidebar)
            #expect(shell.toggle == nil, "the toolbar must not show the system sidebar toggle")
            #expect(!sidebar.isCollapsed)
            if #available(macOS 26, *) {
                let splitView = try #require(shell.split?.splitView)
                try await shell.settle { MeasuredShell.views(in: splitView).contains { $0 is NSGlassEffectView } }
                #expect(MeasuredShell.views(in: splitView).contains { $0 is NSGlassEffectView })
            }
            for collapsed in [true, false] {
                #expect(try shell.pressSidebarShortcut())
                try await shell.settle { sidebar.isCollapsed == collapsed }
                #expect(sidebar.isCollapsed == collapsed)
            }
            // AppKit owns divider collapse: one press of the shortcut must reopen it.
            sidebar.isCollapsed = true
            try await shell.settle { sidebar.isCollapsed && shell.router.columnVisibility == .detailOnly }
            #expect(try shell.pressSidebarShortcut())
            try await shell.settle { !sidebar.isCollapsed }
            #expect(!sidebar.isCollapsed, "one press must reopen the sidebar")
            shell.router.go(.news)
            try await shell.settle { shell.window.title == "Novità" }
            #expect(shell.toggle == nil)
        }

        /// The sidebar's geometry is app.css's (Codex round 3 P2): the first row starts 44 pt from
        /// the window's top (`.side` 8 + padding 10 + `.lights` 26), 16 pt from its left (8 + 8),
        /// is 32 pt tall, and «Corsi» follows the fixed rows as a 28 pt header with its text 8 pt
        /// in. Fails on the system List's insets (Home 8 pt lower, «Corsi» 12 pt lower, headers 4 pt left).
        @Test func sidebarRowsAndHeadersSitWhereTheBoardHasThem() async throws {
            SidebarProbes.frames = [:]
            let shell = try await MeasuredShell()
            defer { shell.close() }
            try await shell.settle { SidebarProbes.frames["home"] != nil && SidebarProbes.frames["courses-header"] != nil }
            try await Task.sleep(for: .milliseconds(150))
            let home = try #require(SidebarProbes.frames["home"])
            let header = try #require(SidebarProbes.frames["courses-header"])
            let fixedRows: CGFloat = shell.authentication.recordings.isEnabled ? 3 : 2
            #expect(home.minY == ShellMetrics.sidebarContentTop, "Home at \(home)")
            #expect(home.minX == ShellMetrics.panelInset + ShellMetrics.panelPadding, "Home at \(home)")
            #expect(home.height == ShellMetrics.rowHeight)
            #expect(header.minY == ShellMetrics.sidebarContentTop + fixedRows * ShellMetrics.rowHeight, "Corsi at \(header)")
            #expect(header.minX == home.minX && header.height == ShellMetrics.sectionHeaderHeight, "Corsi at \(header)")
        }

        /// The window's background (wall, tint, aura) covers the whole window, under the toolbar
        /// and to the bottom edge, at first layout and after a resize. The size it is drawn at comes
        /// from a measurement of the background itself; measured inside the safe area it left the
        /// toolbar's 52 pt uncovered, a pale band along the bottom of the page (#337, found on the
        /// merged Home). Fails if the drawn frame is shorter or narrower than the window.
        @Test func theWindowBackgroundCoversTheWholeWindowAtFirstLayoutAndAfterAResize() async throws {
            SidebarProbes.frames = [:]
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let host = try #require(shell.window.contentView)
            func check(_ step: String) throws {
                let frame = try #require(SidebarProbes.frames["backdrop-window"], "\(step): no backdrop")
                #expect(frame.minX <= 0.5 && frame.minY <= 0.5, "\(step): starts at \(frame.origin)")
                #expect(frame.width >= host.bounds.width - 0.5 && frame.height >= host.bounds.height - 0.5, "\(step): \(frame.size) does not cover the window \(host.bounds.size)")
            }
            try await shell.settle { SidebarProbes.frames["backdrop-window"] != nil }
            try await Task.sleep(for: .milliseconds(300))
            try check("first layout")
            var frame = shell.window.frame
            frame.size = CGSize(width: frame.width + 120, height: frame.height + 90)
            shell.window.setFrame(frame, display: true)
            try await Task.sleep(for: .milliseconds(400))
            try check("after growing")
            frame.size = CGSize(width: frame.width - 100, height: frame.height - 70)
            shell.window.setFrame(frame, display: true)
            try await Task.sleep(for: .milliseconds(400))
            try check("after shrinking")
        }

        /// Up and Down move the sidebar's selection and the page follows (Codex review of wave 2,
        /// P1): the rows are buttons in a ScrollView, which has no arrow-key navigation of its
        /// own, so the panel handles the keys. Real arrow-key events go through the hosted
        /// window after a click on Home, and the router's page is what the user sees. Fails if the
        /// key handling is removed (the page stays Home).
        @Test func arrowKeysMoveTheSidebarSelection() async throws {
            SidebarProbes.frames = [:]
            let shell = try await MeasuredShell()
            defer { shell.close() }
            shell.window.makeKeyAndOrderFront(nil)
            try await shell.settle { SidebarProbes.frames["home"] != nil }
            try await Task.sleep(for: .milliseconds(200))
            let home = try #require(SidebarProbes.frames["home"])
            let height = try #require(shell.window.contentView?.bounds.height)
            // A click on Home: opens it and gives the rows the keyboard focus.
            shell.click(NSPoint(x: home.midX, y: height - home.midY))
            try await shell.settle { shell.router.page == .home }
            let order = ShellSidebar.arrowOrder(showsRecordings: shell.authentication.recordings.isEnabled,
                                                syncedCourseIDs: ShellLiveState.groups(shell.authentication).synced.map(\.id), hasUnsynced: false)
            try #require(order.count >= 3 && order[0] == .home)

            shell.pressArrow(down: true)
            try await shell.settle { shell.router.page == order[1] }
            #expect(shell.router.page == order[1], "Down from Home opens \(order[1]), the router shows \(shell.router.page)")
            shell.pressArrow(down: true)
            try await shell.settle { shell.router.page == order[2] }
            #expect(shell.router.page == order[2], "a second Down opens \(order[2])")
            shell.pressArrow(down: false)
            try await shell.settle { shell.router.page == order[1] }
            #expect(shell.router.page == order[1], "Up goes back to \(order[1])")
        }

        /// Stepping down a long course list keeps the selected row inside the panel (Codex review of
        /// wave 2, P2): at the 960 × 600 minimum with 15 or more courses, every Down press leaves
        /// the selected row between the window's top and the footer. Fails without the scroll
        /// to the selection (the row moves below the fold and stays there).
        @Test func theSelectedRowStaysVisibleWhileSteppingDownALongList() async throws {
            SidebarProbes.frames = [:]
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let courses = (1...20).map { RemoteCourseSummary(id: Int64($0), shortName: "C\($0)", displayName: "Corso \($0)", isVisible: true, startDate: nil, endDate: nil) }
            shell.authentication.setCoursesForTesting(courses)
            shell.authentication.setEnabledCourseIDsForTesting(Set(courses.map(\.id)))
            shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
            shell.window.makeKeyAndOrderFront(nil)
            try await shell.settle { SidebarProbes.frames["home"] != nil }
            try await Task.sleep(for: .milliseconds(200))
            let order = ShellSidebar.arrowOrder(showsRecordings: shell.authentication.recordings.isEnabled,
                                                syncedCourseIDs: ShellLiveState.groups(shell.authentication).synced.map(\.id), hasUnsynced: false)
            try #require(order.count >= 15, "the fixture must have a long course list, has \(order.count)")
            let home = try #require(SidebarProbes.frames["home"])
            let height = try #require(shell.window.contentView?.bounds.height)
            shell.click(NSPoint(x: home.midX, y: height - home.midY))
            try await shell.settle { shell.router.page == .home }
            for step in 1..<order.count {
                shell.pressArrow(down: true)
                try await shell.settle { shell.router.page == order[step] }
                try await Task.sleep(for: .milliseconds(120))
                if case .course = order[step], let row = SidebarProbes.frames["selected"] {
                    // Above the footer (about 60 pt) and below the toolbar band's top.
                    #expect(row.minY >= 0 && row.maxY <= height - 40, "step \(step) \(order[step]): row at \(row), window height \(height)")
                }
            }
        }

        /// On the «Non sincronizzati» page its rows show as selected, for the eye and VoiceOver
        /// (the row's selected trait); a synced page leaves them unselected.
        @Test func unsyncedRowsAreSelectedOnTheirPage() async throws {
            SidebarProbes.rowSelection = [:]
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let courses = (1...4).map { RemoteCourseSummary(id: Int64($0), shortName: "C\($0)", displayName: "Corso \($0)", isVisible: true, startDate: nil, endDate: nil) }
            shell.authentication.setCoursesForTesting(courses)
            shell.authentication.setEnabledCourseIDsForTesting([1, 2])
            let unsynced = Set(ShellLiveState.groups(shell.authentication).unsynced.map(\.name))
            #expect(!unsynced.isEmpty)
            shell.router.go(.unsynced)
            try await shell.settle { unsynced.allSatisfy { SidebarProbes.rowSelection[$0] == true } }
            #expect(unsynced.allSatisfy { SidebarProbes.rowSelection[$0] == true }, "\(SidebarProbes.rowSelection)")
            shell.router.go(.home)
            try await shell.settle { unsynced.allSatisfy { SidebarProbes.rowSelection[$0] == false } }
            #expect(unsynced.allSatisfy { SidebarProbes.rowSelection[$0] == false }, "off their page they are not selected")
        }

        /// The order the arrows step through and its ends, as pure decisions: no wrap, and a page
        /// that is not in the list (a hidden Watchlist) enters at the nearest end.
        @Test func arrowOrderFollowsTheRowsAndStopsAtTheEnds() {
            let with = ShellSidebar.arrowOrder(showsRecordings: true, syncedCourseIDs: [7, 9], hasUnsynced: true)
            #expect(with == [.home, .watchlist, .news, .course(7), .course(9), .unsynced])
            let without = ShellSidebar.arrowOrder(showsRecordings: false, syncedCourseIDs: [], hasUnsynced: false)
            #expect(without == [.home, .news])
            #expect(ShellSidebar.pageAfterArrow(from: .home, step: 1, in: with) == .watchlist)
            #expect(ShellSidebar.pageAfterArrow(from: .home, step: -1, in: with) == nil)
            #expect(ShellSidebar.pageAfterArrow(from: .unsynced, step: 1, in: with) == nil)
            #expect(ShellSidebar.pageAfterArrow(from: .course(9), step: -1, in: with) == .course(7))
            #expect(ShellSidebar.pageAfterArrow(from: .watchlist, step: 1, in: without) == .home)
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
            try await shell.settle { shell.window.title == "Home" && shell.search?.placeholderString == "Cerca" && shell.split != nil }
            try await Task.sleep(for: .milliseconds(150))
            #expect(shell.window.title == "Home")
            #expect(!shell.window.subtitle.isEmpty, "Courses' subtitle")
            #expect(shell.toggle == nil, "no system sidebar toggle after onboarding either")
            #expect(shell.search?.placeholderString == "Cerca")
            let split = try #require(shell.split)
            let host = try #require(shell.window.contentView)
            #expect(split.splitView.convert(split.splitView.bounds, to: host) == host.bounds)
            // The shortcut still reaches the split built after the late switch.
            let sidebar = try #require(shell.sidebar)
            #expect(try shell.pressSidebarShortcut())
            try await shell.settle { sidebar.isCollapsed }
            #expect(sidebar.isCollapsed)
        }

        /// At the window's minimum every control of the shell toolbar stays in the window, none
        /// pushed into the overflow menu, and the search keeps a usable field instead of collapsing
        /// to a magnifier (owner rework, #337): back and forward, sync line and button, search and
        /// keyboard button, on every page. Guards the minimum in `contentMinSize`: lower it
        /// below what the toolbar needs (900 pt collapses the search) and this fails.
        @Test(.timeLimit(.minutes(2))) func toolbarKeepsEveryControlAtTheMinimum() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
            let pages: [(String, () -> Void)] = [
                ("Home", { shell.router.go(.home) }),
                ("Novità", { shell.router.go(.news) }),
                (RecordingsPresentation.courseName(course), {
                    authentication.recordings.selectDestination(.course(course.id))
                    shell.router.go(.watchlist)
                }),
            ]
            for (title, go) in pages {
                go()
                try await shell.settle { shell.window.title == title && shell.search != nil }
                try await Task.sleep(for: .milliseconds(200))
                shell.window.contentView?.superview?.layoutSubtreeIfNeeded()
                let search = try #require(shell.search, "\(title): the search collapsed at \(shell.window.frame.width) pt")
                let searchFrame = search.convert(search.bounds, to: nil)
                #expect(searchFrame.width >= 150, "\(title): search field \(searchFrame.width) pt wide")
                #expect(searchFrame.minX >= 0 && searchFrame.maxX <= shell.window.frame.width)
                let items = try #require(shell.window.toolbar?.items)
                let shown = items.compactMap { item -> (String, NSRect)? in
                    guard let view = item.view, view.window === shell.window, !view.isHiddenOrHasHiddenAncestor else { return nil }
                    return (item.itemIdentifier.rawValue, view.convert(view.bounds, to: nil))
                }
                // Back and forward, sync, search and keyboard have a view in the window, the
                // search before the keyboard button as in the board.
                #expect(shell.toggle == nil)
                let keyboard = try #require(shown.max { $0.1.maxX < $1.1.maxX })
                #expect(keyboard.1.minX >= searchFrame.maxX - 0.5, "\(title): the keyboard button comes after the search")
                #expect(shown.count >= 4, "\(title): items in the window \(shown.map(\.0)) of \(items.map(\.itemIdentifier.rawValue))")
                for (identifier, frame) in shown {
                    #expect(frame.width >= 16 && frame.minX >= 0 && frame.maxX <= shell.window.frame.width + 0.5,
                            "\(title): \(identifier) at \(frame)")
                }
                let sync = try #require(shown.map(\.1).sorted { $0.width > $1.width }.first { $0 != searchFrame },
                                        "\(title): no sync control")
                #expect(sync.width >= 60, "\(title): the sync line keeps its text, \(sync.width) pt")
            }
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
                try await check("Home", search: "Cerca")
                authentication.recordings.selectDestination(.course(course.id))
                shell.router.go(.watchlist) // Today's Recordings page on the stored destination (the router here has no `didNavigate`).
                try await shell.settle { authentication.recordings.listing(for: key)?.recordings?.isEmpty == false }
                try await check(name, search: "Cerca")
                let lesson = try #require(authentication.recordings.listing(for: key)?.recordings?.first)
                if !authentication.recordings.study.contains(lesson) {
                    authentication.recordings.toggleWatchlist(lesson, courseName: name)
                }
                authentication.recordings.selectDestination(.watchlist)
                try await check("Watchlist", search: "Cerca")
                shell.router.go(.news)
                try await check("Novità", search: "Cerca") // The shared field filters the sidebar's courses (issue #337).
                shell.router.goToResolve()
                try await check("Novità", search: "Cerca") // The shared field filters the sidebar's courses (issue #337).
            }

            func check(_ title: String, search prompt: String? = nil) async throws {
                try await shell.settle { shell.window.title == title && shell.search?.placeholderString == prompt }
                try await Task.sleep(for: .milliseconds(150))
                #expect(shell.window.title == title)
                #expect(shell.window.toolbar?.allowsUserCustomization == false)
                #expect(shell.window.toolbar?.autosavesConfiguration == false)
                let split = try #require(shell.split)
                let detail = try #require(split.splitViewItems.last?.viewController.view)
                let top = shell.window.contentLayoutRect.maxY
                // The sidebar's rows start inside the toolbar band, as on the board (44 pt from
                // the top, `sidebarRowsAndHeadersSitWhereTheBoardHasThem`).
                #expect(SidebarProbes.frames["home"]?.minY == ShellMetrics.sidebarContentTop, "\(title): Home row \(String(describing: SidebarProbes.frames["home"]))")
                let detailBounds = detail.convert(detail.bounds, to: nil)
                #expect(detailBounds.maxY - detail.safeAreaInsets.top <= top + 1, "\(title): detail content starts above \(top)")
                if let row = MeasuredShell.firstRow(in: detail) {
                    #expect(row.maxY <= top + 1, "\(title): first detail row \(row), title bar starts at \(top)")
                }
                let host = try #require(shell.window.contentView)
                let splitFrame = split.splitView.convert(split.splitView.bounds, to: host)
                #expect(splitFrame == host.bounds, "\(title): split frame \(splitFrame), host bounds \(host.bounds)")
                #expect(shell.window.contentMinSize.width == ConfigurationWindowController.contentMinSize.width)
                // The whole window's minimum is `contentMinSize` (frame and content are the same
                // size with `.fullSizeContentView`), not 600 below a 52 pt toolbar (Codex round 2 P2).
                #expect(shell.window.contentMinSize.height == ConfigurationWindowController.contentMinSize.height, "\(title): minimum \(shell.window.contentMinSize)")
                #expect(host.safeAreaInsets.top == ConfigurationWindowController.toolbarHeight, "\(title): toolbar \(host.safeAreaInsets.top)")
                #expect(shell.window.frameRect(forContentRect: NSRect(origin: .zero, size: ConfigurationWindowController.contentMinSize)).size == ConfigurationWindowController.contentMinSize)
                #expect(abs(host.frame.width - shell.window.frame.width) <= 1)
                if let prompt {
                    let search = try #require(shell.search, "\(title) should show \(prompt) at \(shell.window.frame.width) pt")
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
            shell.router.go(.watchlist) // Today's Recordings page on the stored destination (the router here has no `didNavigate`).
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
            shell.router.go(.watchlist) // Today's Recordings page on the stored destination (the router here has no `didNavigate`).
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

        /// «Non sincronizzati» is listed open, as in the mockup: its courses are drawn without
        /// any click (owner fidelity pass, #337). Fails if the section goes back to folded
        /// («Non sincronizzati 2») or stops listing its courses.
        @Test(.timeLimit(.minutes(1))) func unsyncedCoursesAreListedOpen() async throws {
            var drawn: [String] = []
            RecordingsPageProbes.sidebarRow = { name, _ in drawn.append(name) }
            defer { RecordingsPageProbes.sidebarRow = nil }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let unsynced = ShellLiveState.groups(shell.authentication).unsynced
            let first = try #require(unsynced.first, "the fixture has courses that are not synced")
            try await shell.settle { drawn.contains(first.abbreviation) }
            #expect(drawn.contains(first.abbreviation), "drew \(Set(drawn).sorted().prefix(8))")
        }

        /// The Watchlist is the same table: a Course column instead of Type, lesson rows of 32 pt,
        /// and the toolbar search of layer 1 still present.
        ///
        /// The Course column only exists in a roomy pane (≥ `RecordingsTableMetrics.roomyPaneWidth`):
        /// a narrow pane builds the five-column table by design. The test used to inherit whatever
        /// width the window came up with, so a run whose pane was narrow failed on «Corso» at both
        /// the wave 1 tip and wave 2 (reproduced at 980 pt on 4b197f4 and 8d22c2d, #337). It now
        /// sets the default size itself and checks the narrow table too.
        @Test(.timeLimit(.minutes(2))) func watchlistTableUsesTheSameRowsWithACourseColumn() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            authentication.recordings.selectDestination(.course(course.id))
            shell.router.go(.watchlist) // Today's Recordings page on the stored destination (the router here has no `didNavigate`).
            try await shell.settle { authentication.recordings.listing(for: key)?.recordings?.isEmpty == false }
            let lesson = try #require(authentication.recordings.listing(for: key)?.recordings?.first)
            authentication.recordings.toggleWatchlist(lesson, courseName: RecordingsPresentation.courseName(course))
            authentication.recordings.selectDestination(.watchlist)
            try await shell.settle { shell.window.title == "Watchlist" && shell.detailTable()?.numberOfRows ?? 0 >= 2 && shell.detailTable()?.tableColumns.count == 7 }
            try await Task.sleep(for: .milliseconds(150))
            let table = try #require(shell.detailTable())
            #expect(table.tableColumns.map { $0.title } .contains("Corso"), "titles \(table.tableColumns.map(\.title))")
            #expect(!table.tableColumns.map { $0.title }.contains("Tipo"))
            let lessonRows = (0..<table.numberOfRows).map { table.rect(ofRow: $0).height }.filter { $0 > 0 && $0 != 28 }
            #expect(!lessonRows.isEmpty && lessonRows.allSatisfy { $0 == RecordingsTableMetrics.rowHeight }, "rows \(lessonRows)")
            #expect(shell.search?.placeholderString == "Cerca")
            // At the minimum the pane is narrow: the five-column table, without Course or Type.
            shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
            try await shell.settle { shell.detailTable()?.tableColumns.count == 5 }
            let narrow = try #require(shell.detailTable()).tableColumns.map(\.title)
            #expect(narrow.count == 5 && !narrow.contains("Corso") && !narrow.contains("Tipo"), "titles \(narrow)")
        }

        /// A search with no match shows the system empty state in the detail, not an empty table,
        /// without pushing content under the title bar.
        @Test(.timeLimit(.minutes(2))) func searchWithoutResultsShowsTheEmptyState() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            authentication.recordings.selectDestination(.course(course.id))
            shell.router.go(.watchlist) // Today's Recordings page on the stored destination (the router here has no `didNavigate`).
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
            shell.router.go(.watchlist) // Today's Recordings page on the stored destination (the router here has no `didNavigate`).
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
            shell.router.go(.watchlist) // Today's Recordings page on the stored destination (the router here has no `didNavigate`).
            let summary = "2026 / 27 · 1000 registrazioni · 1000 h · 0/1000 fatte · ~1000 h rimanenti"
            try await shell.settle { shell.window.title == name && shell.window.subtitle == summary }
            #expect(shell.window.title == name)
            #expect(shell.window.subtitle == summary)
            let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
            // With the fixture's loaded rows and no banners, the list starts at the top of
            // the detail. The former title and summary would take up space above it.
            let firstRow = try #require(MeasuredShell.firstRow(in: detail))
            let gap = shell.window.contentLayoutRect.maxY - firstRow.maxY
            // The page's action bar (`PageActionBar`, at least 40 pt: the page actions moved
            // out of the toolbar, #337) and the table's column header (28 pt) sit between the
            // toolbar and the first row; anything more is a title block come back.
            #expect((0...80).contains(gap), "the list starts directly below the toolbar, gap \(gap)")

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

    /// ⌃⌘S, the Vista menu's «Mostra/Nascondi barra laterale», through the window's key equivalents.
    func pressSidebarShortcut() throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        return window.performKeyEquivalent(with: event)
    }

    /// A left click at a point in window coordinates (AppKit's, origin bottom left).
    func click(_ point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
    }

    /// An Up or Down arrow key press, sent to the window as the keyboard would.
    func pressArrow(down: Bool) {
        let character = String(UnicodeScalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character,
                                         isARepeat: false, keyCode: down ? 125 : 126)!
            window.sendEvent(event)
        }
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
