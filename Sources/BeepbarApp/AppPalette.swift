import BeepbarCore
import Foundation
import os

// The app's colour palettes (design revision of 15 December: `.mac` / `.mac.dark` hold Politecnico,
// `.mac.pal-*` the others, `pal-custom` is computed in OKLCH by the prototype's `customVars`).
// Everything here is pure data and maths, so tests can check it without AppKit; the live state
// (current palette, persistence, the cross-fade) is in `PaletteController`.

/// The identity of a palette. The raw value is what is stored in `UserDefaults`, so never rename one:
/// an older or newer version of the app reads the same preference.
nonisolated enum AppPaletteID: String, CaseIterable, Sendable, Identifiable {
    case polimi, classica, carta, nebbia, nitido, aurora, custom

    var id: String { rawValue }

    /// The six palettes the app ships, in the order the Aspetto cards show them.
    static let builtIn: [AppPaletteID] = [.polimi, .classica, .carta, .nebbia, .nitido, .aurora]

    /// `PM().metas[].name`.
    var name: String {
        switch self {
        case .polimi: "Politecnico"
        case .classica: tr("Classica", "Classic")
        case .carta: "Carta"
        case .nebbia: "Nebbia"
        case .nitido: "Nitido"
        case .aurora: "Aurora"
        case .custom: tr("Personalizzata", "Custom")
        }
    }

    /// `PM().metas[].ch`: the character of the palette, under its name on the card.
    var caption: String {
        switch self {
        case .polimi: tr("Blu d’ateneo, cielo lombardo", "University blue, Lombard sky")
        case .classica: tr("Grafite neutro, cielo pastello", "Neutral graphite, pastel sky")
        case .carta: tr("Avorio caldo e terracotta", "Warm ivory and terracotta")
        case .nebbia: tr("Ardesia fredda, molto macOS", "Cool slate, very macOS")
        case .nitido: tr("Contrasto alto, poco colore", "High contrast, little colour")
        case .aurora: tr("Lilla, pesca e menta", "Lilac, peach and mint")
        case .custom: tr("Azione, neutri, sfondo e trasparenza: scegli tu.", "Action, neutrals, wallpaper and transparency: your choice.")
        }
    }
}

/// Every colour of one palette in one appearance, as plain numbers. The names follow
/// `BeepbarStyle.Tokens`; `wall` holds the four radial layers of `--wall` (top-left, top-right,
/// bottom, bottom-left), `wallTop`/`wallBottom` its base gradient and `aura` the `--a1`…`--a4`.
nonisolated struct PaletteMode: Equatable, Sendable {
    var label, secondary, tertiary, hair, fill, fill2, selection, selectionStrong: RGBA
    var accent, onAccent, focus: RGBA
    var new, newInk, newBackground, ok, okInk, okBackground: RGBA
    var warn, warnInk, warnBackground, bad, badInk, badBackground: RGBA
    var window, surface, surface2, field: RGBA
    var glassStart, glassEnd, glassMenu, spec, spec2, rim, drop, scrim: RGBA
    var aura: [RGBA]
    var wall: [RGBA]
    var wallTop, wallBottom: RGBA
    var menuBar: RGBA
}

