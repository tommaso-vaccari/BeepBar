import Foundation
import Testing
@testable import BeepbarCore

/// Shared reference cases for the planning phase. The FileStore reads an actual local tree on
/// each platform before the Core makes its decision. Outcomes come from the sync specification.
struct SyncPlanningParityTests {
    private struct Scenario: Sendable {
        let name: String
        let baselineRevision: String?
        let local: String?
        let remoteHash: String
        let remoteRevision: String
        let decision: SyncDecision
    }

    private static let original = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private static let update = "50ae61e841fac4e8f9e40baf2ad36ec868922ea48368c18f9535e47db56dd7fb"

    private static let scenarios: [Scenario] = [
        .init(name: "first download", baselineRevision: nil, local: nil,
              remoteHash: original, remoteRevision: "1", decision: .installRemote),
        .init(name: "unchanged", baselineRevision: "1", local: "abc",
              remoteHash: original, remoteRevision: "1", decision: .noOp),
        .init(name: "revision only", baselineRevision: "1", local: "abc",
              remoteHash: original, remoteRevision: "2", decision: .adoptRemoteBaseline),
        .init(name: "local file deleted", baselineRevision: "1", local: nil,
              remoteHash: original, remoteRevision: "1", decision: .installRemote),
        .init(name: "local edit", baselineRevision: "1", local: "def",
              remoteHash: original, remoteRevision: "1", decision: .preserveLocal),
        .init(name: "remote edit", baselineRevision: "1", local: "abc",
              remoteHash: update, remoteRevision: "2", decision: .installRemote),
        .init(name: "competing edits", baselineRevision: "1", local: "def",
              remoteHash: update, remoteRevision: "2", decision: .conflict),
        .init(name: "identical edits", baselineRevision: "1", local: "ghi",
              remoteHash: update, remoteRevision: "2", decision: .adoptRemoteBaseline),
    ]

    @Test(arguments: SyncPlanningParityTests.scenarios)
    private func localTreeAndRemoteListingProduceReferenceDecision(_ scenario: Scenario) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let localDirectory = root.appendingPathComponent("Analisi", isDirectory: true)
            .appendingPathComponent("Dispense", isDirectory: true)
        try fm.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let listing = RemoteFileCandidate(
            id: "9:4:/pluginfile.php/notes.pdf", courseID: 9, sectionID: 1, moduleID: 4,
            sectionName: "Materiali", moduleName: "Dispense", filename: "notes.pdf",
            remoteFilePath: "/", canonicalPluginPath: "/pluginfile.php/notes.pdf",
            downloadURL: nil, size: 3, modifiedAt: nil,
            observedRevision: scenario.remoteRevision, isSupported: true
        )
        let path = try LocalPathPolicy.destination(courseFolder: "Analisi", file: listing)
        #expect(path.value == "Analisi/Dispense/notes.pdf", "\(scenario.name)")

        // Seed the fixture at the reference path before reading the computed destination.
        let localFile = localDirectory.appendingPathComponent("notes.pdf")
        if let local = scenario.local { try Data(local.utf8).write(to: localFile) }

        let baseline = try scenario.baselineRevision.map { revision in
            Baseline(remoteID: listing.id, relativePath: try RelativePath("Analisi/Dispense/notes.pdf"),
                     sha256: Self.original, remoteRevision: revision, courseID: 9, moduleID: 4)
        }
        let remote = RemoteState(sha256: scenario.remoteHash, revision: listing.observedRevision)
        do {
            let store = try FileStore(root: root)
            let local = try await store.inspect(path)
            #expect(SyncPlanner.decide(baseline: baseline, local: local, remote: remote) == scenario.decision,
                    "\(scenario.name)")
        }
    }
}
