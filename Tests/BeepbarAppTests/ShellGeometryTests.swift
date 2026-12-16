import AppKit
import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp

extension ProbeHostedUI {
    @MainActor struct ShellGeometryTests {
        /// The synced course's right-click menu is a native `NSMenu`: its items must send our own
        /// selector, and choosing «Non sincronizzare più…» must show the confirmation (#372).
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func sidebarCourseMenuItemsReachTheirActions() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let courses = (1...2).map { RemoteCourseSummary(id: Int64($0), shortName: "C\($0)", displayName: "Course \($0)", isVisible: true, startDate: nil, endDate: nil) }
            shell.authentication.setCoursesForTesting(courses)
            shell.authentication.setEnabledCourseIDsForTesting([1, 2])
            let course = try #require(ShellLiveState.groups(shell.authentication).synced.first { $0.id == 2 })
            let menu = CourseOrganizeScreen.courseMenu(course: course, authentication: shell.authentication, router: shell.router)
            for item in menu.items where item.target != nil {
                // Checked before performing: with the wrong selector AppKit raises instead of failing.
                try #require(item.action.map(NSStringFromSelector) == "runMenuAction:", "\(item.title)")
            }
            func perform(_ title: String) throws {
                let index = menu.indexOfItem(withTitle: title)
                try #require(index >= 0 && menu.items[index].isEnabled, "\(title)")
                menu.performActionForItem(at: index)
            }
            try perform(tr("Apri", "Open"))
            try await shell.settle { shell.router.page == .course(2) }
            #expect(shell.router.page == .course(2))
            try perform(tr("Non sincronizzare più…", "Stop Syncing…"))
            func confirmButton() -> AnyObject? {
                guard let content = shell.window.contentView else { return nil }
                return MeasuredShell.elements(content).first {
                    ($0.accessibilityRole?() ?? nil) == .button && MeasuredShell.strings(of: $0).contains(tr("Non sincronizzare", "Stop syncing"))
                }
            }
            try await shell.settle { confirmButton() != nil }
            _ = try #require(confirmButton()).accessibilityPerformPress?()
            try await shell.settle { !shell.authentication.enabledCourseIDs.contains(2) }
            #expect(shell.authentication.enabledCourseIDs == [1])
        }

