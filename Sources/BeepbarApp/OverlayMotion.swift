import BeepbarCore
import AppKit
import SwiftUI

// Motion of the overlays (docs/new-ui/design/app.css, section "Movimento": `.dd` menu-in, `.sheet`
// sheet-in/out, `.alert` alert-in/out, `.kbs` kbs-in, `.scrim` fade, `.toast` toast-a/out, `.obw`).
// The mockup keeps a leaving overlay on screen in an intermediate state (`.sh-out`, `.toast.out`)
// and removes it afterwards; `OverlayHost` does the same, so closing is never a cut. Nothing here
// runs while nothing is presented: no timers, no repeating animation.

/// The mockup's curves, exact, as SwiftUI timing curves.
nonisolated enum OverlayCurve {
    /// `--ease` `(.2,.8,.2,1)`.
    static func ease(_ duration: Double) -> Animation { BeepbarStyle.Motion.ease(duration) }
    /// `--ease-in` `(.4,0,1,1)`.
    static func easeIn(_ duration: Double) -> Animation { BeepbarStyle.Motion.easeIn(duration) }
    /// `--spring` `(.34,1.56,.64,1)`: a quick overshoot.
    static func spring(_ duration: Double) -> Animation { BeepbarStyle.Motion.spring(duration) }
    /// `--spring-soft` `(.3,1.3,.5,1)`.
    static func springSoft(_ duration: Double) -> Animation { BeepbarStyle.Motion.springSoft(duration) }
}

/// Which mockup surface an overlay is. Each has its own entrance, exit and origin.
nonisolated enum OverlayKind: Equatable {
    /// `.sheet`: sheet-in .34 s ease (from -14 pt, scale .98), sheet-out .18 s ease-in.
    case sheet
    /// `.alert`: alert-in .32 s spring (scale .92), alertout .16 s ease-in (scale .96).
    case alert
    /// `.kbs`: kbs-in .3 s ease (from -6 pt, scale .97), pop-out .16 s ease-in.
    case keys
    /// `.setw`, `.obw`: pop .22 s ease (scale .97), obout .26 s ease-in (scale .96).
    case window

    /// opacity, vertical offset and scale before the entrance.
    var entry: (opacity: Double, dy: CGFloat, scale: CGFloat) {
        switch self {
        case .sheet: (0, -14, 0.98)
        case .alert: (0, 0, 0.92)
        case .keys: (0, -6, 0.97)
        case .window: (0, 0, 0.97)
        }
    }

    /// opacity, vertical offset and scale at the end of the exit.
    var exit: (opacity: Double, dy: CGFloat, scale: CGFloat) {
        switch self {
        case .sheet: (0, -10, 0.98)
        case .alert: (0, 0, 0.96)
        case .keys: (0, 0, 0.96)
        case .window: (0, 0, 0.96)
        }
    }

    var enterDuration: Double {
        switch self {
        case .sheet: 0.34
        case .alert: 0.32
        case .keys: 0.30
        case .window: 0.22
        }
    }

    var exitDuration: Double {
        switch self {
        case .sheet: 0.18
        case .alert, .keys: 0.16
        case .window: 0.26
        }
    }

    var enterAnimation: Animation {
        self == .alert ? OverlayCurve.spring(enterDuration) : OverlayCurve.ease(enterDuration)
    }

    var exitAnimation: Animation { OverlayCurve.easeIn(exitDuration) }
}

/// Where in the presentation an overlay is.
nonisolated enum OverlayPhase: Equatable { case hidden, entering, shown, leaving }

/// Keeps an overlay mounted through its exit and animates it in and out like the mockup's
/// `.scrim` + `.sheet` / `.alert` / `.kbs`: a fade for the scrim, the kind's own pose for the panel.
///
/// `isPresented` is the truth; the host owns only the time between the truth changing and the
/// panel being gone. A newer change cancels the older one (`generation`), so presenting again
/// mid-exit reverses cleanly and a late timer never removes a panel that came back. With Reduce
/// Motion the panel only fades, for 0.12 s.
struct OverlayHost<Panel: View>: View {
    let isPresented: Bool
    var kind: OverlayKind
    /// Distance of the panel's top from the host's top; nil centres it (`.alert`).
    var top: CGFloat?
    var scrim = true
    var dismiss: () -> Void = {}
    @ViewBuilder var panel: () -> Panel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: OverlayPhase = .hidden
    @State private var memory = Memory()

