import AppKit
import SwiftUI

// The semantic tokens of the new visual system (docs/new-ui/spec.md section 2). Values are copied
// from `.mac` / `.mac.dark` in docs/new-ui/design/app.css; views use these names and never write a
// literal colour, size or radius of their own (issue #336).

/// One sRGB colour with alpha, kept as plain numbers so tests can read the value a token resolves
/// to without going through AppKit, and so light and dark are explicit side by side.
nonisolated struct RGBA: Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    /// 0...255 channel values, as written in the CSS source.
    init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
        self.red = red / 255
        self.green = green / 255
        self.blue = blue / 255
        self.alpha = alpha
    }

    /// `0xRRGGBB` with an optional alpha.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 255), Double((hex >> 8) & 255), Double(hex & 255), alpha)
    }

    static func black(_ alpha: Double) -> RGBA { RGBA(0, 0, 0, alpha) }
    static func white(_ alpha: Double) -> RGBA { RGBA(255, 255, 255, alpha) }

    /// `self` painted over an opaque `base` (source-over), opaque result.
    func over(_ base: RGBA) -> RGBA {
        RGBA(red * 255 * alpha + base.red * 255 * (1 - alpha), green * 255 * alpha + base.green * 255 * (1 - alpha),
             blue * 255 * alpha + base.blue * 255 * (1 - alpha))
    }

    func with(alpha: Double) -> RGBA {
        var copy = self
        copy.alpha = alpha
        return copy
    }

    /// `color-mix(in srgb, self p%, other)`: used by the mockup for the folder glyph.
    func mixed(_ fraction: Double, with other: RGBA) -> RGBA {
        var mixed = RGBA(0, 0, 0, 1)
        mixed.red = red * fraction + other.red * (1 - fraction)
        mixed.green = green * fraction + other.green * (1 - fraction)
        mixed.blue = blue * fraction + other.blue * (1 - fraction)
        mixed.alpha = alpha * fraction + other.alpha * (1 - fraction)
        return mixed
    }

    /// The prototype's `shade(hex, k)`: each channel scaled by `1 - k`.
    func shaded(_ amount: Double) -> RGBA {
        var copy = self
        copy.red = (red * 255 * (1 - amount)).rounded() / 255
        copy.green = (green * 255 * (1 - amount)).rounded() / 255
        copy.blue = (blue * 255 * (1 - amount)).rounded() / 255
        return copy
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

/// A semantic colour with its light and dark value. `color` follows the appearance of the view it
/// is drawn in (including a forced `.preferredColorScheme`), so a view never branches on the
/// scheme itself.
nonisolated struct ColorToken: Equatable, Sendable {
    let light: RGBA
    let dark: RGBA
    /// Values used while System Settings > Accessibility > Display > Increase Contrast is on; nil
    /// keeps the normal value. Only the tokens that fall short of 4.5:1 (text) or 3:1 (glyphs and
    /// borders) on the window surface have one (see `ContrastTests`).
    let increasedLight: RGBA?
    let increasedDark: RGBA?
    /// Opaque values used while Reduce Transparency is on: the translucent material composited over
    /// the window's own opaque base (`material`), so the tone is the same and nothing shows through.
    let opaqueLight: RGBA?
    let opaqueDark: RGBA?

    init(light: RGBA, dark: RGBA, increasedLight: RGBA? = nil, increasedDark: RGBA? = nil,
         opaqueLight: RGBA? = nil, opaqueDark: RGBA? = nil) {
        self.light = light
        self.dark = dark
        self.increasedLight = increasedLight
        self.increasedDark = increasedDark
        self.opaqueLight = opaqueLight
        self.opaqueDark = opaqueDark
    }

    /// The window colour without its transparency: what a Reduce Transparency window is painted with.
    static let opaqueWindowLight = RGBA(246, 246, 250)
    static let opaqueWindowDark = RGBA(22, 22, 30)

    /// A translucent material whose opaque twin is itself composited over the opaque window.
    static func material(light: RGBA, dark: RGBA) -> ColorToken {
        ColorToken(light: light, dark: dark,
                   opaqueLight: light.over(opaqueWindowLight), opaqueDark: dark.over(opaqueWindowDark))
    }

    func value(for scheme: ColorScheme) -> RGBA { scheme == .dark ? dark : light }

    /// The value for an appearance with or without Increase Contrast: the pure rule the dynamic
    /// colours below apply, kept apart so tests can check it without AppKit.
    func value(dark isDark: Bool, increasedContrast: Bool, reduceTransparency: Bool = false) -> RGBA {
        let base: RGBA
        if isDark { base = (increasedContrast ? increasedDark : nil) ?? dark }
        else { base = (increasedContrast ? increasedLight : nil) ?? light }
        guard reduceTransparency, let opaque = isDark ? opaqueDark : opaqueLight else { return base }
        return opaque
    }

    private func resolved(_ appearance: NSAppearance) -> NSColor {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return value(dark: isDark, increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
                     reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency).nsColor
    }

    /// The same dynamic colour for AppKit (`NSTextField.textColor`, placeholders).
    var dynamicNSColor: NSColor {
        let token = self
        return NSColor(name: nil) { token.resolved($0) }
    }

    var color: Color {
        let token = self
        return Color(nsColor: NSColor(name: nil) { token.resolved($0) })
    }
}

extension BeepbarStyle {
    /// Semantic colours. Selection is graphite and never the course colour; blue (`new`) means
    /// new; green/amber/red mean state and always come with a word (see `ProgressStatus`).
    nonisolated enum Tokens {
        // Text
        static let label = ColorToken(light: .black(0.88), dark: .white(0.93))
        static let secondary = ColorToken(light: .black(0.6), dark: .white(0.66), increasedLight: .black(0.75), increasedDark: .white(0.82))
        static let tertiary = ColorToken(light: .black(0.4), dark: .white(0.4), increasedLight: .black(0.62), increasedDark: .white(0.68))
        // Lines, fills and selection
        static let hair = ColorToken(light: .black(0.09), dark: .white(0.1), increasedLight: .black(0.45), increasedDark: .white(0.36))
        static let fill = ColorToken(light: .black(0.045), dark: .white(0.06))
        static let fill2 = ColorToken(light: .black(0.08), dark: .white(0.1))
        static let selection = ColorToken(light: .black(0.075), dark: .white(0.1))
        static let selectionStrong = ColorToken(light: .black(0.11), dark: .white(0.15))
        // Primary buttons and focus
        static let accent = ColorToken(light: RGBA(hex: 0x1d1d1f), dark: RGBA(hex: 0xf2f2f7))
        static let onAccent = ColorToken(light: .white(1), dark: RGBA(hex: 0x141416))
        static let focus = ColorToken(light: RGBA(10, 122, 255, 0.55), dark: RGBA(59, 155, 255, 0.7))
        // New (blue)
        static let new = ColorToken(light: RGBA(hex: 0x0a7aff), dark: RGBA(hex: 0x3b9bff))
        static let newInk = ColorToken(light: RGBA(hex: 0x0059c7), dark: RGBA(hex: 0x8cc4ff))
        static let newBackground = ColorToken(light: RGBA(10, 122, 255, 0.11), dark: RGBA(59, 155, 255, 0.2))
        // Good state (green)
        static let ok = ColorToken(light: RGBA(hex: 0x30a46c), dark: RGBA(hex: 0x3dd68c))
        static let okInk = ColorToken(light: RGBA(hex: 0x12703c), dark: RGBA(hex: 0x5ad49a))
        static let okBackground = ColorToken(light: RGBA(48, 164, 108, 0.14), dark: RGBA(61, 214, 140, 0.16))
        // Attention (amber)
        static let warn = ColorToken(light: RGBA(hex: 0xf2a10d), dark: RGBA(hex: 0xffb224))
        static let warnInk = ColorToken(light: RGBA(hex: 0x8a4b00), dark: RGBA(hex: 0xffc252))
        static let warnBackground = ColorToken(light: RGBA(242, 161, 13, 0.17), dark: RGBA(255, 178, 36, 0.16))
        // Error (red)
        static let bad = ColorToken(light: RGBA(hex: 0xe5484d), dark: RGBA(hex: 0xff6369))
        static let badInk = ColorToken(light: RGBA(hex: 0xb3261e), dark: RGBA(hex: 0xff8a8f))
        static let badBackground = ColorToken(light: RGBA(229, 72, 77, 0.11), dark: RGBA(255, 99, 105, 0.16))
        // Window and content surfaces
        static let window = ColorToken.material(light: RGBA(246, 246, 250, 0.72), dark: RGBA(22, 22, 30, 0.74))
        /// `.lg`'s glass fill (a gradient in the mockup, white .66 to .44 in light, (86,86,104,.5)
        /// to (44,44,56,.44) in dark), as one tint: the system glass draws its own light.
        static let panel = ColorToken.material(light: .white(0.55), dark: RGBA(65, 65, 80, 0.47))
        /// `--glass`'s two stops, top and bottom (the panel's actual fill; `panel` is their midpoint).
        static let glassStart = ColorToken.material(light: .white(0.66), dark: RGBA(86, 86, 104, 0.5))
        static let glassEnd = ColorToken.material(light: .white(0.44), dark: RGBA(44, 44, 56, 0.44))
        /// `--spec` (the glass's top highlight) and `--spec-2` (its edge lines).
        static let spec = ColorToken(light: .white(0.96), dark: .white(0.24))
        static let spec2 = ColorToken(light: .white(0.42), dark: .white(0.07))
        static let surface = ColorToken.material(light: .white(0.62), dark: .white(0.05))
        static let surface2 = ColorToken.material(light: .white(1), dark: .white(0.08))
        static let field = ColorToken.material(light: .white(0.9), dark: .white(0.08))
        // Rows (`--row-h`, `--row-s`), glass rim and sheet scrim
        static let rowHover = ColorToken(light: RGBA(hex: 0xeeeef2), dark: RGBA(hex: 0x33333b))
        static let rowSelected = ColorToken(light: RGBA(hex: 0xe3e3e9), dark: RGBA(hex: 0x3d3d46))
        static let rim = ColorToken(light: .black(0.1), dark: .black(0.55))
        static let scrim = ColorToken(light: RGBA(18, 20, 40, 0.18), dark: .black(0.3))
        /// `--drop`: the shadow under floating glass, as colour only (radius and offset below).
        static let drop = ColorToken(light: RGBA(30, 32, 80, 0.32), dark: .black(0.6))
    }

    /// The type scale: SF system font. 13 is the body size; 10, 10.5 and 26 are isolated cases
    /// (a tiny label, the course badge, the onboarding title).
    nonisolated enum TypeSize {
        static let micro: CGFloat = 10
        static let badge: CGFloat = 10.5
        static let caption: CGFloat = 11
        static let small: CGFloat = 12
        static let body: CGFloat = 13
        static let headline: CGFloat = 15
        static let title3: CGFloat = 17
        static let title: CGFloat = 22
        static let hero: CGFloat = 26
        static let scale: [CGFloat] = [micro, badge, caption, small, body, headline, title3, title, hero]
    }

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Course resizing tokens. CSS parity: `.win` is 1280 pt and `.srch` is 200 pt;
    /// the 120 pt search is the native compact variant agreed on 4 Dec 2026 (#339), absent in CSS.
    nonisolated enum CourseLayout {
        /// The board's 1280 pt is the first specified full layout. Below it, reserve toolbar
        /// room by dropping «Organizza»'s title and narrowing search; the 960 pt minimum must
        /// keep search visible. Using the board width avoids guessing an unverified fit point.
        static let fullToolbarMinimumWidth: CGFloat = 1280
        static let searchWidth: CGFloat = 200
        static let compactSearchWidth: CGFloat = 120
    }

    /// Radii used by the mockup, from the 6 pt control to the 18 pt window and sheet.
    nonisolated enum Radius {
        static let tiny: CGFloat = 5   // course badge, key caps
        static let control: CGFloat = 6
        static let row: CGFloat = 8
        static let tile: CGFloat = 10
        static let card: CGFloat = 12
        static let course: CGFloat = 14
        static let pill: CGFloat = 16
        static let sheet: CGFloat = 18
        static let scale: [CGFloat] = [control, row, tile, card, course, pill, sheet]
    }

    /// 4 pt grid: `space(3)` is 12 pt.
    nonisolated static func space(_ steps: CGFloat) -> CGFloat { steps * 4 }

    /// Hairline separators are half a point in the mockup.
    static let hairline: CGFloat = 0.5

    /// One motion vocabulary for pages, controls and overlays (#335). The four curves are
    /// derived from app.css; physical springs preserve velocity when interactions are interrupted.
    /// Nothing repeats: these tokens describe discrete changes only.
    nonisolated enum Motion {
        static let pageDuration = 0.34
        static let windowResizeDuration = 0.3
        static let reducedDuration = 0.12
        static let spring = spring(0.38)
        static let springSoft = springSoft(0.34)
        static let ease = ease(0.25)
        static let easeIn = easeIn(0.2)
        /// Pointer contact follows app.css (150 ms); departure lingers softly for 250 ms.
        static let hover = ease(0.15)
        static func hover(_ entering: Bool) -> Animation {
            entering ? hover : .easeInOut(duration: 0.25)
        }
        /// A quiet, velocity-preserving spring shared by every moving selection indicator.
        /// The prototype specifies 340 ms; damping 0.84 keeps overshoot barely perceptible.
        static let selection = springSoft
        /// Switch travel follows app.css's 320 ms thumb; fill and stretch have separate channels.
        static let toggle = springSoft(0.32)
        static let toggleFill = ease(0.25)
        static let toggleStretch = ease(0.18)
        /// Radio selection settles without changing its resting ring or colour.
        static let radio = spring(0.26)
        static let control = ease(0.2)
        /// app.css active contact is 80 ms ease-out; release settles over a 320 ms spring.
        static let press = Animation.easeOut(duration: 0.08)
        static let release = spring(0.32)
        static let page = ease(pageDuration)
        static let progress = ease(0.45)
        static let reduced = ease(reducedDuration)

        /// `--ease`: content arrives without overshooting its layout.
        static func ease(_ duration: Double, delay: Double = 0) -> Animation {
            Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: duration).delay(delay)
        }
        /// `--ease-in`: an outgoing surface accelerates away.
        static func easeIn(_ duration: Double) -> Animation {
            Animation.timingCurve(0.4, 0, 1, 1, duration: duration)
        }
        /// Physical equivalent of `--spring`: discrete confirmations, with continuous retargeting.
        static func spring(_ duration: Double, delay: Double = 0) -> Animation {
            Animation.spring(duration: duration, bounce: 0.18).delay(delay)
        }
        /// Physical equivalent of `--spring-soft`: retain velocity across rapid selection changes.
        static func springSoft(_ duration: Double) -> Animation {
            Animation.spring(response: duration, dampingFraction: 0.84, blendDuration: 0)
        }
    }
}

