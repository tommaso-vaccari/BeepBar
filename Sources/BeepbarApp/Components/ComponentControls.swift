import AppKit
import BeepbarCore
import SwiftUI

/// The component-only colours missing from the original token set. Existing tokens stay intact.
nonisolated enum ComponentTokens {
    static let clear = ColorToken(light: .black(0), dark: .black(0))
    static let white = ColorToken(light: .white(1), dark: .white(1))
    static let checkInk = ColorToken(light: .white(1), dark: RGBA(hex: 0x06210f))
    static let toggleThumb = ColorToken(light: .white(1), dark: RGBA(hex: 0x1c1c1e))
    static let viewSelected = ColorToken(light: .white(1), dark: .white(0.2))
    /// `.seg button.on`: `--surface-2` in light (it follows the palette), white 18% in dark.
    static var segmentSelected: ColorToken { ColorToken(light: BeepbarStyle.Tokens.surface2.light, dark: .white(0.18)) }
    /// `--glass-menu` of the palette in use (read each time: see `BeepbarStyle.Tokens`).
    static var glassMenu: ColorToken { BeepbarStyle.Tokens.glassMenu }
    static let videoMenu = ColorToken(light: RGBA(36,36,44,0.86), dark: RGBA(36,36,44,0.86))
    static let videoBar = ColorToken(light: RGBA(42,42,52,0.525), dark: RGBA(42,42,52,0.525))
    static let videoIconHover = ColorToken(light: .white(0.16), dark: .white(0.16))
    static let videoChip = ColorToken(light: .white(0.12), dark: .white(0.12))
    static let videoChipHover = ColorToken(light: .white(0.22), dark: .white(0.22))
    static let videoDone = ColorToken(light: RGBA(hex: 0x30a46c, alpha: 0.34), dark: RGBA(hex: 0x3dd68c, alpha: 0.34))
    static let coverButton = ColorToken(light: .white(0.94), dark: .white(0.94))
    static let coverGhost = ColorToken(light: .white(0.16), dark: .white(0.16))
    static let coverInk = ColorToken(light: RGBA(hex: 0x1d1d1f), dark: RGBA(hex: 0x1d1d1f))
    /// `.cta`: `--surface-2` in light (it follows the palette), white 10% in dark.
    static var cta: ColorToken { ColorToken(light: BeepbarStyle.Tokens.surface2.light, dark: .white(0.1)) }
    static let markHover = ColorToken(light: RGBA(hex: 0x30a46c, alpha: 0.26), dark: RGBA(hex: 0x3dd68c, alpha: 0.26))
    static let coverShade = [RGBA(10,8,30,0.86), RGBA(10,8,30,0.55), RGBA(10,8,30,0.1)]
    static let brand = [RGBA(hex: 0x6b9bf5), RGBA(hex: 0x2b4fc7), RGBA(hex: 0x5a3fd1)]
    static let avatarTop = RGBA(hex: 0x5b6372)
    static let avatarBottom = RGBA(hex: 0x2a2f3a)
    static let brandShadow = ColorToken(light: RGBA(43,79,199,0.7), dark: RGBA(43,79,199,0.7))
    static let nextCardTop = ColorToken(light: RGBA(60,60,72,0.55), dark: RGBA(60,60,72,0.55))
    static let nextCardBottom = ColorToken(light: RGBA(24,24,32,0.5), dark: RGBA(24,24,32,0.5))
    /// .mac.dark .cta has greater specificity than .cta:hover, so dark hover keeps its fill.
    static var ctaHover: ColorToken { ColorToken(light: BeepbarStyle.Tokens.field.light, dark: cta.dark) }
}

