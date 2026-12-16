import Foundation

/// The last successful Recman listing of each course, kept on disk so Home and the course pages
/// can show lectures at launch while the archive (slow: a WebKit browser, several seconds per
/// course) is asked again in the background (stale-while-revalidate).
///
/// What this type guarantees, each covered by `RecordingsListingCacheTests`:
/// - **One identity per file.** The file names the WeBeep account (`owner`) and site it was
///   written for. A read for another account or site finds none of it and removes the file; a
///   write for another identity replaces it. A cache is never shown to anyone else.
/// - **Nothing secret.** Only what the archive table already shows (`RecmanRecording`): no
///   cookies, no tokens, no Webex player links, no seen or progress state (those live in
///   `RecordingsSeenStore`, which stays the only source of truth for them).
/// - **Off the main actor, in call order.** Every operation runs on one private serial queue,
///   enqueued synchronously under the caller's turn, so "store, then discard" ends with no file
///   and "discard, then store" with the new one. `discard()` also bumps an *epoch* at once: a
///   `store` that captured an older epoch (its cycle began before a turn-off, a sign-out or an
///   account change) is refused at commit time, so a late write can't bring a deleted cache back.
/// - **Atomic, private, bounded.** Written with `PrivateFile.replace` (0600, whole or not at
///   all); at most `maxEntries` courses (least recently updated go first) and `maxBytes` of
///   JSON. A file over the bound, damaged, or of a format this build doesn't know is ignored
///   and removed, never trusted.
/// - **No rewrite for nothing.** A listing equal to the stored one writes nothing, so a refresh
///   that finds the archive unchanged costs no disk write.
///
/// Compatibility: the file is `recordings-listings-v1.json` and carries `version`. A build that
/// doesn't know the file ignores it (it is a new name); a later build that finds a version it
/// doesn't read deletes it and lists as before. A cache is never required for correctness.
public final class RecordingsListingCache: @unchecked Sendable {
    public static let fileName = "recordings-listings-v1.json"
    public static let formatVersion = 1
    public static let maxEntries = 64
    public static let maxBytes = 4 * 1024 * 1024

    /// Where the bytes live: the app passes `fileStorage`, tests an in-memory box.
    public struct Storage: Sendable {
        public var load: @Sendable () throws -> Data?
        public var save: @Sendable (Data) throws -> Void
        public var delete: @Sendable () throws -> Void
        public init(load: @escaping @Sendable () throws -> Data?, save: @escaping @Sendable (Data) throws -> Void, delete: @escaping @Sendable () throws -> Void) {
            self.load = load
            self.save = save
            self.delete = delete
        }
    }

    /// `Storage.load` found a file over the bound without reading it: handled as a damaged one.
    public struct FileTooLarge: Error, Sendable { public init() {} }

    /// One course's cached listing.
    public struct Entry: Equatable, Sendable {
        public let key: RecmanCourseKey
        public let recordings: [RecmanRecording]
        public let updatedAt: Date
        public init(key: RecmanCourseKey, recordings: [RecmanRecording], updatedAt: Date) {
            self.key = key
            self.recordings = recordings
            self.updatedAt = updatedAt
        }
    }

    // MARK: Format

    private struct File: Codable, Equatable {
        var version: Int
        var site: String
        var owner: Int
        var entries: [StoredEntry]
    }

    private struct StoredEntry: Codable, Equatable {
        var courseCode: String
        var academicYear: Int
        var updatedAt: Date
        var recordings: [RecmanRecording]

        var entry: Entry? {
            guard let key = RecmanCourseKey(courseCode: courseCode, academicYear: academicYear),
                  recordings.allSatisfy({ $0.courseCode == courseCode && $0.academicYear == academicYear }) else { return nil }
            return Entry(key: key, recordings: recordings, updatedAt: updatedAt)
        }
    }

    // MARK: State