// MARK: Entrances (the mockup's `bb-in`, `bb-pop`, `page-a`, `fade-up`)

private struct ShellPageBornKey: EnvironmentKey { static let defaultValue: Date? = nil }

extension EnvironmentValues {
    /// When the page now on screen was created. Staggered entrances play only for views that appear
    /// within `EntranceModifier.pageWindow` of it, so a `LazyVStack` row scrolled into view later
    /// does not replay the page's entrance.
    fileprivate var shellPageBorn: Date? {
        get { self[ShellPageBornKey.self] }
        set { self[ShellPageBornKey.self] = newValue }
    }
}

/// Stamps the page's creation time into the environment; applied inside the detail's `.id`, so a
/// page switch resets it.
struct ShellPageBirth: ViewModifier {
    @State private var born = Date()
    func body(content: Content) -> some View { content.environment(\.shellPageBorn, born) }
}

/// An element entering with the mockup's `animation: … both`: invisible until `delay`, then it fades
/// in while moving from `offset` and/or scaling from `scale`. Plays once when the view first
/// appears; with Reduce Motion (the CSS drops every animation) it simply shows.
///
/// `pageOnly` limits it to views appearing as part of a fresh page (see `ShellPageBornKey`); without
/// it the view animates on every first appearance, which is what an inserted row wants.
struct EntranceModifier: ViewModifier {
    var delay: Double = 0
    var duration: Double = 0.3
    var offset: CGSize = CGSize(width: 0, height: 6)
    var scale: CGFloat = 1
    var spring = false
    var pageOnly = true
    static let pageWindow: TimeInterval = 0.8

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shellPageBorn) private var born

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : scale)
            .offset(x: shown || reduceMotion ? 0 : offset.width, y: shown || reduceMotion ? 0 : offset.height)
            .onAppear {
                guard !shown else { return }
                let fresh = !pageOnly || born.map { Date().timeIntervalSince($0) < Self.pageWindow } ?? true
                if reduceMotion || !fresh {
                    shown = true
                } else {
                    withAnimation(spring ? BeepbarStyle.Motion.spring(duration, delay: delay) : BeepbarStyle.Motion.ease(duration, delay: delay)) { shown = true }
                }
            }
    }
}