/// The semantic tokens of one palette, ready for `BeepbarStyle.Tokens`: light and dark together, with the
/// Increase Contrast and Reduce Transparency variants derived from the palette's own ink and window.
nonisolated struct PaletteTokens: Equatable, Sendable {
    let label, secondary, tertiary, hair, fill, fill2, selection, selectionStrong: ColorToken
    let accent, onAccent, focus: ColorToken
    let new, newInk, newBackground, ok, okInk, okBackground: ColorToken
    let warn, warnInk, warnBackground, bad, badInk, badBackground: ColorToken
    let window, panel, glassStart, glassEnd, glassMenu, spec, spec2, surface, surface2, field: ColorToken
    let rim, scrim, drop, menuBar: ColorToken

    init(light: PaletteMode, dark: PaletteMode) {
        // Reduce Transparency paints a material over the window's own colour without its transparency.
        let baseLight = light.window.with(alpha: 1), baseDark = dark.window.with(alpha: 1)
        func plain(_ k: KeyPath<PaletteMode, RGBA>) -> ColorToken { ColorToken(light: light[keyPath: k], dark: dark[keyPath: k]) }
        func material(_ l: RGBA, _ d: RGBA) -> ColorToken { .material(light: l, dark: d, baseLight: baseLight, baseDark: baseDark) }
        // Increase Contrast: the same ink at a higher alpha (the values the graphite palette always had).
        func ink(_ alphaLight: Double, _ alphaDark: Double) -> (RGBA, RGBA) {
            (light.label.with(alpha: alphaLight), dark.label.with(alpha: alphaDark))
        }
        label = plain(\.label)
        let sec = ink(0.75, 0.82), ter = ink(0.62, 0.68), line = ink(0.45, 0.36)
        secondary = ColorToken(light: light.secondary, dark: dark.secondary, increasedLight: sec.0, increasedDark: sec.1)
        tertiary = ColorToken(light: light.tertiary, dark: dark.tertiary, increasedLight: ter.0, increasedDark: ter.1)
        hair = ColorToken(light: light.hair, dark: dark.hair, increasedLight: line.0, increasedDark: line.1)
        fill = plain(\.fill); fill2 = plain(\.fill2); selection = plain(\.selection); selectionStrong = plain(\.selectionStrong)
        accent = plain(\.accent); onAccent = plain(\.onAccent); focus = plain(\.focus)
        new = plain(\.new); newInk = plain(\.newInk); newBackground = plain(\.newBackground)
        ok = plain(\.ok); okInk = plain(\.okInk); okBackground = plain(\.okBackground)
        warn = plain(\.warn); warnInk = plain(\.warnInk); warnBackground = plain(\.warnBackground)
        bad = plain(\.bad); badInk = plain(\.badInk); badBackground = plain(\.badBackground)
        window = material(light.window, dark.window)
        // `panel` is the midpoint of the glass's two stops (the system glass draws its own light).
        panel = material(light.glassStart.mixed(0.5, with: light.glassEnd), dark.glassStart.mixed(0.5, with: dark.glassEnd))
        glassStart = material(light.glassStart, dark.glassStart)
        glassEnd = material(light.glassEnd, dark.glassEnd)
        glassMenu = plain(\.glassMenu); spec = plain(\.spec); spec2 = plain(\.spec2)
        surface = material(light.surface, dark.surface)
        surface2 = material(light.surface2, dark.surface2)
        field = material(light.field, dark.field)
        rim = plain(\.rim); scrim = plain(\.scrim); drop = plain(\.drop); menuBar = plain(\.menuBar)
    }
}

/// One palette: its two appearances, the tokens built from them and its ten course colours.
nonisolated struct AppPalette: Equatable, Sendable {
    let id: AppPaletteID
    let light: PaletteMode
    let dark: PaletteMode
    let tokens: PaletteTokens
    let courseHues: [CourseHue]

    init(id: AppPaletteID, light: PaletteMode, dark: PaletteMode, courseHues: [CourseHue]) {
        self.id = id
        self.light = light
        self.dark = dark
        self.tokens = PaletteTokens(light: light, dark: dark)
        self.courseHues = courseHues
    }

    func mode(dark isDark: Bool) -> PaletteMode { isDark ? dark : light }

    /// A palette the app ships. Its colours are `AppPaletteData` (generated from app.css).
    static func builtIn(_ id: AppPaletteID) -> AppPalette {
        let key = id == .custom ? AppPaletteID.polimi : id
        let pair: (PaletteMode, PaletteMode) = switch key {
        case .classica: (AppPaletteData.classicaLight, AppPaletteData.classicaDark)
        case .carta: (AppPaletteData.cartaLight, AppPaletteData.cartaDark)
        case .nebbia: (AppPaletteData.nebbiaLight, AppPaletteData.nebbiaDark)
        case .nitido: (AppPaletteData.nitidoLight, AppPaletteData.nitidoDark)
        case .aurora: (AppPaletteData.auroraLight, AppPaletteData.auroraDark)
        default: (AppPaletteData.polimiLight, AppPaletteData.polimiDark)
        }
        return AppPalette(id: key, light: pair.0, dark: pair.1, courseHues: CoursePalette.hues(forHex: AppPaletteData.courseHues[key.rawValue] ?? []))
    }

    /// The palette the app starts with when nothing is stored (and for every existing user after
    /// updating): Politecnico, the design's new default.
    static let defaultID = AppPaletteID.polimi
}

// MARK: Live palette