    /// The last panel shown, drawn again during the exit when the caller has already cleared its
    /// state. A class, written from `body` without invalidating anything.
    final class Memory { var panel: AnyView?; var generation = 0 }

    var body: some View {
        // A zero-size anchor keeps the modifiers below attached while the stage is absent: on a host
        // that is created already presented (e.g. Organize, whose flow is created with the sheet) an
        // empty Group never ran `onChange(initial:)`, so the sheet stayed invisible.
        ZStack {
            Color.clear.frame(width: 0, height: 0).allowsHitTesting(false)
            if phase != .hidden {
                stage
            }
        }
        .onChange(of: isPresented, initial: true) { _, presented in update(presented) }
    }

    private var stage: some View {
        let live = isPresented
        let content: AnyView
        if live {
            content = AnyView(panel())
            memory.panel = content
        } else {
            content = memory.panel ?? AnyView(EmptyView())
        }
        let shown = phase == .shown
        let pose = phase == .leaving ? kind.exit : kind.entry
        let visible = shown
        return ZStack(alignment: top == nil ? .center : .top) {
            if scrim {
                SheetScrim()
                    .opacity(visible ? 1 : 0)
                    .onTapGesture { if phase == .shown { dismiss() } }
            }
            content
                .opacity(visible ? 1 : pose.opacity)
                .scaleEffect(reduceMotion || visible ? 1 : pose.scale, anchor: .top)
                .offset(y: reduceMotion || visible ? 0 : pose.dy)
                .padding(.top, top ?? 0)
                .allowsHitTesting(phase == .shown)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: top == nil ? .center : .top)
        .allowsHitTesting(phase != .leaving)
    }

    private func update(_ presented: Bool) {
        memory.generation += 1
        let generation = memory.generation
        if presented {
            if phase == .hidden || phase == .leaving {
                if phase == .hidden {
                    var instant = Transaction(); instant.disablesAnimations = true
                    withTransaction(instant) { phase = .entering }
                }
                // One run-loop turn at the entry pose, so the first frame is the "from" keyframe.
                Task { @MainActor in
                    guard memory.generation == generation else { return }
                    withAnimation(reduceMotion ? BeepbarStyle.Motion.reduced : kind.enterAnimation) { phase = .shown }
                }
            }
        } else if phase != .hidden {
            let duration = reduceMotion ? 0.12 : kind.exitDuration
            withAnimation(reduceMotion ? .easeOut(duration: duration) : kind.exitAnimation) { phase = .leaving }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(duration + 0.04))
                guard memory.generation == generation else { return }
                var instant = Transaction(); instant.disablesAnimations = true
                withTransaction(instant) { phase = .hidden; memory.panel = nil }
            }
        }
    }
}

/// Lets a sheet's own buttons close the overlay it is drawn in, where `@Environment(\.dismiss)`
/// would do nothing (it only knows system presentations).
private struct OverlayDismissKey: EnvironmentKey { static let defaultValue: (@MainActor () -> Void)? = nil }

extension EnvironmentValues {
    var overlayDismiss: (@MainActor () -> Void)? {
        get { self[OverlayDismissKey.self] }
        set { self[OverlayDismissKey.self] = newValue }
    }
}

/// A drop-in for `@Environment(\.dismiss)`: closes the custom overlay when there is one, the
/// system presentation otherwise. Use as `private let dismiss = SheetDismiss()` and call `dismiss()`.
struct SheetDismiss: DynamicProperty {
    @Environment(\.dismiss) private var system
    @Environment(\.overlayDismiss) private var overlay
    @MainActor func callAsFunction() { if let overlay { overlay() } else { system() } }
}

extension View {
    /// A sheet drawn in this view over the mockup's scrim, replacing `.sheet(isPresented:)`.
    /// `glass` wraps content that has no surface of its own in the 18 pt menu glass.
    func overlaySheet<Content: View>(isPresented: Binding<Bool>, kind: OverlayKind = .sheet, top: CGFloat? = 60, glass: Bool = false,
                                     @ViewBuilder content: @escaping () -> Content) -> some View {
        overlay {
            OverlayHost(isPresented: isPresented.wrappedValue, kind: kind, top: top, dismiss: { isPresented.wrappedValue = false }) {
                Group {
                    if glass { content().componentGlass(ComponentMetrics.sheet.radius, menu: true) } else { content() }
                }
                .environment(\.overlayDismiss) { isPresented.wrappedValue = false }
                .accessibilityAddTraits(.isModal)
            }
        }
    }

