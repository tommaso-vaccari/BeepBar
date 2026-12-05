import AppKit
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Exercises the real Activity table for the owner's realistic worst case, 1,000 files in one
/// course (decision of 2026-11-15, #99). `activity-15000` stays a stress scenario, not a criterion.
/// The table builds only the rows in view, so no "Show more" step is left to press.
@MainActor @Suite(.serialized) struct ActivityVirtualizationTests {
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

}
