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

    init(light: RGBA, dark: RGBA) {
        self.light = light
        self.dark = dark
    }

    func value(for scheme: ColorScheme) -> RGBA { scheme == .dark ? dark : light }

    var color: Color {
        let light = light, dark = dark
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark.nsColor : light.nsColor
        })
    }
}

extension BeepbarStyle {
    /// Semantic colours. Selection is graphite and never the course colour; blue (`new`) means
    /// new; green/amber/red mean state and always come with a word (see `ProgressStatus`).
    nonisolated enum Tokens {
        // Text
        static let label = ColorToken(light: .black(0.88), dark: .white(0.93))
        static let secondary = ColorToken(light: .black(0.6), dark: .white(0.66))
        static let tertiary = ColorToken(light: .black(0.4), dark: .white(0.4))
        // Lines, fills and selection
        static let hair = ColorToken(light: .black(0.09), dark: .white(0.1))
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
        static let window = ColorToken(light: RGBA(246, 246, 250, 0.72), dark: RGBA(22, 22, 30, 0.74))
        /// `.lg`'s glass fill (a gradient in the mockup, white .66 to .44 in light, (86,86,104,.5)
        /// to (44,44,56,.44) in dark), as one tint: the system glass draws its own light.
        static let panel = ColorToken(light: .white(0.55), dark: RGBA(65, 65, 80, 0.47))
        /// `--glass`'s two stops, top and bottom (the panel's actual fill; `panel` is their midpoint).
        static let glassStart = ColorToken(light: .white(0.66), dark: RGBA(86, 86, 104, 0.5))
        static let glassEnd = ColorToken(light: .white(0.44), dark: RGBA(44, 44, 56, 0.44))
        /// `--spec` (the glass's top highlight) and `--spec-2` (its edge lines).
        static let spec = ColorToken(light: .white(0.96), dark: .white(0.24))
        static let spec2 = ColorToken(light: .white(0.42), dark: .white(0.07))
        static let surface = ColorToken(light: .white(0.62), dark: .white(0.05))
        static let surface2 = ColorToken(light: .white(1), dark: .white(0.08))
        static let field = ColorToken(light: .white(0.9), dark: .white(0.08))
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

    /// Motion. The mockup's cubic-bezier curves map to the closest SwiftUI equivalents:
    /// - `spring` `(.34,1.56,.64,1)`, a quick overshoot (checkbox pop, toast): `.spring(duration: 0.38, bounce: 0.3)`;
    /// - `spring-soft` `(.3,1.3,.5,1)`, a gentler overshoot: `.spring(duration: 0.35, bounce: 0.18)`;
    /// - `ease` `(.2,.8,.2,1)` (sheets, rows entering) is a plain curve, kept exactly with `timingCurve`;
    /// - `ease-in` `(.4,0,1,1)` (things leaving) likewise.
    /// Animations only run on discrete state changes, never as a loop, so none of this costs
    /// anything at rest.
    enum Motion {
        static let spring = Animation.spring(duration: 0.38, bounce: 0.3)
        static let springSoft = Animation.spring(duration: 0.35, bounce: 0.18)
        static let ease = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.25)
        static let easeIn = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.2)
        /// 0.12 s hover wash on rows, 0.15 s on buttons and checkboxes.
        static let hover = Animation.easeOut(duration: 0.12)
        static let control = Animation.easeOut(duration: 0.15)
    }
}
