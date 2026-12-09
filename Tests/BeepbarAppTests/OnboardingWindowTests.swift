import AppKit
import Foundation
import SwiftUI
import Testing
@testable import BeepbarApp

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
        for _ in 0..<50 where controller.currentWindowForTesting != nil {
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
        for _ in 0..<50 where controller.currentWindowForTesting === onboarding {
            try await Task.sleep(for: .milliseconds(20))
        }
        let main = try #require(controller.currentWindowForTesting)
        #expect(!controller.windowShouldClose(main), "the close button must not close the main window")
        for _ in 0..<50 where !main.isMiniaturized {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(main.isMiniaturized)
        #expect(controller.currentWindowForTesting === main, "no windowWillClose rebuild")
        // A Dock reopen goes through `show`, which must bring the minimized window back.
        controller.show(authentication)
        #expect(!main.isMiniaturized)
        #expect(controller.currentWindowForTesting === main)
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
        for _ in 0..<50 where controller.currentWindowForTesting === onboarding {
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
