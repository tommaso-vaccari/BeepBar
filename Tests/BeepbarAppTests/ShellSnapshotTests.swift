import AppKit
import Foundation
import Testing
@testable import BeepbarApp

/// Opt-in visual check of the shell: renders Courses, a Recordings course and Settings in light
/// and dark into the folder named by `BEEPBAR_SHELL_SNAPSHOT_DIR`, and does nothing when the
/// variable is unset, so the regular run neither depends on it nor writes files. The window stays
/// invisible and the app is never activated.
@MainActor @Suite(.serialized) struct ShellSnapshotTests {
    @Test(.timeLimit(.minutes(2))) func renderShell() async throws {
        guard let directory = ProcessInfo.processInfo.environment["BEEPBAR_SHELL_SNAPSHOT_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "recordings-1000", "--report", "/tmp/ui-fixture-unused-\(UUID().uuidString).json"])
        let fixture = try await UIFixture.make(scenario)
        defer { fixture.dispose() }
        let authentication = fixture.controller
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for (name, step) in [("courses", 0), ("recordings-course", 1), ("settings-general", 2)] {
                let router = ShellRouter()
                let window = ConfigurationWindowController.makeWindow(authentication: authentication, router: router)
                window.appearance = NSAppearance(named: appearance)
                window.alphaValue = 0
                window.setContentSize(ConfigurationWindowController.defaultContentSize)
                window.orderFront(nil)
                switch step {
                case 1:
                    if let id = authentication.courses.first?.id { authentication.recordings.selectDestination(.course(id)) }
                    router.go(.recordings)
                case 2: router.go(.settings, section: .general)
                default: break
                }
                try await Task.sleep(for: .seconds(2))
                if let view = window.contentView?.superview {
                    // The sidebar's table, material and glass are layer-drawn and may be missing
                    // from `cacheDisplay`; make every material active, then also render the layer tree.
                    Self.activateMaterials(in: view)
                    try await Task.sleep(for: .milliseconds(500))
                    let url = URL(fileURLWithPath: directory)
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try rep.representation(using: .png, properties: [:])?.write(to: url.appending(path: "\(name)-\(suffix).png"))
                    }
                    if let layer = view.layer ?? window.contentView?.layer, let png = Self.render(layer: layer, size: view.bounds.size) {
                        try png.write(to: url.appending(path: "\(name)-\(suffix)-layer.png"))
                    }
                    if name == "courses", suffix == "light" {
                        func dump(_ v: NSView, _ depth: Int) -> [String] { ["\(String(repeating: " ", count: depth))\(type(of: v)) \(v.frame.integral) layer=\(v.layer != nil)"] + v.subviews.flatMap { dump($0, depth + 1) } }
                        try dump(view, 0).joined(separator: "\n").write(to: url.appending(path: "tree.txt"), atomically: true, encoding: .utf8)
                    }
                }
                window.close()
            }
        }
    }

    /// Sets every visual effect view in `view` active, so sidebar materials draw in a window that
    /// is not key. Snapshot only.
    static func activateMaterials(in view: NSView) {
        if let effect = view as? NSVisualEffectView { effect.state = .active }
        view.subviews.forEach(activateMaterials)
    }

    /// The layer tree drawn into a bitmap, which includes the layer-backed views `cacheDisplay`
    /// may skip.
    static func render(layer: CALayer, size: CGSize) -> Data? {
        let scale = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        layer.render(in: context.cgContext)
        return rep.representation(using: .png, properties: [:])
    }
}

/// The Recordings Watchlist registers its search in the window's toolbar (it once sat inside
/// `#if DEBUG`, so release builds had none). Hosted in a real invisible configuration window,
/// because only a window has a toolbar to receive it. Fails if the `.searchable` modifier is
/// removed; the Debug-only gating itself cannot be seen from a Debug test run, the modifier now
/// being outside `#if DEBUG` is what fixes that.
@MainActor @Suite(.serialized) struct WatchlistToolbarSearchTests {
    @Test(.timeLimit(.minutes(2))) func theWatchlistRegistersAToolbarSearch() async throws {
        _ = NSApplication.shared
        let scenario = try UIFixtureScenario(arguments: ["--scenario", "recordings-1000", "--report", "/tmp/ui-fixture-unused-\(UUID().uuidString).json"])
        let fixture = try await UIFixture.make(scenario)
        defer { fixture.dispose() }
        let authentication = fixture.controller
        authentication.recordings.selectDestination(.watchlist)
        let router = ShellRouter()
        router.go(.recordings)
        let window = ConfigurationWindowController.makeWindow(authentication: authentication, router: router)
        defer { window.close() }
        window.alphaValue = 0
        window.setContentSize(ConfigurationWindowController.defaultContentSize)
        window.orderFront(nil)
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable, field.placeholderString == "Cerca lezioni o corsi" { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        var found: NSTextField?
        for _ in 0..<100 where found == nil {
            try await Task.sleep(for: .milliseconds(50))
            if let frame = window.contentView?.superview { found = find(frame) }
        }
        #expect(found != nil, "the Watchlist must put its search in the toolbar")
    }
}
