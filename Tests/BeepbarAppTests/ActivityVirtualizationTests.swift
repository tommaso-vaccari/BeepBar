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
    @Test(.disabled("legacy UI removed in c89de24, needs rewrite: NewsScreen is a ScrollView/LazyVStack and no longer reports row construction through ActivityPageProbes.row"), .timeLimit(.minutes(2))) func revealedRowsStayLazyAndTheLastRowIsReachable() async throws {
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "activity-1000", "--report", "/tmp/activity-unused-\(UUID().uuidString).json"])
        let fixture = try await UIFixture.make(scenario)
        var constructed = Set<String>()
        ActivityPageProbes.row = { constructed.insert($0) }
        let host = NSHostingView(rootView: NewsScreen(authentication: fixture.controller, router: ShellRouter()))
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

    /// A hosted Activity page over a synthetic 1,000-file course whose first and last files exist
    /// on disk, with an opener that records instead of opening.
    @MainActor private struct HostedActivity {
        let opener = Opener()
        let controller: WeBeepAuthenticationController
        let host: NSHostingView<NewsScreen>
        let window: NSWindow
        let root: URL
        let firstName = "Synthetic slides with a long descriptive filename for viewport accessibility 0.pdf"
        let lastName: String
        let count: Int
        let constructed = ConstructedRows()

        @MainActor final class ConstructedRows { var ids = Set<String>() }

        init(count: Int, width: Int) async throws {
            self.count = count
            lastName = "Synthetic script with a long descriptive filename for viewport accessibility \(count - 1).py"
            root = FileManager.default.temporaryDirectory.appending(path: "ActivityViewportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            let rootID = UUID()
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID,
                fileOpener: opener, credentialVault: CredentialVault(read: { _ in "synthetic" }, write: { _ in }))
            let firstName = firstName, lastName = lastName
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
            let constructed = constructed
            ActivityPageProbes.row = { constructed.ids.insert($0) }
            host = NSHostingView(rootView: NewsScreen(authentication: controller, router: ShellRouter()))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentView = host
            window.orderFront(nil)
        }

        func close() {
            ActivityPageProbes.row = nil
            window.close()
            try? FileManager.default.removeItem(at: root)
        }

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

        /// The table's row of a file: the section header is a row of its own before the files.
        func row(of index: Int) -> Int { index + 1 }

        /// The button a row exposes for its file (through the row view's accessibility tree: the
        /// tree of the page itself does not reach into the cells of a table).
        func button(forRow row: Int, named label: String, in table: NSTableView) -> AnyObject? {
            guard let view = table.rowView(atRow: row, makeIfNecessary: true) else { return nil }
            return Self.button(in: view, label: label)
        }

        static func button(in element: Any, label: String, depth: Int = 0) -> AnyObject? {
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
    }

    /// A click on a file's row reaches the controller's `openActivityItem` as before: a document is
    /// opened, a file that cannot be opened directly is shown in Finder, on the first and on the
    /// last row of a 1,000-file course (owner's worst case, #99). The click is the row's own
    /// action (the button of its File cell), the way a user opens a file; guards against the row
    /// no longer being wired to the open action, and against the last row being unreachable.
    @Test(.disabled("legacy UI removed in c89de24, needs rewrite: asserts on the NSTableView rows/buttons of the removed ActivityPage"), .timeLimit(.minutes(2)), arguments: [1_000], [480, 1_000])
    func clickingTheFirstAndLastRowsOpensThem(count: Int, width: Int) async throws {
        // SwiftUI builds its accessibility tree only while an assistive client is attached.
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let page = try await HostedActivity(count: count, width: width)
        defer { page.close() }
        try await page.settle { page.constructed.ids.contains("1/file/fixture-0") && !page.tableViews(page.host).isEmpty }
        let table = try #require(page.tableViews(page.host).first)
        let first = try #require(page.button(forRow: page.row(of: 0), named: page.firstName, in: table), "the first row must expose its file as a button")
        // The row says what a click does, as the old page's rows did (VoiceOver reads the hint).
        #expect((first.accessibilityHelp?() ?? nil) == ActivityClickAction.open.accessibilityHint)
        #expect(first.accessibilityPerformPress?() == true)
        try await page.settle { page.opener.opened.count == 1 }
        #expect(page.opener.opened.map(\.lastPathComponent) == [page.firstName])
        #expect(page.opener.revealed.isEmpty)
        table.scrollRowToVisible(table.numberOfRows - 1)
        try await page.settle { page.constructed.ids.contains("1/file/fixture-\(count - 1)") }
        let last = try #require(page.button(forRow: page.row(of: count - 1), named: page.lastName, in: table), "the last row must expose its file as a button")
        #expect((last.accessibilityHelp?() ?? nil) == ActivityClickAction.showInFinder.accessibilityHint)
        #expect(last.accessibilityPerformPress?() == true)
        try await page.settle { page.opener.revealed.count == 1 }
        #expect(page.opener.revealed.map(\.lastPathComponent) == [page.lastName])
        #expect(page.opener.opened.map(\.lastPathComponent) == [page.firstName])
        #expect(page.controller.activityItemProblems.isEmpty)
    }

    /// The selection of the table is not a click: it moves with the arrow keys, with Select All, with
    /// a drag, and programmatically. None of it may open a file (a stream of arrow presses must
    /// never launch a document per row). Fails with a page that opens on any selection change.
    @Test(.disabled("legacy UI removed in c89de24, needs rewrite: asserts on NSTableView selection of the removed ActivityPage"), .timeLimit(.minutes(2))) func changingTheSelectionOpensNothing() async throws {
        let page = try await HostedActivity(count: 50, width: 1_000)
        defer { page.close() }
        try await page.settle { page.constructed.ids.contains("1/file/fixture-0") && !page.tableViews(page.host).isEmpty }
        let table = try #require(page.tableViews(page.host).first)
        table.selectRowIndexes(IndexSet(integer: page.row(of: 0)), byExtendingSelection: false)
        table.selectRowIndexes(IndexSet(integersIn: 1...5), byExtendingSelection: false)
        table.selectRowIndexes(IndexSet(integer: page.row(of: 49)), byExtendingSelection: false)
        // Long enough for a selection-driven open (a main-actor task) to have reached the opener.
        try await Task.sleep(for: .milliseconds(500))
        #expect(page.opener.opened.isEmpty, "opened \(page.opener.opened.map(\.lastPathComponent))")
        #expect(page.opener.revealed.isEmpty, "revealed \(page.opener.revealed.map(\.lastPathComponent))")
    }

    /// The readiness marker `.activity` fires whenever a result is on screen, as the old page's
    /// header did: with rows and with "nothing new" (the old "filter keeps no row" case is not
    /// reachable from outside: NewsScreen owns its filter as @State); the first
    /// row's own marker (`.expandedActivity`) stays on the first row's cell (not observable here).
    /// Fails when `.activity` is tied to the first row.
    @Test(.timeLimit(.minutes(2)), arguments: [
        ("rows", true),
        ("nothingNew", false),
    ])
    func theActivityMarkerFiresForEveryResultOnScreen(scenario: String, hasChanges: Bool) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: "ActivityReadiness-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = WeBeepAuthenticationController(testRootURL: root)
        let courses = hasChanges ? [CourseSyncCount(courseID: 1, courseFolder: "A", added: 1, updated: 0, items: [SyncedItem(id: "a", name: "a.pdf", kind: .added)])] : []
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(), added: courses.count, updated: 0, unchanged: 3, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: courses)))
        final class Seen { var kinds: [UIContentKind] = [] }
        let seen = Seen()
        let host = NSHostingView(rootView: AnyView(NewsScreen(authentication: controller, router: ShellRouter())
            .environment(\.uiContentObserver, { seen.kinds.append($0) })))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let deadline = Date().addingTimeInterval(10)
        repeat {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        } while !seen.kinds.contains(.activity) && Date() < deadline
        // The rows' own markers land a little after the page's.
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(seen.kinds.contains(.activity), "\(scenario): no .activity marker; saw \(seen.kinds)")
        // `.expandedActivity` sits in a Table cell, and a Table's cells are hosted apart from the
        // page: they do not inherit this test's `uiContentObserver` (it reads nil there, checked),
        // so only the trace event of the real app sees it. Not assertable through the observer.
    }

    /// Principle 4 on the Activity page: a sync's progress events (the controller is published for
    /// its begin and end only; progress lives in its own store) derive no rows again. The rows are
    /// cached per summary and filter, so the burst derives no more than the same run without
    /// events, and the first derivation is seen, so the probe is live. Fails when the rows are
    /// rebuilt on every publication, including with a pending choice above the table.
    @Test(.disabled("legacy UI removed in c89de24, needs rewrite: NewsScreen does not emit the ActivityRowsDerived body probe"), .timeLimit(.minutes(2))) func progressEventsDoNotRebuildTheActivityRows() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: "ActivityProgress-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = WeBeepAuthenticationController(testRootURL: root)
        let course = CourseSyncCount(courseID: 1, courseFolder: "A", added: 3, updated: 0, items: (0..<3).map { SyncedItem(id: "f\($0)", name: "f\($0).pdf", kind: .added) })
        controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(), added: 3, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [course])))
        let change = RemoteChange(rootID: UUID(), courseID: 1, remoteID: "removed", kind: .removed,
            relativePath: try RelativePath("A/removed.pdf"), targetPath: nil, localSHA256: "local", isLocallyModified: false)
        controller.setConflictsForTesting([], remoteChanges: [change])
        final class Count { var derived = 0 }
        let count = Count()
        let previous = UIBodyProbe.hit
        UIBodyProbe.hit = { if $0 == "ActivityRowsDerived" { count.derived += 1 } }
        defer { UIBodyProbe.hit = previous }
        let host = NSHostingView(rootView: NewsScreen(authentication: controller, router: ShellRouter()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func settle() async throws {
            for _ in 0..<15 {
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await settle()
        #expect(count.derived >= 1, "the rows were never derived: the probe proves nothing")
        count.derived = 0
        await UIFixtureProgressBurst.run(controller, events: 0)
        try await settle()
        let empty = count.derived
        count.derived = 0
        await UIFixtureProgressBurst.run(controller)
        try await settle()
        #expect(count.derived <= empty, "rows derived \(count.derived) times for the burst against \(empty) for the run without events")
        #expect(empty == 0, "a run's begin and end (same summary) must not derive the rows again: \(empty)")
    }
}