/// Replays a short entrance every time `token` changes (the course page's `nv0`/`nv1`, which
/// alternate so the animation restarts even when one course replaces another).
struct ReplayEntranceModifier<Token: Hashable>: ViewModifier {
    let token: Token
    var delay: Double = 0
    var duration: Double = 0.34
    var offset: CGFloat = 6
    var scale: CGFloat = 1
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : scale, anchor: .top)
            .offset(y: shown || reduceMotion ? 0 : offset)
            .task(id: token) { await replay() }
    }

    @MainActor private func replay() async {
        guard !reduceMotion else { shown = true; return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { shown = false }
        await Task.yield()
        guard !Task.isCancelled else { return }
        withAnimation(BeepbarStyle.Motion.ease(duration, delay: delay)) { shown = true }
    }
}

/// `bb-wipe`: reveals the content from its left edge, `.6 s var(--ease)` after `delay` (the course
/// cards' histogram). Plays once on first appearance of a fresh page; Reduce Motion shows it whole.
struct WipeEntranceModifier: ViewModifier {
    var delay: Double
    var duration: Double = 0.6
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shellPageBorn) private var born

    func body(content: Content) -> some View {
        content
            .mask {
                GeometryReader { proxy in
                    Rectangle().frame(width: revealed ? proxy.size.width : 0).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .onAppear {
                guard !revealed else { return }
                let fresh = born.map { Date().timeIntervalSince($0) < EntranceModifier.pageWindow } ?? true
                if reduceMotion || !fresh { revealed = true }
                else { withAnimation(BeepbarStyle.Motion.ease(duration, delay: delay)) { revealed = true } }
            }
    }
}

extension View {
    /// `bb-wipe` after `delay` seconds; nil leaves the view as it is.
    @ViewBuilder func wipeEntrance(delay: Double?) -> some View {
        if let delay { modifier(WipeEntranceModifier(delay: delay)) } else { self }
    }
    /// `bb-in`: rises 6 pt while fading in, `.3 s var(--ease)`, `index` steps of 25 ms apart (Home's rows).
    func pageEntrance(index: Int = 0, step: Double = 0.025, base: Double = 0, duration: Double = 0.3) -> some View {
        modifier(EntranceModifier(delay: base + Double(min(index, 8)) * step, duration: duration))
    }
    /// `bb-pop`: scales up from .4 with the spring, `.36 s`, as the sidebar and card badges do.
    func popEntrance(delay: Double = 0, duration: Double = 0.36, pageOnly: Bool = false) -> some View {
        modifier(EntranceModifier(delay: delay, duration: duration, offset: .zero, scale: 0.4, spring: true, pageOnly: pageOnly))
    }
    /// The course page's `page-a`: 6 pt rise and fade, replayed whenever the course changes.
    func courseEntrance<Token: Hashable>(token: Token, delay: Double = 0) -> some View {
        modifier(ReplayEntranceModifier(token: token, delay: delay))
    }
}


extension AnyTransition {
    /// `row-out` / `row-back`: a row that leaves fades and shrinks to 97 % while its height closes
    /// (`.24 s cubic-bezier(.4,0,.2,1)`); one that comes back (Annulla) fades in.
    static var rowOut: AnyTransition { .asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 0.97))) }
}

