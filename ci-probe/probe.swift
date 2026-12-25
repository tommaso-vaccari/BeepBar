// TEMPORARY (#431): which patterns warn, and which make the compiler emit an executor check.
import AppKit
import ObjectiveC

// Positive control: an isolated override, whose ObjC thunk must show the check.
final class IsolatedControl: NSWindow {
    var count = 0
    override func sendEvent(_ event: NSEvent) { count += 1; super.sendEvent(event) }
}

// Today's shape.
final class Baseline: NSWindow {
    nonisolated override func sendEvent(_ event: NSEvent) {
        nonisolated(unsafe) let forwarded = event
        super.sendEvent(forwarded)
    }
    nonisolated override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.windowNumber == windowNumber && styleMask.contains(.fullScreen)
    }
}

@objc protocol ProbeViewReading {
    var bounds: CGRect { get }
    var windowNumber: Int { get }
    @objc(isDescendantOf:) func isDescendant(of view: NSView) -> Bool
    func hitTest(_ point: NSPoint) -> NSView?
}

typealias SendEventIMP = @convention(c) (AnyObject, Selector, NSEvent) -> Void

// Candidate shape: messages through a nonisolated @objc protocol, super through the superclass IMP.
final class Candidate: NSWindow {
    nonisolated override func sendEvent(_ event: NSEvent) {
        let selector = #selector(NSWindow.sendEvent(_:))
        guard let imp = class_getMethodImplementation(NSWindow.self, selector) else { return }
        unsafeBitCast(imp, to: SendEventIMP.self)(self, selector, event)
    }
    nonisolated override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let reading = unsafeBitCast(self as AnyObject, to: ProbeViewReading.self)
        return event.windowNumber == reading.windowNumber
    }
}

final class CandidateView: NSView {
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? {
        let reading = unsafeBitCast(self as AnyObject, to: ProbeViewReading.self)
        return reading.bounds.contains(point) ? self : nil
    }
}