/// Whether the last input was the keyboard, i.e. CSS `:focus-visible`: a click or the sheet's initial
/// focus never draws the ring, Tab and arrow navigation do. The monitor only records a flag (no state
/// is touched from AppKit); the ring reads it when focus moves, which always follows the key event.
final class KeyboardModality: @unchecked Sendable {
    static let shared = KeyboardModality()
    private let lock = NSLock()
    private var keyboard = false
    private var monitor: Any?
    var isKeyboard: Bool { lock.lock(); defer { lock.unlock() }; return keyboard }
    @MainActor func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                   handler: Self.makeHandler(for: self))
    }

    /// WARNING (#30, #241, #793): AppKit runs this on every key press and click. Keep it `nonisolated`:
    /// a closure written inside `start()` would inherit the main actor and carry the runtime executor
    /// check that crashed the app after a wake from sleep. No `@MainActor` and no `assumeIsolated` in it.
    /// Guards: `ExecutorCheckGuardTests` (source) and `scripts/checks/check-executor-checks.sh` (binary).
    nonisolated static func makeHandler(for modality: KeyboardModality) -> @Sendable (NSEvent) -> NSEvent? {
        { event in
            modality.lock.lock(); modality.keyboard = event.type == .keyDown; modality.lock.unlock()
            return event
        }
    }
}

/// CSS keyboard focus is an outset 3 pt ring, never a change to the control's layout. The system's own
/// focus ring is switched off: the mockup has no native blue outline, only this one, and only for the keyboard.
private struct ComponentFocus: ViewModifier {
    let radius: CGFloat
    @FocusState private var focused: Bool
    @State private var visible = false
    func body(content: Content) -> some View {
        content.focusEffectDisabled().focused($focused).overlay {
            if focused && visible {
                RoundedRectangle(cornerRadius: radius + ComponentMetrics.focusInset)
                    .stroke(BeepbarStyle.Tokens.focus.color, lineWidth: ComponentMetrics.focusWidth)
                    .padding(-ComponentMetrics.focusInset).allowsHitTesting(false)
            }
        }
        .onAppear { KeyboardModality.shared.start() }
        .onChange(of: focused) { _, now in visible = now && KeyboardModality.shared.isKeyboard }
    }
}

extension View {
    func componentFocus(_ radius: CGFloat) -> some View { modifier(ComponentFocus(radius: radius)) }
}

/// Press feedback shared by plain controls, respecting accessibility's Reduce Motion setting.
struct ComponentPressStyle: ButtonStyle {
    var scale: CGFloat = ComponentInteraction.buttonScale
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        // Final CSS control rule: .97; checkbox .86 and compact quick play .92 are scoped exceptions.
        configuration.label.scaleEffect(ComponentInteraction.scale(pressed: configuration.isPressed, enabled: enabled, reduceMotion: reduceMotion, amount: (scale == 0.86 || scale == 0.92) ? scale : 0.97))
            // 80 ms soft Bézier press / 300 ms release; checkbox uses its 60/200 ms spring curve.
            .motionAnimation(reduceMotion ? nil : (configuration.isPressed ? (scale == 0.86 ? BeepbarStyle.Motion.checkboxPress : BeepbarStyle.Motion.press) : (scale == 0.86 ? BeepbarStyle.Motion.spring(0.2) : BeepbarStyle.Motion.release)), value: configuration.isPressed)
    }
}

/// A labelled .btn with an explicit 6 pt icon gap (Label's system gap is different).
struct ComponentButton: View {
    let title: String
    var systemImage: String? = nil
    var kind: BeepbarButtonStyle.Kind = .regular
    var large = false
    var action: () -> Void = {}
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.button.gap) {
                if let systemImage {
                    if systemImage == "checkmark" { CheckmarkShape().stroke(style: StrokeStyle(lineWidth: 2.8 / 24 * 14, lineCap: .round, lineJoin: .round)).frame(width: 14, height: 14) }
                    else { Image(systemName: systemImage).frame(width: 14, height: 14).bookmarkDrop(systemImage == "bookmark.fill") }
                }
                // Chrome sits 13 pt label glyphs ~1.5 pt higher in the same box than SwiftUI (fitted on the onboarding boards).
                Text(title).offset(y: OnboardingMetrics.choiceTitleNudge)
            }
        }.buttonStyle(BeepbarButtonStyle(kind: kind, large: large))
    }
}