extension Animation {
    /// `row-out`'s curve, `cubic-bezier(.4,0,.2,1)` over `.24 s`.
    static let rowOut = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.24)
}


/// `.btn.donebtn.just { animation: donepulse .42s var(--spring), halo .6s ease-out }`: when `done`
/// turns true the button pulses to 106 % and a green halo spreads 10 pt and fades. It plays only
/// for a change seen on screen, never for a lesson that is already done when the page opens.
struct DonePulseModifier: ViewModifier {
    let done: Bool
    @State private var pulses = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Phase { var scale = 1.0; var halo = 1.0 }

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: Phase(), trigger: pulses) { view, phase in
                view
                    .scaleEffect(phase.scale)
                    .background {
                        Capsule()
                            .strokeBorder(BeepbarStyle.Tokens.ok.color.opacity(0.45 * (1 - phase.halo)), lineWidth: 1 + 9 * phase.halo)
                            .padding(-10 * phase.halo)
                            .allowsHitTesting(false)
                    }
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    CubicKeyframe(1.06, duration: 0.17)
                    SpringKeyframe(1.0, duration: 0.25, spring: .init(duration: 0.3, bounce: 0.3))
                }
                KeyframeTrack(\.halo) {
                    LinearKeyframe(0.0, duration: 0.001)
                    CubicKeyframe(1.0, duration: 0.6)
                }
            }
            .onChange(of: done) { _, now in if now && !reduceMotion { pulses += 1 } }
    }
}