    private let storage: Storage
    private let maxEntries: Int
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "io.github.tvaccari.beepbar.recordings-listing-cache")
    private let lock = NSLock()
    private var currentEpoch = 0
    /// Queue-confined: what the file holds (nil: not read yet), kept to compare and merge.
    private var held: File?
    /// Queue-confined: a deletion failed; retried before the next read or write.
    private var deletionPending = false

    public init(storage: Storage, maxEntries: Int = RecordingsListingCache.maxEntries, maxBytes: Int = RecordingsListingCache.maxBytes) {
        self.storage = storage
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = maxBytes
    }

    /// Changes at every `discard()`; pass the value read before a cycle to `store`.
    public var epoch: Int { lock.withLock { currentEpoch } }

    // MARK: Operations

    /// The cached listings of `owner` at `site`, or none: no file, another identity's (removed),
    /// a file that can't be read right now (kept for the next try), or a damaged one (removed).
    /// Returns nothing too when `discard()` ran meanwhile.
    public func load(owner: Int, site: String) async -> [Entry] {
        let started = epoch
        return await withCheckedContinuation { continuation in
            queue.async {
                guard self.epoch == started else { continuation.resume(returning: []); return }
                let file = self.read(owner: owner, site: site)
                continuation.resume(returning: self.epoch == started ? (file?.entries.compactMap(\.entry) ?? []) : [])
            }
        }
    }

    /// Records `recordings` as `key`'s listing at `updatedAt`, unless the cache already holds
    /// exactly these recordings (nothing is written then) or `discard()` ran since `epoch` was
    /// read. Fire and forget: the write happens on the queue, in order after earlier calls.
    public func store(_ recordings: [RecmanRecording], for key: RecmanCourseKey, updatedAt: Date, owner: Int, site: String, epoch started: Int) {
        queue.async {
            guard self.epoch == started, var file = self.read(owner: owner, site: site) else { return }
            let stored = StoredEntry(courseCode: key.courseCode, academicYear: key.academicYear, updatedAt: updatedAt, recordings: recordings)
            if let existing = file.entries.first(where: { $0.courseCode == key.courseCode && $0.academicYear == key.academicYear }),
               existing.recordings == recordings { return }
            file.entries.removeAll { $0.courseCode == key.courseCode && $0.academicYear == key.academicYear }
            file.entries.append(stored)
            // Most recently updated first: what is trimmed is what the student went back to least.
            file.entries.sort { $0.updatedAt > $1.updatedAt }
            if file.entries.count > self.maxEntries { file.entries.removeLast(file.entries.count - self.maxEntries) }
            var data = try? Self.encoder.encode(file)
            while let encoded = data, encoded.count > self.maxBytes, file.entries.count > 1 {
                file.entries.removeLast()
                data = try? Self.encoder.encode(file)
            }
            guard let data, data.count <= self.maxBytes else { return }
            // The commit point: a discard that came after this call was enqueued runs after it.
            guard self.epoch == started else { return }
            do {
                try self.storage.save(data)
                self.held = file
            } catch {
                // Not written: the next listing of this course compares with what the file holds.
            }
        }
    }

    /// Forgets everything now and removes the file on the queue. A failed removal is retried
    /// before the next read or write; whatever survives it is still bound to its owner and
    /// site, and never read for another.
    /// `completion` runs on the queue once the removal has been tried, with whether the file is
    /// gone; a caller that must survive a relaunch records the failure (a flag it retries from).
    public func discard(completion: (@Sendable (Bool) -> Void)? = nil) {
        lock.withLock { currentEpoch += 1 }
        queue.async {
            self.held = nil
            self.deleteFile()
            completion?(!self.deletionPending)
        }
    }

    /// Returns once every operation enqueued before this call has finished; for tests and for
    /// callers that must not read the disk state earlier.
    public func settle() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    // MARK: Queue-confined

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    /// The file's content for this identity, creating an empty one in memory when there is none
    /// or it isn't this identity's (the stale file is removed). Nil only when the file can't be
    /// read right now, so a write can't replace what it never saw.
    private func read(owner: Int, site: String) -> File? {
        if deletionPending {
            deleteFile()
            if deletionPending { return nil }
        }
        if let held, held.owner == owner, held.site == site { return held }
        let empty = File(version: Self.formatVersion, site: site, owner: owner, entries: [])
        let data: Data?
        do { data = try storage.load() }
        catch is FileTooLarge { deleteFile(); held = empty; return empty }
        catch { return nil }
        guard let data else { held = empty; return empty }
        guard data.count <= maxBytes, let file = try? Self.decoder.decode(File.self, from: data),
              file.version == Self.formatVersion, file.owner == owner, file.site == site else {
            // Damaged, unknown, over the bound or another identity's: never used, removed.
            deleteFile()
            held = empty
            return empty
        }
        var kept = file
        // An entry that doesn't name its own course is damage, not data.
        kept.entries = file.entries.filter { $0.entry != nil }
        held = kept
        return kept
    }

    private func deleteFile() {
        do { try storage.delete(); deletionPending = false } catch { deletionPending = true }
    }

    // MARK: Files

    /// `recordings-listings-v1.json` in `directory`, private (0600 in a 0700 folder) and replaced
    /// whole, with any temporary file a crash left swept at each write.
    public static func fileStorage(directory: @escaping @Sendable () throws -> URL, maxBytes: Int = RecordingsListingCache.maxBytes) -> Storage {
        let tempPrefix = ".recordings-listings-"
        let tempSuffix = ".tmp"
        return Storage(
            load: {
                let url = try directory().appendingPathComponent(fileName)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { throw FileTooLarge() }
                if let size = attributes[.size] as? NSNumber, size.intValue > maxBytes { throw FileTooLarge() }
                return try Data(contentsOf: url)
            },
            save: { data in
                let folder = try directory()
                try PrivateFile.ensureDirectory(folder)
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(tempPrefix) && name.hasSuffix(tempSuffix) {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
                }
                try PrivateFile.replace(folder.appendingPathComponent(fileName), with: data, temporaryName: "\(tempPrefix)\(UUID().uuidString)\(tempSuffix)")
            },
            delete: {
                let folder = try directory()
                guard FileManager.default.fileExists(atPath: folder.path) else { return }
                var failure: (any Error)?
                for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name == fileName || (name.hasPrefix(tempPrefix) && name.hasSuffix(tempSuffix)) {
                    do { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) } catch { failure = failure ?? error }
                }
                if let failure { throw failure }
            }
        )
    }
}
