import AppKit
import Testing
@testable import BeepbarApp

/// The record of the exceptions AppKit swallows (#793). `@MainActor` for `NSApplication`, which also
/// keeps these tests from overlapping: they are the only ones that touch `ExceptionLog`'s globals.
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
        ExceptionLog.reported.withLock { $0 = 0 }
        NSApplication.shared.reportException(NSException(name: .init("BeepBarProbe"), reason: "why", userInfo: nil))
        #expect(entries.all.map(\.reason) == ["why"])
    }

    private nonisolated(unsafe) static var forwarded = 0

    @Test func aRepeatingExceptionIsRecordedOnlyUpToTheLimit() {
        let entries = Entries()
        ExceptionLog.install()
        let write = ExceptionLog.write
        let original = ExceptionLog.original
        defer {
            ExceptionLog.write = write
            ExceptionLog.original = original
            ExceptionLog.reported.withLock { $0 = 0 }
        }
        ExceptionLog.reported.withLock { $0 = 0 }
        Self.forwarded = 0
        ExceptionLog.original = { _, _, _ in ExceptionLogTests.forwarded += 1 }
        ExceptionLog.write = { name, reason, _ in entries.all.append((name, reason)) }
        let exception = NSException(name: .init("BeepBarProbe"), reason: "again", userInfo: nil)
        for _ in 0..<(ExceptionLog.limit + 5) { NSApplication.shared.reportException(exception) }
        #expect(entries.all.count == ExceptionLog.limit + 1)
        #expect(entries.all.filter { $0.name == "BeepBarProbe" }.count == ExceptionLog.limit)
        #expect(entries.all.last?.name.hasSuffix("further exceptions are not logged") == true)
        // AppKit's implementation runs for every one of them.
        #expect(Self.forwarded == ExceptionLog.limit + 5)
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
