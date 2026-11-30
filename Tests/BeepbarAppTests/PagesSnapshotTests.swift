import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
@testable import BeepbarCore
@testable import BeepbarApp

extension ProbeHostedUI {
/// The Conflicts page hosted offscreen (buttons reach the controller), and an opt-in capture of
/// the Courses, Activity and Conflicts pages in the real window. Alpha stays at zero throughout.
@MainActor struct PagesSnapshotTests {
    private static func conflict(_ path: String, rootID: UUID = UUID()) throws -> ConflictRecord {
        ConflictRecord(id: UUID(), rootID: rootID, remoteID: path, relativePath: try RelativePath(path), incomingPath: try RelativePath(internal: ".beepbar/conflicts/\(UUID().uuidString)/x"), baseSHA256: "b", localSHA256: "l", remoteSHA256: "r", remoteRevision: "2", detectedAt: Date().addingTimeInterval(-3600), status: .open)
    }

    private static func remoteChange(_ kind: RemoteChange.Kind, _ path: String, target: String?) throws -> RemoteChange {
        RemoteChange(rootID: UUID(), courseID: 1, remoteID: path, kind: kind, relativePath: try RelativePath(path), targetPath: try target.map { try RelativePath($0) }, localSHA256: "l", isLocallyModified: true)
    }

    /// The page's list rows, from the table behind it: the accessibility tree of a list does not
    /// reach into the cells of its rows.
    private static func rowViews(in root: NSView) -> [NSView] {
        var tables: [NSTableView] = []
        func walk(_ view: NSView) {
            if let table = view as? NSTableView { tables.append(table) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return tables.flatMap { table in
            (0..<table.numberOfRows).compactMap { table.rowView(atRow: $0, makeIfNecessary: true) }
        }
    }

    private static func buttons(_ element: Any, titled title: String, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let object = element as AnyObject
        let role: NSAccessibility.Role? = object.accessibilityRole?() ?? nil
        let label: String = (object.accessibilityLabel?() ?? nil) ?? ""
        let current = role == .button && label == title ? [object] : []
        return current + ((object.accessibilityChildren?() ?? nil) ?? []).flatMap { buttons($0, titled: title, depth: depth + 1) }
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
        let host = NSHostingView(rootView: ConflictsPage(authentication: controller))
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
        try await shell.settle { shell.window.title == "Corsi" && controller.lastSyncSummary != nil }
        shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
        for (page, route) in [("Courses", ShellPage.home), ("Activity", .activity)] {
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
    @Test(.timeLimit(.minutes(3))) func activityFilterSegmentsKeepTheirLabels() async throws {
        let shell = try await MeasuredShell()
        defer { shell.close() }
        let controller = shell.authentication
        let course = try #require(controller.courses.first)
        let counts = [CourseSyncCount(courseID: course.id, courseFolder: "A", added: 1, updated: 0, items: [SyncedItem(id: "a", name: "a.pdf", kind: .added)])]
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(), added: 1, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: counts)))
        shell.window.makeKeyAndOrderFront(nil)
        shell.router.go(.activity)
        func segmented(in view: NSView) -> [NSSegmentedControl] {
            ((view as? NSSegmentedControl).map { [$0] } ?? []) + view.subviews.flatMap(segmented)
        }
        var control: NSSegmentedControl?
        try await shell.settle {
            let root = shell.window.contentView?.superview ?? shell.window.contentView
            control = root.flatMap { segmented(in: $0).first { $0.segmentCount == 4 } }
            return control != nil
        }
        let found = try #require(control)
        let labels = (0..<found.segmentCount).map { found.label(forSegment: $0) ?? "" }
        #expect(labels == ["Tutto", "Nuovi", "Aggiornati", "Problemi"])
        #expect(found.selectedSegment == 0)
    }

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
            try await shell.settle { shell.window.title == "Corsi" }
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
            shell.router.go(.activity)
            try await shell.settle { shell.window.title == "Attività" }
            try await capture("activity-all")
            shell.window.setContentSize(NSSize(width: 820, height: ConfigurationWindowController.defaultContentSize.height))
            try await capture("activity-820")
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            // The segmented filter is the only other way to change it: host the page on Problems.
            let problems = NSHostingView(rootView: ActivityPage(authentication: controller, initialFilter: .problems))
            let original = try #require(shell.window.contentView)
            shell.window.contentView = problems
            try await capture("activity-problems")
            shell.window.contentView = original
            shell.router.go(.conflicts)
            try await shell.settle { shell.window.title == "Conflitti" }
            try await capture("conflicts-empty")
            controller.setConflictsForTesting([try Self.conflict("Analisi 2/Esame.pdf"), try Self.conflict("Fisica/Note.pdf")], remoteChanges: [
                try Self.remoteChange(.moved, "Fisica/Tema 2023.pdf", target: "Fisica/Archivio/Tema 2023.pdf"),
                try Self.remoteChange(.removed, "Chimica/Vecchio.pdf", target: nil),
            ])
            try await shell.settle { shell.window.subtitle.hasPrefix("4") }
            try await capture("conflicts-items")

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