        /// The hosting view behind a synced course row takes its size from the row and publishes no
        /// intrinsic size: publishing one fed AppKit's constraint pass back into itself and killed
        /// the process.
        @Test func sidebarCourseRowHostTakesItsSizeFromTheRow() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            shell.authentication.setCoursesForTesting((1...2).map { RemoteCourseSummary(id: Int64($0), shortName: "C\($0)", displayName: "Course \($0)", isVisible: true, startDate: nil, endDate: nil) })
            shell.authentication.setEnabledCourseIDsForTesting([1, 2])
            func hosts() -> [NSView] {
                var queue = [shell.window.contentView].compactMap { $0 }, found: [NSView] = []
                while let view = queue.popLast() {
                    if String(describing: type(of: view)).hasPrefix("CourseMenuHost") { found.append(view) }
                    queue += view.subviews
                }
                return found
            }
            // The list may not have made every row yet: each one it has made must hold.
            try await shell.settle { !hosts().isEmpty }
            #expect(!hosts().isEmpty)
            for host in hosts() {
                #expect(host.intrinsicContentSize == NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric))
                #expect(host.frame.height == ShellMetrics.rowHeight)
                #expect(host.frame.width > ShellSidebar.columnWidth / 2)
            }
        }

        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func courseToolbarMenuOpensFromEdgeOfButton() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let course = try #require(ShellLiveState.groups(shell.authentication).synced.first)
            shell.router.go(.course(course.id))
            func element(_ label: String) -> AnyObject? {
                guard let content = shell.window.contentView else { return nil }
                return MeasuredShell.elements(content).first { MeasuredShell.strings(of: $0).contains(label) }
            }
            try await shell.settle { element(tr("Altre azioni", "More actions")) != nil }
            let button = try #require(element(tr("Altre azioni", "More actions")))
            let frame = shell.window.convertFromScreen(try #require(button.accessibilityFrame?()))
            shell.window.makeKeyAndOrderFront(nil)
            shell.click(NSPoint(x: frame.minX + 2, y: frame.midY))
            try await shell.settle { element(tr("Aggiorna le registrazioni", "Refresh the recordings")) != nil }
            #expect(element(tr("Aggiorna le registrazioni", "Refresh the recordings")) != nil)
            let stop = try #require(element(tr("Non sincronizzare più…", "Stop Syncing…")))
            _ = stop.accessibilityPerformPress?()
            try await shell.settle { shell.router.unsyncingCourseID == course.id }
            #expect(shell.router.unsyncingCourseID == course.id)
        }

        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func lectureLinkButtonsRespondToMouseClicks() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let url = try #require(URL(string: "https://example.com/synthetic-lecture"))
            shell.fixture.browser.playerLink = url
            let course = try #require(shell.authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            shell.router.go(.course(course.id))
            try await shell.settle { shell.authentication.recordings.listing(for: key)?.recordings?.first != nil }
            let recording = try #require(shell.authentication.recordings.listing(for: key)?.recordings?.first)
            shell.router.go(.lecture(LectureRoute(recording: recording, courseID: course.id,
                                                   owner: shell.authentication.recordings.manualLessonOwner)))
            shell.window.makeKeyAndOrderFront(nil)
            for (label, copied) in [("Apri nel browser", false), ("Copia il link", true)] {
                try await shell.settle { shell.element(containing: label) != nil }
                let button = try #require(shell.element(containing: label))
                let frame = shell.window.convertFromScreen(try #require(button.accessibilityFrame?()))
                shell.click(NSPoint(x: frame.midX, y: frame.midY))
                try await shell.settle { copied ? shell.fixture.actions.copied == [url] : shell.fixture.actions.opened == [url] }
                #expect(copied ? shell.fixture.actions.copied == [url] : shell.fixture.actions.opened == [url])
            }
        }

        /// Every point of the title bar band right of the traffic lights belongs to the page's own
        /// views, also after the app was deactivated and activated again. AppKit lays the window's
        /// title bar out again on activation; if its container then covers the band, whatever sits
        /// there stops reacting to clicks (seen live on 2026-12-05 after the app was sent to the
        /// background and reopened).
        @Test func titleBarBandStaysClickableAfterTheAppIsReactivated() async throws {
            let shell = try await MeasuredShell()
            defer { shell.close() }
            try await shell.settle { shell.sidebar != nil && shell.search != nil }
            let window = try #require(shell.window as? ConfigurationWindow)
            let content = try #require(window.contentView)
            func swallowed() -> [String] {
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                window.layoutIfNeeded()
                let top = window.frame.height
                var result: [String] = []
                for x in stride(from: ShellTitleBarMetrics.lightsClearance + 20, to: window.frame.width - 20, by: 40) {
                    for y in [top - 18, top - 30, top - 45] {
                        let hit = window.hitView(at: NSPoint(x: x, y: y))
                        if let hit, !hit.isDescendant(of: content) { result.append("\(Int(x)),\(Int(top - y)) -> \(type(of: hit))") }
                    }
                }
                return result
            }
            #expect(swallowed().isEmpty, "before: \(swallowed())")
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            #expect(swallowed().isEmpty, "after: \(swallowed())")
        }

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
            shell.window.makeKeyAndOrderFront(nil)
            for collapsed in [true, false] {
                try #require(try shell.pressSidebarShortcut())
                try await requireSidebar(collapsed: collapsed)
            }
            // AppKit owns divider collapse: one press of the shortcut must reopen it.
            sidebar.isCollapsed = true
            try await requireSidebar(collapsed: true)
            try #require(try shell.pressSidebarShortcut())
            try await requireSidebar(collapsed: false)

            shell.router.go(.news)
            try await shell.settle { shell.window.pageTitle == "Novità" }
            #expect(shell.toggle == nil)

            func requireSidebar(collapsed: Bool) async throws {
                // AppKit updates the item and SwiftUI writes back its binding separately.
                // The next shortcut reads the binding, so wait for both before sending it.
                var routerIsCollapsed: Bool { shell.router.columnVisibility == .detailOnly }
                try await shell.settle { sidebar.isCollapsed == collapsed && routerIsCollapsed == collapsed }
                try #require(sidebar.isCollapsed == collapsed, "native sidebar should be \(collapsed ? "collapsed" : "expanded")")
                try #require(routerIsCollapsed == collapsed, "the router should agree with the native sidebar")
            }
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

        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func unsyncedDisclosureCollapsesAndReopensCourses() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            SidebarProbes.rowSelection = [:]
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let courses = (1...4).map { RemoteCourseSummary(id: Int64($0), shortName: "C\($0)", displayName: "Corso \($0)", isVisible: true, startDate: nil, endDate: nil) }
            shell.authentication.setCoursesForTesting(courses)
            shell.authentication.setEnabledCourseIDsForTesting([1, 2])
            let unsynced = ShellLiveState.groups(shell.authentication).unsynced
            try #require(!unsynced.isEmpty)
            let sidebar = try #require(shell.split?.splitViewItems.first?.viewController.view)
            func disclosure() -> AnyObject? {
                MeasuredShell.elements(sidebar).first {
                    ($0.accessibilityRole?() ?? nil) == .button && MeasuredShell.strings(of: $0).contains { $0.contains("Non sincronizzati") }
                }
            }
            func courseVisible() -> Bool {
                MeasuredShell.elements(sidebar).contains { MeasuredShell.strings(of: $0).contains("Sincronizza \(unsynced[0].name)") }
            }
            try await shell.settle { disclosure() != nil && courseVisible() }
            #expect(courseVisible())
            let button = try #require(disclosure())
            #expect(MeasuredShell.strings(of: button).contains("Espanso"))
            let frame = shell.window.convertFromScreen(try #require(button.accessibilityFrame?()))
            shell.window.makeKeyAndOrderFront(nil)
            shell.click(NSPoint(x: frame.midX, y: frame.midY))
            try await shell.settle { MeasuredShell.strings(of: disclosure() ?? button).contains("Compresso") && !courseVisible() }
            #expect(MeasuredShell.strings(of: try #require(disclosure())).contains("Compresso"))
            #expect(!courseVisible())
            shell.click(NSPoint(x: frame.midX, y: frame.midY))
            try await shell.settle { MeasuredShell.strings(of: disclosure() ?? button).contains("Espanso") && courseVisible() }
            #expect(MeasuredShell.strings(of: try #require(disclosure())).contains("Espanso"))
            #expect(courseVisible())
            #expect(unsynced.allSatisfy { SidebarProbes.rowSelection[$0.name] == false })
        }

        /// The order the arrows step through and its ends, as pure decisions: no wrap, and a page
        /// that is not in the list (a hidden Watchlist) enters at the nearest end.
        @Test func arrowOrderFollowsTheRowsAndStopsAtTheEnds() {
            let with = ShellSidebar.arrowOrder(showsRecordings: true, syncedCourseIDs: [7, 9], hasUnsynced: true, unsyncedCourseIDs: [11])
            #expect(ShellSidebar.arrowOrder(showsRecordings: true, syncedCourseIDs: [7, 9], hasUnsynced: false, unsyncedCourseIDs: [11]) == [.home, .watchlist, .news, .course(7), .course(9)])
            #expect(with == [.home, .watchlist, .news, .course(7), .course(9), .course(11)])
            let without = ShellSidebar.arrowOrder(showsRecordings: false, syncedCourseIDs: [], hasUnsynced: false)
            #expect(without == [.home, .news])
            #expect(ShellSidebar.pageAfterArrow(from: .home, step: 1, in: with) == .watchlist)
            #expect(ShellSidebar.pageAfterArrow(from: .home, step: -1, in: with) == nil)
            #expect(ShellSidebar.pageAfterArrow(from: .course(11), step: 1, in: with) == nil)
            #expect(ShellSidebar.pageAfterArrow(from: .course(9), step: -1, in: with) == .course(7))
            #expect(ShellSidebar.pageAfterArrow(from: .watchlist, step: 1, in: without) == .home)
        }

        /// Finish replaces the dedicated onboarding window with a fresh main shell. Its
        /// toolbar, full-size split and sidebar shortcut must work on that first shell too.
        @Test func shellAfterOnboardingHasSearchAndFullSizeSplit() async throws {
            let shell = try await MeasuredShell(onboarding: true)
            defer { shell.close() }
            let onboarding = shell.window
            #expect(onboarding.title == tr("Benvenuto in BeepBar", "Welcome to BeepBar"))
            #expect(onboarding.contentView?.frame.size == NSSize(width: 640, height: 560))
            #expect(!onboarding.styleMask.contains(.resizable))
            #expect(onboarding.toolbar == nil)
            #expect(shell.split == nil, "onboarding shows no split view")
            shell.authentication.setNeedsOnboardingForTesting(false)
            try await shell.settle { shell.window !== onboarding && shell.window.pageTitle == "Home" && shell.search?.placeholderAttributedString?.string == "Cerca" && shell.split != nil }
            #expect(shell.window !== onboarding, "Finish creates a separate main shell window")
            #expect(!onboarding.isVisible)
            #expect(shell.window.isVisible)
            #expect(shell.window.styleMask.contains(.resizable))
            try await Task.sleep(for: .milliseconds(150))
            #expect(shell.window.pageTitle == "Home")
            #expect(!shell.window.subtitle.isEmpty, "Courses' subtitle")
            #expect(shell.toggle == nil, "no system sidebar toggle after onboarding either")
            #expect(shell.search?.placeholderAttributedString?.string == "Cerca")
            let split = try #require(shell.split)
            let host = try #require(shell.window.contentView)
            #expect(split.splitView.convert(split.splitView.bounds, to: host) == host.bounds)
            // The shortcut reaches the split in the newly created main window.
            let sidebar = try #require(shell.sidebar)
            let handled = try shell.pressSidebarShortcut()
            #expect(handled)
            try await shell.settle { sidebar.isCollapsed }
            #expect(sidebar.isCollapsed)
        }

        /// At the window's minimum every control of the shell toolbar stays in the window, none
        /// pushed into the overflow menu, and the search keeps a usable field instead of collapsing
        /// to a magnifier (owner rework, #337): back and forward, sync line and button, search and
        /// keyboard button, on every page. Guards the minimum in `contentMinSize`: lower it
        /// below what the toolbar needs (900 pt collapses the search) and this fails.
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), .timeLimit(.minutes(2))) func toolbarKeepsEveryControlAtTheMinimum() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let authentication = shell.authentication
            let course = try #require(authentication.courses.first)
            shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
            let pages: [(String, () -> Void)] = [
                ("Home", { shell.router.go(.home) }),
                ("Novità", { shell.router.go(.news) }),
                (CourseAbbreviation.make(course.displayName), {
                    shell.router.go(.course(course.id))
                }),
            ]
            for (title, go) in pages {
                go()
                try await shell.settle { shell.window.pageTitle == title && shell.search != nil }
                try await Task.sleep(for: .milliseconds(200))
                shell.window.contentView?.superview?.layoutSubtreeIfNeeded()
                let search = try #require(shell.search, "\(title): the search collapsed at \(shell.window.frame.width) pt")
                let searchFrame = search.convert(search.bounds, to: nil)
                let capsuleWidth: CGFloat = if case .course = shell.router.page { 120 } else { 200 }
                #expect(abs(searchFrame.width + 41 - capsuleWidth) <= 3, "\(title): search field \(searchFrame.width) pt wide")
                #expect(searchFrame.minX >= 0 && searchFrame.maxX <= shell.window.frame.width)
                #expect(shell.toggle == nil)
                let status = ShellLiveState.syncPresentation(authentication, recordings: authentication.recordings, override: shell.router.previewSyncState)
                for label in ["Indietro", "Avanti", status.line, "Sincronizza ora", "Scorciatoie da tastiera"] {
                    let control = try #require(shell.element(containing: label), "\(title): missing \(label)")
                    let frame = shell.window.convertFromScreen(try #require(control.accessibilityFrame?()))
                    if label == "Scorciatoie da tastiera" { #expect(frame.minX >= searchFrame.maxX) }
                    #expect(frame.width > 0 && frame.minX >= 0 && frame.maxX <= shell.window.frame.width + 0.5,
                            "\(title): \(label) at \(frame)")
                }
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
                shell.router.go(.course(course.id))
                try await shell.settle { authentication.recordings.listing(for: key)?.recordings?.isEmpty == false }
                try await check(CourseAbbreviation.make(course.displayName), search: "Cerca")
                let lesson = try #require(authentication.recordings.listing(for: key)?.recordings?.first)
                if !authentication.recordings.study.contains(lesson) {
                    authentication.recordings.toggleWatchlist(lesson, courseName: name)
                }
                authentication.recordings.selectDestination(.watchlist)
                shell.router.go(.watchlist)
                try await check("Watchlist", search: "Cerca")
                shell.router.go(.news)
                try await check("Novità", search: "Cerca") // The shared field filters the sidebar's courses (issue #337).
                shell.router.goToResolve()
                try await check("Novità", search: "Cerca") // The shared field filters the sidebar's courses (issue #337).
            }

            func check(_ title: String, search prompt: String? = nil) async throws {
                try await shell.settle { shell.window.pageTitle == title && shell.search?.placeholderAttributedString?.string == prompt }
                try await Task.sleep(for: .milliseconds(150))
                #expect(shell.window.pageTitle == title)
                #expect(shell.window.toolbar == nil)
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
                    #expect(search.placeholderAttributedString?.string == prompt)
                    #expect(frame.minX >= 0 && frame.maxX < shell.window.frame.width && frame.maxY <= shell.window.frame.height)
                } else {
                    #expect(shell.search == nil)
                }
            }
        }

        /// «Non sincronizzati» is listed open, as in the mockup: its courses are drawn without
        /// any click (owner fidelity pass, #337). Fails if the section goes back to folded
        /// («Non sincronizzati 2») or stops listing its courses.
        @Test(.timeLimit(.minutes(2))) func unsyncedCoursesAreListedOpen() async throws {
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

        /// The old narrow table's fit guarantee remains: #339's 40 pt lesson rows must fit
        /// the detail pane at both supported window sizes. Exact five/seven-column layouts retired.
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), .timeLimit(.minutes(2))) func courseLessonRowsFitAtBothWindowSizes() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let course = try #require(shell.authentication.courses.first)
            shell.router.go(.course(course.id))
            for size in [ConfigurationWindowController.defaultContentSize, ConfigurationWindowController.contentMinSize] {
                shell.window.setContentSize(size)
                try await shell.settle { shell.element(containing: "Synthetic lecture") != nil }
                // CourseLessonRow explicitly labels its container; inspect that row rather than
                // accepting a static-text child whose geometry says nothing about row height.
                let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
                let rows = MeasuredShell.elements(detail).filter {
                    let label: String = ($0.accessibilityLabel?() ?? nil) ?? ""
                    let role = $0.accessibilityRole?() ?? nil
                    return label.contains("Synthetic lecture") && role != .staticText
                }
                let row = try #require(rows.first, "the course must render a lesson row")
                let frame = try #require(row.accessibilityFrame?())
                #expect(frame.height == ComponentMetrics.row.height)
                try shell.expectBelowToolbar(row)
                let split = try #require(shell.split)
                let host = try #require(shell.window.contentView)
                #expect(split.splitView.convert(split.splitView.bounds, to: host) == host.bounds)
            }
        }

        /// #342 replaces columns with lesson rows and course chips. A saved lesson and its course
        /// must still be readable at both supported sizes, with the shared toolbar search present.
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), .timeLimit(.minutes(2))) func watchlistKeepsTheLessonAndCourseAtBothWindowSizes() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let course = try #require(shell.authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            shell.router.go(.course(course.id))
            try await shell.settle { shell.authentication.recordings.listing(for: key)?.recordings?.isEmpty == false }
            let lesson = try #require(shell.authentication.recordings.listing(for: key)?.recordings?.first)
            shell.authentication.recordings.toggleWatchlist(lesson, courseName: RecordingsPresentation.courseName(course))
            shell.router.go(.watchlist)
            for size in [ConfigurationWindowController.defaultContentSize, ConfigurationWindowController.contentMinSize] {
                shell.window.setContentSize(size)
                try await shell.settle { shell.element(containing: RecmanPresentation.title(lesson)) != nil }
                let title = try #require(shell.element(containing: RecmanPresentation.title(lesson)))
                try shell.expectBelowToolbar(title)
                let chip = CourseAbbreviation.make(course.displayName)
                #expect(shell.element(containing: chip) != nil, "the course must remain identifiable without a Course column")
                #expect(shell.search?.placeholderAttributedString?.string == "Cerca")
            }
        }

        /// A page's own content must never size the window: the empty Watchlist (what Tom saw while
        /// WeBeep was down) asked for a minimum height of ~1900pt, so the shell overflowed the window,
        /// pushing the title bar and toolbar out of view and the sidebar under the traffic lights.
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), .timeLimit(.minutes(2))) func emptyWatchlistDoesNotInflateTheShell() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            shell.router.go(.watchlist)
            try await shell.settle { shell.element(containing: "La watchlist è vuota") != nil }
            #expect(shell.element(containing: "La watchlist è vuota") != nil)
            for size in [ConfigurationWindowController.defaultContentSize, ConfigurationWindowController.contentMinSize] {
                shell.window.setContentSize(size)
                try await shell.settle { shell.split?.splitView.frame.height == shell.window.contentView?.bounds.height }
                let split = try #require(shell.split?.splitView)
                #expect(split.frame.height == shell.window.contentView?.bounds.height, "the shell must fit the window at \(size)")
                #expect(split.frame.minY >= 0, "the shell must not be scrolled above the title bar")
            }
        }

        /// Search must replace real course lessons with an explicit no-results message, then restore
        /// the lessons when cleared. An absent table alone cannot prove this on the new page (#339).
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), .timeLimit(.minutes(2))) func searchWithoutResultsShowsTheEmptyState() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let course = try #require(shell.authentication.courses.first)
            shell.router.go(.course(course.id))
            try await shell.settle { shell.element(containing: "Synthetic lecture") != nil }
            #expect(shell.element(containing: "Synthetic lecture") != nil)
            let search = try #require(shell.search)
            // Set the shared query directly: this test is about the page's answer to a query.
            // Typing into the toolbar field is covered by SearchFieldFocusTests and
            // WatchlistToolbarSearchTests; synthetic keystrokes into a never-key hosted window
            // were intermittently dropped here, which proved nothing about the empty state.
            shell.router.searchQuery = "zzzz"
            try await shell.settle { search.stringValue == "zzzz" && shell.element(containing: "Nessun risultato") != nil }
            #expect(search.stringValue == "zzzz", "the toolbar field shows the shared query")
            let empty = try #require(shell.element(containing: "Nessun risultato"))
            #expect(shell.element(containing: "Nessuna corrispondenza per \u{201C}zzzz\u{201D}") != nil)
            #expect(shell.element(containing: "Synthetic lecture") == nil)
            try shell.expectBelowToolbar(empty)
            shell.router.searchQuery = ""
            try await shell.settle { shell.element(containing: "Synthetic lecture") != nil }
            #expect(shell.element(containing: "Synthetic lecture") != nil)
            #expect(shell.element(containing: "Nessun risultato") == nil)
        }

        /// Opening failures still occupy a slim strip above the lesson rows (#339), leaving the
        /// same first lesson visible below it and all content below the window toolbar.
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2"), .timeLimit(.minutes(2))) func bannerSitsAboveLessonsWithoutBreakingTheChrome() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let recordings = shell.authentication.recordings
            let course = try #require(shell.authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            shell.router.go(.course(course.id))
            try await shell.settle { shell.element(containing: "Synthetic lecture") != nil }
            let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
            let visible = detail.convert(detail.bounds, to: nil)
            let rows = MeasuredShell.elements(detail).filter { element in
                guard let label = element.accessibilityLabel?(), label.contains("Synthetic lecture"),
                      let screenFrame = element.accessibilityFrame?() else { return false }
                let frame = shell.window.convertFromScreen(screenFrame)
                return frame.minY >= visible.minY && frame.maxY <= shell.window.contentLayoutRect.maxY
            }
            let row = try #require(rows.max { ($0.accessibilityFrame?().maxY ?? 0) < ($1.accessibilityFrame?().maxY ?? 0) })
            let label = try #require(row.accessibilityLabel?())
            try #require(label.contains("Synthetic lecture"), "the first match must be the labelled lesson row")
            let before = try #require(row.accessibilityFrame?()).maxY
            let lesson = try #require(recordings.listing(for: key)?.recordings?.first)
            recordings.playInSeparateWindow(lesson)
            try await shell.settle { recordings.openingProblem != nil }
            let problem = try #require(recordings.openingProblem).message
            try await shell.settle { shell.element(containing: problem) != nil && (shell.element(containing: label)?.accessibilityFrame?().maxY ?? before) < before }
            let banner = try #require(shell.element(containing: problem))
            let afterRow = try #require(shell.element(containing: label))
            let after = try #require(afterRow.accessibilityFrame?()).maxY
            #expect(after < before && before - after <= 60, "the failure is a slim strip above the same lesson")
            try shell.expectBelowToolbar(banner)
            try shell.expectBelowToolbar(afterRow)
        }

        /// #339 moves progress to the course cover; the subtitle is now the full course name.
        /// A committed completion must update the rendered totals, not just the controller model.
        @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func courseHasWindowTitleAndLiveCoverCounts() async throws {
            AssistiveClient.acquire()
            defer { AssistiveClient.release() }
            let shell = try await MeasuredShell()
            defer { shell.close() }
            let course = try #require(shell.authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            shell.router.go(.course(course.id))
            try await shell.settle { shell.element(containing: "0 di 1000 fatte") != nil }
            #expect(shell.window.pageTitle == CourseAbbreviation.make(course.displayName))
            #expect(shell.window.subtitle == course.displayName)
            #expect(shell.element(containing: "0 di 1000 fatte") != nil)
            let lesson = try #require(shell.authentication.recordings.listing(for: key)?.recordings?.first)
            shell.authentication.recordings.setDone(lesson, true)
            try await shell.settle { shell.element(containing: "1 di 1000 fatte") != nil }
            #expect(shell.element(containing: "1 di 1000 fatte") != nil)
            #expect(shell.element(containing: "0 di 1000 fatte") == nil)
        }
    }
}

