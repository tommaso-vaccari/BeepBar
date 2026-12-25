import BeepbarCore
import AppKit
import SwiftUI

// Motion of the overlays (docs/new-ui/design/app.css, section "Movimento": `.dd` menu-in, `.sheet`
// sheet-in/out, `.alert` alert-in/out, `.kbs` kbs-in, `.scrim` fade, `.toast` toast-a/out, `.obw`).
// The mockup keeps a leaving overlay on screen in an intermediate state (`.sh-out`, `.toast.out`)
// and removes it afterwards; `OverlayHost` does the same, so closing is never a cut. Nothing here
// runs while nothing is presented: no timers, no repeating animation.

/// Which mockup surface an overlay is. Each has its own entrance, exit and origin.
nonisolated enum OverlayKind: Equatable {
    /// `.sheet`: sheet-in .34 s ease (translate -100%, clipped unroll), sheet-out .22 s, removed at .18 s ease-in.
    case sheet
    /// `.alert`: alert-in .34 s ease from -240 pt, alert-out .2 s ease-in.
    case alert
    /// `.kbs`: sheet-in .34 s ease, sheet-out .22 s ease-in.
    case keys
    /// `.setw`, `.obw`: pop .22 s ease (scale .97), obout .26 s ease-in (scale .96).
    case window

    var enterDuration: Double {
        switch self {
        case .sheet: 0.34
        case .alert: 0.34
        case .keys: 0.34
        case .window: 0.22
        }
    }

    var exitDuration: Double {
        switch self {
        case .sheet, .keys: 0.22
        case .alert: 0.2
        case .window: 0.26
        }
    }


}

/// Where in the presentation an overlay is.
nonisolated enum OverlayPhase: Equatable { case hidden, entering, shown, leaving }

/// Keeps an overlay mounted through its exit and animates it in and out like the mockup's
/// `.scrim` + `.sheet` / `.alert` / `.kbs`: a fade for the scrim, the kind's own pose for the panel.
///
/// `isPresented` is the truth; the host owns only the time between the truth changing and the
/// panel being gone. A newer change cancels the older one (`generation`), so presenting again
/// mid-exit reverses cleanly and a late timer never removes a panel that came back. With Reduce
/// Motion disables animation; the prototype removal lifetime is preserved.
struct OverlayHost<Panel: View>: View {
    let isPresented: Bool
    var kind: OverlayKind
    /// Distance of the panel's top from the host's top; nil centres it (`.alert`).
    var top: CGFloat?
    var scrim = true
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var dismiss: () -> Void = {}
    @ViewBuilder var panel: () -> Panel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.motionAlertTravel) private var alertTravel
    @State private var phase: OverlayPhase = .hidden
    @State private var panelProgress = 0.0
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
        let visible = shown
        return ZStack(alignment: top == nil ? .center : .top) {
            if scrim {
                SheetScrim()
                    .opacity(reduceMotion || visible ? 1 : 0)
                    .animation(reduceMotion ? nil : (visible ? BeepbarStyle.Motion.scrimIn : BeepbarStyle.Motion.scrimOut), value: visible)
                    .onTapGesture { if phase == .shown { dismiss() } }
            }
            content
                .modifier(OverlayPanelPose(progress: panelProgress, kind: kind, leaving: phase == .leaving, reduceMotion: reduceMotion, alertTravel: alertTravel))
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
                    withTransaction(instant) { phase = .entering; panelProgress = 0 }
                }
                // One run-loop turn at the entry pose, so the first frame is the "from" keyframe.
                Task { @MainActor in
                    guard memory.generation == generation else { return }
                    phase = .shown
                    withAnimation(reduceMotion ? nil : .linear(duration: kind.enterDuration)) { panelProgress = 1 }
                }
            }
        } else if phase != .hidden {
            let duration = kind == .window ? kind.exitDuration : BeepbarStyle.Motion.overlayRemoval
            phase = .leaving
            if !reduceMotion { withAnimation(.linear(duration: kind.exitDuration)) { panelProgress = 0 } }
            Task { @MainActor in
                try? await sleep(.seconds(duration))
                guard memory.generation == generation else { return }
                var instant = Transaction(); instant.disablesAnimations = true
                withTransaction(instant) { phase = .hidden; memory.panel = nil }
            }
        }
    }
}

