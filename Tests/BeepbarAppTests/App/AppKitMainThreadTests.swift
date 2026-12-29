import AppKit
import ObjectiveC
import SwiftUI
import Testing
@testable import BeepbarApp

/// `AppKitMainThread.swift` sends messages the compiler cannot check (#30, #241, #431): these
/// tests check the selectors, the types and that each `super` call reaches the superclass.
@MainActor
struct AppKitMainThreadTests {
    /// A misspelled selector or a wrong type would be a crash or a garbage value at run time.
    @Test func everyReadExistsOnTheRealClassWithTheSameTypes() throws {
        try expect(MainThreadView.self, matches: NSView.self, methods: 11)
        try expect(MainThreadWindow.self, matches: NSWindow.self, methods: 6)
    }

    private func expect(_ reads: Protocol, matches type: AnyClass, methods: Int) throws {
        var count: UInt32 = 0
        let list = try #require(protocol_copyMethodDescriptionList(reads, true, true, &count))
        defer { free(list) }
        #expect(Int(count) == methods, "the protocol's methods are all checked")
        // Offsets and class names differ between a protocol's and a class's encodings; types don't.
        func types(_ encoding: UnsafePointer<CChar>) -> String {
            String(cString: encoding).replacingOccurrences(of: #""[^"]*"|[0-9]"#, with: "", options: .regularExpression)
        }
        for index in 0..<Int(count) {
            let name = try #require(list[index].name)
            let declared = try #require(list[index].types)
            let method = try #require(class_getInstanceMethod(type, name), "\(type) has no \(name)")
            let actual = try #require(method_getTypeEncoding(method))
            #expect(types(declared) == types(actual), "\(name)")
        }
    }

    /// `super` is looked up on a literal class: it must be the direct superclass, or a change of
    /// base class would silently skip a level, and it must have the method (not forwarding).
    @Test func eachLiteralSuperclassIsTheDirectOneAndImplementsTheOverride() {
        let overrides: [(AnyClass, AnyClass, [Selector])] = [
            (RecordingPlayerWindow.self, RecordingPlayerWindow.appKitSuperclass,
             [#selector(NSWindow.sendEvent(_:)), #selector(NSWindow.performKeyEquivalent(with:))]),
            (LectureInlineHost.self, LectureInlineHost.appKitSuperclass,
             [#selector(NSView.layout), #selector(NSView.viewDidMoveToWindow)]),
            (LectureFullscreenOverlay.self, LectureFullscreenOverlay.appKitSuperclass, [#selector(NSView.hitTest(_:))]),
            (TourMarkerView.self, TourMarkerView.appKitSuperclass, [#selector(NSView.viewDidMoveToWindow)]),
        ]
        for (subclass, literal, selectors): (AnyClass, AnyClass, [Selector]) in overrides {
            #expect(class_getSuperclass(subclass).map(ObjectIdentifier.init) == ObjectIdentifier(literal), "\(subclass)")
            for selector in selectors {
                #expect(class_getInstanceMethod(literal, selector) != nil, "\(literal) \(selector)")
            }
        }
    }

    @Test func superCallsReachTheSuperclassWithTheirArgumentsAndResult() throws {
        let window = SuperProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let event = try #require(key("x", window: window))
        AppKitSuper.sendEvent(window, event, superclass: SuperProbeWindow.self)
        #expect(window.sent === event)
        window.answer = true
        #expect(AppKitSuper.performKeyEquivalent(window, event, superclass: SuperProbeWindow.self))
        window.answer = false
        #expect(!AppKitSuper.performKeyEquivalent(window, event, superclass: SuperProbeWindow.self))
        #expect(window.offered === event)

        let view = SuperProbeView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        AppKitSuper.layout(view, superclass: SuperProbeView.self)
        AppKitSuper.viewDidMoveToWindow(view, superclass: SuperProbeView.self)
        #expect(view.layouts == 1 && view.moves == 1)
        #expect(AppKitSuper.hitTest(view, NSPoint(x: 3, y: 4), superclass: SuperProbeView.self) === view.hit)
        #expect(view.point == NSPoint(x: 3, y: 4))
        view.hit = nil
        #expect(AppKitSuper.hitTest(view, .zero, superclass: SuperProbeView.self) == nil)
    }

    /// The real window: what it does not take still goes through `NSWindow`.
    @Test func theRecordingsWindowPassesUnhandledEventsAndKeyEquivalentsOn() throws {
        let window = RecordingPlayerWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let catcher = KeyCatcher(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(catcher)
        #expect(window.makeFirstResponder(catcher))
        window.sendEvent(try #require(key("x", window: window)))
        #expect(catcher.keys == ["x"])
        let chord = try #require(key("x", modifiers: .command, window: window))
        #expect(!window.performKeyEquivalent(with: chord))
        catcher.takesKeyEquivalents = true
        #expect(window.performKeyEquivalent(with: chord))
    }

    /// The monitor behind `:focus-visible` (#793): it records keyboard or mouse and keeps the event.
    @Test func theKeyboardMonitorRecordsTheLastInputAndKeepsTheEvent() throws {
        let modality = KeyboardModality()
        let handler = KeyboardModality.makeHandler(for: modality)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(handler(key) === key)
        #expect(modality.isKeyboard)
        #expect(handler(click) === click)
        #expect(!modality.isKeyboard)
    }

    private func key(_ characters: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 7)
    }
}

/// Stand-ins for the AppKit superclass: they record what a `super` call delivered.
private class SuperProbeWindow: NSWindow {
    var sent: NSEvent?
    var offered: NSEvent?
    var answer = false
    override func sendEvent(_ event: NSEvent) { sent = event }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { offered = event; return answer }
}

private class SuperProbeView: NSView {
    var layouts = 0
    var moves = 0
    var point: NSPoint?
    lazy var hit: NSView? = NSView()
    override func layout() { layouts += 1; super.layout() }
    override func viewDidMoveToWindow() { moves += 1 }
    override func hitTest(_ point: NSPoint) -> NSView? { self.point = point; return hit }
}

private final class KeyCatcher: NSView {
    var keys: [String] = []
    var takesKeyEquivalents = false
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { keys.append(event.characters ?? "") }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { takesKeyEquivalents }
}
