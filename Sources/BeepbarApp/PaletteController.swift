import AppKit
import SwiftUI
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
        guard target != selection else { return }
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
/// A snapshot of each visible window's content is laid over it before the change and faded out after
/// the new colours are in place, so the old and the new picture dissolve into each other instead of
/// the colours jumping. The overlay never takes a click (`hitTest` is nil) and is removed when the
/// fade ends; it adds nothing while no change is running.
@MainActor enum PaletteTransition {
    /// The default View Transition cross-fade.
    static let duration: TimeInterval = 0.25
    /// The mockup waits 45 ms between the change and the fade so the new colours are laid out first.
    static let settle: Duration = .milliseconds(45)

    private final class Veil: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    static func run(animated: Bool = true, _ change: () -> Void) {
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { change(); return }
        var veils: [Veil] = []
        for window in NSApp.windows where window.isVisible && !window.isMiniaturized {
            guard let view = window.contentView, view.bounds.width > 1, view.bounds.height > 1,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: view.bounds.size)
            image.addRepresentation(rep)
            let veil = Veil(frame: view.bounds)
            veil.image = image
            veil.imageScaling = .scaleAxesIndependently
            veil.autoresizingMask = [.width, .height]
            view.addSubview(veil, positioned: .above, relativeTo: nil)
            veils.append(veil)
        }
        change()
        guard !veils.isEmpty else { return }
        Task { @MainActor in
            try? await Task.sleep(for: settle)
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                for veil in veils { veil.animator().alphaValue = 0 }
            }
            for veil in veils { veil.removeFromSuperview() }
        }
    }
}
