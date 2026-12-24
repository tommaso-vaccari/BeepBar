#!/usr/bin/env python3
"""Run the recordings history fixtures when the local CLT lacks SwiftUI macros.

The copied recordings implementation and tests are unchanged. Only app-global settings
providers are substitutes; their pure policy rules are extracted unchanged.
This is a targeted runtime check, not the full app/CI gate.
--mutate-cap reintroduces global eviction only in a disposable source copy (expected red).
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
mutations = parser.add_mutually_exclusive_group()
mutations.add_argument("--mutate-cap", action="store_true")
mutations.add_argument("--mutate-main-actor", action="store_true", help="Run the history worker on main; expected off-main regression failure")
mutations.add_argument("--mutate-reset", action="store_true", help="Remove the persisted reset namespace; expected same-account reset regression failure")
mutations.add_argument("--mutate-snapshot", action="store_true", help="Publish the fresh list when history fails; expected previous-snapshot regression failure")
mutations.add_argument("--mutate-revision", action="store_true", help="Skip acknowledgement revision validation; expected stale-read regression failure")
mutations.add_argument("--mutate-coalescing", action="store_true", help="Queue duplicate acknowledgements; expected slow-disk repetition failure")
mutations.add_argument("--mutate-cleanup-kind", action="store_true", help="Restore recursive file removal; expected unexpected-directory preservation failure")
parser.add_argument("--probe-disk", action="store_true", help="Measure synthetic 32-character IDs, disk bytes and synchronous operation cost")
options = parser.parse_args()
root = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="beepbar-seen-fixture-") as scratch:
    fixture = Path(scratch)
    for name in ("Sources/CSQLite", "Sources/BeepbarCore", "Sources/BeepbarEngine"):
        shutil.copytree(root / name, fixture / name)
    app = fixture / "Sources/BeepbarApp"
    app.mkdir(parents=True)
    for name in (
        "RecordingsController.swift", "RecordingsSessionStore.swift", "WatchlistPreviewBrowser.swift",
        "RecmanWebSession.swift", "WebexURLSessionTransport.swift", "SystemEngineClock.swift",
        "RecordingPlayerController.swift", "RecordingPlayerControls.swift", "RecordingNowPlaying.swift",
        "PlayerZoom.swift", "RecordingsWatchProgressModel.swift",
        # The player and the controller drive enhanced audio.
        "AudioEnhancer.swift", "LiveAudioSession.swift", "VoiceIsolator.swift",
        # The new lecture UI's pure value types the controllers route through (no SwiftUI).
        "LectureModel.swift", "PlayerSession.swift", "AppWindowActivation.swift",
    ):
        shutil.copy(root / "Sources/BeepbarApp" / name, app / name)
    # Watchlist reconciliation now depends on the unchanged pure presentation rules.
    # Extract their source before the SwiftUI page rather than substitute the matcher.
    presentation = (root / "Sources/BeepbarApp/LessonPresentation.swift").read_text()
    marker = "struct RecordingsSignInPage: View {"
    if presentation.count(marker) != 1:
        raise SystemExit("Presentation extraction anchor changed; update the isolated fixture")
    probe = "    static var bulkScan: ((Int) -> Void)?"
    if presentation.count(probe) != 1:
        raise SystemExit("Debug probe extraction anchor changed; update the isolated fixture")
    (app / "RecordingsPresentation.swift").write_text(
        presentation.split(marker, 1)[0] + "\n#if DEBUG\n@MainActor enum RecordingsPageProbes {\n" + probe + "\n}\n#endif\n"
    )
    def section(text, start, end):
        if text.count(start) != 1 or text.count(end) != 1:
            raise SystemExit("Source extraction anchor changed; update the isolated fixture")
        return text.split(start, 1)[1].split(end, 1)[0]

    folder = (root / "Sources/BeepbarApp/RootFolderActions.swift").read_text()
    testSupport = (root / "Sources/BeepbarApp/WeBeepAuthenticationController+TestSupport.swift").read_text()
    policy = section(folder, "    /// What `chooseRoot` does with the activation policy once its folder panel is closed.\n", "    func chooseRoot() {")
    defaults = section(testSupport, "    /// in that folder. Tests that need a second handle on the same suite open it by this name.\n", "    /// Waits until the settings already chosen are stored.")
    installed = section((root / "Sources/BeepbarApp/CredentialStorage.swift").read_text(),
        "enum InstalledData {\n", "/// File-backed storage for the revocable Moodle mobile token.")
    cleanup = section((root / "Tests/BeepbarAppTests/SyncNotificationTests.swift").read_text(), "func removeTestDefaults(_ suitePath: String) {", "/// Test defaults must not pile up")
    (app / "FixtureSupport.swift").write_text('''import AppKit
import BeepbarCore
// App settings providers only: fixtures never use installed data or UI.
enum PreviewMode { static let isActive = true }
enum FileTokenStore {
    static let applicationSupportDirectoryName = "Beepbar"
    static let directoryName = "isolated-never-production"
}
enum InstalledData {
''' + installed + '''enum WeBeepAuthenticationController {
''' + defaults + policy + "}\n")
    # Window roles and the title setter are small exact sections of otherwise SwiftUI-heavy files.
    roles = section((root / "Sources/BeepbarApp/ShellCommands.swift").read_text(),
        "/// BeepBar's windows, for the menus' context (`MenuCommandContext.keyWindow`) and the\n", "/// Whether a command can run now. Pure, so every rule is covered by a test.")
    titles = section((root / "Sources/BeepbarApp/ShellTitleBar.swift").read_text(),
        "extension NSWindow {\n", "/// Replaces `.navigationTitle` for the main shell window")
    abbreviation = section((root / "Sources/BeepbarApp/ShellNavigation.swift").read_text(),
        "enum CourseAbbreviation {\n", "extension RecordingsPresentation {\n    /// Which Recordings destination is open")
    # The warm-up reads Low Power Mode and the network through the same injected environment as sync.
    # The last declaration of its file.
    environment = (root / "Sources/BeepbarApp/BackgroundSyncScheduler.swift").read_text().split("struct AutomaticSyncEnvironment: Sendable {\n", 1)[1]
    audioChoice = section((root / "Sources/BeepbarApp/SettingsTabs.swift").read_text(),
        "    /// The audio popup's choices in the player's own order.\n", "    /// The line under «Audio migliorato».")
    with (app / "FixtureSupport.swift").open("a") as support:
        support.write("\nstruct AutomaticSyncEnvironment: Sendable {\n" + environment)
        support.write("\nnonisolated enum LessonsSettingsModel {\n" + audioChoice + "}\n")
        support.write("\nenum CourseAbbreviation {\n" + abbreviation)
        support.write("\n/// BeepBar's windows, for the menus' context (`MenuCommandContext.keyWindow`) and the\n" + roles)
        support.write("extension NSWindow {\n" + titles)
        # UI-only types the player and controller reference but the seen/history tests never exercise.
        support.write('''
import SwiftUI
enum ShellCommand: Hashable, Sendable { case markDone, addToWatchlist }
nonisolated enum CoursePalette {
    struct Assignment { var indices: [Int64: Int] }
    static func resolve(courseIDs: [Int64]) -> Assignment { Assignment(indices: [:]) }
}
enum BeepbarStyle { static var locale: Locale { Locale(identifier: "en_US") } }
final class LectureInlineHost: NSView {
    var isVideoZoomed = false
    func connect(to controller: RecordingPlayerController) {}
    func disconnect() {}
}
struct LecturePlayerWindowContent: View {
    init(controller: RecordingPlayerController, video: NSView, recordingID: String) {}
    var body: some View { EmptyView() }
}
extension RecordingPlayerController {
    func configureLectureFullscreen(recordings: RecordingsController, model: LectureModel?) {}
    func showNativeFullscreenControls() {}
}
''')
    tests = fixture / "Tests/BeepbarAppTests"
    tests.mkdir(parents=True)
    (tests / "FixtureCleanup.swift").write_text("import Foundation\nfunc removeTestDefaults(_ suitePath: String) {" + cleanup)
    text = (root / "Tests/BeepbarAppTests/RecordingsControllerTests.swift").read_text()
    text = text.split("/// Recordings through the real account controller:", 1)[0]
    # Three tests render the real SwiftUI lecture screens, which this fixture does not build.
    # Each is removed whole by its unique signature and fails loudly if that changes.
    for signature in ("    @Test func courseLessonLookupTracksBookmarkChanges() async throws {\n",
                      "    @Test func retryingFailedNextOpensTheSelectedLecture() async throws {\n",
                      "    @Test(arguments: [false, true]) func lecturePageKeepsLinkActionDuringTransition(copy: Bool) async throws {\n"):
        if text.count(signature) != 1:
            raise SystemExit("UI test anchor changed; update the isolated fixture")
        head, rest = text.split(signature, 1)
        text = head + rest.split("\n    }\n", 1)[1]
    (tests / "RecordingsControllerTests.swift").write_text(text)
    core = fixture / "Tests/BeepbarCoreTests"
    core.mkdir(parents=True)
    # The seen-store tests share the private-access assertions with the other Core stores (#356).
    for name in ("RecordingsSeenStoreTests.swift", "PrivateAccessAssertions.swift"):
        shutil.copy(root / "Tests/BeepbarCoreTests" / name, core)
    (fixture / "Package.swift").write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "SeenValidation", platforms: [.macOS(.v14)], targets: [
.target(name: "CSQLite", linkerSettings: [.linkedLibrary("sqlite3")]),
.target(name: "BeepbarCore", dependencies: ["CSQLite"]),
.target(name: "BeepbarEngine", dependencies: ["BeepbarCore"]),
.target(name: "BeepbarApp", dependencies: ["BeepbarCore", "BeepbarEngine"], linkerSettings: [.linkedFramework("WebKit")]),
.testTarget(name: "BeepbarAppTests", dependencies: ["BeepbarApp"]),
.testTarget(name: "BeepbarCoreTests", dependencies: ["BeepbarCore"])
])
''')
    if options.mutate_cap:
        source = fixture / "Sources/BeepbarCore/Persistence/RecordingsSeenStore.swift"
        text = source.read_text()
        anchor = "for id in ids { try bind(scope + [id], to: statement); _ = try hasRow(statement) }"
        if text.count(anchor) != 1:
            raise SystemExit("Mutation anchor changed; update the controlled fixture mutation")
        text = text.replace(anchor, anchor + '''
        try run("DELETE FROM seen WHERE (owner,course,year,id) IN (SELECT owner,course,year,id FROM seen ORDER BY owner,course,year,id LIMIT max(0,(SELECT count(*) FROM seen)-5000))", [], db: db)''')
        source.write_text(text)
    filters = []
    if options.mutate_main_actor:
        source = fixture / "Sources/BeepbarCore/Persistence/RecordingsSeenStore.swift"
        text = source.read_text()
        assert text.count("public actor RecordingsSeenHistory {") == 1
        source.write_text(text.replace("public actor RecordingsSeenHistory {", "@MainActor public final class RecordingsSeenHistory {"))
        filters = ["--filter", "historyRunsOffMainAndLateResultCannotReviveClosedPage"]
    if options.mutate_reset:
        source = fixture / "Sources/BeepbarApp/RecordingsController.swift"
        text = source.read_text()
        anchor = "defaults.set(namespace.uuidString, forKey: Self.historyNamespaceKey)"
        assert text.count(anchor) == 1
        text = text.replace(anchor, "defaults.removeObject(forKey: Self.historyNamespaceKey)")
        text = text.replace("seenHistory = makeSeenHistory(namespace)", "seenHistory = makeSeenHistory(nil)")
        source.write_text(text)
        filters = ["--filter", "failedCleanupNeverReusesOldBaselineAfterReenableAndRelaunch"]
    if options.mutate_snapshot:
        source = fixture / "Sources/BeepbarApp/RecordingsController.swift"
        text = source.read_text()
        anchor = "listings[key, default: RecordingsListing()].isLoading = queue.contains(.list(key))"
        assert text.count(anchor) == 1
        source.write_text(text.replace(anchor, "listings[key, default: RecordingsListing()].recordings = recordings\n            " + anchor))
        filters = ["--filter", "transientHistoryFailureRetainsPreviousListAndRetries"]
    if options.mutate_revision:
        source = fixture / "Sources/BeepbarApp/RecordingsController.swift"
        text = source.read_text()
        anchor = "if historyRevision[key, default: 0] == revision { break }"
        assert text.count(anchor) == 1
        source.write_text(text.replace(anchor, "break"))
        filters = ["--filter", "delayedReadCannotOverwriteNewerAcknowledgement"]
    if options.mutate_coalescing:
        source = fixture / "Sources/BeepbarApp/RecordingsController.swift"
        text = source.read_text()
        anchor = " && !pending.contains($0)"
        assert text.count(anchor) == 1
        source.write_text(text.replace(anchor, ""))
        filters = ["--filter", "repeatedAcknowledgementsAreCoalescedWhileDiskIsSlow"]
    if options.mutate_cleanup_kind:
        source = fixture / "Sources/BeepbarCore/Persistence/RecordingsSeenStore.swift"
        text = source.read_text()
        anchor = "removeFile: Self.unlinkFile"
        assert text.count(anchor) == 1
        source.write_text(text.replace(anchor, "removeFile: { try FileManager.default.removeItem(at: $0) }"))
        filters = ["--filter", "cleanupDoesNotRecursivelyDeleteUnexpectedDatabaseDirectory"]
    if options.probe_disk:
        (core / "DiskCostProbe.swift").write_text('''import Foundation
import Testing
@testable import BeepbarCore
struct DiskCostProbe {
    @Test func syntheticDiskCost() throws {
        let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
        for count in [1, 5_001, 10_000] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("seen-cost-\\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = RecordingsSeenStore { folder }
            let ids = (0..<count).map { String(repeating: "0", count: 26) + String(format: "%06d", $0) }
            let start = ContinuousClock.now
            _ = try store.seen(owner: 42, key: key, ids: ids, establishBaseline: true, legacy: .init(ids: [], baselines: []))
            let write = start.duration(to: .now)
            let readStart = ContinuousClock.now
            _ = try store.seen(owner: 42, key: key, ids: ids, establishBaseline: false, legacy: .init(ids: [], baselines: []))
            let read = readStart.duration(to: .now)
            let bytes = (try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(RecordingsSeenStore.fileName).path))[.size] as! Int
            print("SEEN_COST ids=\\(count) bytes=\\(bytes) baseline=\\(write) lookup=\\(read)")
        }
    }
}
''')
    args = ["swift", "test", "--package-path", str(fixture), "--build-system", "native"]
    frameworks = Path("/Library/Developer/CommandLineTools/Library/Developer/Frameworks")
    developer = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True, check=False).stdout.strip()
    if developer.endswith("/CommandLineTools") and frameworks.is_dir():
        args += ["-Xswiftc", "-F", "-Xswiftc", str(frameworks), "-Xlinker", "-rpath", "-Xlinker", str(frameworks)]
    args += filters
    if options.probe_disk:
        args += ["--filter", "DiskCostProbe"]
    raise SystemExit(subprocess.run(args, check=False).returncode)
