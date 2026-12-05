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
        // News choice buttons publish «title, subtitle» as one AX label (ComponentOption), with no
        // children. Match the exact title or that title followed by the subtitle separator, or the
        // exact title in the button's subtree, retaining the control role so a text node cannot
        // pass as a button and «Mantieni la mia» never matches a longer, different title.
        let hasTitle = label == title || label.hasPrefix(title + ", ") || text(title, in: object) != nil
        let current = (role == .button || role == .link) && hasTitle ? [object] : []
        return current + ((object.accessibilityChildren?() ?? nil) ?? []).flatMap { buttons($0, titled: title, depth: depth + 1) }
    }

    /// Count badges can join a segment's AX label. Match its own title, never another button.
    private static func segment(_ title: String, in window: NSWindow) -> AnyObject? {
        MeasuredShell.elements(window).first { element in
            guard element.accessibilityRole?() == .button else { return false }
            let label: String = (element.accessibilityLabel?() ?? nil) ?? ""
            return label == title || label.hasPrefix(title + " ") || label.hasPrefix(title + ",")
                || text(title, in: element) != nil
        }
    }

    /// #343 draws pending cards instead of tables. Inserting choices must keep the actual
    /// choice controls below the toolbar and preserve the already rendered last-sync file.
    @Test(.timeLimit(.minutes(2))) func choicesInsertedWhileActivityIsOpenStayBelowToolbar() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let counts = [CourseSyncCount(courseID: 1, courseFolder: "Analisi", added: 1, updated: 0,
            items: [SyncedItem(id: "a", name: "Riepilogo.pdf", kind: .added)])]
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(),
            added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)))
        var refreshes = 0
        controller.setBeforePendingChoicesForTesting { refreshes += 1 }
        shell.router.go(.news)
        // Entering News reloads pending choices from the (empty) fixture database. Inject only
        // after that reload published, or it would wipe the injected choices and the test would
        // prove nothing about insertion while the page is open.
        try await shell.settle { refreshes == 1 && shell.element(containing: "Riepilogo.pdf") != nil }
        #expect(refreshes == 1)
        #expect(shell.element(containing: "Riepilogo.pdf") != nil)
        #expect(Self.buttons(shell.window, titled: "Mantieni la mia").isEmpty)
        controller.setConflictsForTesting([try Self.conflict("Analisi/Scelta.pdf"), try Self.conflict("Fisica/Note.pdf")],
            remoteChanges: [try Self.remoteChange(.removed, "Chimica/Vecchio.pdf", target: nil)])
        try await shell.settle { Self.buttons(shell.window, titled: "Mantieni la mia").count == 2 }
        let buttons = Self.buttons(shell.window, titled: "Mantieni la mia")
        #expect(buttons.count == 2)
        for button in buttons { try shell.expectBelowToolbar(button) }
        #expect(shell.element(containing: "Riepilogo.pdf") != nil)
        try shell.expectBelowToolbar(try #require(shell.element(containing: "Riepilogo.pdf")))
    }

    private static func text(_ title: String, in element: Any, depth: Int = 0) -> AnyObject? {
        guard depth < 40 else { return nil }
        let object = element as AnyObject
        // Static text publishes its copy as the AX value (read safely by `MeasuredShell.strings`).
        if MeasuredShell.strings(of: object).contains(title) {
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
        try await shell.settle { shell.window.pageTitle == "Home" && shell.search != nil }
        let shortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: shell.window.windowNumber, context: nil,
            characters: "3", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: 20))
        #expect(shell.window.performKeyEquivalent(with: shortcut))
        try await shell.settle { shell.window.pageTitle == "Novità" && refreshes == 1 }
        #expect(refreshes == 1)
        #expect(emptyMessage() == nil)

        shell.router.goToResolve()
        try await shell.settle { refreshes == 2 && emptyMessage() != nil }
        #expect(refreshes == 2)
        #expect(emptyMessage() != nil)
        #expect(shell.router.activityScrollRequest == nil)

        // Onboarding now owns another window. Recreate this shell directly to prove the
        // consumed Activity request survives a new hierarchy with the same navigation state.
        let previousWindow = shell.window
        shell.rebuildWindow()
        #expect(shell.window !== previousWindow)
        #expect(!previousWindow.isVisible)
        try await shell.settle { emptyMessage() != nil }
        try await Task.sleep(for: .milliseconds(150))
        #expect(refreshes == 2)
        #expect(emptyMessage() != nil)
        #expect(shell.router.activityScrollRequest == nil)

        shell.router.go(.home)
        try await shell.settle { shell.window.pageTitle == "Home" }
        // The sidebar is BeepBar's own rows now (#337), which call `router.go` on click.
        shell.router.go(.news)
        try await shell.settle { shell.window.pageTitle == "Novità" && refreshes == 3 }
        #expect(shell.window.pageTitle == "Novità")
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
        let host = NSHostingView(rootView: NewsScreen(authentication: controller, router: shell.router))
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
        let row = NewsPendingCard(pending: .conflict(try Self.conflict("Analisi/esame.pdf")), platform: "WeBeep", locked: false, resolving: false,
            resolveConflict: { _, resolution in asked.resolutions.append(resolution) }, resolveRemote: { _, _ in }, reveal: {})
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

    /// The course-management table moved to Non sincronizzati (#338). Its columns must still
    /// fit the supported minimum. News has no columns since #343; its choice buttons must fit too.
    @Test(.timeLimit(.minutes(3))) func pagesFitTheMinimumWindow() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
        shell.router.go(.unsynced)
        try await shell.settle { shell.window.contentView.flatMap(Self.columnFit(in:)) != nil }
        let measured = try #require(shell.window.contentView.flatMap(Self.columnFit(in:)))
        let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
        let pane = measured.visible - detail.safeAreaInsets.left - detail.safeAreaInsets.right
        #expect(measured.columns <= pane + 0.5)
        // Stored like a real conflict, so News's own entry reload is what shows it.
        try await shell.fixture.database.insertConflict(try Self.conflict("Analisi/Scelta.pdf", rootID: shell.fixture.rootID))
        shell.router.go(.news)
        try await shell.settle { !Self.buttons(shell.window, titled: "Mantieni la mia").isEmpty }
        for title in ["Mantieni la mia", "Usa la versione remota"] {
            let button = try #require(Self.buttons(shell.window, titled: title).first)
            try shell.expectBelowToolbar(button)
        }
    }

    /// Last-sync filters moved from a native segment to a menu (#343). Drive its actual actions:
    /// All/New keep the added file; Updated/Problems hide it, while pending choices stay present.
    @Test(.timeLimit(.minutes(3))) func activityFilterMenuKeepsItsLabelsAndFiltersOnlyLastSync() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let course = try #require(controller.courses.first)
        let counts = [CourseSyncCount(courseID: course.id, courseFolder: "A", added: 1, updated: 0,
            items: [SyncedItem(id: "a", name: "Filter-proof.pdf", kind: .added)])]
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(), added: 1, updated: 0,
            unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)))
        let choice = try Self.conflict("Analisi/Scelta.pdf", rootID: shell.fixture.rootID)
        try await shell.fixture.database.insertConflict(choice)
        shell.router.go(.news)
        try await shell.settle { menuButton() != nil && !Self.buttons(shell.window, titled: "Mantieni la mia").isEmpty }
        // Open the real menu once and drive the items SwiftUI built for it. A second AX press does
        // not reopen a SwiftUI menu in this inactive, transparent test window, which says nothing
        // about the app, so the menu is not reopened between choices.
        let menu = try await openLastSyncMenu()
        #expect(menu.items.map(\.title) == ["Tutto", "Nuovi", "Aggiornati", "Problemi"], "the menu keeps its four labels")
        for (label, visible) in [("Nuovi", true), ("Aggiornati", false), ("Problemi", false), ("Tutto", true)] {
            let index = menu.indexOfItem(withTitle: label)
            try #require(index >= 0, "missing filter label: \(label)")
            menu.performActionForItem(at: index)
            // The menu's own title reports the chosen filter, so a dead action cannot pass.
            try await shell.settle { title(of: menuButton()) == "Ultima sincronizzazione · \(label)"
                && (shell.element(containing: "Filter-proof.pdf") != nil) == visible }
            #expect(title(of: menuButton()) == "Ultima sincronizzazione · \(label)")
            #expect((shell.element(containing: "Filter-proof.pdf") != nil) == visible, "\(label): the added file")
            #expect(!Self.buttons(shell.window, titled: "Mantieni la mia").isEmpty, "\(label): pending choices stay")
        }
        /// The page-action menu, a SwiftUI `Menu` exposed as an AX menu button titled with the filter.
        func menuButton() -> AnyObject? {
            MeasuredShell.elements(shell.window).first { element in
                element.accessibilityRole?() == .menuButton && title(of: element).hasPrefix("Ultima sincronizzazione")
            }
        }
        func title(of element: AnyObject?) -> String {
            guard let object = element as? NSObject, let value = object.value(forKey: "accessibilityTitle") else { return "" }
            return (value as? NSAttributedString)?.string ?? value as? String ?? ""
        }
        /// SwiftUI builds the NSMenu only when it opens. Press the real button as VoiceOver does,
        /// take the menu AppKit starts tracking and end tracking at once, so no modal loop stays up.
        func openLastSyncMenu() async throws -> NSMenu {
            final class Opened: @unchecked Sendable { var menu: NSMenu?; var ended = false }
            let opened = Opened()
            let center = NotificationCenter.default
            let began = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                nonisolated(unsafe) let menu = note.object as? NSMenu
                opened.menu = menu
                menu?.cancelTrackingWithoutAnimation()
            }
            let ended = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
                nonisolated(unsafe) let menu = note.object as? NSMenu
                if let menu, menu === opened.menu { opened.ended = true }
            }
            defer { center.removeObserver(began); center.removeObserver(ended) }
            let button = try #require(menuButton(), "the last-sync filter must remain reachable")
            #expect(button.accessibilityPerformPress?() == true)
            try await shell.settle { opened.menu != nil && opened.ended }
            #expect(opened.ended, "the menu closes again")
            return try #require(opened.menu, "pressing the filter must open its menu")
        }
    }

    /// #343 resolves in a dedicated tab. Repeated routes must reload and reveal the first card,
    /// keep the saved summary intact, and restore its file when the user returns to File.
    @Test(.timeLimit(.minutes(2))) func reopeningResolutionScrollsAndKeepsLastSync() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let counts = [CourseSyncCount(courseID: 1, courseFolder: "Analisi", added: 1, updated: 0,
            items: [SyncedItem(id: "a", name: "Riepilogo.pdf", kind: .added)])]
        let summary = SyncCompletionSummary(completedAt: Date(), added: 1, updated: 0, unchanged: 0,
            preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)
        controller.setSyncStateForTesting(.synced(summary))
        let items = try (0..<24).map { try Self.conflict("Analisi/Scelta \($0).pdf", rootID: shell.fixture.rootID) }
        for item in items { try await shell.fixture.database.insertConflict(item) }
        controller.setConflictsForTesting(items)
        shell.router.go(.news)
        try await shell.settle { Self.segment("File", in: shell.window) != nil }
        let files = try #require(Self.segment("File", in: shell.window))
        #expect(files.accessibilityPerformPress?() == true)
        try await shell.settle { shell.element(containing: "Riepilogo.pdf") != nil }
        #expect(shell.element(containing: "Riepilogo.pdf") != nil)
        for _ in 0..<2 {
            let all = try #require(Self.segment("Tutte", in: shell.window))
            #expect(all.accessibilityPerformPress?() == true)
            // Scroll away from the top before each resolution request, using the real scroll view.
            let detail = try #require(shell.split?.splitViewItems.last?.viewController.view)
            let scroll = try #require(Self.views(of: NSScrollView.self, in: detail).first)
            let document = try #require(scroll.documentView)
            try await shell.settle { document.bounds.height > scroll.contentSize.height + 50 }
            document.scroll(NSPoint(x: 0, y: max(0, document.bounds.height - scroll.contentSize.height)))
            try await shell.settle { scroll.contentView.bounds.minY > 50 }
            #expect(scroll.contentView.bounds.minY > 50, "precondition: the first pending card is scrolled away")
            shell.router.goToResolve()
            try await shell.settle { shell.router.activityScrollRequest == nil && controller.conflicts.count == 24 }
            #expect(shell.router.openedToResolve && shell.router.page == .news)
            #expect(controller.conflicts.count == 24)
            #expect(controller.lastSyncSummary == summary)
            // The first card is the first choice as reloaded (the database orders by detection
            // time, newest first), not the insertion order of `items`.
            let firstName = try #require(NewsPending.list(conflicts: controller.conflicts, changes: controller.remoteChanges).first).name
            #expect(Set(controller.conflicts.map(\.id)) == Set(items.map(\.id)))
            try await shell.settle { scroll.contentView.bounds.minY < 50 && shell.element(containing: firstName) != nil }
            #expect(scroll.contentView.bounds.minY < 50, "a repeated resolve route returns to the first card")
            try shell.expectBelowToolbar(try #require(shell.element(containing: firstName)))
            let files = try #require(Self.segment("File", in: shell.window))
            #expect(files.accessibilityPerformPress?() == true)
            try await shell.settle { shell.element(containing: "Riepilogo.pdf") != nil }
            #expect(shell.element(containing: "Riepilogo.pdf") != nil, "the last-sync file survives loading and reopening choices")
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
            try await shell.settle { shell.window.pageTitle == "Home" }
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
            try await shell.settle { shell.window.pageTitle == "Novità" }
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
                try await shell.settle { shell.window.pageTitle == "Home" }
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
