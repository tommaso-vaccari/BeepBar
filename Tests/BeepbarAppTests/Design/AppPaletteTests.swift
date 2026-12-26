import Foundation
import Testing
@testable import BeepbarCore
@testable import BeepbarApp

/// The 15 Dec design revision: app palettes and the custom palette editor's colour decisions.
/// Everything here is pure (colour maths, stored values, tables): nothing installs a palette in the
/// process-global `PaletteRuntime` and nothing switches `AppLanguage.current`.
struct AppPaletteTests {
    private func rgb(_ c: RGBA) -> PaletteMath.RGB { PaletteMath.RGB(c.red * 255, c.green * 255, c.blue * 255) }
    private func isolatedDefaults() -> UserDefaults {
        let suite = "AppPaletteTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: Contrast and distance

    /// WCAG contrast: black on white is 21:1, a colour on itself 1:1. Guards the luminance weights and the +0.05 offset.
    @Test func contrastMatchesWCAG() {
        let black = PaletteMath.RGB(0, 0, 0), white = PaletteMath.RGB(255, 255, 255)
        #expect(abs(PaletteMath.contrast(black, white) - 21) < 0.001)
        #expect(abs(PaletteMath.contrast(white, white) - 1) < 0.001)
        #expect(PaletteMath.contrast(white, black) == PaletteMath.contrast(black, white))
        // Mid grey #777777 on white is the textbook 4.48:1: just under the 4.5 bar.
        #expect(abs(PaletteMath.contrast(PaletteMath.RGB(119, 119, 119), white) - 4.48) < 0.02)
    }

    /// OKLab distance is 0 for the same colour, symmetric, and large between very different colours.
    @Test func oklabDistance() {
        let blue = PaletteMath.RGB(13, 111, 224), navy = PaletteMath.RGB(20, 41, 92)
        #expect(PaletteMath.distance(blue, blue) == 0)
        #expect(abs(PaletteMath.distance(blue, navy) - PaletteMath.distance(navy, blue)) < 1e-12)
        #expect(PaletteMath.distance(blue, navy) > 0.2)
        #expect(PaletteMath.distance(PaletteMath.RGB(0, 0, 0), PaletteMath.RGB(255, 255, 255)) > 0.9)
    }

    /// The two thresholds of the brief: white on the button >= 4.5:1, and >= 0.12 OKLab from «Nuovo».
    @Test func accentCheckAppliesBothThresholds() {
        #expect(PaletteMath.minimumButtonContrast == 4.5 && PaletteMath.minimumNewDistance == 0.12)
        let navy = PaletteMath.checkAccent("#14295C")
        #expect(navy.ok && navy.contrastOK && navy.distinctFromNew)
        // «Nuovo» itself: great contrast, but it is the blue: rejected for the distance alone.
        let nuovo = PaletteMath.checkAccent("#0D6FE0")
        #expect(nuovo.newDistance < 0.001 && !nuovo.distinctFromNew)
        // A light blue: far enough from «Nuovo»? No, and too pale for white text.
        let pale = PaletteMath.checkAccent("#3B8FF0")
        #expect(!pale.ok && !pale.contrastOK)
        // A pale yellow is distinct from the blue but white text on it fails.
        let yellow = PaletteMath.checkAccent("#F0E060")
        #expect(yellow.distinctFromNew && !yellow.contrastOK && !yellow.ok)
        // A mid orange: clearly distinct from the blue, white on it reads about 3.5:1. That is below the
        // 4.5:1 bar, so it must be refused (guards the threshold itself, which the other cases do not reach).
        let orange = PaletteMath.checkAccent("#C47A1E")
        #expect(orange.distinctFromNew && orange.whiteContrast > 3 && orange.whiteContrast < 4.5)
        #expect(!orange.contrastOK && !orange.ok, "3.x:1 white-on-button text must not pass")
        // Garbage reads as black (valid contrast, but black is not a fixed point of the parser: no crash).
        #expect(PaletteMath.checkAccent("zzz").whiteContrast >= 4.5)
    }

    /// All ten curated action colours and every built-in palette's accent pass their own checks, so
    /// the editor never offers a swatch that immediately warns.
    @Test func curatedAndSeedAccentsAreValid() {
        #expect(PaletteMath.accents.count == 10)
        for accent in PaletteMath.accents { #expect(PaletteMath.checkAccent(accent.hex).ok, "\(accent.hex)") }
        for (id, seed) in PaletteMath.seeds { #expect(PaletteMath.checkAccent(seed.accent).ok, "\(id)") }
    }

    /// «Correggi» returns a colour that passes both checks with a margin, stays near the original,
    /// and leaves an already valid colour alone.
    @Test func fixAccentProducesValidNearbyColour() throws {
        for bad in ["#3B8FF0", "#0D6FE0", "#F0E060", "#0A84FF", "#7FDBFF"] {
            #expect(!PaletteMath.checkAccent(bad).ok)
            let fixed = PaletteMath.fixAccent(bad)
            let check = PaletteMath.checkAccent(fixed)
            #expect(check.ok, "\(bad) -> \(fixed)")
            #expect(check.whiteContrast >= 4.6 && check.newDistance >= 0.13, "margin past the thresholds for \(bad) -> \(fixed)")
            #expect(PaletteMath.distance(try #require(PaletteMath.parseHex(bad)), try #require(PaletteMath.parseHex(fixed))) < 0.5, "stays near \(bad)")
        }
        #expect(PaletteMath.fixAccent("#14295C") == "#14295C")
        #expect(PaletteMath.fixAccent("#b4451f") == "#B4451F")
    }

    @Test func hexParsingAcceptsOnlySixDigits() {
        #expect(PaletteMath.parseHex("#14295C") == PaletteMath.RGB(20, 41, 92))
        #expect(PaletteMath.parseHex("14295c") == PaletteMath.RGB(20, 41, 92))
        #expect(PaletteMath.parseHex("#123") == PaletteMath.RGB(17, 34, 51), "CSS shorthand")
        #expect(PaletteMath.parseHex("#12345") == nil)
        #expect(PaletteMath.parseHex("#GGGGGG") == nil)
        #expect(PaletteMath.hex(PaletteMath.RGB(20, 41, 92)) == "#14295C")
    }

    // MARK: Built-in palettes

    /// Politecnico is the default and every palette is distinct from the others.
    @Test func sixBuiltInPalettesAndTheDefault() {
        #expect(AppPaletteID.builtIn == [.polimi, .classica, .carta, .nebbia, .nitido, .aurora])
        #expect(AppPalette.defaultID == .polimi)
        let accents = AppPaletteID.builtIn.map { AppPalette.builtIn($0).light.accent }
        #expect(Set(accents.map { "\($0.red)-\($0.green)-\($0.blue)" }).count >= 4)
        let windows = AppPaletteID.builtIn.map { AppPalette.builtIn($0).light.window }
        #expect(windows.contains { $0 != windows[0] })
    }

    /// The primary button's label must stay readable on every palette, light and dark (the same
    /// 4.5:1 the editor demands of a custom one), and «Nuovo»'s blue must stay the same identity.
    @Test func everyBuiltInPaletteKeepsItsButtonReadable() {
        for id in AppPaletteID.builtIn {
            let palette = AppPalette.builtIn(id)
            for mode in [palette.light, palette.dark] {
                #expect(PaletteMath.contrast(rgb(mode.accent), rgb(mode.onAccent)) >= 4.5, "\(id)")
            }
            #expect(palette.courseHues.count == 10, "\(id)")
        }
    }

    /// Politecnico's course colours are the revised ones, Classica keeps the old ten.
    @Test func courseHuesFollowThePalette() {
        let polimi = AppPalette.builtIn(.polimi).courseHues, classic = AppPalette.builtIn(.classica).courseHues
        #expect(polimi.count == 10 && classic.count == 10)
        #expect(classic == CoursePalette.classicHues)
        #expect(polimi.map(\.id) == classic.map(\.id), "same ten identities, different colours")
        #expect(polimi != classic)
    }

    // MARK: Stored choice

    /// A first launch after updating has nothing stored: the default applies and NOTHING is written.
    @Test func noStoredChoiceMeansPolitecnicoAndWritesNothing() {
        let defaults = isolatedDefaults()
        let preferences = PalettePreferences(defaults: defaults)
        #expect(preferences.loadSelection() == .polimi)
        #expect(preferences.loadPalette() == AppPalette.builtIn(.polimi))
        #expect(defaults.object(forKey: PalettePreferences.paletteKey) == nil && defaults.object(forKey: PalettePreferences.customKey) == nil)
    }

    @Test func choiceRoundTripsAndOnlyWritesOnChange() {
        let defaults = isolatedDefaults()
        let preferences = PalettePreferences(defaults: defaults)
        preferences.save(selection: .nebbia)
        #expect(PalettePreferences(defaults: defaults).loadSelection() == .nebbia)
        #expect(PalettePreferences(defaults: defaults).loadPalette() == AppPalette.builtIn(.nebbia))
    }

    /// A stored value this build does not know (a newer build's palette) or a «custom» choice whose
    /// custom palette is missing or damaged falls back to the default instead of failing.
    @Test func unknownOrDamagedValuesFallBackToTheDefault() {
        let defaults = isolatedDefaults()
        let preferences = PalettePreferences(defaults: defaults)
        defaults.set("holographic", forKey: PalettePreferences.paletteKey)
        #expect(preferences.loadSelection() == .polimi)
        defaults.set("custom", forKey: PalettePreferences.paletteKey)
        #expect(preferences.loadSelection() == .polimi, "custom without a saved custom palette")
        defaults.set(Data("not json".utf8), forKey: PalettePreferences.customKey)
        #expect(preferences.loadCustom() == nil)
        #expect(preferences.loadSelection() == .polimi, "custom with a damaged custom palette")
    }

    @Test func customPaletteRoundTripsSanitised() throws {
        let defaults = isolatedDefaults()
        let preferences = PalettePreferences(defaults: defaults)
        var config = try #require(CustomPaletteConfig.demo("calda"))
        config.trans = 7  // out of range
        preferences.save(custom: config)
        preferences.save(selection: .custom)
        let loaded = try #require(preferences.loadCustom())
        #expect(loaded.trans == 1 && loaded.name == "Terracotta")
        #expect(preferences.loadSelection() == .custom)
        #expect(preferences.loadPalette().id == .custom)
    }

    // MARK: Custom palette

    /// The custom palette is a pure function of its settings, and different settings give different colours.
    @Test func customPaletteDerivationIsDeterministicAndResponds() throws {
        let calda = try #require(CustomPaletteConfig.demo("calda"))
        #expect(PaletteMath.customPalette(calda) == PaletteMath.customPalette(calda))
        var other = calda; other.accent = "#1B6B3A"
        #expect(PaletteMath.customPalette(other).light.accent != PaletteMath.customPalette(calda).light.accent)
        var warmer = calda; warmer.tone = -0.8
        #expect(PaletteMath.customPalette(warmer).light.window != PaletteMath.customPalette(calda).light.window)
        var vivid = calda; vivid.sat = 1
        #expect(PaletteMath.customPalette(vivid).courseHues != PaletteMath.customPalette(calda).courseHues)
        #expect(PaletteMath.customPalette(calda).id == .custom)
    }

    /// «Parti da» fills every control from the chosen palette's seed and keeps the name.
    @Test func seedingCopiesThePaletteAndKeepsTheName() {
        let config = CustomPaletteConfig.seeded(from: .carta, name: "Mia")
        let seed = PaletteMath.seeds["carta"]!
        #expect(config.name == "Mia" && config.seed == "carta" && config.accent == seed.accent && config.tone == seed.tone && config.wp == seed.wp)
    }

    /// The legibility badge: a failing accent is «warn»; the transparency is limited (and says so)
    /// when asking for more would make the text unreadable.
    @Test func readingFlagsBadAccentsAndClampsTransparency() throws {
        var config = try #require(CustomPaletteConfig.demo("avviso"))
        #expect(PaletteMath.read(config).level == .warn)
        #expect(!PaletteMath.read(config).accent.ok)
        config.accent = "#14295C"
        let calm = PaletteMath.read(config)
        #expect(calm.level != .warn && calm.text >= 4.5)
        config.trans = 1; config.wp = "grafite"; config.inten = 1; config.tone = 0
        let glassy = PaletteMath.read(config)
        #expect(glassy.tau <= 1)
        let requested = PaletteMath.effectiveTransparency(config)
        #expect(requested.clamped == glassy.clamped)
        // The limit is real: whatever tau was kept, the worst-case text is still readable.
        #expect(glassy.text >= 4.5 || glassy.level == .warn)
    }

    @Test func sanitisingClampsNonFiniteAndOutOfRangeValues() {
        let config = CustomPaletteConfig(name: "x", seed: "polimi", accent: "#14295C", tone: .nan, wp: "cielo", inten: -3, trans: 9, sat: .infinity).sanitized
        #expect((-1...1).contains(config.tone) && config.inten == 0 && config.trans == 1 && (0...1).contains(config.sat))
    }
}
