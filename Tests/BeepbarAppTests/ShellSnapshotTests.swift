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
                if let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appending(path: "\(name)-\(suffix).png"))
                }
                window.close()
            }
        }
    }
}
