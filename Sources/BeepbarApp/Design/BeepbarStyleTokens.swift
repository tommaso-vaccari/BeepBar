import AppKit
import SwiftUI
import os

// The semantic tokens of the new visual system (docs/new-ui/spec.md section 2). Values are copied
// from `.mac` / `.mac.dark` in docs/new-ui/design/app.css; views use these names and never write a
// literal colour, size or radius of their own (issue #336).

/// Increase Contrast and Reduce Transparency, read once and refreshed when System Settings changes
/// them. Every dynamic colour asked `NSWorkspace` for both on each resolution (hundreds per window
/// build). A colour already resolved keeps its value until AppKit asks again, as before; AppKit
/// re-resolves dynamic colours when the display options change, and the notification below updates
/// the cache first (the observer is registered at the first read, before any resolution uses it).
nonisolated enum AccessibilityDisplayOptions {
    struct Values: Sendable { var increasedContrast: Bool; var reduceTransparency: Bool }
    private static let box = OSAllocatedUnfairLock<Values?>(initialState: nil)
    /// Registered once, for the life of the process (the token is deliberately dropped).
    private static let registered: Bool = {
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: nil) { _ in
            box.withLock { $0 = nil }
        }
        return true
    }()

    static var current: Values {
        if let cached = box.withLock({ $0 }) { return cached }
        _ = registered
        let fresh = Values(increasedContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
                           reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        box.withLock { $0 = fresh }
        return fresh
    }
}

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

    /// This translucent colour such that, drawn over `background` saturated by `amount`, it gives
    /// what saturating by `amount` after drawing it over `background` gives (CSS `saturate`).
    /// A channel the saturation pushes out of range is kept by raising the alpha instead: clamping
    /// it would dull the colour, as a saturation of the finished picture does not.
    func saturated(_ amount: Double, over background: RGBA) -> RGBA {
        func saturate(_ colour: RGBA) -> [Double] {
            let luminance = 0.2126 * colour.red + 0.7152 * colour.green + 0.0722 * colour.blue
            return [colour.red, colour.green, colour.blue].map { luminance + amount * ($0 - luminance) }
        }
        let under = saturate(background).map { min(1, max(0, $0)) }
        let offsets = zip(saturate(self), under).map { $0 - $1 }
        // How much further than the channel's room the colour wants to go.
        let excess = zip(offsets, under).map { offset, base in
            offset > 0 ? offset / max(1 - base, 0.001) : -offset / max(base, 0.001)
        }.max() ?? 1
        let stretch = min(max(1, excess), alpha > 0 ? 1 / alpha : 1)
        let channels = zip(offsets, under).map { min(1, max(0, $1 + $0 / stretch)) }
        var result = self
        result.red = channels[0]; result.green = channels[1]; result.blue = channels[2]
        result.alpha = alpha * stretch
        return result
    }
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
        material(light: light, dark: dark, baseLight: opaqueWindowLight, baseDark: opaqueWindowDark)
    }

    /// The same over a palette's own opaque window colour (each palette has its own).
    static func material(light: RGBA, dark: RGBA, baseLight: RGBA, baseDark: RGBA) -> ColorToken {
        ColorToken(light: light, dark: dark, opaqueLight: light.over(baseLight), opaqueDark: dark.over(baseDark))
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
        let options = AccessibilityDisplayOptions.current
        return value(dark: isDark, increasedContrast: options.increasedContrast, reduceTransparency: options.reduceTransparency).nsColor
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
    /// Semantic colours of the palette in use (`PaletteRuntime`). The accent (selection, primary buttons)
    /// is the palette's ink and never the course colour; blue (`new`) means new; green/amber/red mean
    /// state and always come with a word (see `ProgressStatus`).
    ///
    /// Every property reads the live palette each time, so a view that is rebuilt after a palette
    /// change picks up the new colours. Never keep a token in a `static let` or a stored property that
    /// outlives a palette change (it would show the old palette); `PaletteController` rebuilds the
    /// views, it cannot reach a cached value.
    nonisolated enum Tokens {
        private static var t: PaletteTokens { PaletteRuntime.current.tokens }
        // Text
        static var label: ColorToken { t.label }
        static var secondary: ColorToken { t.secondary }
        static var tertiary: ColorToken { t.tertiary }
        // Lines, fills and selection
        static var hair: ColorToken { t.hair }
        static var fill: ColorToken { t.fill }
        static var fill2: ColorToken { t.fill2 }
        static var selection: ColorToken { t.selection }
        static var selectionStrong: ColorToken { t.selectionStrong }
        // Primary buttons and focus
        static var accent: ColorToken { t.accent }
        static var onAccent: ColorToken { t.onAccent }
        static var focus: ColorToken { t.focus }
        // New (blue)
        static var new: ColorToken { t.new }
        static var newInk: ColorToken { t.newInk }
        static var newBackground: ColorToken { t.newBackground }
        // Good state (green)
        static var ok: ColorToken { t.ok }
        static var okInk: ColorToken { t.okInk }
        static var okBackground: ColorToken { t.okBackground }
        // Attention (amber)
        static var warn: ColorToken { t.warn }
        static var warnInk: ColorToken { t.warnInk }
        static var warnBackground: ColorToken { t.warnBackground }
        // Error (red)
        static var bad: ColorToken { t.bad }
        static var badInk: ColorToken { t.badInk }
        static var badBackground: ColorToken { t.badBackground }
        // Window and content surfaces
        static var window: ColorToken { t.window }
        /// `.lg`'s glass fill (a gradient in the mockup), as one tint (the midpoint of its two stops):
        /// the system glass draws its own light.
        static var panel: ColorToken { t.panel }
        /// `--glass`'s two stops, top and bottom (the panel's actual fill; `panel` is their midpoint).
        static var glassStart: ColorToken { t.glassStart }
        static var glassEnd: ColorToken { t.glassEnd }
        /// `--spec` (the glass's top highlight) and `--spec-2` (its edge lines).
        static var spec: ColorToken { t.spec }
        static var spec2: ColorToken { t.spec2 }
        static var surface: ColorToken { t.surface }
        static var surface2: ColorToken { t.surface2 }
        static var field: ColorToken { t.field }
        /// `--glass-menu`: menus, the menu panel and popovers.
        static var glassMenu: ColorToken { t.glassMenu }
        /// `--mbar`: the tint of the desktop's menu bar in the mockup (used by the Aspetto previews).
        static var menuBar: ColorToken { t.menuBar }
        // Rows (`--row-h`, `--row-s`: the same in every palette), glass rim and sheet scrim
        static let rowHover = ColorToken(light: RGBA(hex: 0xeeeef2), dark: RGBA(hex: 0x33333b))
        static let rowSelected = ColorToken(light: RGBA(hex: 0xe3e3e9), dark: RGBA(hex: 0x3d3d46))
        static var rim: ColorToken { t.rim }
        static var scrim: ColorToken { t.scrim }
        /// `--drop`: the shadow under floating glass, as colour only (radius and offset below).
        static var drop: ColorToken { t.drop }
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

    /// Authoritative motion table: app.css (7 December), including its final overrides.
    /// CSS's "spring" names are cubic Beziers, never physical SwiftUI springs.
    nonisolated enum Motion {
        enum Curve {
            case ease, exit, spring, soft, slide, toggle, css, easeIn, easeOut, easeInOut, organize, rowExit
            var points: (Double, Double, Double, Double) {
                switch self {
                case .ease: (0.2, 0.8, 0.2, 1)
                case .exit: (0.4, 0, 1, 1)
                case .spring: (0.34, 1.56, 0.64, 1)
                case .soft: (0.3, 1.3, 0.5, 1)
                case .slide: (0.3, 1.25, 0.5, 1)
                case .toggle: (0.3, 1.35, 0.5, 1)
                case .css: (0.25, 0.1, 0.25, 1)
                case .easeIn: (0.42, 0, 1, 1)
                case .easeOut: (0, 0, 0.58, 1)
                case .easeInOut: (0.42, 0, 0.58, 1)
                case .organize: (0.45, 0, 0.2, 1)
                case .rowExit: (0.4, 0, 0.2, 1)
                }
            }
            var mediaTimingFunction: CAMediaTimingFunction {
                let (x1, y1, x2, y2) = points
                return CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2))
            }
            func animation(_ duration: Double, delay: Double = 0) -> Animation {
                let (x1, y1, x2, y2) = points
                return .timingCurve(x1, y1, x2, y2, duration: duration).delay(delay)
            }
            /// CSS easing is applied separately between each pair of keyframes.
            func value(_ x: Double) -> Double {
                if x <= 0 { return 0 }; if x >= 1 { return 1 }
                let (x1, y1, x2, y2) = points
                func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
                    let u = 1 - t
                    return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
                }
                var low = 0.0, high = 1.0
                for _ in 0..<32 {
                    let t = (low + high) / 2
                    if bezier(t, x1, x2) < x { low = t } else { high = t }
                }
                return bezier((low + high) / 2, y1, y2)
            }
        }
        static func keyframes(_ progress: Double, _ frames: [(Double, Double)], curve: Curve = .ease) -> Double {
            guard let first = frames.first, let last = frames.last else { return 0 }
            if progress <= first.0 { return first.1 }; if progress >= last.0 { return last.1 }
            for i in 1..<frames.count where progress <= frames[i].0 {
                let a = frames[i - 1], b = frames[i]
                return a.1 + (b.1 - a.1) * curve.value((progress - a.0) / (b.0 - a.0))
            }
            return last.1
        }
        enum Frames {
            static let sheetInOpacity = [(0.0, 0.0), (0.25, 1.0), (1.0, 1.0)]
            static let sheetOutOpacity = [(0.0, 1.0), (0.75, 1.0), (1.0, 0.0)]
            static let checkbox = [(0.0, 1.0), (0.14, 0.88), (0.55, 1.1), (1.0, 1.0)]
            static let donePulse = [(0.0, 1.0), (0.4, 1.06), (1.0, 1.0)]
            static let iconPop = [(0.0, 1.0), (0.4, 1.18), (1.0, 1.0)]
            static let rowDoneHeight = [(0.0, 40.0), (0.55, 22.0), (1.0, 0.0)]
            static let rowDoneOpacity = [(0.0, 1.0), (0.55, 0.0), (1.0, 0.0)]
            static let rowDoneScale = [(0.0, 1.0), (0.55, 0.97), (1.0, 0.96)]
            static let rowOutHeight = [(0.0, 40.0), (0.45, 40.0), (1.0, 0.0)]
            static let rowOutOpacity = [(0.0, 1.0), (0.45, 0.0), (1.0, 0.0)]
            static let rowOutScale = [(0.0, 1.0), (0.45, 0.97), (1.0, 0.97)]
            static let rowBack = [(0.0, 0.0), (0.5, 1.0), (1.0, 1.0)]
            static let rowBackWash = [(0.0, 1.0), (0.5, 1.0), (1.0, 0.0)]
            static let skeleton = [(0.0, 1.0), (0.5, 0.45), (1.0, 1.0)]
            /// `bb-breathe`: `50%{opacity:.35}`, 1.4 s `ease-in-out` per segment.
            static let breathe = [(0.0, 1.0), (0.5, 0.35), (1.0, 1.0)]
            /// `rcout`: opacity/scale reach their end at 30%, the card then collapses (`rcfade`: no collapse).
            static let resolveOutOpacity = [(0.0, 1.0), (0.3, 0.0), (1.0, 0.0)]
            static let resolveOutScale = [(0.0, 1.0), (0.3, 0.97), (1.0, 0.97)]
            static let quickLookOpacity = [(0.0, 0.0), (0.35, 1.0), (1.0, 1.0)]
            static let flyOpacity = [(0.0, 0.0), (0.6, 1.0), (1.0, 1.0)]
        }
        static let pageDuration = 0.34
        static let windowResizeDuration = 0.3
        static let reducedDuration = 0.0
        static let reduced = Animation.linear(duration: 0)
        static let blockStagger = 0.07
        static let rowStagger = 0.035
        static let rowStart = 0.11
        static let sheetIn = ease(0.34)
        static let sheetOut = easeIn(0.22)
        static let alertOut = easeIn(0.2)
        static let overlayRemoval = 0.18 // prototype shut(), before sheet-out finishes
        static let scrimIn = Curve.easeOut.animation(0.22)
        static let scrimOut = Curve.easeIn.animation(0.18)
        static let toastIn = spring(0.38)
        static let toastOut = easeIn(0.2)
        static let menuIn = ease(0.18)
        static let menuOut = easeIn(0.12)
        static let panelIn = ease(0.28)
        static let panelOut = Curve.easeIn.animation(0.14)
        static let panelInDuration = 0.28
        static let panelOutDuration = 0.14
        static let iconFillDuration = 0.32
        static let iconPopDuration = 0.5
        static let spring = spring(0.38)
        static let springSoft = springSoft(0.34)
        static let ease = Curve.css.animation(0.25)
        static let easeIn = easeIn(0.2)
        static let hover = Curve.css.animation(0.2)
        static func hover(_ entering: Bool) -> Animation { hover }
        static let rowHover = Curve.css.animation(0.12)
        static let selection = Curve.slide.animation(0.35)
        static let toggle = Curve.toggle.animation(0.32)
        static let toggleFill = Curve.css.animation(0.25)
        static let toggleStretch = ease(0.18)
        static let radio = spring(0.26)
        static let control = Curve.css.animation(0.2)
        static let press = springSoft(0.08)
        static let release = springSoft(0.3)
        static let checkboxPress = spring(0.06)
        static let page = ease(pageDuration)
        static let progress = ease(0.45)
        static let rolling = ease(0.3)
        static let skeletonDuration = 1.4
        static let breatheDuration = 1.4
        /// `.rc.out`: `rcout .34s .1s var(--ease) forwards`.
        static let resolveOutDuration = 0.34
        static let resolveOutDelay = 0.1
        /// `.pn-bar i`: `pn-bar .7s var(--ease)`.
        static let panelBarDuration = 0.7
        static let skeletonHalf = Curve.easeInOut.animation(0.7)
        static let organizeFill = Curve.organize.animation(1.6)
        static let selectionBarIn = spring(0.4)
        static let selectionBarOut = easeIn(0.22)
        static let rowOut = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.24)
        static func ease(_ duration: Double, delay: Double = 0) -> Animation { Curve.ease.animation(duration, delay: delay) }
        static func easeIn(_ duration: Double) -> Animation { Curve.exit.animation(duration) }
        static func spring(_ duration: Double, delay: Double = 0) -> Animation { Curve.spring.animation(duration, delay: delay) }
        static func springSoft(_ duration: Double) -> Animation { Curve.soft.animation(duration) }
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
    var duration: Double = 0.34
    var offset: CGSize = CGSize(width: 0, height: 6)
    var scale: CGFloat = 1
    var spring = false
    var pageOnly = true
    static let pageWindow: TimeInterval = 1.5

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
                if reduceMotion || !fresh || HomeProbe.omits(.entrance) {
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
    @ViewBuilder func pageEntrance(index: Int = 0, step: Double = 0.035, base: Double = 0.11, duration: Double = 0.34) -> some View {
        if index < 6 { modifier(EntranceModifier(delay: base + Double(index) * step, duration: duration)) } else { self }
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
    static var rowOut: AnyTransition {
        .asymmetric(insertion: .modifier(active: RowBackPose(progress: 0), identity: RowBackPose(progress: 1)).animation(.linear(duration: 0.45)),
                    removal: .modifier(active: RowExitPose(progress: 1), identity: RowExitPose(progress: 0)).animation(.linear(duration: 0.24)))
    }
}

extension Animation {
    /// `row-out`'s curve, `cubic-bezier(.4,0,.2,1)` over `.24 s`.
    static let rowOut = BeepbarStyle.Motion.rowOut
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
            .keyframeAnimator(initialValue: Phase(), trigger: pulses) { [reduceMotion] view, phase in
                view
                    .scaleEffect(reduceMotion ? 1 : BeepbarStyle.Motion.keyframes(phase.scale, BeepbarStyle.Motion.Frames.donePulse, curve: .spring))
                    .background {
                        Capsule()
                            .strokeBorder(BeepbarStyle.Tokens.ok.color.opacity(reduceMotion ? 0 : 0.45 * (1 - BeepbarStyle.Motion.Curve.easeOut.value(phase.halo))), lineWidth: 1 + 9 * BeepbarStyle.Motion.Curve.easeOut.value(phase.halo))
                            .padding(-10 * BeepbarStyle.Motion.Curve.easeOut.value(phase.halo))
                            .allowsHitTesting(false)
                    }
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    LinearKeyframe(0, duration: 0)
                    LinearKeyframe(1, duration: 0.42)
                }
                KeyframeTrack(\.halo) {
                    LinearKeyframe(0.0, duration: 0)
                    LinearKeyframe(1.0, duration: 0.6)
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
struct ConfirmationPulse: ViewModifier {
    let active: Bool
    let amount: Double
    let peak: Double
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: 1.0, trigger: count) { [reduceMotion] view, scale in
                view.scaleEffect(reduceMotion ? 1 : BeepbarStyle.Motion.keyframes(scale, [(0, 1), (peak, amount), (1, 1)], curve: .spring))
            } keyframes: { _ in
                LinearKeyframe(0, duration: 0)
                LinearKeyframe(1, duration: 0.42)
            }
            .onChange(of: active) { _, value in
                if value && !reduceMotion { count += 1 }
            }
    }
}

extension View {
    /// A one-shot response to a confirmation observed on screen; existing state never pulses.
    func confirmationPulse(_ active: Bool, amount: Double, peak: Double = 0.45) -> some View {
        modifier(ConfirmationPulse(active: active, amount: amount, peak: peak))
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
    private let sleep: @Sendable (Duration) async throws -> Void
    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }
    @Published private(set) var entries: [Entry] = []
    private(set) var groups: [String: [Entry]] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private(set) var activeRows: [Row] = []
    private(set) var activeIDs: [String] = []
    private var latestRows: [Row] = []
    private var latestCompleted: Set<String> = []
    private var rowLimit: Int?
    private var group: (Row) -> String = { _ in "" }

    func update(_ rows: [Row], completed: Set<String>, reduceMotion: Bool, limit: Int? = nil, group: @escaping (Row) -> String = { _ in "" }) {
        rebuild(rows, completed: completed, reduceMotion: reduceMotion, limit: limit, group: group, previous: entries)
    }

    private func rebuild(_ rows: [Row], completed: Set<String>, reduceMotion: Bool, limit: Int?, group: @escaping (Row) -> String, previous: [Entry]) {
        self.group = group
        latestRows = rows; latestCompleted = completed; rowLimit = limit
        let live = rows.filter { !completed.contains($0.id) }
        let ids = Set(live.map(\.id))
        var next = live.map { Entry(row: $0) }
        var cascade = 0
        for (index, old) in previous.enumerated() {
            guard !ids.contains(old.id), completed.contains(old.id) else {
                tasks.removeValue(forKey: old.id)?.cancel()
                continue
            }
            var retained = old
            if !old.completing { retained.completing = true; retained.order = min(cascade, 5); cascade += 1 }
            next.insert(retained, at: min(index, next.count))
            if tasks[old.id] == nil {
                let id = old.id, delay = Double(retained.order) * 0.07
                let sleep = self.sleep
                tasks[id] = Task { [weak self] in
                    do {
                        try await sleep(.seconds(0.65 + delay))
                        guard !Task.isCancelled, let self else { return }
                        withAnimation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.32)) {
                            var next = self.entries
                            if let i = next.firstIndex(where: { $0.id == id }) { next[i].closed = true }
                            self.publish(next)
                        }
                        try await sleep(.seconds(0.35))
                        guard !Task.isCancelled else { return }
                        self.tasks[id] = nil
                        self.rebuild(self.latestRows, completed: self.latestCompleted, reduceMotion: reduceMotion, limit: self.rowLimit, group: self.group, previous: self.entries.filter { $0.id != id })
                    } catch { /* Undo/navigation invalidated this presentation, never its saved data. */ }
                }
            }
        }
        publish(limit.map { Array(next.prefix($0)) } ?? next)
    }

    private func publish(_ next: [Entry]) {
        let nextGroups = Dictionary(grouping: next, by: { group($0.row) })
        guard next != entries || nextGroups != groups else { return }
        groups = nextGroups
        activeRows = next.filter { !$0.completing }.map(\.row)
        activeIDs = activeRows.map(\.id)
        entries = next
    }

    func cancel() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll(); latestRows.removeAll(); latestCompleted.removeAll()
        publish([])
    }
}