private struct AlertTravelKey: EnvironmentKey { static let defaultValue: CGFloat = 240 }
extension EnvironmentValues {
    var motionAlertTravel: CGFloat {
        get { self[AlertTravelKey.self] }
        set { self[AlertTravelKey.self] = newValue }
    }
}

/// CSS sheet-in/out translate by their own height; clipping reveals the unrolling edge.
private struct OverlayPanelPose: AnimatableModifier {
    nonisolated var progress: Double
    let kind: OverlayKind
    let leaving: Bool
    let reduceMotion: Bool
    let alertTravel: CGFloat
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let p = reduceMotion ? (progress > 0 ? 1.0 : 0.0) : progress
        let t = leaving ? 1 - p : p
        let curve: BeepbarStyle.Motion.Curve = leaving ? .exit : .ease
        let travel = curve.value(t)
        let shown = leaving ? 1 - travel : travel
        let unroll = kind == .sheet || kind == .keys
        let opacity = unroll
            ? BeepbarStyle.Motion.keyframes(t, leaving ? BeepbarStyle.Motion.Frames.sheetOutOpacity : BeepbarStyle.Motion.Frames.sheetInOpacity, curve: curve)
            : shown
        content
            .opacity(reduceMotion ? p : opacity)
            .scaleEffect(kind == .window && !reduceMotion ? 0.97 + 0.03 * shown : 1, anchor: .topLeading)
            .offset(y: kind == .alert && !reduceMotion ? -alertTravel * (1 - shown) : 0)
            .mask {
                GeometryReader { geometry in
                    let height = geometry.size.height
                    Rectangle().frame(width: geometry.size.width + 120, height: unroll && !reduceMotion ? height * shown + 60 : height + 120)
                        .offset(x: -60, y: unroll && !reduceMotion ? height * (1 - shown) : -60)
                }
            }
            .visualEffect { view, geometry in
                view.offset(y: unroll && !reduceMotion ? -geometry.size.height * (1 - shown) : 0)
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
            // The mockup's `.sheet`/`.kbs` offsets (`top: 60px`, 44) are measured from the window's
            // top edge, not from under the title bar: without this they sat one title bar lower.
            .ignoresSafeArea()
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
            .ignoresSafeArea()
        }
    }
}

// MARK: - Menus, toasts

/// `.dd` `menu-in`: .18 s ease from opacity 0, scale .96, origin at the top leading corner
/// (the top trailing corner for `.cap .dd`). Entry is 180 ms, retained exit 120 ms.
private struct DropdownVisibleKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    fileprivate var dropdownVisible: Bool {
        get { self[DropdownVisibleKey.self] }
        set { self[DropdownVisibleKey.self] = newValue }
    }
}

struct MenuEntrance: ViewModifier {
    var anchor: UnitPoint = .topLeading
    /// `.dd` starts at scale .96; `.vpop` at .94, 6 pt down.
    var scale: CGFloat = 0.96
    var dy: CGFloat = 0
    var duration: Double = 0.18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    @Environment(\.dropdownVisible) private var visible
    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || (entered && visible) ? 1 : 0)
            .scaleEffect(reduceMotion || (entered && visible) ? 1 : scale, anchor: anchor)
            .offset(y: reduceMotion || (entered && visible) ? 0 : dy)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.menuOut, value: visible)
            .onAppear { withAnimation(reduceMotion ? nil : BeepbarStyle.Motion.ease(duration)) { entered = true } }
    }
}

extension View {
    func dropdownVisibility(_ shown: Bool) -> some View { environment(\.dropdownVisible, shown) }
    func menuEntrance(anchor: UnitPoint = .topLeading) -> some View { modifier(MenuEntrance(anchor: anchor)) }
}