/// The palette in use, readable from any thread: `BeepbarStyle.Tokens`, the wall and the course
/// colours read it at the moment a view is built. It changes only through `PaletteController`,
/// which rebuilds the views afterwards (a token read is a snapshot, not a subscription).
nonisolated enum PaletteRuntime {
    private struct State { var palette: AppPalette; var generation: Int }
    private static let box = OSAllocatedUnfairLock(initialState: State(palette: AppPalette.builtIn(AppPalette.defaultID), generation: 0))

    static var current: AppPalette { box.withLock { $0.palette } }
    /// Bumps on every real change; views use it as their identity so they are rebuilt with the new colours.
    static var generation: Int { box.withLock { $0.generation } }

    /// Returns whether anything changed (an identical palette does not bump the generation).
    @discardableResult
    static func install(_ palette: AppPalette) -> Bool {
        box.withLock { state in
            guard state.palette != palette else { return false }
            state.palette = palette
            state.generation += 1
            return true
        }
    }
}

// MARK: Custom palette configuration

/// What the editor stores for «Personalizzata» (`custom` with `v: 1` in the prototype). Values are
/// clamped on read, so a damaged or future entry still yields a usable palette.
nonisolated struct CustomPaletteConfig: Codable, Equatable, Sendable {
    var v: Int = 1
    var name: String
    /// The built-in palette the sliders were started from («Parti da»).
    var seed: String
    /// `#RRGGBB`, the colour of the action (primary button, selection ink).
    var accent: String
    /// -1 cold … +1 warm.
    var tone: Double
    var wp: String
    var inten: Double
    var trans: Double
    var sat: Double

    static let defaultName = "La mia palette"

    /// Values pulled into their ranges, an unknown wallpaper or seed replaced by the default.
    var sanitized: CustomPaletteConfig {
        var copy = self
        func unit(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0.5 }
        copy.tone = tone.isFinite ? min(1, max(-1, tone)) : 0
        copy.inten = unit(inten); copy.trans = unit(trans); copy.sat = unit(sat)
        if !PaletteMath.wallpapers.contains(where: { $0.id == wp }) { copy.wp = PaletteMath.wallpapers[0].id }
        if PaletteMath.seeds[seed] == nil { copy.seed = AppPaletteID.polimi.rawValue }
        if PaletteMath.parseHex(accent) == nil { copy.accent = PaletteMath.seeds[copy.seed]?.accent ?? "#14295C" }
        copy.accent = copy.accent.uppercased()
        if copy.name.trimmingCharacters(in: .whitespaces).isEmpty { copy.name = Self.defaultName }
        return copy
    }

    /// `seedCfg(id, name)`: every slider filled from one of the six palettes.
    static func seeded(from id: AppPaletteID, name: String? = nil) -> CustomPaletteConfig {
        let key = PaletteMath.seeds[id.rawValue] != nil ? id.rawValue : AppPaletteID.polimi.rawValue
        let s = PaletteMath.seeds[key]!
        return CustomPaletteConfig(name: name ?? defaultName, seed: key, accent: s.accent, tone: s.tone, wp: s.wp, inten: s.inten, trans: s.trans, sat: s.sat)
    }

    /// The prototype's two demo palettes (`PM().demo`), used by the boards.
    static func demo(_ key: String) -> CustomPaletteConfig? {
        switch key {
        case "calda": CustomPaletteConfig(name: "Terracotta", seed: "carta", accent: "#B4451F", tone: 0.55, wp: "pesca", inten: 0.6, trans: 0.5, sat: 0.55)
        case "avviso": CustomPaletteConfig(name: "La mia palette", seed: "polimi", accent: "#3B8FF0", tone: -0.3, wp: "cielo", inten: 0.6, trans: 0.55, sat: 0.5)
        default: nil
        }
    }
}

/// How a palette choice is stored. A missing, damaged or unknown value reads as the default, never as
/// an error, and nothing is written until the student chooses (an upgrade creates nothing).
nonisolated struct PalettePreferences {
    static let paletteKey = "io.github.tvaccari.beepbar.palette.v1"
    static let customKey = "io.github.tvaccari.beepbar.palette.custom.v1"

    let defaults: UserDefaults

    func loadCustom() -> CustomPaletteConfig? {
        guard let data = defaults.data(forKey: Self.customKey),
              let config = try? JSONDecoder().decode(CustomPaletteConfig.self, from: data) else { return nil }
        return config.sanitized
    }

    /// The stored choice; «custom» without a saved custom palette falls back to the default, as the prototype does.
    func loadSelection() -> AppPaletteID {
        guard let raw = defaults.string(forKey: Self.paletteKey), let id = AppPaletteID(rawValue: raw) else { return AppPalette.defaultID }
        if id == .custom && loadCustom() == nil { return AppPalette.defaultID }
        return id
    }

    func save(selection: AppPaletteID) {
        if defaults.string(forKey: Self.paletteKey) != selection.rawValue { defaults.set(selection.rawValue, forKey: Self.paletteKey) }
    }

    func save(custom: CustomPaletteConfig) {
        guard let data = try? JSONEncoder().encode(custom.sanitized) else { return }
        if defaults.data(forKey: Self.customKey) != data { defaults.set(data, forKey: Self.customKey) }
    }

    /// The palette these preferences select.
    func loadPalette() -> AppPalette {
        let id = loadSelection()
        if id == .custom, let custom = loadCustom() { return PaletteMath.customPalette(custom) }
        return AppPalette.builtIn(id)
    }
}

