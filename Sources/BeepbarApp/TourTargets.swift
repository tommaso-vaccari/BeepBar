import AppKit
import SwiftUI

// First-launch Tour: the real UI elements the spotlight, the labels and the demo cursor point at.
//
// A view is tagged with `.tourTarget(.key)`. The tag is an empty AppKit view in the view's background
// that registers itself (weakly) while it is in a window. The Tour reads frames when a step is shown
// and when layout changes while it is active, without polling. AppKit views bridge the different
// hosting views used by the sidebar, page and Settings (including its separate window).

/// The elements a Tour step can point at. A key may be tagged by several views (every lesson row's
/// checkbox, say); the registry answers with the topmost visible one.
nonisolated enum TourTarget: Hashable, Sendable {
    case overlay
    case sidebar, sidebarHome, sidebarWatchlist, sidebarNews, sidebarCourse, sidebarUnsynced
    case lessonsPane, lessonFilter, lessonCheckbox, lessonProgress
    case materialsPane, materialFile, materialFolder
    case page, syncButton
    case menuPanel, panelStatus, panelResume, panelDone, panelCourses
    case lectureSpeed, lectureDone, lectureWatchlist
    case settingsTheme, settingsPalettes, settingsCourseColours, paletteFirst, paletteThird
}

@MainActor final class TourTargetRegistry {
    static let shared = TourTargetRegistry()

    private struct Entry { weak var view: NSView? }
    private var entries: [TourTarget: [Entry]] = [:]
    var onGeometryChange: (() -> Void)?

    func geometryChanged() { onGeometryChange?() }

    func register(_ target: TourTarget, _ view: NSView) {
        var list = entries[target, default: []].filter { $0.view != nil && $0.view !== view }
        list.append(Entry(view: view))
        entries[target] = list
        geometryChanged()
    }

    func unregister(_ target: TourTarget, _ view: NSView) {
        guard var list = entries[target] else { return }
        list.removeAll { $0.view == nil || $0.view === view }
        entries[target] = list.isEmpty ? nil : list
        geometryChanged()
    }

    /// The frame, in AppKit screen coordinates, of the topmost visible view tagged `target`.
    func screenFrame(of target: TourTarget, in window: NSWindow) -> CGRect? {
        var best: CGRect?
        for entry in entries[target] ?? [] {
            guard let view = entry.view, view.window === window, window.isVisible,
                  !view.isHiddenOrHasHiddenAncestor else { continue }
            // Some SwiftUI hosting views report the ancestor's entire visible area in marker
            // coordinates, including points outside the marker itself.
            let visible = view.bounds.intersection(view.visibleRect)
            guard !visible.isNull, !visible.isEmpty else { continue }
            let frame = window.convertToScreen(view.convert(visible, to: nil))
            if best == nil || frame.maxY > best!.maxY { best = frame }
        }
        return best
    }

    /// The overlay can have a different origin from the window frame (title bar, safe area).
    func overlayFrame(in window: NSWindow) -> CGRect {
        let frame = screenFrame(of: .overlay, in: window) ?? window.frame
        return CGRect(x: Self.rounded(frame.minX), y: Self.rounded(frame.minY), width: Self.rounded(frame.width), height: Self.rounded(frame.height))
    }

    /// Keep markers from other windows out of the tour. Settings is the only external scene.
    func frames(in window: NSWindow, settings: NSWindow? = nil) -> [TourTarget: CGRect] {
        let origin = overlayFrame(in: window)
        var result: [TourTarget: CGRect] = [:]
        for target in entries.keys where target != .overlay {
            let screen = screenFrame(of: target, in: window) ?? settings.flatMap { screenFrame(of: target, in: $0) }
            guard let screen else { continue }
            result[target] = Self.local(screen, in: origin)
        }
        return result
    }

    /// AppKit screen rectangle to a top-left-origin rectangle relative to `frame`.
    nonisolated static func local(_ screen: CGRect, in frame: CGRect) -> CGRect {
        // AppKit transforms in a hosted SwiftUI view can differ by floating-point noise between
        // otherwise identical layouts. Quantize below a display pixel to avoid a measurement loop.
        return CGRect(x: rounded(screen.minX - frame.minX), y: rounded(frame.maxY - screen.maxY),
                      width: rounded(screen.width), height: rounded(screen.height))
    }

    nonisolated private static func rounded(_ value: CGFloat) -> CGFloat { (value * 100).rounded() / 100 }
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
        if let target {
            background { TourMarker(target: target).accessibilityHidden(true) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                    TourTargetRegistry.shared.geometryChanged()
                }
        } else { self }
    }
}