/// `.toast` `toast-a`/`toast-b` in (.38 s spring from 64 pt down) and `toast-out`
/// (.2 s ease-in, 64 pt down). Drive it with `isShown` from the owner's state; the owner
/// removes the toast after `OverlayToast.exitDuration`.
struct ToastMotion: ViewModifier {
    var isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || (entered && isShown) ? 1 : 0)
            .offset(y: reduceMotion || (entered && isShown) ? 0 : 64)
            .animation(reduceMotion ? nil : (isShown ? BeepbarStyle.Motion.toastIn : BeepbarStyle.Motion.toastOut), value: isShown)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.toastIn, value: entered)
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
    enum Style { case fadeUp, rise, fadeIn, fadeCSS, flyIn, slide(CGFloat), zoomIn }
    let style: Style
    var delay: Double = 0
    var duration: Double = 0.26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    @State private var progress = 0.0

    func body(content: Content) -> some View {
        let from = pose
        content
            .modifier(AppearOpacity(progress: progress, fly: flies, reduceMotion: reduceMotion, curve: opacityCurve))
            .scaleEffect(entered || reduceMotion || !zooms ? 1 : 0.94)
            .offset(x: entered || reduceMotion ? 0 : from.dx, y: entered || reduceMotion ? 0 : from.dy)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(animation.delay(delay)) { entered = true }
                withAnimation(.linear(duration: duration).delay(delay)) { progress = 1 }
            }
    }

    private var flies: Bool { if case .flyIn = style { return true } else { return false } }
    /// `zoomin`: from scale .94 (the fullscreen slide).
    private var zooms: Bool { if case .zoomIn = style { return true } else { return false } }

    private var pose: (opacity: Double, dx: CGFloat, dy: CGFloat) {
        switch style {
        case .fadeUp: (0, 0, 6)
        case .rise: (0, 0, 8)
        case .fadeIn, .fadeCSS: (0, 0, 0)
        case .flyIn: (0, -56, 0)
        case .slide(let dx): (0, dx, 0)
        case .zoomIn: (0, 0, 0)
        }
    }

    private var opacityCurve: BeepbarStyle.Motion.Curve {
        if case .fadeIn = style { return .easeOut }
        if case .fadeCSS = style { return .css }
        return .ease
    }

    private var animation: Animation {
        switch style {
        case .fadeIn: BeepbarStyle.Motion.Curve.easeOut.animation(duration)
        case .fadeCSS: BeepbarStyle.Motion.Curve.css.animation(duration)
        default: BeepbarStyle.Motion.ease(duration)
        }
    }
}

private struct AppearOpacity: AnimatableModifier {
    nonisolated var progress: Double
    let fly: Bool
    let reduceMotion: Bool
    let curve: BeepbarStyle.Motion.Curve
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        content.opacity(reduceMotion ? 1 : BeepbarStyle.Motion.keyframes(progress, fly ? BeepbarStyle.Motion.Frames.flyOpacity : [(0, 0), (1, 1)], curve: curve))
    }
}

extension View {
    func appearMotion(_ style: AppearMotion.Style, delay: Double = 0, duration: Double = 0.26) -> some View {
        modifier(AppearMotion(style: style, delay: delay, duration: duration))
    }
}

// MARK: - Alerts

