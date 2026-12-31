import AppKit
import Foundation
import SwiftUI
import os
import Testing
@testable import BeepbarApp
import BeepbarCore

struct OnboardingWindowPolicyTests {
    /// Window selection follows the existing gate, including existing installs and missing roots.
    @Test func windowSelectionPreservesExistingGating() {
        let root = URL(fileURLWithPath: "/synthetic/Materials")
        for completed in [false, true] {
            for existingRoot in [nil, root] {
                let needs = WeBeepAuthenticationController.resolveNeedsOnboarding(existingRootURL: existingRoot, onboardingAlreadyCompleted: completed)
                #expect(ConfigurationWindowController.presentation(needsOnboarding: needs) == (existingRoot == nil && !completed ? .onboarding : .main))
            }
        }
    }
}

extension ProbeHostedUI {
@MainActor @Suite(.serialized) struct OnboardingWindowTests {
    /// Production and samples share actual native chrome: no shell minimum or resizable mask
    /// may enlarge the 640 × 560 content or move the aura below an extra safe-area strip.
    @Test func dedicatedWindowHasFixedBoardGeometry() {
        let window = ConfigurationWindowController.makeOnboardingWindow(content: Color.clear)
        defer { window.close() }
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.closable))
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.contentView?.frame.size == NSSize(width: 640, height: 560))
        #expect(window.contentMinSize == NSSize(width: 640, height: 560))
        #expect(window.contentMaxSize == NSSize(width: 640, height: 560))
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent)
        #expect(window.toolbar == nil)
    }

    /// Closing must dispose the host without marking setup complete. A subsequent open uses
    /// the onboarding window again, rather than a shell or an invisible, dead controller.
    @Test func incompleteOnboardingReopensAfterClose() async throws {
        let authentication = fixture()
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        let first = try #require(controller.currentWindowForTesting)
        first.close()
        for _ in 0..<750 where controller.currentWindowForTesting != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.currentWindowForTesting == nil)
        #expect(authentication.needsOnboarding)
        controller.show(authentication)
        defer { controller.closeForTesting() }
        let reopened = try #require(controller.currentWindowForTesting)
        #expect(reopened !== first)
        #expect(reopened.isVisible)
        #expect(!reopened.styleMask.contains(.resizable))
        #expect(reopened.contentView?.frame.size == NSSize(width: 640, height: 560))
    }

    /// A refused full screen sends no `didEnter` or `didExit`: the delegate says so itself, or
    /// the lecture page keeps waiting with its button dead (#918 P2-5).
    @Test func aRefusedFullScreenIsAnnounced() async throws {
        let controller = ConfigurationWindowController(savesFrame: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let announced = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(forName: .windowDidFailFullScreen, object: window, queue: nil) { _ in
            announced.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        controller.windowDidFailToEnterFullScreen(window)
        controller.windowDidFailToExitFullScreen(window)
        await drainMainQueue()
        #expect(announced.withLock { $0 } == 2)
    }

    /// The shell window's close button / ⌘W minimizes instead of closing (so the Dock icon and the
    /// window object survive), while onboarding still closes. Fails if `windowShouldClose` goes
    /// back to allowing the close or starts applying to onboarding.
    @Test func closeMinimizesOnlyTheMainWindow() async throws {
        _ = NSApplication.shared // `show` activates the app; a filtered run has no NSApp yet.
        let authentication = fixture()
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        defer { controller.closeForTesting() }
        let onboarding = try #require(controller.currentWindowForTesting)
        #expect(controller.windowShouldClose(onboarding), "onboarding closes as before")

        authentication.setNeedsOnboardingForTesting(false)
        for _ in 0..<750 where controller.currentWindowForTesting === onboarding {
            try await Task.sleep(for: .milliseconds(20))
        }
        let main = try #require(controller.currentWindowForTesting)
        #expect(!controller.windowShouldClose(main), "the close button must not close the main window")
        for _ in 0..<750 where !main.isMiniaturized {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(main.isMiniaturized)
        for _ in 0..<750 where main.contentView != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(main.contentView == nil)
        #expect(controller.currentWindowForTesting === main, "no windowWillClose rebuild")
        // A Dock reopen goes through `show`, which must bring the minimized window back.
        controller.show(authentication)
        #expect(!main.isMiniaturized)
        #expect(controller.currentWindowForTesting === main)
        #expect(main.contentView != nil)
    }

    @Test func minimizedWindowDropsAndRestoresItsHost() async throws {
        _ = NSApplication.shared
        let authentication = fixture()
        authentication.setNeedsOnboardingForTesting(false)
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        defer { controller.closeForTesting() }
        let window = try #require(controller.currentWindowForTesting)
        controller.router.go(.news)
        let page = controller.router.page
        weak let host = window.contentViewController
        #expect(host != nil)
        window.miniaturize(nil)
        for _ in 0..<750 where window.contentView != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(window.isMiniaturized)
        #expect(window.contentView == nil)
        #expect(host == nil)
        window.deminiaturize(nil)
        for _ in 0..<750 where window.contentView == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.currentWindowForTesting === window)
        #expect(window.contentView != nil)
        #expect(controller.router.page == page)
    }

    /// Installing a new content controller resizes the window: restoring must keep the frame.
    @Test func restoringKeepsTheWindowFrame() async throws {
        _ = NSApplication.shared
        let authentication = fixture()
        authentication.setNeedsOnboardingForTesting(false)
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        defer { controller.closeForTesting() }
        let window = try #require(controller.currentWindowForTesting)
        window.setFrame(NSRect(x: 80, y: 80, width: 1103, height: 687), display: false)
        let frame = window.frame
        window.miniaturize(nil)
        for _ in 0..<750 where window.contentView != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        controller.show(authentication)
        for _ in 0..<750 where window.contentView == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(window.contentView != nil)
        #expect(window.frame == frame)
    }

    /// Releasing the view tree must run the video host's teardown: its close observer and event
    /// monitor would otherwise pile up on the window that stays, one per minimize.
    @Test func releasingTheTreeDisconnectsTheLectureVideoHost() async throws {
        _ = NSApplication.shared
        final class Count { var closes = 0 }
        let count = Count()
        let window = ConfigurationWindowController.makeWindow(content: LectureInlineVideo(
            player: nil, recordingID: "lecture", onWindowClose: { count.closes += 1 }))
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.close() }
        func host(in view: NSView?) -> LectureInlineHost? {
            guard let view else { return nil }
            if let host = view as? LectureInlineHost { return host }
            return view.subviews.lazy.compactMap(host(in:)).first
        }
        for _ in 0..<750 where host(in: window.contentView) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        weak let video = host(in: window.contentView)
        #expect(video != nil)
        try await Task.sleep(for: .milliseconds(100))
        window.contentViewController = nil
        window.contentView = nil
        for _ in 0..<750 where video != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(video == nil)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(count.closes == 0, "the released host still observes the window")
    }

    /// A page changed while the view tree is gone never reaches the shell's `onChange`.
    @Test func leavingALecturePageWhileReleasedEndsIt() {
        let recording = RecmanRecording(id: "a", courseCode: "054321", academicYear: 2026, title: "Lecture",
            recordedAt: Date(timeIntervalSince1970: 0), kind: "Lecture", duration: "60 min", size: nil,
            previewURL: URL(string: "https://example.invalid/a")!)
        #expect(ConfigurationWindowController.leavesLecture(shownOn: .home))
        #expect(ConfigurationWindowController.leavesLecture(shownOn: .course(1)))
        #expect(!ConfigurationWindowController.leavesLecture(shownOn:
            .lecture(LectureRoute(recording: recording, courseID: 1, owner: 1))))
    }

    @Test func closingSuspendedWindowDoesNotRestoreIt() async throws {
        _ = NSApplication.shared
        let authentication = fixture()
        authentication.setNeedsOnboardingForTesting(false)
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        let window = try #require(controller.currentWindowForTesting)
        window.miniaturize(nil)
        for _ in 0..<750 where window.contentView != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(window.contentView == nil)
        window.close()
        for _ in 0..<750 where controller.currentWindowForTesting != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(controller.currentWindowForTesting == nil)
    }

    @Test func accountChangeWhileMinimizedClearsNavigation() async throws {
        _ = NSApplication.shared
        let authentication = fixture()
        authentication.setNeedsOnboardingForTesting(false)
        authentication.setMaterialsAccountForTesting(1)
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        defer { controller.closeForTesting() }
        let window = try #require(controller.currentWindowForTesting)
        controller.router.go(.news)
        controller.router.searchQuery = "previous account"
        window.miniaturize(nil)
        for _ in 0..<750 where window.contentView != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(window.contentView == nil)
        let identity = authentication.courseMaterialsIdentity
        authentication.setMaterialsAccountForTesting(2)
        #expect(authentication.courseMaterialsIdentity != identity)
        controller.show(authentication)
        #expect(controller.router.page == .home)
        #expect(controller.router.searchQuery.isEmpty)
    }

    /// In native full screen AppKit won't minimize, so close must leave full screen. Pure decision:
    /// a real full-screen window cannot be made in a test.
    @Test func closeLeavesFullScreenOnlyInFullScreen() {
        #expect(ConfigurationWindowController.closeLeavesFullScreen(styleMask: [.titled, .closable, .fullScreen]))
        #expect(!ConfigurationWindowController.closeLeavesFullScreen(styleMask: [.titled, .closable, .resizable]))
    }

    /// The flag written by Finish automatically replaces the visible onboarding window. The
    /// test setter avoids writing production preferences; optionalSignInAndCompletionDispatch
    /// separately proves the visible Finish button dispatch. Removing the observer fails here.
    @Test func finishFlagTransitionsToMainWindow() async throws {
        let authentication = fixture()
        let controller = ConfigurationWindowController(savesFrame: false)
        controller.show(authentication)
        defer { controller.closeForTesting() }
        let onboarding = try #require(controller.currentWindowForTesting)
        authentication.setNeedsOnboardingForTesting(false)
        for _ in 0..<750 where controller.currentWindowForTesting === onboarding {
            try await Task.sleep(for: .milliseconds(20))
        }
        let main = try #require(controller.currentWindowForTesting)
        #expect(main !== onboarding)
        #expect(!onboarding.isVisible)
        #expect(main.isVisible)
        #expect(main.styleMask.contains(.resizable))
        #expect(main.contentMinSize == ConfigurationWindowController.contentMinSize)
    }

    private func fixture() -> WeBeepAuthenticationController {
        let authentication = WeBeepAuthenticationController(testRootURL: URL(fileURLWithPath: "/synthetic/Materials"))
        authentication.setDisconnectedForTesting()
        authentication.setNeedsOnboardingForTesting(true)
        return authentication
    }
}
}