    /// `.sheet(item:)` counterpart.
    func overlaySheet<Item: Identifiable, Content: View>(item: Binding<Item?>, kind: OverlayKind = .sheet, top: CGFloat? = 60, glass: Bool = false,
                                                         @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        overlay {
            OverlayHost(isPresented: item.wrappedValue != nil, kind: kind, top: top, dismiss: { item.wrappedValue = nil }) {
                Group {
                    if let value = item.wrappedValue {
                        if glass { content(value).componentGlass(ComponentMetrics.sheet.radius, menu: true) } else { content(value) }
                    }
                }
                .environment(\.overlayDismiss) { item.wrappedValue = nil }
                .accessibilityAddTraits(.isModal)
            }
        }
    }
}

// MARK: - Menus, toasts

/// `.dd` `menu-in`: .18 s ease from opacity 0, scale .96, 3 pt up, origin at the top leading corner
/// (the top trailing corner for `.cap .dd`). Played once when the menu appears; the exit is a cut,
/// as in the mockup (menus have no out keyframes). The native entrance settles over .2 s.
struct MenuEntrance: ViewModifier {
    var anchor: UnitPoint = .topLeading
    /// `.dd` starts at scale .96, 3 pt up; `.vpop` at .94, 6 pt down.
    var scale: CGFloat = 0.96
    var dy: CGFloat = -3
    var duration: Double = 0.2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    func body(content: Content) -> some View {
        content
            .opacity(entered ? 1 : 0)
            .scaleEffect(reduceMotion || entered ? 1 : scale, anchor: anchor)
            .offset(y: reduceMotion || entered ? 0 : dy)
            .onAppear { withAnimation(reduceMotion ? BeepbarStyle.Motion.reduced : OverlayCurve.ease(duration)) { entered = true } }
    }
}

extension View {
    func menuEntrance(anchor: UnitPoint = .topLeading) -> some View { modifier(MenuEntrance(anchor: anchor)) }
}

/// `.toast` `toast-a`/`toast-b` in (.38 s spring from 12 pt down, scale .94) and `toast-out`
/// (.2 s ease-in, 8 pt down, scale .97). Drive it with `isShown` from the owner's state; the owner
/// removes the toast after `OverlayToast.exitDuration`.
struct ToastMotion: ViewModifier {
    var isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    func body(content: Content) -> some View {
        content
            .opacity(entered && isShown ? 1 : 0)
            .scaleEffect(reduceMotion || (entered && isShown) ? 1 : (entered ? 0.97 : 0.94))
            .offset(y: reduceMotion || (entered && isShown) ? 0 : (entered ? 8 : 12))
            .animation(reduceMotion ? BeepbarStyle.Motion.reduced : (isShown ? OverlayCurve.spring(0.38) : OverlayCurve.easeIn(0.2)), value: isShown)
            .animation(reduceMotion ? BeepbarStyle.Motion.reduced : OverlayCurve.spring(0.38), value: entered)
            .onAppear { entered = true }
    }
}

nonisolated enum OverlayToast {
    static let exitDuration = 0.2
}

extension View {
    func toastMotion(isShown: Bool = true) -> some View { modifier(ToastMotion(isShown: isShown)) }
}

// MARK: - Entrances of rows inside an overlay

/// A one-shot entrance played when the view first appears (the mockup's `animation ... both` with a
/// `--i` stagger): `fadeUp` (`fade-up` .26-.3 s ease, 6 pt), `fadeIn` (.26 s ease-out), `flyIn`
/// (`fly-in` .42 s ease from -56 pt, full opacity at 60 %), `slide` (`obin`/`step-in`, from `dx`).
struct AppearMotion: ViewModifier {
    enum Style { case fadeUp, rise, fadeIn, flyIn, slide(CGFloat), zoomIn }
    let style: Style
    var delay: Double = 0
    var duration: Double = 0.26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false