extension View {
    /// The mockup's `.alert` (300 pt glass dialog over the scrim, `alert-in` / `alert-out`) in
    /// place of a system `confirmationDialog`: icon, bold title, secondary message, a primary
    /// (optionally destructive) button over «Annulla». Escape and a tap on the scrim cancel.
    /// `cancel` runs for every dismissal that is not the confirmation.
    func overlayAlert(isPresented: Binding<Bool>, title: String, message: String, symbol: String = "exclamationmark.triangle",
                      confirmTitle: String, destructive: Bool = false, cancelFirst: Bool = false, solidConfirm: Bool = false,
                      confirm: @escaping () -> Void, cancel: @escaping () -> Void = {}) -> some View {
        overlay {
            OverlayHost(isPresented: isPresented.wrappedValue, kind: .alert, top: nil,
                        dismiss: { isPresented.wrappedValue = false; cancel() }) {
                ComponentAlert(title: title, message: message) {
                    Group {
                        // The mockup draws its own trash glyph (`.ic.l`, 18 pt) rather than the SF Symbol.
                        if symbol == "trash" { PanelSVGGlyph.trash(size: 18) } else { Image(systemName: symbol).font(.system(size: 18)) }
                    }
                        .foregroundStyle((destructive ? BeepbarStyle.Tokens.badInk : BeepbarStyle.Tokens.secondary).color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background((destructive ? BeepbarStyle.Tokens.badBackground : BeepbarStyle.Tokens.fill).color)
                } actions: {
                    // The mockup's confirmation alerts differ in order: «Non sincronizzare» sits above
                    // «Annulla», the study-data alert puts «Annulla» first.
                    let confirmButton = ComponentButton(title: confirmTitle, kind: solidConfirm ? .solidDestructive : destructive ? .destructive : .primary) {
                        // Before clearing the binding: the caller's closure may read what it points at.
                        confirm()
                        isPresented.wrappedValue = false
                    }.keyboardShortcut(.defaultAction)
                    let cancelButton = ComponentButton(title: tr("Annulla", "Cancel")) {
                        isPresented.wrappedValue = false
                        cancel()
                    }.keyboardShortcut(.cancelAction)
                    if cancelFirst { cancelButton; confirmButton } else { confirmButton; cancelButton }
                }
                .accessibilityAddTraits(.isModal)
            }
            .ignoresSafeArea()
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
    /// Almost every reduction merges empty lists (closed menus publish nothing): skip the append so
    /// those stay trivial however many rows a page has.
    static func reduce(value: inout [DropdownRequest], nextValue: () -> [DropdownRequest]) {
        let next = nextValue()
        if !next.isEmpty { value += next }
    }
}

/// Draws the open dropdown under its trigger with the mockup's `menu-in`, over a transparent layer
/// that closes it on a click elsewhere or Escape. Install once near the root of a window.
struct DropdownHost: ViewModifier {
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(DropdownKey.self) { requests in
            GeometryReader { proxy in
                HeldPresence(isPresented: !requests.isEmpty, exitDuration: 0.12) {
                if let request = requests.last {
                    let rect = proxy[request.anchor]
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { request.close() }
                        Button("", action: request.close).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0)
                        if request.above {
                            ComponentMenu(heading: request.heading, items: request.items, dismiss: request.close)
                                .fixedSize()
                                .modifier(MenuEntrance(anchor: .bottomLeading))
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
                } held: { view, shown in
                    view.environment(\.dropdownVisible, shown).allowsHitTesting(shown)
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
        // The anchor sits on a background that exists only while open, never on the content itself. A
        // writer that returns `[]` while closed still is a preference node: every layout pass of the
        // page combined one per button and row, about 20 ms per arrival on Home in the Time Profiler
        // trace (#529). Not `if isPresented { content.anchorPreference } else { content }`: that
        // changes the trigger's identity on opening and drops its focus and state.
        background {
            if isPresented.wrappedValue {
                Color.clear.allowsHitTesting(false).anchorPreference(key: DropdownKey.self, value: .bounds) { anchor in
                    [DropdownRequest(anchor: anchor, heading: heading, items: items(), trailing: trailing, above: above, close: { isPresented.wrappedValue = false })]
                }
            }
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
        let view = self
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
/// every other menu. `items` is read only while the menu is open: never in `body`. A row carries this
/// modifier and Home redraws often, so building the menu per body evaluation made every redraw pay
/// for every row's menu (a measured multi-second hang). Accessibility therefore gets one cheap action
/// that opens the menu, not one action per item (which needed the items to exist while closed).
/// The `DropdownKey` preference is published only while open, so it stays empty (trivial to reduce) otherwise.
private struct ContextDropdown: ViewModifier {
    var heading: String?
    let items: () -> [ComponentMenu.Item]
    @State private var point: CGPoint?
    func body(content: Content) -> some View {
        content
            .overlay(RightClickCatcher { point = $0 })
            .accessibilityAction(named: Text(tr("Mostra azioni", "Show actions"))) {
                // Near the row's leading edge, the same place a click on it would open it.
                if point == nil { point = CGPoint(x: 24, y: 12) }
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

/// `.obb > .logo.big`: the block entrance `cb-a` (.34 s ease, from opacity 0 and 6 pt below) and a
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
            .offset(y: entered || reduceMotion ? 0 : 6)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(BeepbarStyle.Motion.page) { entered = true }
                withAnimation(BeepbarStyle.Motion.Curve.easeInOut.animation(0.45, delay: 0.32)) { sheen = true }
            }
    }
}

/// `.obw` `pop` on entry (.34 s ease from scale .97) of the window's content.
struct WindowPopEntrance: ViewModifier {
    var settings = false
    var leaving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || (entered && !leaving) ? 1 : 0)
            .visualEffect { [reduceMotion, leaving, entered, settings] view, geometry in
                view.scaleEffect(reduceMotion ? 1 : (leaving ? 0.96 : (entered ? 1 : 0.97)),
                    anchor: settings ? UnitPoint(x: -40 / max(1, geometry.size.width), y: 1 + 60 / max(1, geometry.size.height)) : .center)
            }
            .animation(reduceMotion ? nil : (leaving ? (settings ? BeepbarStyle.Motion.easeIn(0.14) : BeepbarStyle.Motion.Curve.easeIn.animation(0.26)) : BeepbarStyle.Motion.ease(settings ? 0.22 : 0.34)), value: leaving)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(settings ? 0.22 : 0.34), value: entered)
            .onAppear { entered = true }
    }
}

/// `.win.hello` / `.win.hello .side`: once onboarding ends the window is given a short welcome, `winin`
/// (.45 s ease, from opacity 0 and scale .97) and the sidebar's `rise` (.4 s ease after .1 s, from 8 pt
/// below). `hello` is read when the shell is built, so a shell rebuilt later (a language switch) does
/// not replay it. Reduce Motion (`animation: none`) shows the window as it is.
struct WindowHello: ViewModifier {
    enum Part { case window, sidebar }
    let part: Part
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered: Bool
    init(hello: Bool, part: Part) { self.part = part; _entered = State(initialValue: !hello) }
    func body(content: Content) -> some View {
        content
            .opacity(entered || reduceMotion ? 1 : 0)
            .scaleEffect(part == .window && !entered && !reduceMotion ? 0.97 : 1)
            .offset(y: part == .sidebar && !entered && !reduceMotion ? 8 : 0)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(part == .window ? 0.45 : 0.4, delay: part == .window ? 0 : 0.1), value: entered)
            .onAppear { entered = true }
    }
}

extension View {
    func windowHello(_ hello: Bool, part: WindowHello.Part) -> some View { modifier(WindowHello(hello: hello, part: part)) }
    func logoEntrance(cornerRadius: CGFloat = 18) -> some View { modifier(LogoEntrance(cornerRadius: cornerRadius)) }
    func windowPopEntrance(leaving: Bool = false, settings: Bool = false) -> some View { modifier(WindowPopEntrance(settings: settings, leaving: leaving)) }
}

// MARK: - News: a resolved card leaves

/// `rcout` reaches opacity 0 / scale .97 at 30%; the final card's `rcfade` takes the
/// entire 340 ms. Geometry stays with the current adaptive grid; the prototype's flex
/// collapse is not implemented here.
private struct ResolveCardExitPose: AnimatableModifier {
    nonisolated var progress: Double
    let last: Bool
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        content
            .opacity(last ? 1 - BeepbarStyle.Motion.Curve.ease.value(progress) : BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.resolveOutOpacity))
            .scaleEffect(last ? 1 - 0.03 * BeepbarStyle.Motion.Curve.ease.value(progress) : BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.resolveOutScale))
    }
}

/// `.rc.out`: `rcout .34s .1s var(--ease) forwards` (a pause of .1 s, then the fade and shrink), with
/// `pointer-events: none`. The caller keeps the card mounted for `ResolveCardExit.lifetime` after it
/// leaves the data (the mockup's `leaveR`), then drops its grid cell. Reduce Motion (`animation: none`) is handled by the caller not holding the card.
struct ResolveCardExit: ViewModifier {
    let leaving: Bool
    var last = false
    /// `.1 s` delay + `.34 s` run: when the held card may be removed.
    static let lifetime = BeepbarStyle.Motion.resolveOutDelay + BeepbarStyle.Motion.resolveOutDuration
    func body(content: Content) -> some View {
        content
            .modifier(ResolveCardExitPose(progress: leaving ? 1 : 0, last: last))
            .animation(leaving ? .linear(duration: BeepbarStyle.Motion.resolveOutDuration).delay(BeepbarStyle.Motion.resolveOutDelay) : nil, value: leaving)
            .allowsHitTesting(!leaving)
    }
}

// MARK: - Presence that outlives its state

/// Keeps `content` mounted for `exitDuration` after `isPresented` turns false, handing the builder
/// the last content it produced and `shown == false` so it can play its exit. The mockup does this
/// with an `.out` class set by `logic.js` before removal (`.toast.out`, `.ql.out`).
/// `token` changing while presented replays the entrance (a new toast replacing the previous one).
struct HeldPresence<Content: View, Held: View>: View {
    let isPresented: Bool
    var exitDuration: Double
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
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
                    try? await sleep(.seconds(exitDuration))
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
            .modifier(QuickLookPose(progress: visible ? 1 : 0, leaving: !shown, origin: origin, reduceMotion: reduceMotion))
            .animation(reduceMotion ? nil : .linear(duration: shown ? 0.32 : 0.16), value: visible)
            .onAppear { entered = true }
    }
}

private struct QuickLookPose: AnimatableModifier {
    nonisolated var progress: Double
    let leaving: Bool
    let origin: UnitPoint
    let reduceMotion: Bool
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let t = leaving ? 1 - progress : progress
        let curve: BeepbarStyle.Motion.Curve = leaving ? .exit : .ease
        let opacity = BeepbarStyle.Motion.keyframes(t, leaving ? [(0, 1), (1, 0)] : BeepbarStyle.Motion.Frames.quickLookOpacity, curve: curve)
        let scale = leaving ? 1 - 0.6 * curve.value(t) : 0.3 + 0.7 * curve.value(t)
        content.opacity(reduceMotion ? 1 : opacity).scaleEffect(reduceMotion ? 1 : scale, anchor: origin)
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
                withAnimation(BeepbarStyle.Motion.spring(duration).delay(delay)) { shown = true }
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
                withAnimation(BeepbarStyle.Motion.ease(duration).delay(delay)) { progress = 1 }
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
                withAnimation(BeepbarStyle.Motion.Curve.easeOut.animation(1.1, delay: delay)) { rung = true }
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
            content.modifier(RowBackPose(progress: shown || reduceMotion ? 1 : 0))
                .onAppear(perform: play)
        }
    }
    private func play() {
        guard !shown, !reduceMotion else { return }
        switch entry {
        case .none: break
        case .stagger(let delay): withAnimation(BeepbarStyle.Motion.ease(0.3).delay(delay)) { shown = true }
        case .back: withAnimation(.linear(duration: 0.45)) { shown = true }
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
            withAnimation(wash ? BeepbarStyle.Motion.Curve.easeOut.animation(0.45) : BeepbarStyle.Motion.ease(0.3)) { level = 0 }
        }
    }
}
