import AppKit
import Testing
@testable import BeepbarApp

/// The record of the exceptions AppKit swallows (#793). `@MainActor` for `NSApplication`; the only
/// test that replaces `ExceptionLog.write`.
@MainActor
struct ExceptionLogTests {
    private final class Entries: @unchecked Sendable {
        var all: [(name: String, reason: String)] = []
    }

    @Test func whatAppKitReportsIsRecordedOnce() {
        let entries = Entries()
        let write = ExceptionLog.write
        defer { ExceptionLog.write = write }
        ExceptionLog.write = { name, reason, _ in
            if name == "BeepBarProbe" { entries.all.append((name, reason)) }
        }
        // Twice: a second install must not record the same exception twice, or call itself.
        ExceptionLog.install()
        ExceptionLog.install()
        NSApplication.shared.reportException(NSException(name: .init("BeepBarProbe"), reason: "why", userInfo: nil))
        #expect(entries.all.map(\.reason) == ["why"])
    }

    @Test func theStackKeepsImageAndSymbolInPiecesThatFitOneEntry() {
        let symbols = (0..<40).map { "\($0)   Beepbar                             0x0000000100001330 symbol\($0) + 72" }
        let parts = ExceptionLog.parts(of: symbols, frames: 30, limit: 100)
        #expect(parts.first?.hasPrefix("Beepbar symbol0 + 72 | Beepbar symbol1 + 72") == true)
        #expect(parts.allSatisfy { $0.utf8.count <= 100 })
        let frames = parts.flatMap { $0.components(separatedBy: " | ") }
        #expect(frames.count == 30)
        #expect(frames.last == "Beepbar symbol29 + 72")
        #expect(ExceptionLog.parts(of: []) == [])
    }
}