// MARK: Colour maths

/// OKLab/OKLCH tools and the custom palette's derivation, ported from the prototype (`pk()`, `wpCss`,
/// `customTau`, `customVars`, `customPal`, `customRead`, `accCheck`, `accFix`). Kept as pure
/// functions so a test can say what the contrast, the distance from «Nuovo» and the «Correggi»
/// suggestion are, and fail if any of them drifts.
nonisolated enum PaletteMath {
    typealias RGB = SIMD3<Double>

    // MARK: sRGB / OKLab

    private static func lin(_ c: Double) -> Double {
        let x = c / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }
    private static func gam(_ v: Double) -> Double {
        (v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055) * 255
    }
    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }

    /// `#RRGGBB` (or `#RGB`) to 0...255 channels; nil for anything else.
    static func parseHex(_ text: String) -> RGB? {
        var h = text.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, let n = UInt32(h, radix: 16) else { return nil }
        return RGB(Double((n >> 16) & 255), Double((n >> 8) & 255), Double(n & 255))
    }

    static func hex(_ c: RGB) -> String {
        func part(_ v: Double) -> String { String(format: "%02X", Int(clamp(v, 0, 255).rounded())) }
        return "#" + part(c.x) + part(c.y) + part(c.z)
    }

    private static func toOK(_ c: RGB) -> RGB {
        let r = lin(c.x), g = lin(c.y), b = lin(c.z)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return RGB(0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
                   1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
                   0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s)
    }

    private static func okToLinear(_ L: Double, _ a: Double, _ b: Double) -> RGB {
        let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(L - 0.0894841775 * a - 1.291485548 * b, 3)
        return RGB(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                   -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                   -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s)
    }

    private static func inGamut(_ v: RGB) -> Bool {
        [v.x, v.y, v.z].allSatisfy { $0 >= -0.0005 && $0 <= 1.0005 }
    }

    /// OKLCH to 0...255 channels; out of gamut the chroma is lowered (lightness and hue stay).
    static func lch(_ L: Double, _ C: Double, _ h: Double) -> RGB {
        let r = h * .pi / 180
        var c = max(0, C)
        var v = okToLinear(L, c * cos(r), c * sin(r))
        if !inGamut(v) {
            var lo = 0.0, hi = c
            for _ in 0..<16 {
                let mid = (lo + hi) / 2
                if inGamut(okToLinear(L, mid * cos(r), mid * sin(r))) { lo = mid } else { hi = mid }
            }
            c = lo
            v = okToLinear(L, c * cos(r), c * sin(r))
        }
        return RGB(gam(clamp(v.x, 0, 1)), gam(clamp(v.y, 0, 1)), gam(clamp(v.z, 0, 1)))
    }

    /// (lightness, chroma, hue in degrees) of an sRGB colour.
    static func toLch(_ c: RGB) -> (L: Double, C: Double, h: Double) {
        let o = toOK(c)
        var h = atan2(o.z, o.y) * 180 / .pi
        if h < 0 { h += 360 }
        return (o.x, hypot(o.y, o.z), h)
    }

    /// WCAG relative luminance.
    static func luminance(_ c: RGB) -> Double { 0.2126 * lin(c.x) + 0.7152 * lin(c.y) + 0.0722 * lin(c.z) }

    /// WCAG contrast ratio, 1...21.
    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// `fg` painted at `alpha` over `bg`.
    static func mix(_ fg: RGB, _ alpha: Double, over bg: RGB) -> RGB { fg * alpha + bg * (1 - alpha) }

    /// Euclidean distance in OKLab, the «too close to Nuovo» measure.
    static func distance(_ a: RGB, _ b: RGB) -> Double {
        let x = toOK(a), y = toOK(b)
        return hypot(hypot(x.x - y.x, x.y - y.y), x.z - y.z)
    }

    static func rgba(_ c: RGB, _ alpha: Double) -> RGBA {
        RGBA(c.x.rounded(), c.y.rounded(), c.z.rounded(), (alpha * 1000).rounded() / 1000)
    }
    private static func solid(_ c: RGB) -> RGBA { RGBA(clamp(c.x, 0, 255).rounded(), clamp(c.y, 0, 255).rounded(), clamp(c.z, 0, 255).rounded(), 1) }

    // MARK: Accent checks

    /// The blues of «Nuovo» (`PM().NEW`), light and its ink.
    static let newBlues: [RGB] = [RGB(13, 111, 224), RGB(10, 79, 179)]
    /// White text on the action button needs this contrast.
    static let minimumButtonContrast = 4.5
    /// An accent must stay at least this far from the blue of «Nuovo» in OKLab.
    static let minimumNewDistance = 0.12

    nonisolated struct AccentCheck: Equatable, Sendable {
        /// Contrast of white text on the accent.
        var whiteContrast: Double
        /// OKLab distance to the nearest blue of «Nuovo».
        var newDistance: Double
        var contrastOK: Bool { whiteContrast >= PaletteMath.minimumButtonContrast }
        var distinctFromNew: Bool { newDistance >= PaletteMath.minimumNewDistance }
        var ok: Bool { contrastOK && distinctFromNew }
    }

    static func checkAccent(_ hexText: String) -> AccentCheck {
        let c = parseHex(hexText) ?? RGB(0, 0, 0)
        return AccentCheck(whiteContrast: contrast(c, RGB(255, 255, 255)), newDistance: newBlues.map { distance(c, $0) }.min() ?? 0)
    }

    /// «Correggi»: the nearest valid colour (a little hue and lightness change, with a margin past the
    /// thresholds), or Politecnico's navy when nothing nearby is valid. A valid colour is returned unchanged.
    static func fixAccent(_ hexText: String) -> String {
        guard !checkAccent(hexText).ok, let source = parseHex(hexText) else { return hexText.uppercased() }
        let (L, C, h) = toLch(source)
        var best: (cost: Double, hex: String)?
        var dh = -64.0
        while dh <= 64.0001 {
            var dl = -0.6
            while dl <= 0.1001 {
                let candidate = hex(lch(max(0.12, min(0.9, L + dl)), C, (h + dh + 360).truncatingRemainder(dividingBy: 360)))
                let check = checkAccent(candidate)
                if check.ok && check.whiteContrast >= 4.6 && check.newDistance >= 0.13 {
                    let cost = distance(source, parseHex(candidate)!)
                    if best == nil || cost < best!.cost { best = (cost, candidate) }
                }
                dl += 0.01
            }
            dh += 2
        }
        return best?.hex ?? "#14295C"
    }

    // MARK: Tables

    nonisolated struct Wallpaper: Sendable { let id: String; let italianName: String; let englishName: String; let hues: [Double]; let chromaFactor: Double
        var name: String { tr(italianName, englishName) } }
    /// `PM().wps`: four hue angles and a chroma factor per wallpaper.
    static let wallpapers: [Wallpaper] = [
        Wallpaper(id: "cielo", italianName: "Cielo", englishName: "Sky", hues: [262, 65, 280, 205], chromaFactor: 1),
        Wallpaper(id: "pesca", italianName: "Pesca", englishName: "Peach", hues: [65, 35, 350, 130], chromaFactor: 1),
        Wallpaper(id: "lavanda", italianName: "Lavanda", englishName: "Lavender", hues: [295, 355, 60, 170], chromaFactor: 1),
        Wallpaper(id: "salvia", italianName: "Salvia", englishName: "Sage", hues: [150, 105, 215, 70], chromaFactor: 0.9),
        Wallpaper(id: "mare", italianName: "Mare", englishName: "Sea", hues: [215, 245, 175, 290], chromaFactor: 1),
        Wallpaper(id: "grafite", italianName: "Grafite", englishName: "Graphite", hues: [258, 65, 258, 175], chromaFactor: 0.3),
    ]
    static func wallpaper(_ id: String) -> Wallpaper { wallpapers.first { $0.id == id } ?? wallpapers[0] }

    nonisolated struct Seed: Sendable { let accent: String; let tone: Double; let wp: String; let inten: Double; let trans: Double; let sat: Double }
    /// `PM().seeds`: what «Parti da» fills the sliders with.
    static let seeds: [String: Seed] = [
        "polimi": Seed(accent: "#14295C", tone: -0.8, wp: "cielo", inten: 0.5, trans: 0.42, sat: 0.5),
        "classica": Seed(accent: "#2B2B30", tone: 0, wp: "lavanda", inten: 0.45, trans: 0.45, sat: 0.45),
        "carta": Seed(accent: "#2E261E", tone: 0.5, wp: "pesca", inten: 0.5, trans: 0.4, sat: 0.4),
        "nebbia": Seed(accent: "#1F2937", tone: -0.55, wp: "mare", inten: 0.3, trans: 0.4, sat: 0.4),
        "nitido": Seed(accent: "#17171A", tone: 0, wp: "grafite", inten: 0.2, trans: 0.2, sat: 0.75),
        "aurora": Seed(accent: "#2B2458", tone: -0.4, wp: "lavanda", inten: 0.75, trans: 0.45, sat: 0.5),
    ]

    /// `PM().accents`: the ten curated action colours (all valid by `checkAccent`).
    static let accents: [(italianName: String, englishName: String, hex: String)] = [
        ("Navy", "Navy", "#14295C"), ("Grafite", "Graphite", "#2B2B30"), ("Terracotta", "Terracotta", "#B4451F"), ("Bordeaux", "Burgundy", "#8B2E3A"),
        ("Lampone", "Raspberry", "#B0305A"), ("Prugna", "Plum", "#8A3FA0"), ("Viola", "Violet", "#6F2FA0"), ("Bosco", "Forest", "#1B6B3A"),
        ("Petrolio", "Petrol", "#0B5D5A"), ("Bronzo", "Bronze", "#7A4B00"),
    ]

    // MARK: Wallpaper, transparency, tints

    nonisolated struct WallpaperRender: Sendable {
        /// The four radial layers' colours (top-left, top-right, bottom, bottom-left).
        var stops: [RGB]
        var base: (top: RGB, bottom: RGB)
        var aura: [RGB]
    }

    /// `wpCss`: the desk picture and the aura from a wallpaper's four hue angles.
    static func wallpaperRender(_ id: String, intensity: Double, dark: Bool) -> WallpaperRender {
        let w = wallpaper(id)
        let L = dark ? 0.38 : 0.8
        let C = (dark ? 0.04 + 0.11 * intensity : 0.03 + 0.12 * intensity) * w.chromaFactor
        let mult = [1.0, 0.75, 1.0, 1.0]
        let stops = w.hues.enumerated().map { i, h in lch(L + (!dark && i == 1 ? 0.07 : 0), C * mult[i], h) }
        let base: (RGB, RGB) = dark
            ? (lch(0.15, 0.03 * w.chromaFactor + 0.01, w.hues[0]), lch(0.16, 0.03 * w.chromaFactor + 0.01, w.hues[0]))
            : (lch(0.935, 0.012 + 0.016 * intensity * w.chromaFactor, w.hues[0]), lch(0.945, 0.012 + 0.016 * intensity * w.chromaFactor, w.hues[0]))
        let aura = w.hues.map { lch(dark ? 0.42 : 0.83, (dark ? 0.06 + 0.1 * intensity : 0.04 + 0.08 * intensity) * w.chromaFactor, $0) }
        return WallpaperRender(stops: stops, base: base, aura: aura)
    }

    private static func toneHue(_ tone: Double) -> Double { tone < 0 ? 262 : 68 }

    /// `alphas`: the alpha of each translucent layer at transparency `t`.
    static func alphas(_ t: Double, dark: Bool) -> (win: Double, sur: Double, g1: Double, gm: Double, mbar: Double) {
        dark ? (0.94 - 0.4 * t, 0.055, 0.62 - 0.28 * t, 0.96 - 0.2 * t, 0.5 - 0.2 * t)
             : (0.94 - 0.42 * t, 0.84 - 0.5 * t, 0.8 - 0.3 * t, 0.94 - 0.2 * t, 0.46 - 0.2 * t)
    }

    /// `winTint`: the colour of the window material before its alpha.
    static func windowTint(_ cfg: CustomPaletteConfig, dark: Bool) -> RGB {
        let cn = abs(cfg.tone)
        let w = wallpaper(cfg.wp)
        let h = cn > 0.12 ? toneHue(cfg.tone) : w.hues[0]
        let C = 0.004 + 0.02 * cn + 0.014 * cfg.inten * w.chromaFactor
        return lch(dark ? 0.2 : 0.955, dark ? C * 0.9 : C, h)
    }

    private static func ink(_ cfg: CustomPaletteConfig, dark: Bool) -> RGB {
        let cn = abs(cfg.tone), hN = toneHue(cfg.tone)
        return dark ? lch(0.97, 0.02 * cn, hN) : lch(0.22, 0.05 * cn, hN)
    }

    /// `customTau`: the highest transparency not above the requested one that keeps the secondary text
    /// at 4.5:1 and the tertiary at 3:1 over the worst point of the wallpaper under the window.
    static func effectiveTransparency(_ cfg: CustomPaletteConfig) -> (tau: Double, clamped: Bool) {
        let requested = min(1, max(0, cfg.trans))
        var t = requested
        func fits(_ tt: Double) -> Bool {
            [false, true].allSatisfy { d in
                let wp = wallpaperRender(cfg.wp, intensity: cfg.inten, dark: d)
                let worst = wp.stops.reduce(wp.stops[0]) { a, c in d ? (luminance(c) > luminance(a) ? c : a) : (luminance(c) < luminance(a) ? c : a) }
                let composite = mix(windowTint(cfg, dark: d), alphas(tt, dark: d).win, over: worst)
                let i = ink(cfg, dark: d)
                return contrast(mix(i, d ? 0.68 : 0.64, over: composite), composite) >= 4.5
                    && contrast(mix(i, d ? 0.46 : 0.5, over: composite), composite) >= 3
            }
        }
        while t > 0 && !fits(t) { t = max(0, t - 0.02) }
        return (t, t < requested - 0.005)
    }

    // MARK: The custom palette

    /// `customVars`: every token of the custom palette in one appearance, over Politecnico's for the
    /// ones the prototype does not override (status colours, specular lines).
    static func customMode(_ raw: CustomPaletteConfig, dark: Bool) -> PaletteMode {
        let cfg = raw.sanitized
        var mode = dark ? AppPaletteData.polimiDark : AppPaletteData.polimiLight
        let cn = abs(cfg.tone), hN = toneHue(cfg.tone)
        let tau = effectiveTransparency(cfg).tau
        let A = alphas(tau, dark: dark)
        let wp = wallpaperRender(cfg.wp, intensity: cfg.inten, dark: dark)
        let w = wallpaper(cfg.wp)
        let acc = parseHex(cfg.accent) ?? RGB(20, 41, 92)
        let (_, aC, aH) = toLch(acc)
        let hW = w.hues[0]
        let win = windowTint(cfg, dark: dark)
        func hexColour(_ L: Double, _ C: Double, _ h: Double) -> RGBA { solid(lch(L, C, h)) }
        if !dark {
            let inkC = lch(0.22, 0.05 * cn, hN), fb = lch(0.42, 0.13 * cn, hN)
            let T = lch(0.985, 0.006 + 0.01 * cn, hN), T2 = lch(0.975, 0.008 + 0.012 * cn, hN)
            let sh = lch(0.28, 0.09 * cn + 0.01, hN)
            mode.label = rgba(inkC, 0.9); mode.secondary = rgba(inkC, 0.64); mode.tertiary = rgba(inkC, 0.5)
            mode.hair = rgba(fb, 0.11); mode.fill = rgba(fb, 0.05); mode.fill2 = rgba(fb, 0.085)
            mode.selection = rgba(fb, 0.08); mode.selectionStrong = rgba(fb, 0.12)
            mode.accent = solid(acc); mode.onAccent = RGBA(255, 255, 255, 1); mode.focus = rgba(lch(0.62, 0.17, aH), 0.55)
            mode.window = rgba(win, A.win); mode.surface = rgba(RGB(255, 255, 255), A.sur)
            mode.surface2 = hexColour(0.99, 0.004 + 0.008 * cn, hN); mode.field = RGBA(255, 255, 255, 0.9)
            mode.glassStart = rgba(T, A.g1); mode.glassEnd = rgba(T, A.g1 - 0.24); mode.glassMenu = rgba(T2, A.gm)
            mode.rim = rgba(fb, 0.12); mode.drop = rgba(sh, 0.32)
            mode.scrim = rgba(lch(0.22, 0.04 * cn, hN), 0.2); mode.menuBar = rgba(RGB(255, 255, 255), A.mbar)
        } else {
            let inkC = lch(0.97, 0.02 * cn, hN), fb = lch(0.82, 0.07 * cn, hN)
            mode.label = rgba(inkC, 0.94); mode.secondary = rgba(inkC, 0.68); mode.tertiary = rgba(inkC, 0.46)
            mode.hair = rgba(fb, 0.11); mode.fill = rgba(fb, 0.055); mode.fill2 = rgba(fb, 0.095)
            mode.selection = rgba(fb, 0.095); mode.selectionStrong = rgba(fb, 0.14)
            mode.accent = hexColour(0.9, min(0.07, aC), aH); mode.onAccent = hexColour(0.2, 0.04, aH); mode.focus = rgba(lch(0.72, 0.15, aH), 0.75)
            mode.window = rgba(win, A.win); mode.surface = rgba(fb, 0.055); mode.surface2 = rgba(fb, 0.09); mode.field = rgba(fb, 0.09)
            mode.glassStart = rgba(lch(0.46, 0.03 + 0.05 * cn, hW), A.g1); mode.glassEnd = rgba(lch(0.3, 0.03 + 0.04 * cn, hW), A.g1 - 0.04)
            mode.glassMenu = rgba(lch(0.27, 0.025 + 0.03 * cn, hN), A.gm)
            mode.spec = rgba(fb, 0.24); mode.spec2 = rgba(fb, 0.07); mode.menuBar = rgba(lch(0.16, 0.03, hN), A.mbar)
        }
        mode.aura = wp.aura.map(solid)
        mode.wall = wp.stops.map(solid)
        mode.wallTop = solid(wp.base.top); mode.wallBottom = solid(wp.base.bottom)
        return mode
    }

    /// `customPal`: the ten course colours of the custom palette, Politecnico's hues at one lightness
    /// each, the chroma following the Saturazione slider.
    static func customCourseHues(saturation: Double) -> [CourseHue] {
        let s = min(1, max(0, saturation))
        let base = AppPalette.builtIn(.polimi).courseHues
        return base.map { hue in
            let h = toLch(RGB(hue.light.red * 255, hue.light.green * 255, hue.light.blue * 255)).h
            return CourseHue(id: hue.id, italianName: hue.italianName, englishName: hue.englishName,
                             light: solid(lch(0.51, 0.07 + 0.1 * s, h)), dark: solid(lch(0.8, 0.065 + 0.09 * s, h)))
        }
    }

    static func customPalette(_ cfg: CustomPaletteConfig) -> AppPalette {
        let clean = cfg.sanitized
        return AppPalette(id: .custom, light: customMode(clean, dark: false), dark: customMode(clean, dark: true),
                          courseHues: customCourseHues(saturation: clean.sat))
    }

    /// `customRead`'s verdict.
    nonisolated enum Legibility: String, Sendable { case best, good, warn }
    nonisolated struct Reading: Equatable, Sendable {
        var text: Double, secondary: Double, tertiary: Double
        var accent: AccentCheck
        var level: Legibility
        var tau: Double
        var clamped: Bool
    }

    /// The worst-case contrast of the palette's text over its own surfaces, light and dark.
    static func read(_ raw: CustomPaletteConfig) -> Reading {
        let cfg = raw.sanitized
        let cn = abs(cfg.tone), hN = toneHue(cfg.tone)
        let (tau, clamped) = effectiveTransparency(cfg)
        var lab = 99.0, sec = 99.0, ter = 99.0
        for d in [false, true] {
            let wp = wallpaperRender(cfg.wp, intensity: cfg.inten, dark: d)
            let worst = wp.stops.reduce(wp.stops[0]) { a, c in d ? (luminance(c) > luminance(a) ? c : a) : (luminance(c) < luminance(a) ? c : a) }
            let a = alphas(tau, dark: d)
            let comp = mix(windowTint(cfg, dark: d), a.win, over: worst)
            let surface = d ? mix(lch(0.82, 0.07 * cn, hN), 0.055, over: comp) : mix(RGB(255, 255, 255), a.sur, over: comp)
            let i = ink(cfg, dark: d)
            let bg = d ? surface : comp
            lab = min(lab, contrast(mix(i, d ? 0.94 : 0.9, over: bg), bg))
            sec = min(sec, contrast(mix(i, d ? 0.68 : 0.64, over: bg), bg))
            ter = min(ter, contrast(mix(i, d ? 0.46 : 0.5, over: bg), bg))
        }
        let accent = checkAccent(cfg.accent)
        let level: Legibility = !accent.contrastOK || sec < 4.5 || ter < 3 ? .warn : (lab >= 9 && sec >= 6 && accent.whiteContrast >= 7 ? .best : .good)
        return Reading(text: lab, secondary: sec, tertiary: ter, accent: accent, level: level, tau: tau, clamped: clamped)
    }

    /// A ratio as the board writes it: one decimal, comma («4,5»).
    static func ratioText(_ x: Double) -> String {
        let text = String(format: "%.1f", (x * 10).rounded() / 10)
        return AppLanguage.current == .italian ? text.replacingOccurrences(of: ".", with: ",") : text
    }
}
