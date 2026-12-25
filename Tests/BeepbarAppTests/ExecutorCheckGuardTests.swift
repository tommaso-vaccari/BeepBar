import Foundation
import Testing

/// Source guard for issues #30 and #241: an executor check under an AppKit callback
/// (`assumeIsolated`, or the thunk of an isolated witness) crashed with SIGBUS on the first
/// callback after a wake from sleep. A callback is `nonisolated` and only hops with
/// `Task { @MainActor in … }`. Behaviour tests can't see the check, so the app's code is scanned.
/// The check is where the damage shows; the throw that causes it is recorded by `ExceptionLog` (#793).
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

    /// `AppKitMainThread.swift` takes AppKit calls out of the compiler's isolation checking: only
    /// for callbacks AppKit makes on the main thread. A new file needs that review before it is
    /// listed here (#30, #241, #431).
    private static let usesAppKitMainThread: Set<String> = [
        "AppKitMainThread.swift", "BeepbarApp.swift", "LecturePlayer.swift", "LectureScreen.swift",
        "PlayerZoom.swift", "RecordingPlayerControls.swift",
    ]

    @Test func uncheckedAppKitAccessStaysInTheReviewedFiles() throws {
        var found: Set<String> = []
        for (name, code) in try Self.appCode() {
            if code.contains(".onMainThread") || code.contains("AppKitSuper") || code.contains("class_getMethodImplementation")
                || code.contains("MainThreadView") || code.contains("MainThreadWindow") {
                found.insert(name)
            }
        }
        #expect(found == Self.usesAppKitMainThread)
    }

    /// An isolated override or delegate method gets a thunk with the executor check.
    @Test func theCallbacksThatUseItStayNonisolated() throws {
        let callbacks = [
            "BeepbarApp.swift": ["func windowShouldClose("],
            "LecturePlayer.swift": ["override func layout(", "override func viewDidMoveToWindow("],
            "LectureScreen.swift": ["override func hitTest("],
            "RecordingPlayerControls.swift": ["override func sendEvent(", "override func performKeyEquivalent("],
        ]
        let sources = Dictionary(uniqueKeysWithValues: try Self.appCode())
        for (file, declarations) in callbacks {
            let code = try #require(sources[file])
            for declaration in declarations {
                let lines = code.split(separator: "\n").filter { $0.contains(declaration) }
                #expect(!lines.isEmpty && lines.allSatisfy { $0.contains("nonisolated") }, "\(file): \(declaration)")
            }
        }
        // `LectureInlineEvents.handle` runs in the event monitor: its class must not be isolated.
        let player = try #require(sources["LecturePlayer.swift"])
        #expect(player.contains("\nfinal class LectureInlineEvents: @unchecked Sendable {"))
        #expect(!player.contains("@MainActor func handle("))
    }

    /// The keyboard-or-mouse monitor runs on every key press and click: written inside the
    /// `@MainActor` `start()`, its closure got the executor check (#793).
    @Test func theKeyboardMonitorIsBuiltOutsideTheMainActor() throws {
        let code = try #require(Dictionary(uniqueKeysWithValues: try Self.appCode())["Components/ComponentControls.swift"])
        #expect(code.contains("handler: Self.makeHandler(for: self))"))
        #expect(code.contains("nonisolated static func makeHandler(for modality: KeyboardModality)"))
    }

    /// The same check under other names: none of these has a reason to be in the app.
    @Test func appCodeNeverAssertsIsolationAtRunTime() throws {
        for (name, code) in try Self.appCode() {
            for word in ["preconditionIsolated", "assertIsolated"] {
                #expect(!code.contains(word), "\(name): \(word) (issues #30, #241)")
            }
        }
    }

    /// The callbacks fixed for #241 and since: without `nonisolated` they compile, and only the
    /// binary check would see it (#793).
    @Test func theCallbacksAfterAWakeStayNonisolated() throws {
        let required = [
            "RecordingPlayerController.swift": ["nonisolated func windowWillEnterFullScreen(", "nonisolated func windowWillClose(",
                                                "nonisolated func windowDidResize("],
            "AgentEnrolmentDialog.swift": ["nonisolated func controlTextDidChange(", "@objc nonisolated private func activated(",
                                           "@objc nonisolated private func pressed(", "@objc nonisolated private func parentWillClose("],
            "LoginWindow.swift": ["@objc private nonisolated func retryTapped(", "nonisolated func windowWillClose("],
            "RecmanWebSession.swift": ["nonisolated func cookiesDidChange(", "nonisolated func windowWillClose(",
                                       "nonisolated func webViewWebContentProcessDidTerminate("],
            "MenuPanelController.swift": ["nonisolated static func makeDispatcher(", "nonisolated static func makeLocalMonitor(",
                                          "nonisolated static func makeGlobalMonitor(", "nonisolated static func makeResignObserver(",
                                          "nonisolated static func makeClose("],
            "RecordingNowPlaying.swift": ["_ command: @escaping @Sendable (NSObject)", "let handler: @Sendable @convention(block)"],
            "TourOverlay.swift": ["nonisolated static func makeKeyHandler("],
            "SyncNotifications.swift": ["final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, Sendable {"],
        ]
        let sources = Dictionary(uniqueKeysWithValues: try Self.appCode())
        for (file, declarations) in required {
            let code = try #require(sources[file])
            for declaration in declarations {
                #expect(code.contains(declaration), "\(file): \(declaration) (issues #241, #793)")
            }
        }
        #expect(try #require(sources["SyncNotifications.swift"]).contains("@MainActor\nfinal class NotificationResponder") == false)
    }

    /// A closure written inside a `@MainActor` method inherits the isolation: an event monitor's
    /// handler comes from a `nonisolated static` factory (#793). `LecturePlayer.swift` has the one
    /// inline closure, inside a class that is not isolated (checked above).
    @Test func eventMonitorHandlersComeFromNonisolatedFactories() throws {
        var inline: [String: Int] = [:]
        for (name, code) in try Self.appCode() {
            for call in ["addLocalMonitorForEvents(", "addGlobalMonitorForEvents("] {
                for rest in code.components(separatedBy: call).dropFirst() {
                    let statement = rest.prefix { $0 != "{" }
                    if !statement.contains("handler: Self.make") { inline[name, default: 0] += 1 }
                }
            }
        }
        #expect(inline == ["LecturePlayer.swift": 1])
    }

    /// Without it a swallowed exception leaves no trace before the crash it causes (#793).
    @Test func theAppRecordsSwallowedExceptionsFromLaunch() throws {
        let code = try #require(Dictionary(uniqueKeysWithValues: try Self.appCode())["BeepbarApp.swift"])
        #expect(code.contains("ExceptionLog.install()\n        BeepbarApp.main()"))
    }

    /// Every app source file with its comments removed, by path under `Sources/BeepbarApp`.
    private static func appCode() throws -> [(String, String)] {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        let files = try #require(FileManager.default.enumerator(atPath: sources.path))
        return try files.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.map { name in
            let code = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
                .joined(separator: "\n")
            return (name, code)
        }
    }
}
