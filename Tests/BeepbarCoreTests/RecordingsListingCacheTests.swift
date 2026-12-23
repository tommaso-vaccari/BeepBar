import Foundation
#if canImport(os)
import os
#endif
import Testing
@testable import BeepbarCore

/// The persisted listing cache: identity, atomicity, bounds, corruption and write economy.
/// An in-memory box stands for the disk, so nothing here waits or touches the real folder.
private final class MemoryBox: Sendable {
    struct State {
        var data: Data?
        var writes = 0
        var deletes = 0
        var deleteFails = false
        var loadFails = false
        var tooLarge = false
        /// Runs once the file has been read and before the read returns.
        var whileReading: (@Sendable () -> Void)?
    }
    let state = OSAllocatedUnfairLock(initialState: State())

    var storage: RecordingsListingCache.Storage {
        .init(
            load: { [self] in
                let (data, whileReading) = try state.withLock { s in
                    if s.loadFails { throw CocoaError(.fileReadUnknown) }
                    if s.tooLarge { throw RecordingsListingCache.FileTooLarge() }
                    return (s.data, s.whileReading)
                }
                whileReading?()
                return data
            },
            save: { [self] data in state.withLock { $0.data = data; $0.writes += 1 } },
            delete: { [self] in
                try state.withLock { s in
                    if s.deleteFails { throw CocoaError(.fileWriteUnknown) }
                    s.data = nil
                    s.deletes += 1
                }
            }
        )
    }
    var data: Data? { state.withLock { $0.data } }
    var writes: Int { state.withLock { $0.writes } }
    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
}

@Suite struct RecordingsListingCacheTests {
    private let key = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private let other = RecmanCourseKey(courseCode: "095857", academicYear: 2026)!

    private func recording(_ id: String, key: RecmanCourseKey, day: Int = 1, title: String = "Lesson") -> RecmanRecording {
        RecmanRecording(id: id, courseCode: key.courseCode, academicYear: key.academicYear, title: title,
                        recordedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(day) * 86_400), kind: "Lezione", duration: "97 min", size: "1 GB",
                        previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=\(id)")!)
    }