/// .seg/.seg.sl: content-sized choices; pages must explicitly opt in to stretching.
struct ComponentSegment: View {
    /// The default follows flex:none; sharing the policy with frame prevents gallery-only fixes.
    enum Sizing {
        case content, fill
        var maxWidth: CGFloat? { self == .fill ? .infinity : nil }
    }
    var sizing: Sizing = .content
    struct Item: Identifiable {
        let id: String
        let title: String
        var count: Int? = nil
        /// .bdg.w: the «Da risolvere» count is amber with dark ink, not the blue .bdg.n.
        var warning = false
    }
    let items: [Item]
    @Binding var selection: String
    @Environment(\.colorScheme) private var scheme
    @Namespace private var cursor
    var body: some View {
        HStack(spacing: ComponentMetrics.segment.gap) {
            ForEach(items) { item in
                Button { selection = item.id } label: {
                    HStack(spacing: ComponentMetrics.segmentItem.gap) {
                        Text(item.title)
                        if let count = item.count {
                            Text("\(count)").font(.system(size: ComponentMetrics.segBadge.font, weight: .semibold))
                                .padding(.horizontal, ComponentMetrics.segBadge.horizontal)
                                .frame(minWidth: ComponentMetrics.segBadge.width, minHeight: ComponentMetrics.segBadge.height)
                                .background((item.warning ? BeepbarStyle.Tokens.warn : BeepbarStyle.Tokens.new).color, in: Capsule())
                                .foregroundStyle(item.warning ? ShellMetrics.badgeWarningInk.color : scheme == .dark ? ShellMetrics.badgeNewInkDark.color : .white)
                        }
                    }
                    .font(.system(size: ComponentMetrics.segmentItem.font, weight: selection == item.id ? .semibold : .medium))
                    .foregroundStyle((selection == item.id ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                    .padding(.horizontal, ComponentMetrics.segmentItem.horizontal)
                    .frame(maxWidth: sizing.maxWidth).frame(height: ComponentMetrics.segmentItem.height)
                    .background {
                        if selection == item.id {
                            RoundedRectangle(cornerRadius: ComponentMetrics.segmentItem.radius)
                                .fill(ComponentTokens.segmentSelected.color)
                                .shadow(color: .black.opacity(0.16), radius: 2, y: 0.5)
                                .motionSelection(in: cursor)
                        }
                    }
                }.buttonStyle(ComponentPressStyle()).componentFocus(ComponentMetrics.segmentItem.radius)
                    .accessibilityAddTraits(selection == item.id ? .isSelected : [])
            }
        }
        .padding(ComponentMetrics.segment.padding)
        .background(BeepbarStyle.Tokens.fill2.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.segment.radius))
        // One spring transaction moves the pill and interpolates its labels, including rapid reversals.
        .motionAnimation(BeepbarStyle.Motion.selection, value: selection)
    }
}

/// .tabs/.tab: settings choices, each with a 20 pt symbol above its label.
struct ComponentTabs: View {
    struct Item: Identifiable { let id: String; let title: String; let symbol: String }
    let items: [Item]
    @Binding var selection: String
    @Namespace private var cursor
    var body: some View {
        HStack(spacing: ComponentMetrics.tabs.gap) {
            ForEach(items) { item in
                ComponentTab(item: item, selected: selection == item.id, cursor: cursor) { selection = item.id }
            }
        }.padding(ComponentMetrics.tabs.padding).contentShape(RoundedRectangle(cornerRadius: ComponentMetrics.tabs.radius))
            .motionAnimation(BeepbarStyle.Motion.selection, value: selection)
    }
}

private struct ComponentTab: View {
    let item: ComponentTabs.Item
    let selected: Bool
    let cursor: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: ComponentMetrics.tab.gap) {
                if let layers = ProtoGlyph.layers(for: item.symbol) { PanelSVGGlyph(layers, size: 20) }
                else { Image(systemName: item.symbol).font(.system(size: 20)).frame(width: 20, height: 20) }
                // The 3h Settings tab «Sincronizzazione» is wider than the fixed tab in semibold
                // (it was cut to «Sincronizzazio…»): shrink a little rather than truncate.
                Text(item.title).font(.system(size: ComponentMetrics.tab.font, weight: selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.frame(width: ComponentMetrics.tab.width, height: ComponentMetrics.tab.height)
                .foregroundStyle((selected ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                .background {
                    RoundedRectangle(cornerRadius: ComponentMetrics.tab.radius)
                        .fill(BeepbarStyle.Tokens.fill.color)
                        .opacity(hovering && !selected ? 1 : 0)
                        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
                    if selected {
                        RoundedRectangle(cornerRadius: ComponentMetrics.tab.radius)
                            .fill(BeepbarStyle.Tokens.selectionStrong.color)
                            .motionSelection(in: cursor)
                    }
                }
        }.buttonStyle(ComponentPressStyle()).onHover { hovering = $0 }
            .componentFocus(ComponentMetrics.tab.radius).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// .tg: the graphite switch; the action is a binding write supplied by its caller.
struct ComponentToggle: View {
    let label: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @GestureState private var pressing = false
    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule().fill((isOn ? BeepbarStyle.Tokens.accent : BeepbarStyle.Tokens.fill2).color)
                .motionAnimation(BeepbarStyle.Motion.toggleFill, value: isOn)
                .overlay(Capsule().strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
                .overlay(alignment: .topLeading) {
                    Capsule().fill(isOn ? ComponentTokens.toggleThumb.color : .white)
                        .frame(width: pressing && enabled ? ComponentMetrics.togglePressedWidth : ComponentMetrics.thumb.width, height: ComponentMetrics.thumb.height)
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .motionAnimation(BeepbarStyle.Motion.toggleStretch, value: pressing)
                        .offset(x: ComponentMetrics.thumb.left + (isOn ? (pressing && enabled ? ComponentMetrics.togglePressedTravel : ComponentMetrics.toggleTravel) : 0), y: ComponentMetrics.thumb.top)
                        .motionAnimation(BeepbarStyle.Motion.toggle, value: isOn)
                        .motionAnimation(BeepbarStyle.Motion.toggleStretch, value: pressing)
                }.frame(width: ComponentMetrics.toggle.width, height: ComponentMetrics.toggle.height)
        }.buttonStyle(.plain).componentFocus(ComponentMetrics.toggle.radius)
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressing) { _, state, _ in state = true })
            .accessibilityAddTraits(.isToggle)
            .accessibilityLabel(label).accessibilityValue(isOn ? tr("Attivo", "On") : tr("Spento", "Off"))
    }
}

/// .radio is a display primitive inside a .choice; the parent owns the focus and action.
struct ComponentRadio: View {
    var selected: Bool
    var body: some View {
        Circle().strokeBorder((selected ? BeepbarStyle.Tokens.accent : BeepbarStyle.Tokens.tertiary).color, lineWidth: selected ? 5 : 1.5)
            .frame(width: ComponentMetrics.radio.width, height: ComponentMetrics.radio.height)
            .motionAnimation(BeepbarStyle.Motion.radio, value: selected).accessibilityHidden(true)
    }
}

/// .pop is a compact popup trigger, distinct from the glass .dd menu it may present.
struct ComponentPopup: View {
    let title: String
    var action: () -> Void = {}
    var body: some View {
        Button(action: action) { ComponentPopupLabel(title: title) }
            .buttonStyle(ComponentPressStyle()).componentFocus(ComponentMetrics.popup.radius)
    }
}

/// The `.pop` chevron pair: the prototype's 24-unit SVG (`m8.5 9.5 3.5-3.5 3.5 3.5M8.5 14.5l3.5 3.5 3.5-3.5`, stroke 2) drawn at 12 pt.
private struct PopupChevrons: Shape {
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        path.move(to: pt(8.5, 9.5)); path.addLine(to: pt(12, 6)); path.addLine(to: pt(15.5, 9.5))
        path.move(to: pt(8.5, 14.5)); path.addLine(to: pt(12, 18)); path.addLine(to: pt(15.5, 14.5))
        return path
    }
}

/// The look of `.pop`: value, up/down chevrons, 24 pt capsule-ish control. Shared by the plain
/// trigger and `ComponentPopupMenu`, so both are checked by the same `.pop` parity assertions.
struct ComponentPopupLabel: View {
    let title: String
    var body: some View {
        HStack(spacing: ComponentMetrics.popup.gap) {
            Text(title)
            PopupChevrons().stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)).frame(width: 12, height: 12)
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color).accessibilityHidden(true)
        }.font(.system(size: ComponentMetrics.popup.font)).foregroundStyle(BeepbarStyle.Tokens.label.color)
            .padding(ComponentMetrics.popupPadding).frame(height: ComponentMetrics.popup.height)
            .background(BeepbarStyle.Tokens.surface2.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.popup.radius))
            .hairlineRing(cornerRadius: ComponentMetrics.popup.radius)
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }
}

