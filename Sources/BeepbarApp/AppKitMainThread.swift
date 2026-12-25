import AppKit
import ObjectiveC

/// How a `nonisolated` AppKit callback reads AppKit state and calls `super` (#30, #241, #431).
///
/// **What must not be done in an AppKit callback** (an override, a delegate method, an event
/// monitor): no `@MainActor` on it or on its type's conformance, no `MainActor.assumeIsolated`,
/// nothing else that makes the runtime check the executor inside it. The app crashed with SIGBUS
/// in that check on the first callback after the Mac woke from sleep. The check is where the damage
/// shows, not its cause: an Objective-C exception that unwinds through a main-actor job leaves the
/// runtime's executor record dangling, and the next check reads it (reproduced in isolation, #793;
/// not confirmed for BeepBar; `ExceptionLog` records such throws). Fewer checks under callbacks
/// still means fewer places that crash. An async hop
/// (`Task { @MainActor in … }`) is right for the *work*, never for an answer AppKit needs now
/// (a `hitTest` result, whether a key was taken) or for `super`, which would change the order of
/// events and focus.
///
/// **What this file does.** AppKit declares its classes `@MainActor`, so a plain `bounds` or
/// `super.hitTest` in a `nonisolated` callback does not type-check cleanly. Here the same
/// Objective-C messages are sent without going through a main-actor declaration: reads through
/// `@objc` protocols (`onMainThread`), `super` through the superclass's implementation
/// (`AppKitSuper`). Neither has a Swift thunk, so neither has an executor check.
///
/// **This does not make the code any safer.** It moves an invariant that was already assumed
/// (AppKit calls these callbacks on the main thread) from compiler warnings everyone ignored to
/// one written and tested place. The compiler no longer checks isolation for what goes through
/// here: a new use needs the same review, only from a callback AppKit itself calls on the main
/// thread, and a new file using it has to be listed in `ExecutorCheckGuardTests`.
///
/// Guards: `ExecutorCheckGuardTests` (where this may be used), `AppKitMainThreadTests` (every
/// selector and type exists on the real classes, every `super` call reaches the superclass).

/// The view members the callbacks read. Each selector must be the real one: a wrong name is an
/// unrecognized-selector crash at run time, which `AppKitMainThreadTests` catches first.
@objc protocol MainThreadView {
    var window: NSWindow? { get }
    var superview: NSView? { get }
    var subviews: [NSView] { get }
    var layer: CALayer? { get }
    var bounds: NSRect { get }
    var visibleRect: NSRect { get }
    var isFlipped: Bool { get }
    var isHiddenOrHasHiddenAncestor: Bool { get }
    @objc(convertPoint:fromView:) func convert(_ point: NSPoint, from view: NSView?) -> NSPoint
    @objc(isDescendantOf:) func isDescendant(of view: NSView) -> Bool
    @objc(hitTest:) func hitTest(_ point: NSPoint) -> NSView?
}

/// The window members the callbacks read. Same rule as `MainThreadView`.
@objc protocol MainThreadWindow {
    var windowNumber: Int { get }
    var styleMask: NSWindow.StyleMask { get }
    var contentView: NSView? { get }
    var firstResponder: NSResponder? { get }
    var attachedSheet: NSWindow? { get }
    var isVisible: Bool { get }
}

extension NSView {
    /// Only from an AppKit callback on the main thread; see the top of `AppKitMainThread.swift`.
    nonisolated var onMainThread: any MainThreadView {
        // A plain thread check, not an isolation check: no executor involved, debug builds only.
        assert(Thread.isMainThread)
        return unsafeBitCast(self as AnyObject, to: (any MainThreadView).self)
    }
}

extension NSWindow {
    /// Only from an AppKit callback on the main thread; see the top of `AppKitMainThread.swift`.
    nonisolated var onMainThread: any MainThreadWindow {
        assert(Thread.isMainThread)
        return unsafeBitCast(self as AnyObject, to: (any MainThreadWindow).self)
    }
}

/// `super` for the `nonisolated` overrides: the superclass's implementation, looked up as `super`
/// looks it up and called with the exact Objective-C signature (self, _cmd, arguments).
///
/// `superclass` is always the caller's literal `appKitSuperclass`, never `object_getClass(self)`:
/// with a dynamic subclass (KVO) that would find the override itself and recurse.
/// `AppKitMainThreadTests` fails if it stops being the class's direct superclass.
enum AppKitSuper {
    private typealias SendEvent = @convention(c) (AnyObject, Selector, NSEvent) -> Void
    private typealias KeyEquivalent = @convention(c) (AnyObject, Selector, NSEvent) -> ObjCBool
    private typealias Plain = @convention(c) (AnyObject, Selector) -> Void
    private typealias HitTest = @convention(c) (AnyObject, Selector, NSPoint) -> Unmanaged<NSView>?

    nonisolated static func sendEvent(_ window: NSWindow, _ event: NSEvent, superclass: AnyClass) {
        let selector = #selector(NSWindow.sendEvent(_:))
        implementation(superclass, selector, as: SendEvent.self)(window, selector, event)
    }

    nonisolated static func performKeyEquivalent(_ window: NSWindow, _ event: NSEvent, superclass: AnyClass) -> Bool {
        let selector = #selector(NSWindow.performKeyEquivalent(with:))
        return implementation(superclass, selector, as: KeyEquivalent.self)(window, selector, event).boolValue
    }

    nonisolated static func layout(_ view: NSView, superclass: AnyClass) {
        let selector = #selector(NSView.layout)
        implementation(superclass, selector, as: Plain.self)(view, selector)
    }

    nonisolated static func viewDidMoveToWindow(_ view: NSView, superclass: AnyClass) {
        let selector = #selector(NSView.viewDidMoveToWindow)
        implementation(superclass, selector, as: Plain.self)(view, selector)
    }

    nonisolated static func hitTest(_ view: NSView, _ point: NSPoint, superclass: AnyClass) -> NSView? {
        let selector = #selector(NSView.hitTest(_:))
        // `hitTest:` returns an unowned (autoreleased) view.
        return implementation(superclass, selector, as: HitTest.self)(view, selector, point)?.takeUnretainedValue()
    }

    private nonisolated static func implementation<Function>(_ superclass: AnyClass, _ selector: Selector, as type: Function.Type) -> Function {
        assert(Thread.isMainThread)
        guard let implementation = class_getMethodImplementation(superclass, selector) else {
            preconditionFailure("\(superclass) has no \(selector)")
        }
        return unsafeBitCast(implementation, to: type)
    }
}
