import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
@testable import BeepbarCore
@testable import BeepbarApp

extension ProbeHostedUI {
/// Activity’s pending choices hosted offscreen (buttons reach the controller), and an opt-in capture of
/// the Courses and Activity pages in the real window. Alpha stays at zero throughout.
@MainActor struct PagesSnapshotTests {
    private static func conflict(_ path: String, rootID: UUID = UUID()) throws -> ConflictRecord {
        ConflictRecord(id: UUID(), rootID: rootID, remoteID: path, relativePath: try RelativePath(path), incomingPath: try RelativePath(internal: ".beepbar/conflicts/\(UUID().uuidString)/x"), baseSHA256: "b", localSHA256: "l", remoteSHA256: "r", remoteRevision: "2", detectedAt: Date().addingTimeInterval(-3600), status: .open)
    }

    private static func remoteChange(_ kind: RemoteChange.Kind, _ path: String, target: String?) throws -> RemoteChange {
        RemoteChange(rootID: UUID(), courseID: 1, remoteID: path, kind: kind, relativePath: try RelativePath(path), targetPath: try target.map { try RelativePath($0) }, localSHA256: "l", isLocallyModified: true)
    }

    private static func views<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(of: type, in: $0) }
    }

    /// The list's accessibility tree does not reach into the cells of its rows.
    private static func rowViews(in root: NSView) -> [NSView] {
        views(of: NSTableView.self, in: root).flatMap { table in
            (0..<table.numberOfRows).compactMap { table.rowView(atRow: $0, makeIfNecessary: true) }
        }
    }

    private static func activityFilter(in window: NSWindow) -> NSSegmentedControl? {
        guard let root = window.contentView?.superview else { return nil }
        return views(of: NSSegmentedControl.self, in: root).first { $0.segmentCount == 4 }
    }

    private static func buttons(_ element: Any, titled title: String, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let object = element as AnyObject
        let role: NSAccessibility.Role? = object.accessibilityRole?() ?? nil
        let label: String = (object.accessibilityLabel?() ?? nil) ?? ""
        let current = (role == .button || role == .link) && label == title ? [object] : []
        return current + ((object.accessibilityChildren?() ?? nil) ?? []).flatMap { buttons($0, titled: title, depth: depth + 1) }
    }

    /// A sync can populate the choices after the full-size window has laid out Activity.
    @Test(.timeLimit(.minutes(2))) func choicesInsertedWhileActivityIsOpenStayBelowToolbar() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        shell.window.makeKeyAndOrderFront(nil)
        let controller = shell.authentication
        let counts = [CourseSyncCount(courseID: 1, courseFolder: "Analisi", added: 1, updated: 0,
            items: [SyncedItem(id: "a", name: "Riepilogo.pdf", kind: .added)])]
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(),
            added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)))
        shell.router.go(.news)
        try await shell.settle { shell.window.title == "Novità" && lastSyncTable() != nil }
        try await Task.sleep(for: .milliseconds(350))
        let table = try #require(lastSyncTable())
        #expect(Self.text("Da risolvere", in: shell.window) == nil)

        controller.setConflictsForTesting([try Self.conflict("Analisi/Scelta.pdf"), try Self.conflict("Fisica/Note.pdf")],
            remoteChanges: [try Self.remoteChange(.removed, "Chimica/Vecchio.pdf", target: nil)])
        try await shell.settle { Self.text("Da risolvere", in: shell.window) != nil }
        try await Task.sleep(for: .milliseconds(150))
        let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
        let element = try #require(Self.text("Da risolvere", in: shell.window))
        let screenFrame = try #require(element.accessibilityFrame?())
        let headerFrame = shell.window.convertFromScreen(screenFrame)
        let detailTop = detail.convert(detail.bounds, to: nil).maxY
        let headerTop = detailTop - headerFrame.maxY
        #expect(detail.safeAreaInsets.top > 0)
        #expect(headerTop >= detail.safeAreaInsets.top,
                "Header starts at \(headerTop) pt, toolbar ends at \(detail.safeAreaInsets.top) pt")
        #expect(lastSyncTable() === table)

        func lastSyncTable() -> NSTableView? {
            guard let detail = shell.split?.splitViewItems.last?.viewController.view else { return nil }
            return Self.views(of: NSTableView.self, in: detail).first { $0.tableColumns.count == 5 && $0.numberOfRows == 2 }
        }
    }

    private static func text(_ title: String, in element: Any, depth: Int = 0) -> AnyObject? {
        guard depth < 40 else { return nil }
        let object = element as AnyObject
        let role = object.accessibilityRole?() ?? nil
        let value: String? = role == .staticText ? object.accessibilityValue?() ?? nil : nil
        if value == title || object.accessibilityLabel?() == title {
            return object
        }
        return ((object.accessibilityChildren?() ?? nil) ?? []).lazy.compactMap {
            text(title, in: $0, depth: depth + 1)
        }.first
    }

    /// The shortcut, sidebar and resolution route each reload once. Rebuilding the shell preserves the
    /// resolved route's empty message without replaying its refresh or arming another scroll.
    @Test(.timeLimit(.minutes(2))) func activityEntryRefreshesOnceAndTheResolveMessageSurvivesRebuilding() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        shell.window.makeKeyAndOrderFront(nil)
        let controller = shell.authentication
        var refreshes = 0
        controller.setBeforePendingChoicesForTesting { refreshes += 1 }
        try await shell.settle { shell.window.title == "Home" && shell.toggle != nil }
        let shortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: shell.window.windowNumber, context: nil,
            characters: "3", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: 20))
        #expect(shell.window.performKeyEquivalent(with: shortcut))
        try await shell.settle { shell.window.title == "Novità" && refreshes == 1 }
        #expect(refreshes == 1)
        #expect(emptyMessage() == nil)

        shell.router.goToResolve()
        try await shell.settle { refreshes == 2 && emptyMessage() != nil }
        #expect(refreshes == 2)
        #expect(emptyMessage() != nil)
        #expect(shell.router.activityScrollRequest == nil)

        controller.setNeedsOnboardingForTesting(true)
        try await shell.settle { shell.split == nil }
        try #require(shell.split == nil)
        controller.setNeedsOnboardingForTesting(false)
        try await shell.settle { emptyMessage() != nil }
        try await Task.sleep(for: .milliseconds(150))
        #expect(refreshes == 2)
        #expect(emptyMessage() != nil)
        #expect(shell.router.activityScrollRequest == nil)

        shell.router.go(.home)
        try await shell.settle { shell.window.title == "Home" }
        let sidebar = try #require(shell.sidebar?.viewController.view)
        let outline = try #require(Self.views(of: NSTableView.self, in: sidebar).first { $0.selectedRow >= 0 })
        // Novità follows Home, after the Watchlist when Recordings shows it.
        let watchlistRows = (controller.recordingsIfCreated?.isEnabled ?? false) ? 1 : 0
        outline.selectRowIndexes(IndexSet(integer: outline.selectedRow + 1 + watchlistRows), byExtendingSelection: false)
        try await shell.settle { shell.window.title == "Novità" && refreshes == 3 }
        #expect(shell.window.title == "Novità")
        #expect(refreshes == 3)
        #expect(emptyMessage() == nil)

        func emptyMessage() -> AnyObject? {
            Self.text("Nessun file da risolvere.", in: shell.window)
        }
    }

    /// "Mantieni la mia" and "Usa la versione remota" still call the controller's single resolver
    /// (it marks the conflict as being resolved at once), and a remote change's choices call the
    /// remote-change one. The page only draws; the lists come from the controller.
    @Test(.timeLimit(.minutes(2)), arguments: ["Mantieni la mia", "Usa la versione remota", "Lascia qui"])
    func theButtonsReachTheControllersResolvers(title: String) async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let conflict = try Self.conflict("Analisi/esame.pdf")
        let change = try Self.remoteChange(.moved, "Fisica/tema.pdf", target: "Fisica/Archivio/tema.pdf")
        controller.setConflictsForTesting([conflict], remoteChanges: [change])
        let host = NSHostingView(rootView: ActivityPage(authentication: controller))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        var started: [UUID] = []
        let cancellable = Publishers.CombineLatest(controller.$resolvingConflictID, controller.$resolvingRemoteChangeID).sink { conflictID, changeID in
            started += [conflictID, changeID].compactMap { $0 }
        }
        defer { cancellable.cancel() }
        var found: [AnyObject] = []
        let deadline = Date().addingTimeInterval(10)
        repeat {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            found = Self.buttons(window, titled: title) + Self.rowViews(in: host).flatMap { Self.buttons($0, titled: title) }
            if !found.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        } while Date() < deadline
        let button = try #require(found.first, "\(title) must be a button of the page")
        #expect(button.accessibilityPerformPress?() == true)
        try await shell.settle { !started.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        let expected = title == "Lascia qui" ? change.id : conflict.id
        #expect(started.contains(expected), "the choice must reach the controller for its own item")
    }

    /// Each button asks for its own resolution: "Mantieni la mia" is `.keepLocal`, "Usa la versione
    /// remota" is `.useRemote`, and nothing else is asked. Fails when the two closures are swapped,
    /// which the controller-level test above cannot tell (both mark the conflict as resolving).
    @Test(.timeLimit(.minutes(2)), arguments: [("Mantieni la mia", ConflictResolution.keepLocal), ("Usa la versione remota", ConflictResolution.useRemote)])
    func eachConflictButtonAsksForItsOwnResolution(title: String, expected: ConflictResolution) async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        _ = NSApplication.shared
        final class Asked { var resolutions: [ConflictResolution] = [] }
        let asked = Asked()
        let row = ConflictRow(conflict: try Self.conflict("Analisi/esame.pdf"), localURL: nil, isResolving: false, isLocked: false, resolve: { asked.resolutions.append($0) })
        let host = NSHostingView(rootView: row.frame(width: 900, height: 80))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        var found: [AnyObject] = []
        let deadline = Date().addingTimeInterval(10)
        repeat {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            found = Self.buttons(window, titled: title)
            if !found.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        } while Date() < deadline
        let button = try #require(found.first, "\(title) must be a button of the row")
        #expect(button.accessibilityPerformPress?() == true)
        #expect(asked.resolutions == [expected])
    }

    /// The widest the columns of the first table under `root` get against the room its scroll view
    /// gives them: (sum of the columns plus the gaps between them, visible width).
    private static func columnFit(in root: NSView) -> (columns: CGFloat, visible: CGFloat, count: Int)? {
        var tables: [NSTableView] = []
        func walk(_ view: NSView) {
            if let table = view as? NSTableView { tables.append(table) }
            view.subviews.forEach(walk)
        }
        walk(root)
        guard let table = tables.first(where: { $0.tableColumns.count >= 4 }) else { return nil }
        let widths = table.tableColumns.filter { !$0.isHidden }.map(\.width).reduce(0, +)
        let gaps = table.intercellSpacing.width * CGFloat(max(0, table.tableColumns.count - 1))
        return (widths + gaps, table.enclosingScrollView?.contentView.bounds.width ?? table.bounds.width, table.tableColumns.count)
    }

    /// At the supported minimum window (820 pt) every column of Courses and of Activity is fully
    /// visible: the columns' total never exceeds the pane, so there is no horizontal scroll and
    /// nothing at the right edge (Status, the actions, Time) is clipped. Fails with the old,
    /// wider ideal widths.
    @Test(.timeLimit(.minutes(3))) func tablesFitTheMinimumWindow() async throws {
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let courses = Array(controller.courses.prefix(3))
        try #require(courses.count == 3)
        let counts = courses.enumerated().map { index, course in
            CourseSyncCount(courseID: course.id, courseFolder: "Cartella \(index)", added: 1, updated: 0, items: [SyncedItem(id: "a\(index)", name: "Lezione \(index).pdf", kind: .added)])
        }
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(), added: 3, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)))
        try await shell.settle { shell.window.title == "Home" && controller.lastSyncSummary != nil }
        shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
        for (page, route) in [("Courses", ShellPage.home), ("Activity", .news)] {
            shell.router.go(route)
            var fit: (columns: CGFloat, visible: CGFloat, count: Int)?
            try await shell.settle {
                shell.window.contentView?.layoutSubtreeIfNeeded()
                fit = shell.window.contentView.flatMap(Self.columnFit(in:))
                return fit != nil
            }
            try await Task.sleep(for: .milliseconds(300))
            let measured = try #require(shell.window.contentView.flatMap(Self.columnFit(in:)))
            // The detail view spans the window under the sidebar; its left safe-area inset is the
            // sidebar, and the pane the table can use is what is left.
            let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
            let pane = measured.visible - detail.safeAreaInsets.left - detail.safeAreaInsets.right
            #expect(measured.columns <= pane + 0.5, "\(page): columns \(measured.columns) pt in a \(pane) pt pane")
        }
    }

    /// The Activity filter is a native segmented control in the toolbar; its selected segment
    /// carries its label ("Tutto"). An empty white pill in an offscreen capture is the inactive
    /// window drawing, not an empty label: this reads the labels from the control itself.
    /// Each segment filters the last-sync table while the choices above it remain visible.
    @Test(.timeLimit(.minutes(3))) func activityFilterSegmentsKeepTheirLabels() async throws {
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let course = try #require(controller.courses.first)
        let counts = [CourseSyncCount(courseID: course.id, courseFolder: "A", added: 1, updated: 0, items: [SyncedItem(id: "a", name: "a.pdf", kind: .added)])]
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)))
        shell.window.makeKeyAndOrderFront(nil)
        let choice = try Self.conflict("Analisi/Scelta.pdf", rootID: shell.fixture.rootID)
        try await shell.fixture.database.insertConflict(choice)
        shell.router.go(.news)
        try await shell.settle { Self.activityFilter(in: shell.window) != nil && controller.conflicts.map(\.id) == [choice.id] }
        #expect(controller.conflicts.map(\.id) == [choice.id])
        let control = Self.activityFilter(in: shell.window)
        let found = try #require(control)
        let labels = (0..<found.segmentCount).map { found.label(forSegment: $0) ?? "" }
        #expect(labels == ["Tutto", "Nuovi", "Aggiornati", "Problemi"])
        #expect(found.selectedSegment == 0)
        let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
        for (segment, hasRows) in [true, true, false, false].enumerated() {
            if segment != 0 {
                found.selectedSegment = segment
                #expect(found.sendAction(found.action, to: found.target))
            }
            try await shell.settle { lastSyncTableIsVisible() == hasRows && pendingListIsVisible() }
            #expect(lastSyncTableIsVisible() == hasRows)
            #expect(pendingListIsVisible(), "segment \(segment) must keep the pending choice visible")
        }

        func lastSyncTableIsVisible() -> Bool {
            Self.views(of: NSTableView.self, in: detail).contains { $0.tableColumns.count == 5 && $0.numberOfRows == 2 }
        }

        func pendingListIsVisible() -> Bool {
            Self.views(of: NSTableView.self, in: detail).contains { $0.tableColumns.count == 1 && $0.numberOfRows == 2 }
        }
    }

    /// The Courses banner opens Activity at the pending choices, and a repeated resolution route
    /// scrolls back to the first choice. Loading the choices keeps the last-sync rows.
    @Test(.timeLimit(.minutes(2))) func reopeningResolutionScrollsAndKeepsLastSync() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let counts = [CourseSyncCount(courseID: 1, courseFolder: "Analisi", added: 1, updated: 0,
            items: [SyncedItem(id: "a", name: "Riepilogo.pdf", kind: .added)])]
        let summary = SyncCompletionSummary(completedAt: Date(), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)
        controller.setSyncStateForTesting(.synced(summary))
        let items = try (0..<24).map { try Self.conflict("Analisi/Scelta \($0).pdf", rootID: shell.fixture.rootID) }
        for item in items { try await shell.fixture.database.insertConflict(item) }
        controller.setConflictsForTesting(Array(items.prefix(1)))

        try await shell.settle { !Self.buttons(shell.window, titled: "Risolvi").isEmpty }
        let resolve = try #require(Self.buttons(shell.window, titled: "Risolvi").first)
        #expect(resolve.accessibilityPerformPress?() == true)
        try await shell.settle { controller.conflicts.count == 24 && pendingTable()?.numberOfRows == 25 }
        #expect(shell.router.page == .news)
        #expect(shell.router.activityScrollRequest == nil)
        #expect(shell.router.openedToResolve)
        #expect(controller.conflicts.count == 24)
        #expect(controller.lastSyncSummary == summary)
        let table = try #require(pendingTable())
        let visible = try #require(table.enclosingScrollView?.contentView)
        table.scrollRowToVisible(table.numberOfRows - 1)
        try await shell.settle { visible.bounds.minY > 50 }
        #expect(visible.bounds.minY > 50)
        shell.router.goToResolve()
        try await shell.settle { visible.bounds.minY < 50 }
        #expect(visible.bounds.minY < 50, "the first choice must be visible after reopening the resolver")

        func pendingTable() -> NSTableView? {
            guard let detail = shell.split?.splitViewItems.last?.viewController.view else { return nil }
            return Self.views(of: NSTableView.self, in: detail).first { $0.numberOfRows > 20 }
        }
    }

    /// Captures the native pages with synthetic rows, including Activity with and without choices.
    @Test(.timeLimit(.minutes(5))) func renderPages() async throws {
        guard let directory = ProcessInfo.processInfo.environment["BEEPBAR_PAGES_SNAPSHOT_DIR"] else { return }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let shell = try await MeasuredShell(appearance: NSAppearance(named: appearance))
            defer { shell.close() }
            let controller = shell.authentication
            shell.window.makeKeyAndOrderFront(nil)
            let courses = Array(controller.courses.prefix(8))
            try #require(courses.count >= 6)
            let failed = FailedSyncItem(id: "f1", name: "Esercizi 4.pdf", reason: "Timeout")
            let counts: [CourseSyncCount] = [
                CourseSyncCount(courseID: courses[0].id, courseFolder: "Analisi 2", added: 3, updated: 1, items: [
                    SyncedItem(id: "a1", name: "Lezione 12.pdf", kind: .added), SyncedItem(id: "a2", name: "Lezione 13.pdf", kind: .added),
                    SyncedItem(id: "a3", name: "Esercizi 3.pdf", kind: .added), SyncedItem(id: "u1", name: "Programma.pdf", kind: .updated),
                ]),
                CourseSyncCount(courseID: courses[1].id, courseFolder: "Fisica", added: 0, updated: 0, failedItems: [failed], movedItems: [
                    MovedSyncItem(id: "m1", name: "Tema 2023.pdf", folder: "Archivio", outcome: .moved),
                    MovedSyncItem(id: "m2", name: "Note mie.pdf", folder: "Archivio", outcome: .keptEdited),
                ]),
                CourseSyncCount(courseID: courses[2].id, courseFolder: "Chimica", added: 0, updated: 0, courseFailure: "Corso non accessibile"),
            ]
            let summary = SyncCompletionSummary(completedAt: Date().addingTimeInterval(-600), added: 3, updated: 1, unchanged: 12, preservedLocal: 1, conflicts: 0, failures: 2, perCourse: counts)
            controller.setSyncStateForTesting(.synced(summary))
            try await shell.settle { shell.window.title == "Home" }
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            try await capture("courses-idle")
            let operation = UUID()
            controller.setOperationForTesting(operation)
            let sink = controller.beginTransferForTesting(operation, automatic: false)
            await sink(SyncProgress(completed: 14, total: 40, added: 3, updated: 1, preservedLocal: 0, unchanged: 10, conflicts: 0, failures: 0))
            try await shell.settle { controller.progressStore.progress.total == 40 }
            try await capture("courses-syncing")
            controller.setOperationForTesting(nil)
            controller.setSyncStateForTesting(.synced(summary))
            try await shell.settle { controller.lastSyncSummary != nil }
            shell.window.setContentSize(NSSize(width: 820, height: ConfigurationWindowController.defaultContentSize.height))
            try await capture("courses-820")
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            shell.router.go(.news)
            try await shell.settle { shell.window.title == "Novità" }
            try await capture("activity-all")
            shell.window.setContentSize(NSSize(width: 820, height: ConfigurationWindowController.defaultContentSize.height))
            try await capture("activity-820")
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            let activityFilter = try #require(Self.activityFilter(in: shell.window))
            activityFilter.selectedSegment = 3
            #expect(activityFilter.sendAction(activityFilter.action, to: activityFilter.target))
            try await capture("activity-problems")
            activityFilter.selectedSegment = 0
            #expect(activityFilter.sendAction(activityFilter.action, to: activityFilter.target))
            try await shell.settle { activityFilter.selectedSegment == 0 }
            controller.setConflictsForTesting([try Self.conflict("Analisi 2/Esame.pdf"), try Self.conflict("Fisica/Note.pdf")], remoteChanges: [
                try Self.remoteChange(.removed, "Chimica/Vecchio.pdf", target: nil),
            ])
            try await shell.settle { shell.window.subtitle.hasPrefix("3 da risolvere") }
            try #require(shell.window.subtitle.hasPrefix("3 da risolvere"))
            try await capture("activity-to-resolve-all")
            if suffix == "light" {
                shell.window.setContentSize(NSSize(width: 820, height: ConfigurationWindowController.defaultContentSize.height))
                try await capture("activity-to-resolve-820")
                shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
                let filter = try #require(Self.activityFilter(in: shell.window))
                filter.selectedSegment = 1
                #expect(filter.sendAction(filter.action, to: filter.target))
                try await shell.settle {
                    guard let detail = shell.split?.splitViewItems.last?.viewController.view else { return false }
                    return Self.views(of: NSTableView.self, in: detail).contains { $0.tableColumns.count == 5 && $0.numberOfRows == 4 }
                }
                let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
                try #require(Self.views(of: NSTableView.self, in: detail).contains { $0.tableColumns.count == 5 && $0.numberOfRows == 4 })
                try await capture("activity-to-resolve-new")
                // An unselected row keeps its text and badge legible in an alpha-zero window.
                shell.router.go(.home)
                try await shell.settle { shell.window.title == "Home" }
                try await capture("activity-sidebar-badge")
            }

            func capture(_ name: String) async throws {
                let view = try #require(shell.window.contentView?.superview)
                try await Task.sleep(for: .milliseconds(350))
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: output.appending(path: "\(name)-\(suffix).png"))
            }
        }
    }
}
}
