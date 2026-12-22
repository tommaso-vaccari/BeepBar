#if os(Windows)
import BeepbarEngine
import Foundation
import Testing
@testable import BeepbarHeadlessSwift

/// The C ABI shim (#463). Only Windows creates an engine. The engine slot is process-wide, so the
/// suite is serialized; no other suite creates an engine through the ABI.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct EngineShimTests {
    @Test func createMakesANewDataDirectoryUserOnly() async throws {
        let base = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let app = base.appendingPathComponent("app", isDirectory: true)

        let engine = try #require(create(try config(app: app, logs: base.appendingPathComponent("logs"))).engine)
        try expectOnlyUserCanAccess(app)
        await destroyAndWaitForRelease(engine)
    }
}

extension EngineShimTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-shim-\(UUID().uuidString)", isDirectory: true)
    }

    private func config(app: URL, logs: URL) throws -> String {
        let document: [String: Any] = [
            "schemaVersion": 1, "appDataDir": app.nativePath, "logDir": logs.nativePath, "language": "it", "channel": "stable",
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)
    }

    private func create(_ config: String) -> (engine: UnsafeMutableRawPointer?, status: Int32) {
        var status: Int32 = 0
        let engine = beepbarEngineCreate(config, &status)
        return (engine, status)
    }

    /// The slot is released on whichever thread drops the old engine last; wait for that itself.
    private func destroyAndWaitForRelease(_ engine: UnsafeMutableRawPointer) async {
        beepbarEngineDestroy(engine)
        await waitForFreeSlot()
    }

    private func waitForFreeSlot() async {
        await withCheckedContinuation { continuation in
            EngineSlot.shared.whenFree { continuation.resume() }
        }
    }
}
#endif
