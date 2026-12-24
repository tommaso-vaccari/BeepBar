import Foundation
import Testing

/// Source guard for issues #30 and #241: an executor check under an AppKit callback
/// (`assumeIsolated`, or the thunk of an isolated witness) crashed with SIGBUS on the first
/// callback after a wake from sleep. A callback is `nonisolated` and only hops with
/// `Task { @MainActor in … }`. Behaviour tests can't see the check, so the app's code is scanned.
struct ExecutorCheckGuardTests {
    /// The uses that remain, by file under `Sources/BeepbarApp`: how many, and why each is still
    /// there. Lower a count when a use goes away; never add one to silence the compiler.
    private static let remaining: [String: (uses: Int, reason: String)] = [
        "Components/ComponentMaterials.swift": (1, "didLiveScroll observer on the main queue: AppKit posts it, so it can follow a wake; to be fixed"),
        "ShellPreview.swift": (1, "DEBUG `--ui-preview` timer inside a menu's tracking loop, where a hop would wait for the menu to close"),
        "TourTargets.swift": (3, "TourMarkerView's target and viewDidMoveToWindow, under SwiftUI updates and an AppKit override; to be fixed"),
    ]

    @Test func appCodeAssumesIsolationOnlyWhereListed() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        let files = try #require(FileManager.default.enumerator(atPath: sources.path), "Sources/BeepbarApp not found: the source guard can't run")
        var scanned = 0
        var found: [String: Int] = [:]
        for case let name as String in files where name.hasSuffix(".swift") {
            scanned += 1
            let source = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            guard source.contains("assumeIsolated") else { continue }
            let uses = source.split(separator: "\n").reduce(0) { total, line in
                let code = line.range(of: "//").map { line[..<$0.lowerBound] } ?? line
                return total + code.components(separatedBy: "assumeIsolated").count - 1
            }
            if uses > 0 { found[name] = uses }
        }
        #expect(scanned > 100, "the scan sees the app's sources")
        for name in Set(found.keys).union(Self.remaining.keys).sorted() {
            let allowed = Self.remaining[name]
            #expect(found[name, default: 0] == allowed?.uses ?? 0,
                    "\(name): \(found[name, default: 0]) assumeIsolated, \(allowed?.uses ?? 0) listed (\(allowed?.reason ?? "none allowed")). Hop with Task { @MainActor in … } instead (issues #30, #241)")
        }
    }
}
