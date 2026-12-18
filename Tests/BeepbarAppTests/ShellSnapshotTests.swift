import AppKit
import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

extension ProbeHostedUI {
/// Opt-in capture of the real window. Alpha stays at zero throughout the test.
@MainActor struct ShellSnapshotTests {
    /// The captures write PNGs for a person to look at, so they run only when a folder is asked
    /// for; without one the suite reports them as skipped, with the reason (#306).
    private nonisolated static let snapshotDirectory = ProcessInfo.processInfo.environment["BEEPBAR_SHELL_SNAPSHOT_DIR"]
    private nonisolated static let snapshotSkip: Comment = "PNG capture for visual review only: set BEEPBAR_SHELL_SNAPSHOT_DIR to a folder to run it"

    @Test(.enabled(if: Self.snapshotDirectory != nil, Self.snapshotSkip), .timeLimit(.minutes(2))) func renderShell() async throws {
        let directory = try #require(Self.snapshotDirectory)
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let shell = try await MeasuredShell(appearance: NSAppearance(named: appearance))
            defer { shell.close() }
            shell.window.makeKeyAndOrderFront(nil)
            let course = try #require(shell.authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            try await shell.settle { shell.window.pageTitle == "Home" && shell.search?.placeholderAttributedString?.string == "Cerca" }
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            try await capture("courses")
            if suffix == "light" {
                shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
                try await capture("courses-820")
                shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            }
            shell.authentication.recordings.selectDestination(.course(course.id))
            shell.router.go(.watchlist)
            try await shell.settle { shell.authentication.recordings.listing(for: key)?.recordings?.isEmpty == false }
            try await capture("recordings-course")
            let lesson = try #require(shell.authentication.recordings.listing(for: key)?.recordings?.first)
            shell.authentication.recordings.toggleWatchlist(lesson, courseName: RecordingsPresentation.courseName(course))
            shell.authentication.recordings.selectDestination(.watchlist)
            try await shell.settle { shell.window.pageTitle == "Watchlist" }
            try await capture("watchlist")
            shell.router.go(.news)
            try await shell.settle { shell.window.pageTitle == "Novità" }
            try await capture("activity")
            shell.router.goToResolve()
            try await shell.settle { shell.router.activityScrollRequest == nil }
            shell.router.go(.home)
            try await shell.settle { shell.window.pageTitle == "Home" }
            // The system toggle is removed from the toolbar, so collapse as ⌃⌘S does.
            try #require(try shell.pressSidebarShortcut())
            try await shell.settle { sidebarCollapseLaidOut() }
            try #require(sidebarCollapseLaidOut())
            try await capture("courses-collapsed")

            func sidebarCollapseLaidOut() -> Bool {
                guard shell.sidebar?.isCollapsed == true, let detail = shell.split?.splitViewItems.last?.viewController.view else { return false }
                return abs(detail.convert(detail.bounds, to: nil).minX + detail.safeAreaInsets.left) <= 1
            }

            func capture(_ name: String) async throws {
                let view = try #require(shell.window.contentView?.superview)
                Self.activateMaterials(in: view)
                try await Task.sleep(for: .milliseconds(250))
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: output.appending(path: "\(name)-\(suffix).png"))
                if let layer = view.layer ?? shell.window.contentView?.layer, let png = Self.render(layer: layer, size: view.bounds.size) {
                    try png.write(to: output.appending(path: "\(name)-\(suffix)-layer.png"))
                }
            }
        }
    }

    /// Opt-in captures of the Recordings table with the design's data: the course in light and
    /// dark, the Watchlist, the window at its minimum width, and the empty state of a search.
    @Test(.enabled(if: Self.snapshotDirectory != nil, Self.snapshotSkip), .timeLimit(.minutes(3))) func renderRecordingsTable() async throws {
        let directory = try #require(Self.snapshotDirectory)
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { RecordingsController.previewUnseenIDs = []; RecordingsController.previewProgress = [:] }
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let shell = try await MeasuredShell(appearance: NSAppearance(named: appearance), showcase: true)
            defer { shell.close() }
            shell.window.makeKeyAndOrderFront(nil)
            let recordings = shell.authentication.recordings
            let course = try #require(shell.authentication.courses.first)
            let key = try #require(RecmanCourseKey(course: course))
            RecordingsController.previewUnseenIDs = WatchlistPreviewBrowser.unseen(for: key)
            RecordingsController.previewProgress = WatchlistPreviewBrowser.progress(for: key)
            _ = recordings.confirmEmail(WatchlistPreviewBrowser.studentEmail)
            shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
            if suffix == "dark" { try await capture(shell, "courses-dark", suffix) }
            recordings.selectDestination(.course(course.id))
            shell.router.go(.watchlist)
            try await shell.settle { recordings.listing(for: key)?.recordings?.count == 5 && shell.detailTable()?.numberOfRows ?? 0 >= 9 }
            let lessons = try #require(recordings.listing(for: key)?.recordings)
            let name = RecordingsPresentation.courseName(course)
            for index in WatchlistPreviewBrowser.showcaseBookmarkedIndices { recordings.toggleWatchlist(lessons[index], courseName: name) }
            if suffix == "light", let table = shell.detailTable(), table.numberOfRows > 1 {
                table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            }
            try await capture(shell, "layer2-course-\(suffix)", suffix)
            if suffix == "light" {
                shell.window.setContentSize(ConfigurationWindowController.contentMinSize)
                try await capture(shell, "layer2-course-820-\(suffix)", suffix)
                shell.window.setContentSize(ConfigurationWindowController.defaultContentSize)
                let search = try #require(shell.search)
                try shell.type("zzzz", into: search)
                try await shell.settle { shell.detailTable() == nil }
                try await capture(shell, "layer2-empty-\(suffix)", suffix)
            }
            if let second = shell.authentication.courses.dropFirst().first, let secondKey = RecmanCourseKey(course: second) {
                recordings.toggleWatchlist(WatchlistPreviewBrowser.lessons(for: secondKey)[0], courseName: RecordingsPresentation.courseName(second))
            }
            recordings.selectDestination(.watchlist)
            try await shell.settle { shell.window.pageTitle == "Watchlist" && shell.detailTable()?.numberOfRows ?? 0 >= 3 }
            try await capture(shell, "layer2-watchlist-\(suffix)", suffix)
            if suffix == "light" {
                let sections = RecordingsStudyState.watchlistSections(recordings.study.bookmarks, manual: recordings.manualLessons, courses: shell.authentication.courses, fallback: "Senza corso")
                if let first = sections.first {
                    recordings.collapsedWatchlistSections.insert("\(first.id)")
                    try await capture(shell, "watchlist-collapsed-v2-light", suffix)
                }
            }
        }

        @MainActor func capture(_ shell: MeasuredShell, _ name: String, _ suffix: String) async throws {
            let view = try #require(shell.window.contentView?.superview)
            Self.activateMaterials(in: view)
            try await Task.sleep(for: .milliseconds(300))
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: output.appending(path: "\(name).png"))
        }
    }

    /// Sets every visual effect view in `view` active, so sidebar materials draw in a window that
    /// is not key. Snapshot only.
    static func activateMaterials(in view: NSView) {
        if let effect = view as? NSVisualEffectView { effect.state = .active }
        view.subviews.forEach(activateMaterials)
    }

    /// The layer tree drawn into a bitmap, which includes the layer-backed views `cacheDisplay`
    /// may skip.
    static func render(layer: CALayer, size: CGSize) -> Data? {
        let scale = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        layer.render(in: context.cgContext)
        return rep.representation(using: .png, properties: [:])
    }
}

