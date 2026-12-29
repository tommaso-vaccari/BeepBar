import AppKit
import Foundation
import os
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
        let name = "058167 - NUMERICAL LINEAR ALGEBRA [2026-27]"
        let token = MoodleRecordingProtocol.register(courses: [(1, name)], userID: 1)
        let browser = FakeRecmanBrowser()
        let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
        let lesson = RecmanRecording(id: "home-lesson", courseCode: key.courseCode, academicYear: key.academicYear,
            title: "Home lesson", recordedAt: Date(), kind: "Lezione", duration: "90 min", size: nil,
            previewURL: URL(string: "https://example.com/lesson")!)
        browser.listResults[key.courseCode] = .success([lesson])
        let controller = WeBeepAuthenticationController(testRootURL: root.appendingPathComponent("sync"),
            apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: CredentialVault(read: { _ in token }, write: { _ in }),
            defaults: defaults, recordingsStore: store, recordingsBrowser: { browser })
        let host = NSHostingView(rootView: HomeScreen(authentication: controller, open: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(browser.listCalls.isEmpty)
        // The courses, and with them their archive keys, arrive with the sign-in while Home is on screen.
        await controller.completeLoginForTesting(moodleLoginCallback(token: token))
        for _ in 0..<750 {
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
    }

    /// The controller refuses to change the scope of the course whose folder is being renamed, so
    /// no caller can race the move (the page also locks the switch; this is the guard behind it).
    /// Other courses stay switchable. Fails without the `renamingCourseID` guard in `setCourse`.
    @Test func theControllerIgnoresSwitchingACourseWhileItsFolderIsRenamed() async throws {
        // Signed in to the local Moodle: the engine takes a selection only for a course it knows.
        let root = FileManager.default.temporaryDirectory.appending(path: "CoursesPageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let token = MoodleRecordingProtocol.register(courses: (1...3).map { (Int64($0), "Corso \($0)") })
        let stored = OSAllocatedUnfairLock(initialState: token)
        let vault = CredentialVault(read: { _ in stored.withLock { $0 } }, write: { renewed in stored.withLock { $0 = renewed } })
        let controller = WeBeepAuthenticationController(testRootURL: root, apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault, deleteCredential: {})
        await controller.completeLoginForTesting(moodleLoginCallback(token: token))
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
