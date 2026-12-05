import AppKit
import Foundation
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarApp

extension ProbeHostedUI {
/// The real Courses page hosted offscreen on a plain test controller (three synthetic courses,
/// course 1 enabled, as the controller starts), looking at what the user could touch or see.
@MainActor struct CoursesPageTests {
    @Test(.timeLimit(.minutes(2))) func homeLoadsLessonsWhenCourseKeysArrive() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HomeListings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let store = RecordingsSessionStore { root }
        try store.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN")], ownerUserID: 1, now: Date()))
        let browser = FakeRecmanBrowser()
        let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
        let lesson = RecmanRecording(id: "home-lesson", courseCode: key.courseCode, academicYear: key.academicYear,
            title: "Home lesson", recordedAt: Date(), kind: "Lezione", duration: "90 min", size: nil,
            previewURL: URL(string: "https://example.com/lesson")!)
        browser.listResults[key.courseCode] = .success([lesson])
        let controller = WeBeepAuthenticationController(testRootURL: root, defaults: defaults, recordingsStore: store, recordingsBrowser: { browser })
        controller.setPreviewAccountName("Test")
        let host = NSHostingView(rootView: HomeScreen(authentication: controller, open: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(browser.listCalls.isEmpty)
        let name = "058167 - NUMERICAL LINEAR ALGEBRA [2026-27]"
        controller.setCoursesForTesting([RemoteCourseSummary(id: 1, shortName: name, displayName: name, isVisible: true, startDate: nil, endDate: nil)])
        for _ in 0..<250 {
            host.layoutSubtreeIfNeeded()
            if controller.recordings.listing(for: key)?.recordings != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.recordings.listing(for: key)?.recordings?.map(\.id) == [lesson.id])
        #expect(HomeLive.courses(controller).first?.lessons.map(\.title) == [lesson.title])
        #expect(browser.listCalls == [key.courseCode])
        for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(browser.listCalls == [key.courseCode])
    }

    @MainActor private final class Hosted {
        let controller: WeBeepAuthenticationController
        let host: NSHostingView<HomeScreen>
        let window: NSWindow
        private let root: URL

        init() throws {
            _ = NSApplication.shared
            root = FileManager.default.temporaryDirectory.appending(path: "CoursesPageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            controller = WeBeepAuthenticationController(testRootURL: root)
            controller.setCoursesForTesting((1...3).map { index in
                RemoteCourseSummary(id: Int64(index), shortName: "\(index)", displayName: "Corso \(index)", isVisible: true, startDate: nil, endDate: nil)
            })
            host = NSHostingView(rootView: HomeScreen(authentication: controller, open: { _ in }))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentView = host
            window.orderFront(nil)
        }

        func close() {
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
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }

        var table: NSTableView? { views(in: host).lazy.compactMap { $0 as? NSTableView }.first }
        var rowCount: Int { table?.numberOfRows ?? -1 }

        /// The Sync switches from the top row down.
        var switches: [NSSwitch] {
            views(in: host).compactMap { $0 as? NSSwitch }.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        }
    }

    /// While a course's folder is being renamed, its own switch is locked: turning the course off
    /// or on mid-rename moves its scope under the rename. Fails when the row ignores the rename.
    @Test(.disabled("legacy UI removed in c89de24, needs rewrite: asserts NSSwitch/NSTableView rows of the removed HomePage"), .timeLimit(.minutes(2))) func theSwitchOfTheCourseBeingRenamedIsLocked() async throws {
        let page = try Hosted()
        defer { page.close() }
        page.controller.setCourse(page.controller.courses[1], enabled: true)
        try await page.settle { page.switches.count == 2 }
        #expect(page.switches.count == 2, "precondition: courses 1 and 2 sync, so both show a switch")
        #expect(page.switches.allSatisfy { $0.isEnabled }, "precondition: nothing locks the switches before a rename")
        page.controller.setRenamingCourseIDForTesting(1)
        try await page.settle { !page.switches[0].isEnabled }
        #expect(!page.switches[0].isEnabled, "the switch of the course being renamed must be locked")
        #expect(page.switches[1].isEnabled, "another course's switch stays usable")
    }

    /// "Not syncing" opens by itself when nothing syncs, and then stays open: enabling a course
    /// from it must not close the very list the user is working in (the row would vanish under the
    /// pointer). Without a latch the section followed `syncing.isEmpty` and shut on the first switch.
    @Test(.disabled("legacy UI removed in c89de24, needs rewrite: asserts NSSwitch/NSTableView rows of the removed HomePage"), .timeLimit(.minutes(2))) func notSyncingStaysOpenOnceItOpenedItself() async throws {
        let page = try Hosted()
        defer { page.close() }
        // Syncing header, course 1, "Not syncing" header (closed): the page appeared with a syncing course.
        try await page.settle { page.rowCount == 3 }
        #expect(page.rowCount == 3, "precondition: starts closed with a syncing course")
        page.controller.setCourse(page.controller.courses[0], enabled: false)
        // Nothing syncs: the section opens by itself, listing the three courses under its header.
        try await page.settle { page.rowCount == 4 }
        #expect(page.rowCount == 4, "precondition: it opens when nothing syncs")
        page.controller.setCourse(page.controller.courses[1], enabled: true)
        // Syncing header, course 2, "Not syncing" header, courses 1 and 3: still open.
        try await page.settle { page.rowCount == 5 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(page.rowCount == 5, "the section closed itself after a course was enabled: \(page.rowCount) rows")
    }

    /// The controller refuses to change the scope of the course whose folder is being renamed, so
    /// no caller can race the move (the page also locks the switch; this is the guard behind it).
    /// Other courses stay switchable. Fails without the `renamingCourseID` guard in `setCourse`.
    @Test func theControllerIgnoresSwitchingACourseWhileItsFolderIsRenamed() throws {
        let page = try Hosted()
        defer { page.close() }
        let controller = page.controller
        #expect(controller.enabledCourseIDs == [1], "precondition: course 1 syncs")
        controller.setRenamingCourseIDForTesting(1)
        controller.setCourse(controller.courses[0], enabled: false)
        #expect(controller.enabledCourseIDs == [1], "the course being renamed was switched off")
        controller.setCourse(controller.courses[1], enabled: true)
        #expect(controller.enabledCourseIDs == [1, 2], "another course must stay switchable")
        controller.setRenamingCourseIDForTesting(nil)
        controller.setCourse(controller.courses[0], enabled: false)
        #expect(controller.enabledCourseIDs == [2], "once the rename is over the course switches again")
    }
}
}
