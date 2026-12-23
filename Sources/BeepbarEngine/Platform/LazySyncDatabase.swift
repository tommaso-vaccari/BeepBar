import BeepbarCore
import Foundation

/// The sync database, opened once on first need and never on the caller's thread: opening migrates
/// and writes, which a launch must not wait for. All the services of a root share one instance.
public actor LazySyncDatabase {
    private let open: @Sendable () throws -> SyncDatabase
    private var opening: Task<SyncDatabase, any Error>?

    /// The file at `url`, its folder created if missing.
    public init(url: URL) {
        self.init(open: {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try SyncDatabase(url: url)
        })
    }

    /// A database the host has already opened.
    public init(_ database: SyncDatabase) {
        self.init(open: { database })
    }

    init(open: @escaping @Sendable () throws -> SyncDatabase) {
        self.open = open
    }

    /// Callers that arrive while the file is being opened wait for that one. A failure reaches all of
    /// them and is not kept: the next call tries again.
    public func database() async throws -> SyncDatabase {
        let task = opening ?? Task.detached(priority: .userInitiated) { [open] in try open() }
        opening = task
        do {
            return try await task.value
        } catch {
            if opening == task { opening = nil }
            throw error
        }
    }
}
