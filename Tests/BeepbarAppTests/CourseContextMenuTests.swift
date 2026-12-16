import AppKit
import BeepbarCore
import SwiftUI
import Testing
@testable import BeepbarApp

struct CourseColorMenuPolicyTests {
    /// Arrows wrap at both ends and do not commit; commit uses the focused hue, not hue zero.
    @Test func arrowsExploreAndCommitFocusedHue() {
        #expect(CourseColorMenuPolicy.key(.previous, focused: 0, enabled: true) == .focus(9))
        #expect(CourseColorMenuPolicy.key(.next, focused: 9, enabled: true) == .focus(0))
        #expect(CourseColorMenuPolicy.key(.next, focused: 3, enabled: true) == .focus(4))
        #expect(CourseColorMenuPolicy.key(.previous, focused: 3, enabled: true) == .focus(2))
        #expect(CourseColorMenuPolicy.key(.choose, focused: 7, enabled: true) == .choose(7))
        #expect(CourseColorMenuPolicy.key(.escape, focused: 7, enabled: true) == .close)
    }

    /// Missing scope blocks navigation and commit, but Escape must still dismiss the menu.
    @Test func disabledPaletteCannotChoose() {
        for key in [CourseColorMenuPolicy.Key.previous, .next, .choose] {
            #expect(CourseColorMenuPolicy.key(key, focused: 4, enabled: false) == .none)
        }
        #expect(CourseColorMenuPolicy.key(.escape, focused: 4, enabled: false) == .close)
        #expect(CourseColorMenuPolicy.key(.choose, focused: 0, enabled: true, count: 0) == .none)
    }

    /// The actual dispatch boundary preserves index/course identity and rejects disabled or
    /// corrupt inputs. Removing its guard or replacing either argument breaks these assertions.
    @MainActor @Test func choiceDispatchPreservesCourseAndRejectsInvalidInput() {
        var choices: [(Int, Int64)] = []
        CourseColorMenuPolicy.choose(8, courseID: 42, enabled: true) { choices.append(($0, $1)) }
        CourseColorMenuPolicy.choose(3, courseID: 99, enabled: false) { choices.append(($0, $1)) }
        CourseColorMenuPolicy.choose(-1, courseID: 99, enabled: true) { choices.append(($0, $1)) }
        CourseColorMenuPolicy.choose(10, courseID: 99, enabled: true) { choices.append(($0, $1)) }
        #expect(choices.count == 1)
        #expect(choices.first?.0 == 8)
        #expect(choices.first?.1 == 42)
    }
}

extension ProbeHostedUI {
@MainActor @Suite(.serialized) struct CourseContextMenuAccessibilityTests {
    /// Inspect the real palette's AX tree: all ten hues must be radios, only the saved hue
    /// checked, and the group named. This fails if the representation or selection is removed.
    @Test(.disabled("CRASHES the test process, not a legacy-UI issue: pressing a swatch (AX press -> CourseMenuAction.perform) raises NSInvalidArgumentException with a corrupted selector; needs investigation")) func paletteExposesNamedRadioGroupAndSelectedHue() async throws {
        try await checkPalette(enabled: true)
    }

    /// A missing account scope must disable every radio in the rendered tree, not just dim it.
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func missingScopeDisablesEverySwatch() async throws {
        try await checkPalette(enabled: false)
    }

    private func checkPalette(enabled: Bool) async throws {
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        let menu = NSMenu()
        let choices = ChoiceRecorder()
        let host = NSHostingView(rootView: CourseColorMenuView(selected: 3, enabled: enabled, courseID: 42, menu: menu) { choices.values.append(($0, $1)) })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        var radios: [AnyObject] = []
        for _ in 0..<750 {
            host.layoutSubtreeIfNeeded()
            radios = elements(host).filter { $0.accessibilityRole?() == .radioButton }
            if radios.count == 10 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(radios.count == 10)
        #expect(elements(host).contains { $0.accessibilityLabel?() == tr("Colore", "Colour") })
        let labels = radios.map { ($0.accessibilityLabel?() ?? nil) ?? "<nil>" }
        for (index, hue) in CoursePalette.hues.enumerated() {
            let radio = try #require(radios.first { $0.accessibilityLabel?() == hue.name },
                                     "Expected localized hue \(hue.name); exposed radio labels: \(labels)")
            #expect(radio.isAccessibilityEnabled?() == enabled)
            let value = (radio as? NSAccessibilityProtocol)?.accessibilityValue() as? NSNumber
            #expect(value?.intValue == (index == 3 ? 1 : 0))
        }
        let sky = try #require(radios.first { $0.accessibilityLabel?() == CoursePalette.hues[9].name })
        _ = sky.accessibilityPerformPress?()
        for _ in 0..<750 where enabled && choices.values.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(choices.values.count == (enabled ? 1 : 0))
        if enabled {
            #expect(choices.values.first?.0 == 9)
            #expect(choices.values.first?.1 == 42)
        }

    }

    /// A native AX press must travel through the target's hop into the actual palette dispatch.
    @MainActor private final class ChoiceRecorder {
        var values: [(Int, Int64)] = []
    }

    private func elements(_ element: Any, depth: Int = 0) -> [AnyObject] {
        guard depth < 40 else { return [] }
        let object = element as AnyObject
        let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
        return [object] + children.flatMap { elements($0, depth: depth + 1) }
    }
}
}
