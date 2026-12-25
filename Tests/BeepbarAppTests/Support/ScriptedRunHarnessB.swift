import BeepbarCore
import Foundation

/// A module move no recovery can finish: its file is gone and something else is where it was going.
/// The engine finds it when it recovers the folder, and keeps the folder blocked.
func leaveAnUnresolvedModuleMove(in database: SyncDatabase, root: URL, rootID: UUID) async throws {
    try await database.upsertBaseline(rootID: rootID, baseline: Baseline(
        remoteID: "missing", relativePath: try RelativePath("missing.txt"), sha256: "missing", remoteRevision: "fixture",
        courseID: 2, moduleID: 99))
    try Data("unrelated".utf8).write(to: root.appending(path: "obstacle.txt"))
    try await database.beginModuleMove(PendingModuleMove(
        rootID: rootID, courseID: 2, moduleID: 99, action: .set, oldFolder: nil, newFolder: "Custom", lastKnownName: "Fixture",
        files: [PendingModuleMoveFile(
            remoteID: "missing", oldPath: try RelativePath("missing.txt"), newPath: try RelativePath("obstacle.txt"), source: .missing)]))
}