/// Explicit height closure preserves the row until 1000 ms, without delaying its saved state.
struct LessonCompletionFrame: ViewModifier {
    let completing: Bool
    let closed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .modifier(LessonDonePose(progress: closed && !reduceMotion ? 1 : 0))
            .allowsHitTesting(!completing)
            .animation(reduceMotion ? nil : .linear(duration: 0.32), value: closed)
    }
}

/// row-done: the height is already 22 pt at 55%; scale/opacity have different stops.
private struct LessonDonePose: AnimatableModifier {
    nonisolated var progress: Double
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let height = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowDoneHeight)
        let opacity = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowDoneOpacity)
        let scale = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowDoneScale)
        content.frame(height: height).opacity(opacity).scaleEffect(scale).clipped()
    }
}


/// CSS sk-pulse has a 1.4 s full cycle and negative row delays, not a 1.4 s half-cycle.
struct SkeletonPulse: ViewModifier {
    var row = 0
    @State private var born = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder func body(content: Content) -> some View {
        if reduceMotion { content } else {
            TimelineView(.animation) { context in
                let elapsed = context.date.timeIntervalSince(born) + Double(row % 3) * 0.45
                let p = elapsed.truncatingRemainder(dividingBy: BeepbarStyle.Motion.skeletonDuration) / BeepbarStyle.Motion.skeletonDuration
                content.opacity(BeepbarStyle.Motion.keyframes(p, BeepbarStyle.Motion.Frames.skeleton, curve: .easeInOut))
            }
        }
    }
}

