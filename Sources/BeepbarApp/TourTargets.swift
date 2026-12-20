import AppKit
import SwiftUI

// First-launch Tour: the real UI elements the spotlight, the labels and the demo cursor point at.
//
// A view is tagged with `.tourTarget(.key)`. The tag is an empty AppKit view in the view's background
// that registers itself (weakly) while it is in a window. Nothing is published, observed or computed
// at rest: the Tour asks the registry for the frames it needs when a step is shown and when the window
// is resized. AppKit views rather than a SwiftUI preference because the sidebar, the page and Settings
// live in separate hosting views (and the Settings window), which a preference cannot cross.

/// The elements a Tour step can point at. A key may be tagged by several views (every lesson row's
/// checkbox, say); the registry answers with the topmost visible one.
nonisolated enum TourTarget: Hashable, Sendable {
    case sidebar, sidebarHome, sidebarWatchlist, sidebarNews, sidebarCourse, sidebarUnsynced
    case lessonsPane, lessonFilter, lessonCheckbox, lessonProgress
    case materialsPane, materialFile, materialFolder
    case page, syncButton
    case menuPanel, panelStatus, panelResume, panelDone, panelCourses
    case settingsTheme, settingsPalettes, settingsCourseColours, paletteFirst, paletteThird
}

@MainActor final class TourTargetRegistry {
    static let shared = TourTargetRegistry()

    private struct Entry { weak var view: NSView? }
    private var entries: [TourTarget: [Entry]] = [:]

    func register(_ target: TourTarget, _ view: NSView) {
        var list = entries[target, default: []].filter { $0.view != nil && $0.view !== view }
        list.append(Entry(view: view))
        entries[target] = list
    }

    func unregister(_ target: TourTarget, _ view: NSView) {
        guard var list = entries[target] else { return }
        list.removeAll { $0.view == nil || $0.view === view }
        entries[target] = list.isEmpty ? nil : list
    }

    /// The frame, in AppKit screen coordinates, of the topmost visible view tagged `target`.
    func screenFrame(of target: TourTarget) -> CGRect? {
        var best: CGRect?
        for entry in entries[target] ?? [] {
            guard let view = entry.view, let window = view.window, window.isVisible,
                  !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 0, view.bounds.height > 0 else { continue }
            let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
            if best == nil || frame.maxY > best!.maxY { best = frame }
        }
        return best
    }

    /// Every target's frame in `window`'s coordinates with a top-left origin (the Tour overlay's space).
    func frames(in window: NSWindow) -> [TourTarget: CGRect] {
        var result: [TourTarget: CGRect] = [:]
        for target in entries.keys {
            guard let screen = screenFrame(of: target) else { continue }
            result[target] = Self.local(screen, in: window.frame)
        }
        return result
    }

    /// AppKit screen rectangle to a top-left-origin rectangle relative to `frame`.
    nonisolated static func local(_ screen: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: screen.minX - frame.minX, y: frame.maxY - screen.maxY, width: screen.width, height: screen.height)
    }
}

private final class TourMarkerView: NSView {
    var target: TourTarget? {
        didSet {
            if oldValue != target, window != nil {
                if let oldValue { MainActor.assumeIsolated { TourTargetRegistry.shared.unregister(oldValue, self) } }
                if let target { MainActor.assumeIsolated { TourTargetRegistry.shared.register(target, self) } }
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let target else { return }
        MainActor.assumeIsolated {
            if window != nil { TourTargetRegistry.shared.register(target, self) }
            else { TourTargetRegistry.shared.unregister(target, self) }
        }
    }
}

private struct TourMarker: NSViewRepresentable {
    let target: TourTarget
    func makeNSView(context: Context) -> NSView { let view = TourMarkerView(); view.target = target; return view }
    func updateNSView(_ view: NSView, context: Context) { (view as? TourMarkerView)?.target = target }
}

extension View {
    /// Marks this view as something the first-launch Tour can point at (`TourTargets.swift`).
    @ViewBuilder func tourTarget(_ target: TourTarget?) -> some View {
        // The marker is an empty AppKit view with nothing to say to VoiceOver. Tag the content inside a
        // control rather than the control itself, or the view can replace the control's accessibility element.
        if let target { background { TourMarker(target: target).accessibilityHidden(true) } } else { self }
    }
}