    func body(content: Content) -> some View {
        let from = pose
        content
            .opacity(entered || reduceMotion ? 1 : (flies ? 0 : from.opacity))
            .scaleEffect(entered || reduceMotion || !zooms ? 1 : 0.94)
            .offset(x: entered || reduceMotion ? 0 : from.dx, y: entered || reduceMotion ? 0 : from.dy)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(animation.delay(delay)) { entered = true }
            }
    }

    private var flies: Bool { if case .flyIn = style { return true } else { return false } }
    /// `zoomin`: from scale .94 (the fullscreen slide).
    private var zooms: Bool { if case .zoomIn = style { return true } else { return false } }

    private var pose: (opacity: Double, dx: CGFloat, dy: CGFloat) {
        switch style {
        case .fadeUp: (0, 0, 6)
        case .rise: (0, 0, 8)
        case .fadeIn: (0, 0, 0)
        case .flyIn: (0, -56, 0)
        case .slide(let dx): (0, dx, 0)
        case .zoomIn: (0, 0, 0)
        }
    }

    private var animation: Animation {
        switch style {
        case .fadeIn: .easeOut(duration: duration)
        default: OverlayCurve.ease(duration)
        }
    }
}

extension View {
    func appearMotion(_ style: AppearMotion.Style, delay: Double = 0, duration: Double = 0.26) -> some View {
        modifier(AppearMotion(style: style, delay: delay, duration: duration))
    }
}

// MARK: - Alerts

extension View {
    /// The mockup's `.alert` (300 pt glass dialog over the scrim, `alert-in` spring, `alertout`) in
    /// place of a system `confirmationDialog`: icon, bold title, secondary message, a primary
    /// (optionally destructive) button over «Annulla». Escape and a tap on the scrim cancel.
    /// `cancel` runs for every dismissal that is not the confirmation.
    func overlayAlert(isPresented: Binding<Bool>, title: String, message: String, symbol: String = "exclamationmark.triangle",
                      confirmTitle: String, destructive: Bool = false, confirm: @escaping () -> Void,
                      cancel: @escaping () -> Void = {}) -> some View {
        overlay {
            OverlayHost(isPresented: isPresented.wrappedValue, kind: .alert, top: nil,
                        dismiss: { isPresented.wrappedValue = false; cancel() }) {
                ComponentAlert(title: title, message: message) {
                    Image(systemName: symbol).font(.system(size: 18))
                        .foregroundStyle((destructive ? BeepbarStyle.Tokens.badInk : BeepbarStyle.Tokens.secondary).color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background((destructive ? BeepbarStyle.Tokens.badBackground : BeepbarStyle.Tokens.fill).color)
                } actions: {
                    ComponentButton(title: confirmTitle, kind: destructive ? .destructive : .primary) {
                        // Before clearing the binding: the caller's closure may read what it points at.
                        confirm()
                        isPresented.wrappedValue = false
                    }.keyboardShortcut(.defaultAction)
                    ComponentButton(title: tr("Annulla", "Cancel")) {
                        isPresented.wrappedValue = false
                        cancel()
                    }.keyboardShortcut(.cancelAction)
                }
                .accessibilityAddTraits(.isModal)
            }
        }
    }
}

// MARK: - Dropdown menus drawn in the window

/// One open dropdown, published up the view tree so `DropdownHost` can draw it above everything
/// else in the window (a menu inside a settings group or a sheet would otherwise be clipped or
/// covered by the rows that follow it).
struct DropdownRequest {
    let anchor: Anchor<CGRect>
    let heading: String?
    let items: [ComponentMenu.Item]
    /// The menu's trailing edge lines up with the trigger's (`.cap .dd`, popups at a row's end).
    let trailing: Bool
    /// Opens upward from the trigger's top edge (a trigger at the bottom of the window: the account row).
    var above = false
    let close: () -> Void
}

struct DropdownKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: [DropdownRequest] = []
    static func reduce(value: inout [DropdownRequest], nextValue: () -> [DropdownRequest]) { value += nextValue() }
}