/// .rd / rlo / rli: animate only the digits that changed. Each glyph clips its own
/// outgoing/incoming copies; the full line remains available to VoiceOver once.
struct RollingText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(Array(text.enumerated()), id: \.offset) { _, glyph in
                RollingGlyph(glyph: String(glyph), rolls: glyph.isNumber)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

private struct RollingGlyph: View {
    let glyph: String
    let rolls: Bool
    @State private var previous = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Text(glyph)
            .keyframeAnimator(initialValue: 1.0, trigger: glyph) { [reduceMotion, previous] view, progress in
                let p = reduceMotion || !rolls ? 1 : BeepbarStyle.Motion.Curve.ease.value(progress)
                view.opacity(p)
                    .visualEffect { view, geometry in view.offset(y: geometry.size.height * (1 - p)) }
                    .overlay {
                        Text(previous).opacity(1 - p)
                            .visualEffect { view, geometry in view.offset(y: -geometry.size.height * p) }
                    }
                    .clipped()
            } keyframes: { _ in
                LinearKeyframe(0, duration: 0)
                LinearKeyframe(1, duration: 0.3)
            }
            .onChange(of: glyph) { old, _ in previous = old }
    }
}

private struct MotionBlockDelayKey: EnvironmentKey { static let defaultValue = 0.0 }
extension EnvironmentValues {
    fileprivate var motionBlockDelay: Double {
        get { self[MotionBlockDelayKey.self] }
        set { self[MotionBlockDelayKey.self] = newValue }
    }
}