/// `bb-settle`: the sync glyph turns in from -180 degrees while fading in, `.45 s var(--ease)`.
struct SettleEntranceModifier: ViewModifier {
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(settled || reduceMotion ? 0 : -180))
            .opacity(settled || reduceMotion ? 1 : 0)
            .onAppear { if !settled { withAnimation(BeepbarStyle.Motion.ease(0.45)) { settled = true } } }
    }
}


/// Accessibility is applied at the animation site as well as window roots, so standalone
/// components and the isolated harness behave the same. No observer, task or timer is needed.
private struct AccessibleMotion<Value: Equatable>: ViewModifier {
    let animation: Animation?
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

/// Keep the indicator alive geometrically across selection changes, without insertion/removal
/// fades. Each control owns its namespace; Reduce Motion bypasses geometry interpolation entirely.
private struct MotionSelection: ViewModifier {
    let namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.matchedGeometryEffect(id: "selection", in: namespace)
                .transition(.identity)
        }
    }
}

/// Stops explicit animation transactions from crossing into a reduced-motion window.
private struct ReducedMotionPolicy: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.transaction {
            if reduceMotion { $0.animation = nil; $0.disablesAnimations = true }
        }
    }
}

extension View {
    /// A discrete value change, animated only while the accessibility setting allows it.
    func motionAnimation<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
        modifier(AccessibleMotion(animation: animation, value: value))
    }

    /// One sliding highlight per control; keep namespace ownership above the selectable items.
    func motionSelection(in namespace: Namespace.ID) -> some View {
        modifier(MotionSelection(namespace: namespace))
    }

    /// Apply to a window root to cover explicit `withAnimation` in its descendants too.
    func respectReducedMotion() -> some View { modifier(ReducedMotionPolicy()) }
}