/// Draws the open dropdown under its trigger with the mockup's `menu-in`, over a transparent layer
/// that closes it on a click elsewhere or Escape. Install once near the root of a window.
struct DropdownHost: ViewModifier {
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(DropdownKey.self) { requests in
            GeometryReader { proxy in
                if let request = requests.last {
                    let rect = proxy[request.anchor]
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { request.close() }
                        Button("", action: request.close).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
                        if request.above {
                            ComponentMenu(heading: request.heading, items: request.items, dismiss: request.close)
                                .fixedSize()
                                .modifier(MenuEntrance(anchor: .bottomLeading, dy: 3))
                                .frame(height: max(0, rect.minY - 4), alignment: .bottomLeading)
                                .offset(x: rect.minX)
                        } else if request.trailing {
                            ComponentMenu(heading: request.heading, items: request.items, dismiss: request.close)
                                .fixedSize()
                                .menuEntrance(anchor: .topTrailing)
                                .frame(width: rect.maxX, alignment: .trailing)
                                .offset(y: rect.maxY + 4)
                        } else {
                            ComponentMenu(heading: request.heading, items: request.items, dismiss: request.close)
                                .fixedSize()
                                .menuEntrance(anchor: .topLeading)
                                .offset(x: rect.minX, y: rect.maxY + 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
    }
}

/// Type-erased `ButtonStyle` so one trigger can take the `.btn` pill or the plain press style.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

struct BareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// A menu button whose menu is the mockup's `.dd` (rebuilt rather than a native `Menu` or a popover,
/// which cannot animate in like it and draw an arrow). `items` is read only while the menu is open.
/// Every converted menu in the app (`ComponentMenuButton`, `ComponentPopupMenu`, row and context
/// menus) goes through this, so all open identically.
struct ComponentDropdown<Label: View>: View {
    var heading: String?
    var trailing = true
    var above = false
    let items: () -> [ComponentMenu.Item]
    var style: AnyButtonStyle = AnyButtonStyle(BareButtonStyle())
    var focusRadius: CGFloat? = nil
    @ViewBuilder var label: () -> Label
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { label() }
            .buttonStyle(style)
            .modifier(OptionalFocus(radius: focusRadius))
            .dropdownPresenting($open, heading: heading, trailing: trailing, above: above, items: items)
            .accessibilityAddTraits(.isButton)
    }
}

extension View {
    /// Publishes the `.dd` menu for this view while `isPresented` is true, for triggers that already
    /// own their button and their open state (a row's hover actions). Same mechanism as `ComponentDropdown`.
    func dropdownPresenting(_ isPresented: Binding<Bool>, heading: String? = nil, trailing: Bool = true, above: Bool = false,
                            items: @escaping () -> [ComponentMenu.Item]) -> some View {
        anchorPreference(key: DropdownKey.self, value: .bounds) { anchor in
            isPresented.wrappedValue
                ? [DropdownRequest(anchor: anchor, heading: heading, items: items(), trailing: trailing, above: above, close: { isPresented.wrappedValue = false })]
                : []
        }
    }
}

private struct OptionalFocus: ViewModifier {
    let radius: CGFloat?
    func body(content: Content) -> some View {
        if let radius { content.componentFocus(radius) } else { content }
    }
}

// MARK: - Right-click menus in the window

/// Catches only a secondary click (or control-click) and passes every other event through to the
/// SwiftUI content below, so an overlay of this view never blocks a left click or a drag. The callback
/// follows the hard rule for AppKit callbacks: `rightMouseDown` is nonisolated, reads only the event
/// and hops to the main actor before anything touches app state.
private final class RightClickCatcherView: NSView {
    nonisolated(unsafe) var onRightClick: (@MainActor @Sendable (CGPoint) -> Void)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        switch event.type {
        case .rightMouseDown: return super.hitTest(point)
        case .leftMouseDown where event.modifierFlags.contains(.control): return super.hitTest(point)
        default: return nil
        }
    }
    nonisolated override func rightMouseDown(with event: NSEvent) {
        let window = event.locationInWindow
        nonisolated(unsafe) let view = self
        Task { @MainActor in
            guard let handler = view.onRightClick else { return }
            handler(view.convert(window, from: nil))
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
        rightMouseDown(with: event)
    }
}

private struct RightClickCatcher: NSViewRepresentable {
    let action: @MainActor @Sendable (CGPoint) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = RightClickCatcherView()
        view.onRightClick = action
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? RightClickCatcherView)?.onRightClick = action }
}

/// A right-click menu drawn as the mockup's `.dd` at the pointer, through the same `DropdownHost` as
/// every other menu. `items` is read only while the menu is open.
private struct ContextDropdown: ViewModifier {
    var heading: String?
    let items: () -> [ComponentMenu.Item]
    @State private var point: CGPoint?
    func body(content: Content) -> some View {
        content
            .overlay(RightClickCatcher { point = $0 })
            .accessibilityActions {
                ForEach(items().filter { !$0.disabled }) { item in
                    Button(item.checked == true ? tr("\(item.title), selezionato", "\(item.title), selected") : item.title,
                           action: item.action)
                }
            }
            .overlay(alignment: .topLeading) {
                if let location = point {
                    Color.clear.frame(width: 0, height: 0)
                        .anchorPreference(key: DropdownKey.self, value: .bounds) { anchor in
                            [DropdownRequest(anchor: anchor, heading: heading, items: items(), trailing: false, close: { point = nil })]
                        }
                        .padding(.leading, location.x).padding(.top, max(0, location.y - 4))
                }
            }
    }
}

extension View {
    /// Replaces `.contextMenu`: opens the `.dd` menu at the pointer on a secondary click.
    func dropdownContextMenu(heading: String? = nil, items: @escaping () -> [ComponentMenu.Item]) -> some View {
        modifier(ContextDropdown(heading: heading, items: items))
    }
}

// MARK: - Onboarding

/// `.obb > .logo.big`: `logoin` (.45 s spring from scale .5, rotated -12 degrees, transparent) and a
/// light `sheen` crossing the tile from .32 s (.45 s ease-in-out). Once, when the tile appears.
struct LogoEntrance: ViewModifier {
    var cornerRadius: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    @State private var sheen = false
    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { proxy in
                        LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .white.opacity(0.5), location: 0.5), .init(color: .clear, location: 0.7)],
                                       startPoint: UnitPoint(x: 0, y: 0.35), endPoint: UnitPoint(x: 1, y: 0.65))
                            .offset(x: sheen ? proxy.size.width * 1.1 : -proxy.size.width * 1.1)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .opacity(entered || reduceMotion ? 1 : 0)
            .scaleEffect(entered || reduceMotion ? 1 : 0.5)
            .rotationEffect(.degrees(entered || reduceMotion ? 0 : -12))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(OverlayCurve.spring(0.45)) { entered = true }
                withAnimation(.easeInOut(duration: 0.45).delay(0.32)) { sheen = true }
            }
    }
}

