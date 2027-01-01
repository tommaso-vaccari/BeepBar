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
    @Test func folderFailureAndNextDispatch() async throws {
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
    @Test func optionalSignInAndCompletionDispatch() async throws {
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

    /// The list offers Polimi and the others as equal rows; pressing one chooses it, and only it (#1066).
    @Test func universityRowDispatchesItsChoice() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        var chosen: [MoodleUniversity] = []
        let view = OnboardingPresentation(model: OnboardingModel(step: .welcome, site: .polimi, rootURL: nil),
                                          language: .italian, chooseUniversity: { chosen.append($0) }) { EmptyView() }
        let window = host(view)
        defer { window.close() }
        let padova = try await element("university-unipd", in: window)
        _ = try await element("university-polimi", in: window)
        #expect(padova.accessibilityPerformPress?() == true)
        #expect(chosen == [.unipd])
    }

    /// The keyboard path (#1066): arrows move without choosing, Return chooses while the list is in use
    /// and does not also press Continue, which takes Return again once the list is at rest.
    @Test func listKeysChooseWithoutContinuing() async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        var chosen: [MoodleUniversity] = []
        var steps: [OnboardingModel.Step] = []
        let view = OnboardingPresentation(model: OnboardingModel(step: .welcome, site: .polimi, rootURL: nil), language: .italian,
                                          changeStep: { steps.append($0) }, chooseUniversity: { chosen.append($0) }) { EmptyView() }
        let window = host(view)
        defer { window.close() }
        _ = try await element("university-search", in: window)
        let field = try #require(textField(in: window.contentView))
        #expect(window.makeFirstResponder(field))
        await drain(window)

        let list = UniversitySearch.universities
        let start = try #require(list.firstIndex(of: .polimi))
        for _ in 0..<2 { press("\u{F701}", keyCode: 125, in: window); await drain(window) }
        #expect(chosen.isEmpty)
        press("\r", keyCode: 36, in: window); await drain(window)
        #expect(chosen == [list[start + 2]])
        #expect(steps.isEmpty)

        for (character, code) in [("u", 32), ("n", 45), ("i", 34), ("p", 35), ("d", 2)] as [(String, UInt16)] {
            press(character, keyCode: code, in: window); await drain(window)
        }
        press("\r", keyCode: 36, in: window); await drain(window)
        #expect(chosen.last == .unipd && chosen.count == 2)
        #expect(steps.isEmpty)

        press("\r", keyCode: 36, in: window); await drain(window)
        #expect(chosen.count == 2)
        #expect(steps == [.folder])
    }

    private func textField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { self.textField(in: $0) }.first
    }

    private func press(_ characters: String, keyCode: UInt16, in window: NSWindow) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            // As the application does: shortcuts (Continue's Return) first, then the focused field.
            if kind == .keyDown, window.performKeyEquivalent(with: event) { continue }
            window.sendEvent(event)
        }
    }

    /// Lets the state changes of an event reach the views, with no clock involved.
    private func drain(_ window: NSWindow) async {
        for _ in 0..<20 {
            await Task.yield()
            window.contentView?.layoutSubtreeIfNeeded()
        }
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
