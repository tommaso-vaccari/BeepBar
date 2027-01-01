import Foundation
import Testing

/// Source guard for issues #30 and #241: an executor check under an AppKit callback
/// (`assumeIsolated`, or the thunk of an isolated witness) crashed with SIGBUS on the first
/// callback after a wake from sleep. A callback is `nonisolated` and only hops with
/// `Task { @MainActor in … }`. Behaviour tests can't see the check, so the app's code is scanned.
/// The check is where the damage shows; the throw that causes it is recorded by `ExceptionLog` (#793).
struct ExecutorCheckGuardTests {
    /// `AppKitMainThread.swift` takes AppKit calls out of the compiler's isolation checking: only
    /// for callbacks AppKit makes on the main thread. A new file needs that review before it is
    /// listed here (#30, #241, #431).
    private static let usesAppKitMainThread: Set<String> = [
        "App/AppKitMainThread.swift", "App/BeepbarApp.swift", "Player/LecturePlayer.swift", "Player/LectureScreen.swift",
        "Player/PlayerZoom.swift", "Player/RecordingPlayerControls.swift", "Onboarding/TourTargets.swift",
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
            "App/BeepbarApp.swift": ["func windowShouldClose("],
            "Player/LecturePlayer.swift": ["override func layout(", "override func viewDidMoveToWindow("],
            "Player/LectureScreen.swift": ["override func hitTest("],
            "Player/RecordingPlayerControls.swift": ["override func sendEvent(", "override func performKeyEquivalent("],
            "Onboarding/TourTargets.swift": ["override func hitTest(", "override func isAccessibilityElement(", "override func viewDidMoveToWindow("],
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
        let player = try #require(sources["Player/LecturePlayer.swift"])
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

    /// No exceptions since #767. The other two are the same check under other names.
    @Test func appCodeNeverAssumesOrAssertsIsolation() throws {
        let files = try Self.appCode()
        #expect(files.count > 100, "the scan sees the app's sources")
        for (name, code) in files {
            #expect(Self.isolationChecks(in: code) == [], "\(name): hop with Task { @MainActor in … } instead (issues #30, #241, #767)")
        }
    }

    /// The guard itself: it must see a use that comes back, and not one in a comment.
    @Test func theIsolationGuardRefusesEveryForm() {
        let source = """
            // MainActor.assumeIsolated is only named here
            observer = { _ in MainActor.assumeIsolated { scroll() } } // trailing comment
            MainActor.preconditionIsolated()
            MainActor.assertIsolated()
            """
        #expect(Self.isolationChecks(in: Self.withoutComments(source)) == ["assumeIsolated", "preconditionIsolated", "assertIsolated"])
        #expect(Self.isolationChecks(in: Self.withoutComments("// assumeIsolated")) == [])
    }

    private static func isolationChecks(in code: String) -> [String] {
        ["assumeIsolated", "preconditionIsolated", "assertIsolated"].filter { code.contains($0) }
    }

    /// The callbacks fixed for #241 and since: without `nonisolated` they compile, and only the
    /// binary check would see it (#793).
    @Test func theCallbacksAfterAWakeStayNonisolated() throws {
        let required = [
            "Player/RecordingPlayerController.swift": ["nonisolated func windowWillEnterFullScreen(", "nonisolated func windowWillClose(",
                                                "nonisolated func windowDidResize("],
            "CLI/AgentEnrolmentDialog.swift": ["nonisolated func controlTextDidChange(", "@objc nonisolated private func activated(",
                                           "@objc nonisolated private func pressed(", "@objc nonisolated private func parentWillClose("],
            "Account/LoginWindow.swift": ["@objc private nonisolated func retryTapped(", "nonisolated func windowWillClose("],
            "Recordings/RecmanWebSession.swift": ["nonisolated func cookiesDidChange(", "nonisolated func windowWillClose(",
                                       "nonisolated func webViewWebContentProcessDidTerminate("],
            "MenuBar/MenuPanelController.swift": ["nonisolated static func makeDispatcher(", "nonisolated static func makeLocalMonitor(",
                                          "nonisolated static func makeGlobalMonitor(", "nonisolated static func makeResignObserver(",
                                          "nonisolated static func makeClose("],
            "Player/RecordingNowPlaying.swift": ["_ command: @escaping @Sendable (NSObject)", "let handler: @Sendable @convention(block)"],
            "Onboarding/TourOverlay.swift": ["nonisolated static func makeKeyHandler("],
            "Settings/SettingsAgentsTab.swift": ["nonisolated static func makeSheetHandler(", "completionHandler: Self.makeSheetHandler {"],
            "Sync/SyncNotifications.swift": ["final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, Sendable {"],
        ]
        let sources = Dictionary(uniqueKeysWithValues: try Self.appCode())
        for (file, declarations) in required {
            let code = try #require(sources[file])
            for declaration in declarations {
                #expect(code.contains(declaration), "\(file): \(declaration) (issues #241, #793)")
            }
        }
        #expect(try #require(sources["Sync/SyncNotifications.swift"]).contains("@MainActor\nfinal class NotificationResponder") == false)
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
        #expect(inline == ["Player/LecturePlayer.swift": 1])
    }

    /// Without it a swallowed exception leaves no trace before the crash it causes (#793).
    @Test func theAppRecordsSwallowedExceptionsFromLaunch() throws {
        let code = try #require(Dictionary(uniqueKeysWithValues: try Self.appCode())["App/BeepbarApp.swift"])
        #expect(code.contains("ExceptionLog.install()\n        BeepbarApp.main()"))
    }

    /// Every app source file with its comments removed, by path under `Sources/BeepbarApp`.
    private static func appCode() throws -> [(String, String)] {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        let files = try #require(FileManager.default.enumerator(atPath: sources.path))
        let names = files.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        try #require(names.count > 100 && names.contains("App/BeepbarApp.swift") && names.contains("Components/ComponentControls.swift"),
                     "the walk of Sources/BeepbarApp missed files: the source guard can't run")
        return try names.map { name in
            let code = Self.withoutComments(try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8))
            return (name, code)
        }
    }

    private static func withoutComments(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
    }
}