/// A transparent multi-view root preserves the caller's stack/grid layout while applying
/// CSS's direct-child cascade (including children expanded from a Group or ForEach).
/// Only the first six rows animate; later lazy rows remain visible immediately.
struct MotionCascade<Content: View>: View {
    enum Kind { case blocks, rows }
    var kind: Kind = .blocks
    var base: Double = 0
    @ViewBuilder var content: Content
    var body: some View {
        _VariadicView.Tree(CascadeRoot(kind: kind, base: base)) { content }
    }
    private struct CascadeRoot: _VariadicView_MultiViewRoot {
        let kind: Kind
        let base: Double
        @Environment(\.motionBlockDelay) private var inherited
        @ViewBuilder func body(children: _VariadicView.Children) -> some View {
            ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                let delay = base + (kind == .blocks
                    ? Double(index) * BeepbarStyle.Motion.blockStagger
                    : inherited + BeepbarStyle.Motion.rowStart + Double(index) * BeepbarStyle.Motion.rowStagger)
                if kind == .rows && index >= 6 {
                    child
                } else {
                    child.modifier(EntranceModifier(delay: delay, duration: BeepbarStyle.Motion.pageDuration, pageOnly: kind == .rows))
                        .environment(\.motionBlockDelay, delay)
                }
            }
        }
    }
}


