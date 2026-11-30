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