/// `.obw` `pop` on entry (.34 s ease from scale .97) of the window's content.
struct WindowPopEntrance: ViewModifier {
    var leaving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    func body(content: Content) -> some View {
        content
            .opacity(entered && !leaving ? 1 : 0)
            .scaleEffect(reduceMotion ? 1 : (leaving ? 0.96 : (entered ? 1 : 0.97)))
            .animation(reduceMotion ? BeepbarStyle.Motion.reduced : (leaving ? OverlayCurve.easeIn(0.26) : OverlayCurve.ease(0.34)), value: leaving)
            .animation(reduceMotion ? BeepbarStyle.Motion.reduced : OverlayCurve.ease(0.34), value: entered)
            .onAppear { entered = true }
    }
}

extension View {
    func logoEntrance(cornerRadius: CGFloat = 18) -> some View { modifier(LogoEntrance(cornerRadius: cornerRadius)) }
    func windowPopEntrance(leaving: Bool = false) -> some View { modifier(WindowPopEntrance(leaving: leaving)) }
}

// MARK: - Presence that outlives its state

/// Keeps `content` mounted for `exitDuration` after `isPresented` turns false, handing the builder
/// the last content it produced and `shown == false` so it can play its exit. The mockup does this
/// with an `.out` class set by `logic.js` before removal (`.toast.out`, `.ql.out`).
/// `token` changing while presented replays the entrance (a new toast replacing the previous one).
struct HeldPresence<Content: View, Held: View>: View {
    let isPresented: Bool
    var exitDuration: Double
    var token: AnyHashable = 0
    @ViewBuilder var content: () -> Content
    @ViewBuilder var held: (_ content: AnyView, _ shown: Bool) -> Held

    @State private var memory = OverlayHost<EmptyView>.Memory()
    @State private var mounted = false

