#if os(Windows)
@testable import BeepbarEngine
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct DPAPIRecordingsSessionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private func with(_ body: (URL, DPAPIRecordingsSession) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BeepbarRecordingsSession-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory, DPAPIRecordingsSession(directory: directory))
    }

    @Test func roundTripsAndNeverStoresPlaintext() throws {
        try with { directory, store in
            #expect(try store.load(now: start) == nil)
            #expect(try store.expirationDate(now: start) == nil)
            try store.save(Data("synthetic-cookie".utf8), now: start)
            #expect(try store.load(now: start) == Data("synthetic-cookie".utf8))
            let blob = try Data(contentsOf: directory.appendingPathComponent(DPAPIRecordingsSession.fileName))
            #expect(blob.range(of: Data("synthetic-cookie".utf8)) == nil)
        }
    }

    /// The ten days run from the sign-in: writing renewed cookies does not extend them.
    @Test func savingAgainKeepsTheFirstDate() throws {
        try with { _, store in
            try store.save(Data("one".utf8), now: start)
            try store.save(Data("two".utf8), now: start + 4 * day)
            #expect(try store.expirationDate(now: start + 4 * day) == start + 10 * day)
            #expect(try store.load(now: start + 10 * day - 1) == Data("two".utf8))
        }
    }

    /// #918 A10-F02: the replaced session's date is not the new sign-in's.
    @Test func aNewSignInStartsTheDaysAgain() throws {
        try with { _, store in
            try store.save(Data("one".utf8), now: start)
            try store.save(Data("two".utf8), newSignIn: true, now: start + 8 * day)
            #expect(try store.expirationDate(now: start + 8 * day) == start + 18 * day)
        }
    }

    @Test func anExpiredSessionIsDeletedAndTheNextOneStartsAgain() throws {
        try with { directory, store in
            try store.save(Data("one".utf8), now: start)
            #expect(try store.load(now: start + 10 * day) == nil)
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(DPAPIRecordingsSession.fileName).path))
            try store.save(Data("two".utf8), now: start + 11 * day)
            #expect(try store.expirationDate(now: start + 11 * day) == start + 21 * day)
        }
    }

    /// #918 A10-F02: a page left open saves renewed cookies over a session that has just ended. Only a sign-in may
    /// start the ten days again.
    @Test func savingOverAnExpiredSessionKeepsItsDate() throws {
        try with { _, store in
            try store.save(Data("one".utf8), now: start)
            try store.save(Data("two".utf8), now: start + 11 * day)
            #expect(try store.expirationDate(now: start + 11 * day) == start + 10 * day)
            #expect(try store.load(now: start + 11 * day) == nil)
        }
    }

    /// A clock that went back must not make the session last longer.
    @Test func aDateInTheFutureHasExpired() throws {
        try with { _, store in
            try store.save(Data("one".utf8), now: start)
            #expect(try store.load(now: start - 1) == nil)
        }
    }

    /// #918 A10-F02: a date that cannot be read is not a first save.
    @Test func aSaveThatCannotReadTheDateKeepsTheSavedSession() throws {
        try with { _, store in
            try store.save(Data("one".utf8), now: start)
            #expect(throws: CocoaError.self) {
                try store.save(Data("two".utf8), newSignIn: false, now: start + day) { throw CocoaError(.fileReadUnknown) }
            }
            #expect(try store.load(now: start + day) == Data("one".utf8))
            #expect(try store.expirationDate(now: start + day) == start + 10 * day)
        }
    }

    /// Not a session BeepBar can read: the vault drops what it cannot decode. Only a sign-in writes over it.
    @Test func aDamagedFileReadsAsUndecodableAndASignInReplacesIt() throws {
        try with { directory, store in
            try store.save(Data("one".utf8), now: start)
            try Data("garbage".utf8).write(to: directory.appendingPathComponent(DPAPIRecordingsSession.fileName))
            #expect(try store.load(now: start) == Data())
            #expect(throws: CocoaError.self) { try store.save(Data("two".utf8), now: start + day) }
            try store.save(Data("two".utf8), newSignIn: true, now: start + day)
            #expect(try store.expirationDate(now: start + day) == start + 11 * day)
        }
    }

    /// The first launch: the path is missing, not only the file (ERROR_PATH_NOT_FOUND).
    @Test func aMissingParentFolderHasNoSession() throws {
        try with { directory, _ in
            let store = DPAPIRecordingsSession(directory: directory.appendingPathComponent("Beepbar", isDirectory: true))
            #expect(try store.load(now: start) == nil)
            try store.delete()
        }
    }

    @Test func deleteRemovesTheFileAndLeftovers() throws {
        try with { directory, store in
            try store.delete()
            try store.save(Data("one".utf8), now: start)
            try Data("x".utf8).write(to: directory.appendingPathComponent(".recordings-session-left.tmp"))
            try store.delete()
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }
}
#endif