/// `.pop` that actually chooses: an in-window dropdown (ComponentDropdown) opened from the `.pop` look. Settings uses it for
/// every value with a short list of choices (language, frequency, audio mode).
struct ComponentPopupMenu<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }
    let label: String
    let options: [Option]
    @Binding var selection: Value
    @State private var open = false
    var body: some View {
        ComponentDropdown(items: {
            options.map { option in
                ComponentMenu.Item(id: "\(option.value)", title: option.title, checked: option.value == selection) { selection = option.value }
            }
        }) {
            ComponentPopupLabel(title: options.first { $0.value == selection }?.title ?? "")
        }.fixedSize().componentFocus(ComponentMetrics.popup.radius).accessibilityLabel(label)
    }
}

/// The look of `.fld` / `.ren` for a plain TextField living inside a larger composition
/// (rename rows, sheets): replaces `.roundedBorder`, which is a native control the mockup lacks.
private struct ComponentFieldChrome: ViewModifier {
    var renaming = false
    var fillsWidth = false
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        let radius: CGFloat = renaming ? 6 : ComponentMetrics.field.radius
        content.textFieldStyle(.plain)
            .font(.system(size: 13)).foregroundStyle(BeepbarStyle.Tokens.label.color)
            .padding(.horizontal, renaming ? 8 : ComponentMetrics.field.horizontal)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            .frame(height: renaming ? 24 : ComponentMetrics.field.height)
            .background((renaming ? BeepbarStyle.Tokens.surface2 : BeepbarStyle.Tokens.field).color,
                        in: RoundedRectangle(cornerRadius: radius))
            .hairlineRing(cornerRadius: radius)
            .focused($focused)
            .overlay { FieldFocusRing(radius: radius, active: focused || renaming) }
    }
}

