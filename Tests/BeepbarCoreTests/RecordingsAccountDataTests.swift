import BeepbarCore
import Foundation
import Testing

/// What keeps one account's recordings data apart from another's now that sign-out keeps it (#916).
struct RecordingsAccountDataTests {
    private let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private let nothing = RecordingsSeenStore.Legacy(ids: [], baselines: [])

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("account-data-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func watch(_ store: RecordingsSeenStore, owner: Int) throws {
        _ = try store.seen(owner: owner, key: key, ids: ["a"], establishBaseline: true, legacy: nothing)
        _ = try store.applyProgress(owner: owner, key: key, id: "a", event: .manual(done: true))
    }

    private func isWatched(_ store: RecordingsSeenStore, owner: Int) throws -> Bool {
        try store.seenAndProgress(owner: owner, key: key, ids: ["a"], establishBaseline: false, legacy: nothing).progress["a"]?.isCompleted == true
    }

    @Test func erasingAnAccountLeavesTheOthers() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecordingsSeenStore(directory: { folder })
        try watch(store, owner: 1)
        try watch(store, owner: 2)
        try store.erase(owner: 1)
        #expect(try !isWatched(store, owner: 1))
        #expect(try store.seen(owner: 1, key: key, ids: ["a"], establishBaseline: false, legacy: nothing) == nil)
        #expect(try isWatched(store, owner: 2))
    }

    /// "Erase study data" leaves no byte of the account on disk, also not in pages SQLite freed or reshuffled before
    /// the erasure was asked for. Enough rows, with another account's between them, to split pages many times.
    @Test func nothingOfAnErasedAccountIsLeftInAnyFile() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecordingsSeenStore(directory: { folder }, namespace: nil, removeFile: RecordingsSeenStore.unlinkFile, durability: .unflushed)
        func ids(_ marker: String) -> [String] { (0..<600).map { "\(marker)-\(($0 * 7_919) % 600)-\(String(repeating: "x", count: 40))" } }
        for start in stride(from: 0, to: 600, by: 50) {
            for (owner, marker) in [(1, "erased"), (2, "kept")] {
                let batch = Array(ids(marker)[start..<start + 50])
                try store.acknowledge(owner: owner, key: key, ids: batch, legacy: nothing)
                _ = try store.applyProgress(owner: owner, key: key, ids: batch, event: .manual(done: true))
                _ = try store.applyProgress(owner: owner, key: key, ids: batch, event: .manual(done: false))
            }
        }
        try store.erase(owner: 1)
        // No journal or WAL stays behind, and the file holds only the other account's.
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(files == [store.databaseFileName])
        let bytes = try Data(contentsOf: folder.appendingPathComponent(store.databaseFileName))
        #expect(bytes.range(of: Data("erased-".utf8)) == nil)
        #expect(bytes.range(of: Data("kept-".utf8)) != nil)
    }

    @Test func erasingWithoutAFileCreatesNoneAndADamagedFileGoes() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecordingsSeenStore(directory: { folder })
        let file = folder.appendingPathComponent(store.databaseFileName)
        try store.erase(owner: 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try Data(repeating: 0x41, count: 4_096).write(to: file)
        try store.erase(owner: 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    /// The worker that takes over erases first and the one before writes nothing afterwards.
    @Test func nothingErasedComesBackThroughAReplacedWorker() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecordingsSeenStore(directory: { folder })
        try watch(store, owner: 1)
        let old = RecordingsSeenHistory(store: store)
        old.invalidate()
        let new = RecordingsSeenHistory(store: store, erasing: [1], after: old)
        let read = try await new.seenAndProgress(owner: 1, key: key, ids: ["a"], legacy: nothing)
        #expect(read.progress.isEmpty)
        await #expect(throws: CancellationError.self) {
            _ = try await old.applyProgress(owner: 1, key: key, id: "a", event: .manual(done: true))
        }
        #expect(try !isWatched(store, owner: 1))
    }

    @Test func aValueOfAnotherAccountIsMovedAsideAndNeverReturned() throws {
        var values: [String: Data] = [:]
        let read: (String) -> Data? = { values[$0] }
        let write: (String, Data?) -> Void = { values[$0] = $1 }
        func value(_ owner: Int) throws -> Data { try PropertyListEncoder().encode(RecordingResumePoints(owner: owner)) }
        let (first, second) = (try value(1), try value(2))
        RecordingsAccountSlot.store(first, in: "k", owner: 1, read: read, write: write)
        #expect(RecordingsAccountSlot.data("k", owner: 2, read: read) == nil)
        RecordingsAccountSlot.store(second, in: "k", owner: 2, read: read, write: write)
        #expect(values["k"] == second) // where 4.1.0 reads the last account's
        #expect(RecordingsAccountSlot.data("k", owner: 1, read: read) == first)
        RecordingsAccountSlot.store(first, in: "k", owner: 1, read: read, write: write)
        #expect(values == ["k": first, "k.account.2": second])
        RecordingsAccountSlot.remove("k", owner: 2, read: read, write: write)
        #expect(values == ["k": first])
        RecordingsAccountSlot.remove("k", owner: 1, read: read, write: write)
        #expect(values.isEmpty)
        // A value nobody can be told to own is nobody's to keep: 4.1.0 reads it as none and writes over it too.
        values["k"] = Data("damaged".utf8)
        #expect(RecordingsAccountSlot.data("k", owner: 1, read: read) == nil)
        RecordingsAccountSlot.store(first, in: "k", owner: 1, read: read, write: write)
        #expect(values == ["k": first])
    }
}
