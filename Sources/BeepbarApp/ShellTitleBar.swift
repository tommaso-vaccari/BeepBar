import AppKit
import SwiftUI

/// The window's own title bar, drawn in the content (`.tbar` in `docs/new-ui/design/app.css`).
///
/// The native toolbar was 52 pt with a 13 pt title and its own subtitle line; the mockup's bar is
/// 60 pt (`padding: 12 16 0 12`, 8 pt gaps), the title is 15 pt bold over an 11 pt secondary line
/// and every control sits in a 36 pt glass capsule (`.cap`). The window therefore hides its native
/// title and toolbar (`ConfigurationWindowController.makeWindow`) and this bar replaces them. The
/// traffic lights are placed by `ConfigurationWindow.placeTrafficLights` (centre 28 pt from the
/// top, as the mockup's `.lights` strip), dragging and double-click zoom come from `TitleBarDragArea`.
enum ShellTitleBarMetrics {
    /// `.tbar { height }`.
    static let height: CGFloat = 60
    /// `.tbar { padding: 12px 16px 0 12px }`.
    static let padding = EdgeInsets(top: 12, leading: 12, bottom: 0, trailing: 16)
    /// `.tbar { gap }` and `.cap { gap }`.
    static let gap: CGFloat = 8
    static let capGap: CGFloat = 2
    /// `.cap { height; padding: 0 4px }` (the radius 18 is half the height: a capsule).
    static let capHeight: CGFloat = 36
    static let capPadding: CGFloat = 4
    /// `.ttl { padding-left }`, `.ttl b`, `.ttl small` and the inherited `line-height: 1.35`.
    static let titlePadding: CGFloat = 6
    static let titleSize: CGFloat = 15
    static let subtitleSize: CGFloat = 11
    static let lineHeight: CGFloat = 1.35
    /// `.stt { padding: 0 4px 0 10px; gap: 7px }`.
    static let statusPadding = EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 4)
    static let statusGap: CGFloat = 7
    /// `.srch { padding: 0 12px; gap: 6px }`, with its 14 pt `.ic.s`.
    static let searchPadding: CGFloat = 12
    static let searchGap: CGFloat = 6
    static let searchIcon: CGFloat = 14
    /// Where the traffic lights' centres sit: `.side` top 8 + padding 10 + `.lights` padding 4 + 6.
    static let lightsCentreY: CGFloat = 28
    static let lightsCentreX: CGFloat = 28
    static let lightsSpacing: CGFloat = 20
    /// Room the bar leaves for the lights when the sidebar is hidden and they sit over it.
    static let lightsClearance: CGFloat = 76
    /// The sidebar button sits right after the lights, centred on their line, as the native
    /// button of a sidebar window does (the board has none; added by request, see `ShellSidebarToggle`).
    static let sidebarButtonLeading: CGFloat = 84
    static let sidebarButtonSize: CGFloat = 28
    /// Where the bar's first control starts (window x) when the sidebar is hidden: 12 pt after the
    /// sidebar button, as the system's toolbar spaces its items.
    static let sidebarHiddenClearance: CGFloat = sidebarButtonLeading + sidebarButtonSize + 12
}

/// `.cap.lg`: a 36 pt glass capsule holding the bar's controls, 2 pt apart.
struct ShellCap<Content: View>: View {
    var horizontalPadding: CGFloat = ShellTitleBarMetrics.capPadding
    var gap: CGFloat = ShellTitleBarMetrics.capGap
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: gap) { content }
            .padding(.horizontal, horizontalPadding)
            .frame(height: ShellTitleBarMetrics.capHeight)
            .beepbarGlass(.capsule, kind: .floating)
    }
}

/// `.ttl`: the page title (15 pt bold) over its subtitle (11 pt secondary), 1.35 line height.
struct ShellTitleBlock: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: ShellTitleBarMetrics.titleSize, weight: .bold))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .frame(height: ShellTitleBarMetrics.titleSize * ShellTitleBarMetrics.lineHeight, alignment: .leading)
                .offset(y: -1) // SwiftUI centres the glyphs 1 pt lower in the line box than CSS does
            Text(subtitle)
                .font(.system(size: ShellTitleBarMetrics.subtitleSize))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .frame(height: ShellTitleBarMetrics.subtitleSize * ShellTitleBarMetrics.lineHeight, alignment: .leading)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.leading, ShellTitleBarMetrics.titlePadding)
        .accessibilityElement(children: .combine)
    }
}