/// `.ren, .fld:focus { animation: ring-in .24s var(--ease) }`: the focus ring closes in on the field, from a
/// 10 pt spread that is fully transparent to the resting 3 pt one (the end of `box-shadow: 0 0 0 3px var(--focus)`).
/// It plays when the ring appears; leaving focus removes it at once, as the CSS does. Reduce Motion
/// (`animation: none`) shows the final ring.
private struct FieldFocusRing: View {
    let radius: CGFloat
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 = the first keyframe, 1 = the resting ring.
    @State private var progress = 1.0
    var body: some View {
        let spread = 10 - 7 * progress
        RoundedRectangle(cornerRadius: radius + (spread - 3) / 2)
            .stroke(BeepbarStyle.Tokens.focus.color, lineWidth: active ? spread : 0)
            .padding(-spread / 2)
            .opacity(progress)
            .allowsHitTesting(false)
            .onAppear { if active { play() } }
            .onChange(of: active) { _, now in if now { play() } else { progress = 1 } }
    }
    private func play() {
        guard !reduceMotion else { progress = 1; return }
        var instant = Transaction(); instant.disablesAnimations = true
        withTransaction(instant) { progress = 0 }
        Task { @MainActor in withAnimation(BeepbarStyle.Motion.ease(0.24)) { progress = 1 } }
    }
}