struct RowBackPose: AnimatableModifier {
    nonisolated var progress: Double
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let open = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowBack)
        let wash = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowBackWash)
        content.frame(height: 40 * open, alignment: .top).opacity(open)
            .background(BeepbarStyle.Tokens.rowSelected.color.opacity(wash)).clipped()
    }
}

struct RowExitPose: AnimatableModifier {
    nonisolated var progress: Double
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let height = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowOutHeight, curve: .rowExit)
        let opacity = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowOutOpacity, curve: .rowExit)
        let scale = BeepbarStyle.Motion.keyframes(progress, BeepbarStyle.Motion.Frames.rowOutScale, curve: .rowExit)
        content.frame(height: height, alignment: .top).opacity(opacity).scaleEffect(scale).clipped()
    }
}


/// bmdrop: runs only when a visible bookmark changes to its filled state.
private struct BookmarkDrop: ViewModifier {
    let active: Bool
    @State private var generation = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: generation) { [reduceMotion] view, progress in
            let p = reduceMotion ? 1 : BeepbarStyle.Motion.Curve.spring.value(progress)
            view.opacity(0.4 + 0.6 * p).scaleEffect(1.2 - 0.2 * p).offset(y: -5 * (1 - p))
        } keyframes: { _ in
            LinearKeyframe(0, duration: 0)
            LinearKeyframe(1, duration: 0.42)
        }
        .onChange(of: active) { _, value in if value && !reduceMotion { generation += 1 } }
    }
}

extension View {
    func bookmarkDrop(_ active: Bool) -> some View { modifier(BookmarkDrop(active: active)) }
}

/// pari-dot: CSS animates only a newly observed caught-up state, never an initial one.
private struct CaughtUpSignal: ViewModifier {
    let active: Bool
    @State private var generation = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: generation) { [reduceMotion] view, progress in
            let p = reduceMotion ? 1 : progress
            let scale = BeepbarStyle.Motion.keyframes(p, [(0, 1), (0.4, 1.5), (1, 1)])
            let ring = BeepbarStyle.Motion.Curve.ease.value(p)
            view.scaleEffect(scale).background {
                Circle().stroke(BeepbarStyle.Tokens.ok.color.opacity(0.55 * (1 - ring)), lineWidth: 8 * ring)
                    .padding(-4 * ring).allowsHitTesting(false)
            }
        } keyframes: { _ in
            LinearKeyframe(0, duration: 0)
            LinearKeyframe(1, duration: 0.6)
        }
        .onChange(of: active) { _, value in if value && !reduceMotion { generation += 1 } }
    }
}

extension View {
    func caughtUpSignal(_ active: Bool) -> some View { modifier(CaughtUpSignal(active: active)) }
}
