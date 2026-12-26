import AppKit
import SwiftUI
import QuartzCore
import BeepbarCore

/// The live state of the app palette: which palette is chosen, the saved custom one, and the
/// generation that views use as their identity.
///
/// A token read (`BeepbarStyle.Tokens.accent`) is a snapshot of `PaletteRuntime.current`, not a
/// subscription, so a palette change has to rebuild the views that drew with the old colours. The
/// roots that own windows (the shell, Settings, the menu panel) observe `generation` and put it in
/// their `.id`, the same way a language switch rebuilds them. The change itself is wrapped in
/// `PaletteTransition`, the mockup's View Transition: a snapshot of each window fades out over the
/// new colours (none under Reduce Motion).
@MainActor final class PaletteController: ObservableObject {
    static let shared = PaletteController()

    /// The palette in use; `.custom` only when a custom palette is saved.
    @Published private(set) var selection: AppPaletteID
    /// The saved custom palette, if the student made one.
    @Published private(set) var custom: CustomPaletteConfig?
    /// Mirrors `PaletteRuntime.generation`: bumps with every real change.
    @Published private(set) var generation: Int

    private let preferences: PalettePreferences
    private var tourDemoOriginal: AppPaletteID?

    init(defaults: UserDefaults = .standard) {
        preferences = PalettePreferences(defaults: defaults)
        let palette = preferences.loadPalette()
        selection = palette.id
        custom = preferences.loadCustom()
        PaletteRuntime.install(palette)
        generation = PaletteRuntime.generation
    }

    /// The palette to draw, for the current selection.
    var palette: AppPalette { PaletteRuntime.current }

    /// Applies a built-in palette (or the saved custom one): persisted, then drawn with the cross-fade.
    func select(_ id: AppPaletteID, animated: Bool = true) {
        let target: AppPaletteID = id == .custom && custom == nil ? AppPalette.defaultID : id
        guard target != selection || tourDemoOriginal != nil else { return }
        tourDemoOriginal = nil
        let palette = target == .custom ? PaletteMath.customPalette(custom!) : AppPalette.builtIn(target)
        let signpost = PerformanceTrace.shared.begin("appearance.apply", category: .ui)
        defer { PerformanceTrace.shared.end("appearance.apply", category: .ui, state: signpost) }
        PaletteTransition.run(animated: animated) {
            preferences.save(selection: target)
            selection = target
            PaletteRuntime.install(palette)
            generation = PaletteRuntime.generation
        }
    }

    /// Saves the custom palette and uses it («Salva e usa» / «Salva»).
    func saveCustom(_ config: CustomPaletteConfig, animated: Bool = true) {
        tourDemoOriginal = nil
        let clean = config.sanitized
        let palette = PaletteMath.customPalette(clean)
        PaletteTransition.run(animated: animated) {
            preferences.save(custom: clean)
            preferences.save(selection: .custom)
            custom = clean
            selection = .custom
            PaletteRuntime.install(palette)
            generation = PaletteRuntime.generation
        }
    }

    /// The scripted Tour momentarily demonstrates a palette. A real user choice (including
    /// clicking the previewed palette) supersedes this demonstration and is persisted normally.
    func beginTourDemo() {
        guard tourDemoOriginal == nil else { return }
        tourDemoOriginal = selection
        previewSelect(selection == .carta ? .nitido : .carta)
    }

    func endTourDemo() {
        guard let original = tourDemoOriginal else { return }
        tourDemoOriginal = nil
        previewSelect(original, custom: custom)
    }

    /// Debug harness only (`--palette-custom=`): a saved custom palette shown on its card, not selected.
    func previewSavedCustom(_ config: CustomPaletteConfig) { custom = config.sanitized }

    /// Debug harness only (`--palette=`): the palette for a capture, never persisted.
    func previewSelect(_ id: AppPaletteID, custom config: CustomPaletteConfig? = nil) {
        let palette: AppPalette
        if id == .custom, let config {
            custom = config.sanitized
            palette = PaletteMath.customPalette(config)
        } else {
            palette = AppPalette.builtIn(id)
        }
        selection = palette.id
        PaletteRuntime.install(palette)
        generation = PaletteRuntime.generation
    }
}

/// The mockup's `fade()`: a View Transition that cross-fades the whole window when the theme or the
/// palette changes, and applies the change at once under Reduce Motion.
///
/// The cross-dissolve is a Core Animation `CATransition` (`.fade`) on each visible window's content
/// layer, added just before the change: the render server keeps the old picture and dissolves it
/// into the new one, so the app pays nothing for the old picture, and the animation never takes a
/// click. The first version laid a bitmap of the old window over the new one (`cacheDisplay`), which
/// rendered the whole window, blurred aura included, on the CPU on the main thread: 0.4-1 s per
/// change in the profile (`appearance.apply`, `ui.profile.changePalette`). Same picture and the
/// same 0.25 s ease-in-out, held 45 ms so the new colours are laid out first.
@MainActor enum PaletteTransition {
    /// The default View Transition cross-fade.
    static let duration: TimeInterval = 0.25
    /// The mockup waits 45 ms between the change and the fade so the new colours are laid out first.
    static let settle: TimeInterval = 0.045
    /// The animation key; adding it again replaces a running fade, as a second change would.
    static let animationKey = "beepbar.paletteTransition"

    /// A fresh transition for one layer.
    static func makeTransition() -> CATransition {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Hold the old picture for `settle`, then dissolve; the animation removes itself when done.
        transition.beginTime = CACurrentMediaTime() + settle
        transition.fillMode = .backwards
        transition.isRemovedOnCompletion = true
        return transition
    }

    static func run(animated: Bool = true, _ change: () -> Void) {
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { change(); return }
        for window in NSApp.windows where window.isVisible && !window.isMiniaturized {
            guard let view = window.contentView, view.bounds.width > 1, view.bounds.height > 1 else { continue }
            view.wantsLayer = true
            view.layer?.add(makeTransition(), forKey: animationKey)
        }
        change()
    }
}
