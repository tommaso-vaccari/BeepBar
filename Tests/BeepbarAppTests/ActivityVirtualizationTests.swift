import AppKit
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Exercises the real Activity table for the owner's realistic worst case, 1,000 files in one
/// course (decision of 2026-11-15, #99). `activity-15000` stays a stress scenario, not a criterion.
/// The table builds only the rows in view, so no "Show more" step is left to press.
@MainActor @Suite(.serialized) struct ActivityVirtualizationTests {
    /// Proves that with all 1,000 rows in the table only a viewport of them is built, and that the last
    /// one is reachable by scrolling. Guards against replacing the table with a stack that constructs
    /// every row, which would break the bounds below.
    @Test(.timeLimit(.minutes(2))) func revealedRowsStayLazyAndTheLastRowIsReachable() async throws {
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "activity-1000", "--report", "/tmp/activity-unused-\(UUID().uuidString).json"])
        let fixture = try await UIFixture.make(scenario)
        var constructed = Set<String>()
        ActivityPageProbes.row = { constructed.insert($0) }
        let host = NSHostingView(rootView: ActivityPage(authentication: fixture.controller))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        defer { ActivityPageProbes.row = nil; window.close(); fixture.dispose() }
        func settle(until condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(10)
            repeat {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            } while !condition() && Date() < deadline
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await settle { constructed.contains("1/file/fixture-0") }
        #expect(constructed.contains("1/file/fixture-0"))
        #expect(constructed.count < 200, "constructed \(constructed.count) rows before scrolling")
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        let scroll = try #require(scrollViews(host).first)
        let document = try #require(scroll.documentView)
        document.scroll(NSPoint(x: 0, y: document.bounds.maxY))
        try await settle { constructed.contains("1/file/fixture-999") }
        #expect(constructed.contains("1/file/fixture-999"), "last revealed row was unreachable")
        #expect(constructed.count < 400, "scrolling to the end constructed \(constructed.count) rows")
    }

    @MainActor private final class Opener: ActivityFileOpening {
        var opened: [URL] = []
        var revealed: [URL] = []
        func open(_ url: URL) { opened.append(url) }
        func reveal(_ url: URL) { revealed.append(url) }
    }

    private func button(in element: Any, label: String, depth: Int = 0) -> AnyObject? {
        guard depth < 40 else { return nil }
        let object = element as AnyObject
        let role: NSAccessibility.Role? = object.accessibilityRole?() ?? nil
        let title: String = (object.accessibilityLabel?() ?? nil) ?? ""
        if (role == .button || role == .link) && title.contains(label) { return object }
        let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
        for child in children {
            if let found = button(in: child, label: label, depth: depth + 1) { return found }
        }
        return nil
    }

    /// Proves that a click on the first and on the last row of a 1,000-file course (owner's worst
    /// case, #99) reaches the controller's `openActivityItem` as before: a document is opened, a file
    /// that cannot be opened directly is shown in Finder. Guards against the table's selection no
    /// longer being wired to the open action, and against the last row being unreachable.
    @Test(.timeLimit(.minutes(2)), arguments: [1_000], [480, 1_000])
    func clickingTheFirstAndLastRowsOpensThem(count: Int, width: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ActivityViewportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let opener = Opener()
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID,
            fileOpener: opener, credentialVault: CredentialVault(read: { _ in "synthetic" }, write: { _ in }))
        let firstName = "Synthetic slides with a long descriptive filename for viewport accessibility 0.pdf"
        let lastName = "Synthetic script with a long descriptive filename for viewport accessibility \(count - 1).py"
        let items = (0..<count).map { index in
            SyncedItem(id: "fixture-\(index)", name: index == 0 ? firstName : index == count - 1 ? lastName : "Synthetic slides \(index).pdf", kind: .added)
        }
        let course = CourseSyncCount(courseID: 1, courseFolder: "Synthetic course", added: count, updated: 0, items: items)
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 1_791_504_000),
            added: count, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [course])))
        for (index, name) in [(0, firstName), (count - 1, lastName)] {
            let relative = "Synthetic course/\(name)"
            let url = root.appending(path: relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("synthetic".utf8).write(to: url)
            try await database.upsertBaseline(rootID: rootID, baseline: Baseline(remoteID: "fixture-\(index)",
                relativePath: try RelativePath(relative), sha256: "synthetic", remoteRevision: "1"))
        }
        var constructed = Set<String>()
        ActivityPageProbes.row = { constructed.insert($0) }
        let host = NSHostingView(rootView: ActivityPage(authentication: controller))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { ActivityPageProbes.row = nil; window.close() }
        func settle(until condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(10)
            repeat {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            } while !condition() && Date() < deadline
            #expect(condition(), "Activity UI did not reach the expected state")
        }
        func tableViews(_ view: NSView) -> [NSTableView] {
            ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tableViews)
        }
        try await settle { constructed.contains("1/file/fixture-0") && !tableViews(host).isEmpty }
        let table = try #require(tableViews(host).first)
        /// The table's row of a file: the section header is a row of its own before the files.
        func row(of id: String) throws -> Int {
            let index = try #require(Int(id.split(separator: "-").last ?? ""))
            return index + 1
        }
        table.selectRowIndexes(IndexSet(integer: try row(of: "fixture-0")), byExtendingSelection: false)
        try await settle { opener.opened.count == 1 }
        #expect(opener.opened.map(\.lastPathComponent) == [firstName])
        #expect(opener.revealed.isEmpty)
        table.scrollRowToVisible(table.numberOfRows - 1)
        try await settle { constructed.contains("1/file/fixture-\(count - 1)") }
        table.selectRowIndexes(IndexSet(integer: try row(of: "fixture-\(count - 1)")), byExtendingSelection: false)
        try await settle { opener.revealed.count == 1 }
        #expect(opener.revealed.map(\.lastPathComponent) == [lastName])
        #expect(opener.opened.map(\.lastPathComponent) == [firstName])
        #expect(controller.activityItemProblems.isEmpty)
    }
}