extension View {
    /// Apply to a `TextField` to give it the mockup's `.fld` (or `.ren`) look.
    func componentFieldStyle(renaming: Bool = false, fillsWidth: Bool = false) -> some View {
        modifier(ComponentFieldChrome(renaming: renaming, fillsWidth: fillsWidth))
    }
}

/// .fld and .ren: editable values; focus is local and never changes global app language.
struct ComponentField: View {
    let label: String
    @Binding var text: String
    var renaming = false
    var fillsWidth = false
    var body: some View {
        TextField(label, text: $text)
            .accessibilityIdentifier("component-field-input")
            .componentFieldStyle(renaming: renaming, fillsWidth: fillsWidth)
    }
}

/// The busy ring (`.tb-sync`): a 1.6 pt ring with a gap on the right, turning once a second.
/// Replaces the native `ProgressView` spinner. It only animates while it is on screen, and holds
/// still under Reduce Motion, so nothing runs at rest.
struct ComponentSpinner: View {
    var size: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false
    var body: some View {
        Circle().trim(from: 0, to: 0.75)
            .stroke(style: StrokeStyle(lineWidth: max(1.6, size / 8), lineCap: .butt))
            .rotationEffect(.degrees(reduceMotion ? 0 : (turning ? 360 : 0)))
            .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .frame(width: size, height: size)
            .task(id: reduceMotion) {
                // A live accessibility change cancels the spin, not only its next appearance.
                var instant = Transaction(); instant.disablesAnimations = true
                withTransaction(instant) { turning = false }
                guard !reduceMotion else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turning = true }
            }
            .accessibilityLabel(tr("Caricamento", "Loading"))
    }
}

/// `.lnk` as a button style, for links that sit inside a native `Button` label (a chevron next
/// to the title): medium 13 pt in the "new" ink, underlined only while hovered.
struct ComponentLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ComponentLinkBody(configuration: configuration)
    }
}

private struct ComponentLinkBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(BeepbarStyle.Tokens.newInk.color)
            .underline(hovering).opacity(enabled ? 1 : ComponentInteraction.disabledOpacity)
            .onHover { hovering = $0 }
            .componentFocus(2)
    }
}

/// Page-level .srch.cap: its 200 pt capsule is independent of the shell toolbar implementation.
struct ComponentSearch: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: ComponentMetrics.search.gap) {
            Image(systemName: "magnifyingglass").frame(width: 16, height: 16)
            TextField(tr("Cerca", "Search"), text: $text).textFieldStyle(.plain)
        }.font(.system(size: 13)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .padding(.horizontal, ComponentMetrics.search.horizontal)
            .frame(width: ComponentMetrics.search.width, height: ComponentMetrics.capsule.height)
            .componentGlass(ComponentMetrics.capsule.radius).componentFocus(ComponentMetrics.capsule.radius)
    }
}

/// .lnk: an inline action that underlines only while hovered.
struct ComponentLink: View {
    let title: String
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) { Text(title).underline(hovering).font(.system(size: 13, weight: .medium)) }
            .buttonStyle(.plain).foregroundStyle(BeepbarStyle.Tokens.newInk.color)
            .onHover { hovering = $0 }.componentFocus(2)
    }
}

/// Dialog and video overrides are scoped to component containers, never app-global state.
private struct ComponentFullWidthKey: EnvironmentKey { static let defaultValue = false }
private struct ComponentVideoKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var componentFullWidthButtons: Bool {
        get { self[ComponentFullWidthKey.self] }
        set { self[ComponentFullWidthKey.self] = newValue }
    }
    var componentVideoControls: Bool {
        get { self[ComponentVideoKey.self] }
        set { self[ComponentVideoKey.self] = newValue }
    }
}
