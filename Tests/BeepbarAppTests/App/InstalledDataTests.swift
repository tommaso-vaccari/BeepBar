import Foundation
import Testing
@testable import BeepbarApp

/// A test process never reaches the installed app's data. Only a temporary folder is named here as
/// Application Support, so a broken guard fails these without touching anything real.
@Suite struct InstalledDataTests {
    private let support = FileManager.default.temporaryDirectory.appending(path: "installed-data-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test func theTestRunnerIsRecognised() {
        #expect(InstalledData.isTestProcess)
    }

    @Test(arguments: ["Beepbar", "beepbar", "BeepBar", "", ".", "..", "Other/../Beepbar"])
    func aTestProcessIsRefusedTheInstalledFolderBeforeAnythingIsLookedUp(folder: String) {
        var lookups = 0
        #expect(throws: InstalledData.Refused.self) {
            try InstalledData.applicationSupport(for: folder, create: true, system: { _ in lookups += 1; return support })
        }
        #expect(lookups == 0)
    }

    @Test func aFolderOfItsOwnAndTheAppAreServed() throws {
        #expect(try InstalledData.applicationSupport(for: "BeepbarTests-1", system: { _ in support }) == support)
        #expect(try InstalledData.applicationSupport(inTestProcess: false, system: { _ in support }) == support)
    }

    /// Every other way to the folder would skip the guard.
    @Test func applicationSupportIsResolvedInOnePlace() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/BeepbarApp").standardizedFileURL
        var users: [String] = []
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            // Not `applicationSupportDirectoryName`, the folder's own name.
            let count = try String(contentsOf: file, encoding: .utf8).matches(of: /\.applicationSupportDirectory\b/).count
            users += Array(repeating: file.lastPathComponent, count: count)
        }
        #expect(users == ["CredentialStorage.swift"])
    }
}