/// A finite confirmation pulse. Two `withAnimation` writes in the same turn can coalesce
/// straight back to the resting value; keyframes retain both halves without a delayed task.
private struct ConfirmationPulse: ViewModifier {
    let active: Bool
    let amount: Double
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: 1.0, trigger: count) { view, scale in
                view.scaleEffect(reduceMotion ? 1 : scale)
            } keyframes: { _ in
                CubicKeyframe(amount, duration: 0.18)
                SpringKeyframe(1, duration: 0.28, spring: .init(duration: 0.36, bounce: 0.18))
            }
            .onChange(of: active) { _, value in
                if value && !reduceMotion { count += 1 }
            }
    }
}

extension View {
    /// A one-shot response to a confirmation observed on screen; existing state never pulses.
    func confirmationPulse(_ active: Bool, amount: Double) -> some View {
        modifier(ConfirmationPulse(active: active, amount: amount))
    }
}

/// The handoff's 9b strike is sized by Text's visible bounds, including an ellipsized title.
/// Its lifecycle follows the retained row, so Undo cancels the sweep without a delayed callback.
struct LessonStrikeModifier: ViewModifier {
    let completing: Bool
    var order = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(completing ? 0.62 : 1)
            .overlay {
                if !reduceMotion {
                    Capsule().fill(BeepbarStyle.Tokens.secondary.color)
                        .frame(height: 1.5).offset(y: 2.5)
                        .scaleEffect(x: completing ? 1 : 0, anchor: .leading)
                }
            }
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.3).delay(completing ? 0.15 + Double(min(order, 5)) * 0.07 : 0), value: completing)
    }
}