/// The Watchlist is searched with the shell's own toolbar field, «Cerca» (`ShellSearchField`,
/// which replaced the page's `.searchable` in wave 2). Hosted in a real invisible configuration
/// window, because only a window has a toolbar. The field must exist on the Watchlist (and not
/// the old «Cerca lezioni o corsi» one), ⌘F's window half must focus it, and typing must reach
/// the router's query, which the Watchlist list reads (`shellSearchQuery`). Fails if the field is
/// missing, is not the one ⌘F focuses, or is not bound to the router.
@MainActor @Suite(.serialized) struct WatchlistToolbarSearchTests {
    @Test(.timeLimit(.minutes(2))) func theWatchlistRegistersAToolbarSearch() async throws {
        _ = NSApplication.shared
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "recordings-1000", "--report", "/tmp/ui-fixture-unused-\(UUID().uuidString).json"])
        let fixture = try await UIFixture.make(scenario)
        defer { fixture.dispose() }
        let authentication = fixture.controller
        authentication.recordings.selectDestination(.watchlist)
        let router = ShellRouter()
        router.go(.watchlist)
        let window = ConfigurationWindowController.makeWindow(authentication: authentication, router: router)
        defer { window.close() }
        window.alphaValue = 0
        window.setContentSize(ConfigurationWindowController.defaultContentSize)
        window.orderFront(nil)
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable, field.placeholderAttributedString?.string == "Cerca" { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        var found: NSTextField?
        for _ in 0..<300 where found == nil {
            try await Task.sleep(for: .milliseconds(50))
            if let frame = window.contentView?.superview { found = find(frame) }
        }
        let field = try #require(found, "the Watchlist must show the shell's «Cerca» field in the toolbar")
        // Searched outside `#expect`: the macro's autoclosure is nonisolated, so AppKit reads inside it warn.
        func old(_ v: NSView) -> NSView? { if (v as? NSTextField)?.placeholderString == "Cerca lezioni o corsi" { return v }; return v.subviews.lazy.compactMap(old).first }
        let pageSearchField = window.contentView?.superview.flatMap(old)
        #expect(pageSearchField == nil, "the page's own .searchable field is gone")
        window.makeKeyAndOrderFront(nil)
        #expect(ConfigurationWindowController.focusSearchField(in: window), "⌘F's window half finds the field")
        // Ordering the window and SwiftUI's first-key-view pass can replace the responder after
        // makeFirstResponder returns. Wait for the actual editor before delivering text.
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(25))
            if let editor = window.firstResponder as? NSTextView,
               editor.isFieldEditor, editor.delegate as? NSTextField === field { break }
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor && editor.delegate as? NSTextField === field, "⌘F gives the field the cursor")
        editor.insertText("lez", replacementRange: NSRange(location: NSNotFound, length: 0))
        var query = router.searchQuery
        for _ in 0..<600 where query != "lez" {
            try await Task.sleep(for: .milliseconds(25))
            query = router.searchQuery
        }
        #expect(query == "lez", "typing reaches the query the Watchlist reads, got \"\(query)\"")
    }
}
}
