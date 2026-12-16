import AppKit
import BeepbarCore
import SwiftUI
import Testing
@testable import BeepbarApp

/// Hosted checks exercise the visible action wiring rather than duplicating model formulas.
extension ProbeHostedUI {
@MainActor @Suite(.serialized) struct OnboardingPresentationTests {
    /// A failed initial folder selection is visible and cannot advance; a subsequent accepted
    /// root enables the same Next control and dispatches Account, without any real file access.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func folderFailureAndNextDispatch() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        var next: OnboardingModel.Step?
        let error = tr("Accesso alla cartella negato.", "Folder access denied.")
        let failed = OnboardingPresentation(model: OnboardingModel(step: .folder, site: .polimi, rootURL: nil),
                                            language: .italian, folderError: error, changeStep: { next = $0 }) { EmptyView() }
        let failedWindow = host(failed)
        defer { failedWindow.close() }
        let failedButton = try await element("onboarding-next", in: failedWindow)
        #expect(failedButton.isAccessibilityEnabled?() == false)
        // The error row exists only while folderError is set; its string is not readable from an
        // in-process accessibility walk, so presence of the element is the rendered proof.
        _ = try await element("onboarding-error", in: failedWindow)
        #expect(next == nil)

        let accepted = OnboardingPresentation(model: OnboardingModel(step: .folder, site: .polimi,
                                                                     rootURL: URL(fileURLWithPath: "/synthetic/Materials")),
                                              language: .italian, changeStep: { next = $0 }) { EmptyView() }
        let acceptedWindow = host(accepted)
        defer { acceptedWindow.close() }
        let button = try await element("onboarding-next", in: acceptedWindow)
        #expect(button.isAccessibilityEnabled?() == true)
        #expect(button.accessibilityPerformPress?() == true)
        #expect(next == .account)
        #expect(!allElements(acceptedWindow).contains {
            ($0.accessibilityIdentifier?() ?? nil) == "onboarding-error"
        })
    }

    /// An unsigned user can finish with an accepted folder; losing that root disables Finish.
    /// This guards against accidentally requiring sign-in or allowing an empty initial root.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func optionalSignInAndCompletionDispatch() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        var completions = 0
        let ready = OnboardingPresentation(model: OnboardingModel(step: .account, site: .polimi,
                                                                  rootURL: URL(fileURLWithPath: "/synthetic/Materials")),
                                           language: .italian, complete: { completions += 1 }) { EmptyView() }
        let readyWindow = host(ready)
        defer { readyWindow.close() }
        let finish = try await element("onboarding-complete", in: readyWindow)
        #expect(finish.isAccessibilityEnabled?() == true)
        #expect(finish.accessibilityPerformPress?() == true)
        for _ in 0..<750 where completions == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(completions == 1)

        let missing = OnboardingPresentation(model: OnboardingModel(step: .account, site: .polimi, rootURL: nil),
                                             language: .italian, complete: { completions += 1 }) { EmptyView() }
        let missingWindow = host(missing)
        defer { missingWindow.close() }
        let disabled = try await element("onboarding-complete", in: missingWindow)
        #expect(disabled.isAccessibilityEnabled?() == false)
        #expect(completions == 1)
    }

    private func host<V: View>(_ view: V) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        return window
    }

    private func element(_ id: String, in window: NSWindow) async throws -> AnyObject {
        for _ in 0..<750 {
            window.contentView?.layoutSubtreeIfNeeded()
            if let found = allElements(window).first(where: { $0.accessibilityIdentifier?() == id }) { return found }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(allElements(window).first { $0.accessibilityIdentifier?() == id })
    }

    private func allElements(_ element: Any, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let object = element as AnyObject
        let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
        return [object] + children.flatMap { allElements($0, depth: depth + 1) }
    }
}
}