/// A presentation-only buffer for Home/Watchlist's strike→hold→close sequence (#335).
/// Writes still happen immediately through the existing owner. Only confirmed done IDs retain
/// a departing row; search, logout and failed writes cannot masquerade as completion. Undo
/// invalidates the finite task before it can remove a restored row. Nothing runs at rest.
@MainActor final class LessonCompletionPresentation<Row: Identifiable & Equatable>: ObservableObject where Row.ID == String {
    struct Entry: Identifiable, Equatable {
        var id: String { row.id }
        var row: Row
        var completing = false
        var order = 0
        var closed = false
    }
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var groups: [String: [Entry]] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    @Published private(set) var activeRows: [Row] = []
    private(set) var activeIDs: [String] = []
    private var latestRows: [Row] = []
    private var latestCompleted: Set<String> = []
    private var rowLimit: Int?
    private var group: (Row) -> String = { _ in "" }

    func update(_ rows: [Row], completed: Set<String>, reduceMotion: Bool, limit: Int? = nil, group: @escaping (Row) -> String = { _ in "" }) {
        self.group = group
        latestRows = rows; latestCompleted = completed; rowLimit = limit
        let live = rows.filter { !completed.contains($0.id) }
        let ids = Set(live.map(\.id))
        var next = live.map { Entry(row: $0) }
        var cascade = 0
        for (index, old) in entries.enumerated() {
            guard !ids.contains(old.id), completed.contains(old.id) else {
                tasks.removeValue(forKey: old.id)?.cancel()
                continue
            }
            var retained = old
            if !old.completing { retained.completing = true; retained.order = min(cascade, 5); cascade += 1 }
            next.insert(retained, at: min(index, next.count))
            if tasks[old.id] == nil {
                let id = old.id, delay = Double(retained.order) * 0.07
                tasks[id] = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .seconds(reduceMotion ? 0 : 0.65 + delay))
                        guard !Task.isCancelled, let self else { return }
                        withAnimation(reduceMotion ? .linear(duration: 0.15) : BeepbarStyle.Motion.ease(0.32)) {
                            if let i = self.entries.firstIndex(where: { $0.id == id }) { self.entries[i].closed = true }
                            self.regroup()
                        }
                        try await Task.sleep(for: .seconds(reduceMotion ? 0.15 : 0.35))
                        guard !Task.isCancelled else { return }
                        self.entries.removeAll { $0.id == id }
                        self.tasks[id] = nil
                        self.update(self.latestRows, completed: self.latestCompleted, reduceMotion: reduceMotion, limit: self.rowLimit, group: self.group)
                    } catch { /* Undo/navigation invalidated this presentation, never its saved data. */ }
                }
            }
        }
        entries = limit.map { Array(next.prefix($0)) } ?? next
        regroup()
    }

    private func regroup() {
        groups = Dictionary(grouping: entries, by: { group($0.row) })
        activeRows = entries.filter { !$0.completing }.map(\.row)
        activeIDs = activeRows.map(\.id)
    }

    func cancel() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll(); entries.removeAll(); groups.removeAll(); activeRows.removeAll(); activeIDs.removeAll(); latestRows.removeAll(); latestCompleted.removeAll()
    }
}

/// Explicit height closure preserves the row until 1000 ms, without delaying its saved state.
struct LessonCompletionFrame: ViewModifier {
    let completing: Bool
    let closed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .frame(height: closed && !reduceMotion ? 0 : ComponentMetrics.row.height)
            .opacity(closed ? 0 : 1)
            .scaleEffect(closed && !reduceMotion ? 0.96 : 1)
            .clipped()
            .allowsHitTesting(!completing)
            // Undo before the removal re-opens the row (it is not inside a `withAnimation`).
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.32), value: closed)
    }
}