    var body: some View {
        // Zero-size anchor: `onChange(initial:)` does not run on an empty Group (see OverlayHost).
        ZStack {
            Color.clear.frame(width: 0, height: 0).allowsHitTesting(false)
            if mounted {
                let live = isPresented
                let view: AnyView = {
                    if live { let v = AnyView(content()); memory.panel = v; return v }
                    return memory.panel ?? AnyView(EmptyView())
                }()
                held(view, live).id(token)
            }
        }
        .onChange(of: isPresented, initial: true) { _, presented in
            memory.generation += 1
            let generation = memory.generation
            if presented { mounted = true } else if mounted {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(exitDuration + 0.04))
                    guard memory.generation == generation else { return }
                    mounted = false
                    memory.panel = nil
                }
            }
        }
    }
}

/// `.ql` `ql-in` (.32 s ease, scale from .3, opaque at 35 %) and `ql-out` (.16 s ease-in, to .4),
/// grown from the file's icon (`--ox/--oy`, here the origin given) and shrunk back into it.
struct QuickLookMotion: ViewModifier {
    var shown: Bool
    var origin: UnitPoint = UnitPoint(x: 0.5, y: 0.3)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    func body(content: Content) -> some View {
        let visible = entered && shown
        content
            .opacity(visible ? 1 : 0)
            .scaleEffect(reduceMotion || visible ? 1 : (entered ? 0.4 : 0.3), anchor: origin)
            .animation(reduceMotion ? BeepbarStyle.Motion.reduced : (visible || !entered ? OverlayCurve.ease(0.32) : OverlayCurve.easeIn(0.16)), value: visible)
            .onAppear { entered = true }
    }
}

// MARK: - Shared micro-animations (app.css "Movimento": bb-pop, bb-ping, chk-draw, ok-pop)

/// `@keyframes bb-pop` / `iconpop` / `ok-pop`: appears from opacity 0 and scale .4 on the spring.
/// Played once, when the view first appears (never repeated while it stays); no motion under Reduce Motion.
struct PopInMotion: ViewModifier {
    var delay: Double = 0
    var duration: Double = 0.4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || shown ? 1 : 0)
            .scaleEffect(reduceMotion || shown ? 1 : 0.4)
            .onAppear {
                guard !reduceMotion, !shown else { return }
                withAnimation(OverlayCurve.spring(duration).delay(delay)) { shown = true }
            }
    }
}

extension View {
    func popInMotion(delay: Double = 0, duration: Double = 0.4) -> some View { modifier(PopInMotion(delay: delay, duration: duration)) }
}

/// The mockup's check (`<path d="M6.2 12.9 10 16.7 17.9 8">` in a 24 unit box), drawn as a stroke so it can
/// be revealed left to right (`chk-draw` / `draw`).
struct CheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let ox = rect.midX - 12 * s, oy = rect.midY - 12 * s
        var path = Path()
        path.move(to: CGPoint(x: ox + 6.2 * s, y: oy + 12.9 * s))
        path.addLine(to: CGPoint(x: ox + 10 * s, y: oy + 16.7 * s))
        path.addLine(to: CGPoint(x: ox + 17.9 * s, y: oy + 8 * s))
        return path
    }
}