    private func cache(_ box: MemoryBox, maxEntries: Int = RecordingsListingCache.maxEntries, maxBytes: Int = RecordingsListingCache.maxBytes) -> RecordingsListingCache {
        RecordingsListingCache(storage: box.storage, maxEntries: maxEntries, maxBytes: maxBytes)
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func roundTripsAListingExactly() async {
        let box = MemoryBox()
        let first = cache(box)
        let list = [recording("a", key: key, day: 1), recording("b", key: key, day: 2, title: "Àccènti — “quote”")]
        first.store(list, for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: first.epoch)
        await first.settle()
        // A new object, as after a relaunch.
        let second = cache(box)
        let loaded = await second.load(owner: 7, site: "polimi")
        #expect(loaded == [.init(key: key, recordings: list, updatedAt: t0)])
    }

    @Test func anotherAccountOrSiteSeesNothingAndTheFileGoes() async {
        let box = MemoryBox()
        let writer = cache(box)
        writer.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: writer.epoch)
        await writer.settle()

        let otherAccount = cache(box)
        #expect(await otherAccount.load(owner: 8, site: "polimi").isEmpty)
        #expect(box.data == nil, "the previous identity's file is removed, not kept for later")

        let again = cache(box)
        again.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: again.epoch)
        await again.settle()
        let otherSite = cache(box)
        #expect(await otherSite.load(owner: 7, site: "other-site").isEmpty)
        #expect(box.data == nil)
    }

    @Test func aWriteForAnotherIdentityReplacesTheFileAndKeepsNothingOfTheOld() async throws {
        let box = MemoryBox()
        let store = cache(box)
        store.store([recording("old", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        store.store([recording("new", key: other)], for: other, updatedAt: t0, owner: 8, site: "polimi", epoch: store.epoch)
        await store.settle()
        let text = String(decoding: try #require(box.data), as: UTF8.self)
        #expect(!text.contains("old"))
        #expect(await cache(box).load(owner: 7, site: "polimi").isEmpty)
    }

    @Test func discardRemovesTheFileAndRefusesAStoreFromBefore() async {
        let box = MemoryBox()
        let store = cache(box)
        store.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        let before = store.epoch
        store.discard()
        // A save whose cycle began before the discard (turn-off, sign-out, account change).
        store.store([recording("late", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: before)
        await store.settle()
        #expect(box.data == nil)
        #expect(store.epoch != before)
        // After the discard a new cycle writes again.
        store.store([recording("fresh", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        #expect(box.data != nil)
    }

    @Test func aLoadThatStartedBeforeADiscardReturnsNothing() async {
        let box = MemoryBox()
        let store = cache(box)
        store.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        // A relaunched cache reads the file, and is discarded with the listing already in hand.
        let relaunched = cache(box)
        #expect(await cache(box).load(owner: 7, site: "polimi").count == 1)
        box.set { $0.whileReading = { relaunched.discard() } }
        #expect(await relaunched.load(owner: 7, site: "polimi").isEmpty)
        box.set { $0.whileReading = nil }
        await relaunched.settle()
        #expect(box.data == nil)
    }

    @Test func aFailedDeletionIsRetriedBeforeTheNextRead() async {
        let box = MemoryBox()
        let store = cache(box)
        store.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        box.set { $0.deleteFails = true }
        store.discard()
        await store.settle()
        #expect(box.data != nil)
        // Still failing: nothing is served from the file that should be gone.
        #expect(await store.load(owner: 7, site: "polimi").isEmpty)
        box.set { $0.deleteFails = false }
        #expect(await store.load(owner: 7, site: "polimi").isEmpty)
        #expect(box.data == nil)
    }

    @Test(arguments: [
        Data("not json".utf8),
        Data(#"{"version":1}"#.utf8),
        Data(#"{"version":99,"site":"polimi","owner":7,"entries":[]}"#.utf8),
        Data(),
    ])
    func damagedOrUnknownFilesAreIgnoredAndRemoved(_ bytes: Data) async {
        let box = MemoryBox()
        box.set { $0.data = bytes }
        let store = cache(box)
        #expect(await store.load(owner: 7, site: "polimi").isEmpty)
        #expect(box.data == nil)
    }

    @Test func anEntryThatDoesNotNameItsOwnCourseIsDropped() async throws {
        let box = MemoryBox()
        let store = cache(box)
        store.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        // The same bytes with the entry's course changed under its recordings.
        let original = try #require(box.data)
        var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var entries = try #require(object["entries"] as? [[String: Any]])
        entries[0]["courseCode"] = "111111"
        object["entries"] = entries
        let edited = try JSONSerialization.data(withJSONObject: object)
        box.set { $0.data = edited }
        let fresh = cache(box)
        #expect(await fresh.load(owner: 7, site: "polimi").isEmpty)
    }

    @Test func aFileOverTheBoundIsRemovedUnread() async {
        let box = MemoryBox()
        box.set { $0.data = Data("x".utf8); $0.tooLarge = true }
        let store = cache(box)
        #expect(await store.load(owner: 7, site: "polimi").isEmpty)
        #expect(box.data == nil)
    }

    @Test func anUnreadableFileIsKeptAndNotOverwritten() async {
        let box = MemoryBox()
        let first = cache(box)
        first.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: first.epoch)
        await first.settle()
        box.set { $0.loadFails = true }
        let second = cache(box)
        #expect(await second.load(owner: 7, site: "polimi").isEmpty)
        second.store([recording("b", key: other)], for: other, updatedAt: t0, owner: 7, site: "polimi", epoch: second.epoch)
        await second.settle()
        #expect(box.writes == 1, "a write that never saw the file would replace it")
        box.set { $0.loadFails = false }
        #expect(await cache(box).load(owner: 7, site: "polimi").count == 1)
    }

    @Test func anUnchangedListingWritesNothing() async {
        let box = MemoryBox()
        let store = cache(box)
        let list = [recording("a", key: key)]
        store.store(list, for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        #expect(box.writes == 1)
        store.store(list, for: key, updatedAt: t0.addingTimeInterval(600), owner: 7, site: "polimi", epoch: store.epoch)
        // Also across a relaunch, where the held copy is read back first.
        let relaunched = cache(box)
        relaunched.store(list, for: key, updatedAt: t0.addingTimeInterval(900), owner: 7, site: "polimi", epoch: relaunched.epoch)
        await store.settle()
        await relaunched.settle()
        #expect(box.writes == 1)
        relaunched.store(list + [recording("b", key: key, day: 2)], for: key, updatedAt: t0.addingTimeInterval(900), owner: 7, site: "polimi", epoch: relaunched.epoch)
        await relaunched.settle()
        #expect(box.writes == 2)
    }

    @Test func writingOneCourseKeepsTheOthersCachedBeforeTheyWereLoaded() async {
        let box = MemoryBox()
        let first = cache(box)
        first.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: first.epoch)
        await first.settle()
        // A sync refresh after a relaunch stores one course without a page having loaded the file.
        let second = cache(box)
        second.store([recording("b", key: other)], for: other, updatedAt: t0.addingTimeInterval(5), owner: 7, site: "polimi", epoch: second.epoch)
        await second.settle()
        let loaded = await cache(box).load(owner: 7, site: "polimi")
        #expect(Set(loaded.map(\.key)) == [key, other])
    }

    @Test func entriesAreBoundedAndTheLeastRecentlyUpdatedGoFirst() async throws {
        let box = MemoryBox()
        let store = cache(box, maxEntries: 2)
        let third = try #require(RecmanCourseKey(courseCode: "111111", academicYear: 2026))
        store.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        store.store([recording("b", key: other)], for: other, updatedAt: t0.addingTimeInterval(10), owner: 7, site: "polimi", epoch: store.epoch)
        store.store([recording("c", key: third)], for: third, updatedAt: t0.addingTimeInterval(20), owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        let loaded = await cache(box, maxEntries: 2).load(owner: 7, site: "polimi")
        #expect(Set(loaded.map(\.key)) == [other, third])
    }

    @Test func bytesAreBounded() async throws {
        let box = MemoryBox()
        let store = cache(box, maxBytes: 3_000)
        let many = (0..<4).compactMap { RecmanCourseKey(courseCode: "10000\($0)", academicYear: 2026) }
        for (index, course) in many.enumerated() {
            store.store((0..<4).map { recording("r\(index)-\($0)", key: course, day: $0) }, for: course, updatedAt: t0.addingTimeInterval(Double(index)), owner: 7, site: "polimi", epoch: store.epoch)
        }
        await store.settle()
        let data = try #require(box.data)
        #expect(data.count <= 3_000)
        let loaded = await cache(box, maxBytes: 3_000).load(owner: 7, site: "polimi")
        #expect(loaded.contains { $0.key == many[3] }, "the newest listing is the last to go")
    }

    @Test func theFileHoldsNoCredentials() async throws {
        let box = MemoryBox()
        let store = cache(box)
        store.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        let text = String(decoding: try #require(box.data), as: UTF8.self).lowercased()
        for word in ["cookie", "token", "password", "email", "webex"] { #expect(!text.contains(word)) }
    }

#if !os(Windows)
    @Test func fileStorageIsPrivateAtomicAndSweepsLeftovers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("listing-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecordingsListingCache(storage: RecordingsListingCache.fileStorage(directory: { folder }))
        store.store([recording("a", key: key)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        let file = folder.appendingPathComponent(RecordingsListingCache.fileName)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
        #expect(mode & 0o077 == 0)
        // A temporary left by a crash goes with the next write and with the discard.
        let leftover = folder.appendingPathComponent(".recordings-listings-crash.tmp")
        try Data("x".utf8).write(to: leftover)
        store.store([recording("b", key: key, day: 2)], for: key, updatedAt: t0, owner: 7, site: "polimi", epoch: store.epoch)
        await store.settle()
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(await RecordingsListingCache(storage: RecordingsListingCache.fileStorage(directory: { folder })).load(owner: 7, site: "polimi").count == 1)
        store.discard()
        await store.settle()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func fileStorageRefusesAnOversizedFileWithoutReadingIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("listing-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(RecordingsListingCache.fileName)
        try Data(count: 200).write(to: file)
        let store = RecordingsListingCache(storage: RecordingsListingCache.fileStorage(directory: { folder }, maxBytes: 100), maxBytes: 100)
        #expect(await store.load(owner: 7, site: "polimi").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
#endif
}
