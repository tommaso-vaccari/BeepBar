import BeepbarCore
import SwiftUI

/// One of the ten course hues. `light` is the mockup's variant A (white on top reaches 4.4:1) and
/// `dark` its variant B (lighter, for dark mode). `id` is the stable key written to disk: never
/// rename or reuse one, because a stored preference refers to it (older and newer versions of the
/// app read the same preference).
nonisolated struct CourseHue: Equatable, Sendable, Identifiable {
    let id: String
    let italianName: String
    let englishName: String
    let light: RGBA
    let dark: RGBA

    /// The name in the language chosen in Settings.
    var name: String { tr(italianName, englishName) }

    func solid(for scheme: ColorScheme) -> RGBA { scheme == .dark ? dark : light }
    /// Text and glyphs on top of the solid colour (play button, primary course button).
    func onSolid(for scheme: ColorScheme) -> RGBA { scheme == .dark ? RGBA(hex: 0x141416) : .white(1) }
    /// The badge fill behind the course abbreviation (`--ct`).
    func badgeFill(for scheme: ColorScheme) -> RGBA { light.with(alpha: scheme == .dark ? 0.3 : 0.13) }
    /// The badge text (`--cink`): the light hue darkened by 22% in light mode, variant B in dark.
    func badgeInk(for scheme: ColorScheme) -> RGBA { scheme == .dark ? dark : light.shaded(0.22) }
    /// The two stops of the course tile's gradient wash (`--ta`, `--tb`).
    func tileWash(for scheme: ColorScheme) -> (RGBA, RGBA) {
        (light.with(alpha: scheme == .dark ? 0.17 : 0.085), dark.with(alpha: scheme == .dark ? 0.04 : 0.035))
    }
}

/// The ten course colours and how they are assigned (`CoursePalette.dc.html`).
///
/// Colour is the course's identity (tile, bars, play button); it never means a state. Courses get
/// colours in order, and the student can change one from the course's context menu (stored by
/// `CourseColorStore`). Everything here is pure, so the assignment is covered by tests.
nonisolated enum CoursePalette {
    /// The ten hues' stable ids and names, in palette order. The colours depend on the app palette
    /// (`hues`); the ids are what is stored on disk, so they are the same in every palette. The order is that of
    /// `CourseHues.ids`: the engine publishes a position in it.
    static let hueNames: [(id: String, italian: String, english: String)] = [
        ("blue", "Blu", "Blue"), ("violet", "Viola", "Violet"), ("magenta", "Magenta", "Magenta"), ("raspberry", "Lampone", "Raspberry"),
        ("orange", "Arancio", "Orange"), ("mustard", "Senape", "Mustard"), ("olive", "Oliva", "Olive"), ("emerald", "Smeraldo", "Emerald"),
        ("lagoon", "Laguna", "Lagoon"), ("sky", "Cielo", "Sky"),
    ]

    /// The hues built from (light, dark) hex pairs in `hueNames` order (a palette's `PALS` row).
    static func hues(forHex pairs: [(UInt32, UInt32)]) -> [CourseHue] {
        zip(hueNames, pairs).map { name, pair in
            CourseHue(id: name.id, italianName: name.italian, englishName: name.english, light: RGBA(hex: pair.0), dark: RGBA(hex: pair.1))
        }
    }

    /// The ten course colours of the palette in use: ten OKLCH hues 36 degrees apart, re-derived per
    /// palette at the same lightness. Read when a view is built; `PaletteController` rebuilds the
    /// views when the palette changes. A student's hand-picked colour is stored as an id, so it
    /// survives every palette change.
    static var hues: [CourseHue] { PaletteRuntime.current.courseHues }

    /// Classica's ten colours, the course colours the app had before palettes existed.
    static let classicHues: [CourseHue] = AppPalette.builtIn(.classica).courseHues

    /// The palette index of every course in `courseIDs`: the rule is `CourseHues.resolve`, the engine's too
    /// (#1051). Pure: nothing is recorded.
    static func resolve(courseIDs: [Int64], chosen: [Int64: Int] = [:], automatic: [Int64: Int] = [:]) -> CourseHues.Assignment {
        CourseHues.resolve(courseIDs: courseIDs, chosen: chosen, automatic: automatic)
    }
}
