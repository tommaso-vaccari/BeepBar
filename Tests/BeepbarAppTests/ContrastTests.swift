import Foundation
import Testing
@testable import BeepbarApp

/// WCAG contrast of the colour tokens on the window surface (wave 6, accessibility): text needs
/// 4.5:1, glyphs and borders 3:1. Pure arithmetic, no AppKit. The window and surface are
/// translucent, so they are composited over the backdrop the system gives each appearance: white
/// in light, black in dark (the extremes of the vibrancy range hold for neither, by design).
struct ContrastTests {
    private typealias T = BeepbarStyle.Tokens

    private static func composite(_ top: RGBA, over base: RGBA) -> RGBA {
        RGBA(top.red * 255 * top.alpha + base.red * 255 * (1 - top.alpha),
             top.green * 255 * top.alpha + base.green * 255 * (1 - top.alpha),
             top.blue * 255 * top.alpha + base.blue * 255 * (1 - top.alpha))
    }

    private static func luminance(_ c: RGBA) -> Double {
        func channel(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
    }

    static func ratio(_ foreground: RGBA, on surface: RGBA) -> Double {
        let top = luminance(composite(foreground, over: surface))
        let bottom = luminance(surface)
        return (max(top, bottom) + 0.05) / (min(top, bottom) + 0.05)
    }

    /// The card surface: `surface` over `window` over the appearance's backdrop.
    private static func surface(dark: Bool) -> RGBA {
        let backdrop = dark ? RGBA(0, 0, 0) : RGBA(255, 255, 255)
        let window = composite(T.window.value(dark: dark, increasedContrast: false), over: backdrop)
        return composite(T.surface.value(dark: dark, increasedContrast: false), over: window)
    }

    @Test(arguments: [false, true])
    func textTokensReachFourPointFive(dark: Bool) {
        let surface = Self.surface(dark: dark)
        let text: [(String, ColorToken)] = [("label", T.label), ("secondary", T.secondary), ("newInk", T.newInk),
                                            ("okInk", T.okInk), ("warnInk", T.warnInk), ("badInk", T.badInk)]
        for (name, token) in text {
            let value = Self.ratio(token.value(dark: dark, increasedContrast: false), on: surface)
            #expect(value >= 4.5, "\(name) \(dark ? "dark" : "light"): \(value)")
        }
    }

    /// Increase Contrast lifts the weak tokens: secondary stays text-grade, tertiary (chevrons,
    /// empty dots) and the hairlines reach the 3:1 of UI glyphs and borders.
    @Test(arguments: [false, true])
    func increasedContrastLiftsWeakTokens(dark: Bool) {
        let surface = Self.surface(dark: dark)
        func ratio(_ token: ColorToken) -> Double { Self.ratio(token.value(dark: dark, increasedContrast: true), on: surface) }
        #expect(ratio(T.secondary) >= 4.5)
        #expect(ratio(T.tertiary) >= 3)
        #expect(ratio(T.hair) >= 3)
        #expect(ratio(T.label) >= 4.5)
    }

    @Test func tokensWithoutAnIncreasedValueKeepTheirOwn() {
        #expect(T.label.value(dark: false, increasedContrast: true) == T.label.light)
        #expect(T.secondary.value(dark: true, increasedContrast: false) == T.secondary.dark)
        #expect(T.secondary.value(dark: true, increasedContrast: true) != T.secondary.dark)
    }

    /// Reduce Transparency: every translucent material has an opaque twin, same tone, and the
    /// default appearance is untouched.
    @Test(arguments: [false, true])
    func reduceTransparencyGivesOpaqueMaterials(dark: Bool) {
        let materials: [ColorToken] = [T.window, T.panel, T.glassStart, T.glassEnd, T.surface, T.surface2, T.field]
        for token in materials {
            let normal = token.value(dark: dark, increasedContrast: false)
            let opaque = token.value(dark: dark, increasedContrast: false, reduceTransparency: true)
            #expect(opaque.alpha == 1)
            // Same tone: what the translucent colour looks like over the opaque window.
            #expect(opaque == normal.over(dark ? ColorToken.opaqueWindowDark : ColorToken.opaqueWindowLight))
        }
        #expect(T.surface.value(dark: dark, increasedContrast: false) == (dark ? T.surface.dark : T.surface.light))
        #expect(T.label.value(dark: dark, increasedContrast: false, reduceTransparency: true) == (dark ? T.label.dark : T.label.light))
    }

    @Test(arguments: [false, true])
    func textStaysReadableOnOpaqueSurface(dark: Bool) {
        let surface = T.surface.value(dark: dark, increasedContrast: false, reduceTransparency: true)
        for token in [T.label, T.secondary, T.newInk, T.okInk, T.warnInk, T.badInk] {
            #expect(Self.ratio(token.value(dark: dark, increasedContrast: false), on: surface) >= 4.5)
        }
    }
}