@MainActor final class MeasuredShell {
    let fixture: UIFixture
    private var initialWindow: NSWindow
    private let windowController: ConfigurationWindowController?
    var window: NSWindow { windowController?.currentWindowForTesting ?? initialWindow }
    let router: ShellRouter
    var authentication: WeBeepAuthenticationController { fixture.controller }

    /// First launch uses the real lifecycle controller so Finish replaces the fixed onboarding
    /// window. Ordinary geometry checks still host directly, without activation or persistence.
    init(appearance: NSAppearance? = nil, showcase: Bool = false, onboarding: Bool = false) async throws {
        _ = NSApplication.shared
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "recordings-1000", "--report", "/tmp/ui-fixture-unused-\(UUID().uuidString).json"])
        fixture = try await UIFixture.make(scenario, showcase: showcase)
        if onboarding { fixture.controller.setNeedsOnboardingForTesting(true) }
        if onboarding {
            let controller = ConfigurationWindowController(savesFrame: false)
            windowController = controller
            router = controller.router
            controller.show(fixture.controller)
            initialWindow = try #require(controller.currentWindowForTesting)
        } else {
            windowController = nil
            router = ShellRouter()
            initialWindow = ConfigurationWindowController.makeWindow(authentication: fixture.controller, router: router)
        }
        window.appearance = appearance
        window.alphaValue = 0
        window.orderFront(nil)
    }

    /// Finds rendered copy, including SwiftUI static text exposed through AX value attributes.
    func element(containing text: String) -> AnyObject? {
        guard let detail = split?.splitViewItems.last?.viewController.view else { return nil }
        return Self.elements(detail).first { Self.strings(of: $0).contains { $0.contains(text) } }
    }

    /// Every string an element publishes to VoiceOver: label, value, title and description.
    /// SwiftUI's `Text` is an `AccessibilityNode` that answers only the NSAccessibility protocol
    /// getters (`accessibilityValue()`), not the legacy `accessibilityAttributeValue(_:)`, so
    /// reading only the latter silently missed every static text and made the page look empty.
    /// The getters are read through KVC because a node may return an attributed string where the
    /// imported Swift signature promises `String`; bridging that directly traps.
    static func strings(of element: AnyObject) -> [String] {
        guard let object = element as? NSObject else { return [] }
        let getters = ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { key -> String? in
            guard object.responds(to: NSSelectorFromString(key)), let value = object.value(forKey: key) else { return nil }
            return (value as? NSAttributedString)?.string ?? value as? String
        }
        let legacy = [NSAccessibility.Attribute.description, .title, .value].compactMap {
            object.accessibilityAttributeValue($0) as? String
        }
        return getters + legacy
    }

    static func elements(_ root: Any, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let object = root as AnyObject
        let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
        return [object] + children.flatMap { elements($0, depth: depth + 1) }
    }

    /// AX frames use screen coordinates; compare them with the actual detail pane and toolbar.
    func expectBelowToolbar(_ element: AnyObject) throws {
        let frame = window.convertFromScreen(try #require(element.accessibilityFrame?()))
        #expect(frame.width > 0 && frame.height > 0)
        #expect(frame.maxY <= window.contentLayoutRect.maxY + 1)
        let detail = try #require(split?.splitViewItems.last?.viewController.view)
        let bounds = detail.convert(detail.bounds, to: nil)
        #expect(frame.minX >= bounds.minX + detail.safeAreaInsets.left - 1 && frame.maxX <= bounds.maxX + 1)
        #expect(frame.minY >= bounds.minY - 1, "the element must be visible above the bottom edge")
    }

    func close() {
        if let windowController { windowController.closeForTesting() } else { window.close() }
        fixture.dispose()
    }

    /// Rebuild the hosted shell with the same router and controller, preserving page-local
    /// request ownership without using onboarding as an artificial in-window switch.
    func rebuildWindow() {
        precondition(windowController == nil)
        let old = initialWindow
        initialWindow = ConfigurationWindowController.makeWindow(authentication: authentication, router: router)
        initialWindow.appearance = old.appearance
        initialWindow.alphaValue = old.alphaValue
        old.close()
        initialWindow.orderFront(nil)
    }

    func settle(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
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