/// The mockup's heavy check (stroke 2.8 of 24) at `size` points. With `draws` it is revealed in
/// `duration` seconds after `delay` (`draw` .3 s ease-out after .12 s for the OK status icon); without,
/// or under Reduce Motion, it is simply there.
struct DrawnCheck: View {
    var size: CGFloat
    var color: Color
    var draws = false
    var delay: Double = 0.12
    var duration: Double = 0.3
    var strokeWidth: CGFloat = 2.8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0
    var body: some View {
        CheckmarkShape().trim(from: 0, to: draws && !reduceMotion ? progress : 1)
            .stroke(color, style: StrokeStyle(lineWidth: strokeWidth / 24 * size, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .onAppear {
                guard draws, !reduceMotion, progress == 0 else { return }
                withAnimation(OverlayCurve.ease(duration).delay(delay)) { progress = 1 }
            }
    }
}

/// `bb-ping`: a 6 pt dot sends one ring outward (`box-shadow 0 0 0 0` to `0 0 0 6px`, 55 % to
/// transparent) in 1.1 s ease-out. One run per appearance, so it is not idle background work.
struct PingDot: View {
    var color: Color
    var size: CGFloat = 6
    var delay: Double = 0.45
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rung = false
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .background {
                Circle().fill(color.opacity(rung ? 0 : 0.55))
                    .scaleEffect(rung ? (size + 12) / size : 1)
                    .allowsHitTesting(false)
                    .opacity(reduceMotion ? 0 : 1)
            }
            .onAppear {
                guard !reduceMotion, !rung else { return }
                withAnimation(.easeOut(duration: 1.1).delay(delay)) { rung = true }
            }
    }
}

/// The mockup's play glyph (`<path d="M8 5.2v13.6…">` in a 24 unit box): a triangle with softly rounded
/// corners, drawn at 10 pt inside the 22 pt disc (`.cta .pl .ic`), smaller than the SF Symbol.
struct PlayGlyph: View {
    var size: CGFloat = 10
    var color: Color = .white
    var body: some View {
        PlayTriangle().fill(color)
            .overlay(PlayTriangle().stroke(color, style: StrokeStyle(lineWidth: 1.2 / 24 * size, lineJoin: .round)))
            .frame(width: size, height: size)
    }
    private struct PlayTriangle: Shape {
        func path(in rect: CGRect) -> Path {
            let s = min(rect.width, rect.height) / 24
            let ox = rect.midX - 12 * s, oy = rect.midY - 12 * s
            var path = Path()
            path.move(to: CGPoint(x: ox + 8.3 * s, y: oy + 5.4 * s))
            path.addLine(to: CGPoint(x: ox + 8.3 * s, y: oy + 18.6 * s))
            path.addLine(to: CGPoint(x: ox + 19.2 * s, y: oy + 12 * s))
            path.closeSubpath()
            return path
        }
    }
}

// MARK: - Row motions of the Finder-like lists (rename flash, undo, folder expand)

/// How a row that has just been created enters: nothing (the ordinary case), `row-in` staggered after
/// its folder opened (`.frow.in`: .3 s ease from 6 pt above, 22 ms per row), or `row-back` after an undo
/// brought it back (.45 s: the height opens from nothing with the selection wash fading away).
enum RowEntry: Equatable {
    case none
    case stagger(delay: Double)
    case back
}

/// Applies `RowEntry` once, when the row first appears. The owner passes a non-`none` entry only during a
/// short window after the user's action, so rows scrolled into view later never replay it.
struct RowEntryMotion: ViewModifier {
    let entry: RowEntry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Bool
    init(entry: RowEntry) { self.entry = entry; _shown = State(initialValue: entry == .none) }
    func body(content: Content) -> some View {
        switch entry {
        case .none:
            content
        case .stagger:
            content.opacity(shown || reduceMotion ? 1 : 0).offset(y: shown || reduceMotion ? 0 : -6).onAppear(perform: play)
        case .back:
            content.opacity(shown || reduceMotion ? 1 : 0)
                .frame(height: shown || reduceMotion ? ComponentMetrics.row.height : 0, alignment: .top).clipped()
                .background(BeepbarStyle.Tokens.rowSelected.color.opacity(shown || reduceMotion ? 0 : 1))
                .onAppear(perform: play)
        }
    }
    private func play() {
        guard !shown, !reduceMotion else { return }
        switch entry {
        case .none: break
        case .stagger(let delay): withAnimation(OverlayCurve.ease(0.3).delay(delay)) { shown = true }
        case .back: withAnimation(OverlayCurve.ease(0.45)) { shown = true }
        }
    }
}

/// `.row.flash` after a rename: `row-wash` (.45 s ease-out, the selection colour fading away) and
/// `name-in` (.3 s ease, the new name settling from 3 pt below at 30 % opacity). Plays when `trigger` turns true.
struct RenameFlashMotion: ViewModifier {
    let trigger: Bool
    var wash = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var level: Double = 0
    func body(content: Content) -> some View {
        Group {
            if wash {
                content.background(BeepbarStyle.Tokens.rowSelected.color.opacity(level), in: RoundedRectangle(cornerRadius: ComponentMetrics.row.radius))
            } else {
                content.opacity(1 - 0.7 * level).offset(y: 3 * level)
            }
        }
        .onChange(of: trigger) { _, now in
            guard now, !reduceMotion else { return }
            var instant = Transaction(); instant.disablesAnimations = true
            withTransaction(instant) { level = 1 }
            withAnimation(wash ? .easeOut(duration: 0.45) : OverlayCurve.ease(0.3)) { level = 0 }
        }
    }
}
