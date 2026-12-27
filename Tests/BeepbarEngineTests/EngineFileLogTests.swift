@testable import BeepbarHeadlessSwift
import Foundation
import Testing

@Suite struct EngineFileLogTests {
    @Test func keepsTheNewestLinesInTwoFilesOfLimitedSize() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = EngineFileLog(directory: folder, limit: 400)
        for entry in 0..<40 { log.log(.info, "entry \(entry)") }

        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["engine.log", "engine.log.1"])
        let texts = try ["engine.log.1", "engine.log"].map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
        #expect(texts.allSatisfy { !$0.isEmpty && $0.utf8.count <= 400 })
        let kept = texts.joined().split(separator: "\n").compactMap { $0.split(separator: " ").last.flatMap { Int($0) } }
        #expect(kept == Array((40 - kept.count)..<40), "in order, whole, and up to the last one")
    }
}