/// The empty part of the bar: dragging moves the window, a double-click does what the user's
/// "double-click a window's title bar" setting says (zoom, minimise or nothing), as the native
/// title bar did. An AppKit view because only AppKit can start a window drag from content.
struct TitleBarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2, let window else { return super.mouseDown(with: event) }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
        }
    }
}

/// Mirrors the hosting window's `subtitle` into the bar. A page that sets its own
/// (`.navigationSubtitle`, the Watchlist's course summary) reaches the window through SwiftUI's
/// scene bridging; with the native title hidden this reads it back so the bar can draw it.
struct WindowSubtitleReader: NSViewRepresentable {
    @Binding var subtitle: String

    func makeNSView(context: Context) -> NSView {
        let view = Reader()
        view.onChange = { text in Task { @MainActor in if subtitle != text { subtitle = text } } }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? Reader)?.onChange = { text in Task { @MainActor in if subtitle != text { subtitle = text } } }
    }

    final class Reader: NSView {
        nonisolated(unsafe) var onChange: ((String) -> Void)?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = nil
            guard let window else { return }
            onChange?(window.subtitle)
            // KVO callback: an AppKit-side callback, so it only hops to the main actor (`onChange`).
            observation = window.observe(\.subtitle, options: [.new]) { [weak self] window, _ in
                let text = window.subtitle
                self?.onChange?(text)
            }
        }
    }
}

/// Places a window's close, minimise and zoom buttons with their centres at `centre` (from the
/// window's top-left), 20 pt apart, as the mockup's `.lights` strip does; the native position is
/// 25.5 pt from the top. AppKit lays the title bar out again on resize, full screen and
/// activation, so the owner window calls this after every layout pass (`layoutIfNeeded`).
///
/// The title bar's container is made `barHeight` tall so the buttons stay inside their parent
/// (outside it they would not be clickable); the content under it still receives clicks. Only
/// window chrome is touched, never controller state (AGENTS.md hard rule on AppKit callbacks).
enum TrafficLights {
    /// `width` limits the container to the lights' own strip. The shell draws its whole title bar in
    /// the content, so a full-width container would sit above the page's controls and could take
    /// their clicks whenever AppKit re-lays the title bar out (activation).
    @MainActor static func place(in window: NSWindow, centre: CGPoint, barHeight: CGFloat, width: CGFloat? = nil) {
        guard !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let bar = close.superview, let container = bar.superview, let frameView = container.superview else { return }
        let wanted = NSRect(x: 0, y: frameView.bounds.height - barHeight, width: width ?? frameView.bounds.width, height: barHeight)
        if container.frame != wanted { container.frame = wanted }
        if bar.frame != container.bounds { bar.frame = container.bounds }
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            let x = centre.x + CGFloat(index) * ShellTitleBarMetrics.lightsSpacing - button.frame.width / 2
            let y = barHeight - centre.y - button.frame.height / 2
            if button.frame.origin != NSPoint(x: x, y: y) { button.setFrameOrigin(NSPoint(x: x, y: y)) }
        }
    }
}

extension NSWindow {
    /// What the Dock menu and the Window menu list every BeepBar window as: the app's name, never
    /// the page or the lecture (`title` stays this). The page's own name lives in the custom title
    /// bar, and here as the accessibility label, for VoiceOver and for tests.
    nonisolated static let dockTitle = "BeepBar"

    /// The page or lecture the window shows, whatever its `title` says.
    @MainActor var pageTitle: String {
        let label = accessibilityLabel() ?? ""
        return label.isEmpty ? title : label
    }

    /// Fixes the title at the app's name and keeps the page's name as `pageTitle`.
    @MainActor func setPageTitle(_ page: String) {
        if title != Self.dockTitle { title = Self.dockTitle }
        if accessibilityLabel() != page { setAccessibilityLabel(page) }
    }
}

/// Replaces `.navigationTitle` for the main shell window: SwiftUI would write the page's name
/// (or the course's, «NAML (055697 - NUMERICAL ANALYSIS …)») into `NSWindow.title`, which the Dock
/// menu lists. The bar draws the visible title itself (`ShellTitleBlock`).
struct WindowPageTitle: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView { Anchor() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let anchor = view as? Anchor else { return }
        anchor.page = title
        anchor.window?.setPageTitle(title)
    }

    final class Anchor: NSView {
        var page = ""
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.setPageTitle(page)
        }
    }
}
