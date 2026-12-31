import BeepbarCore
import Foundation

/// The bytes of `settings.json` and nothing else, so the JSON store can be tested with a file that
/// fails, counts or lives in memory.
public protocol SettingsFile: Sendable {
    /// `nil` when the file does not exist.
    func read() throws -> Data?
    /// All or nothing: a failure leaves the previous contents.
    func replace(with data: Data) throws
    /// Moves an unreadable file out of the way (`settings.json.corrupt-<n>`) so the next
    /// `replace` starts clean and the bad bytes stay available for diagnosis.
    func moveAsideCorrupt() throws
    /// Deletes the copies of the settings left beside the file: the corrupt ones set aside and the temporary ones of a
    /// write cut off. They can hold the Watchlist and the progress of every account, which no erasure would reach
    /// otherwise (#918, T7). No default: a wrapper that did not forward it would do nothing and say it did.
    func removeSetAside() throws
}

/// `settings.json` in `directory`, written through `PrivateFile`: user-only from creation, replaced
/// atomically.
public struct PrivateSettingsFile: SettingsFile {
    public static let fileName = "settings.json"
    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    private var url: URL { directory.appendingPathComponent(Self.fileName) }

    public func read() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func replace(with data: Data) throws {
        try PrivateFile.ensureDirectory(directory)
        try PrivateFile.replace(url, with: data, temporaryName: ".settings-\(UUID().uuidString).tmp")
    }

    /// All are attempted; throws the first failure. No folder is nothing to delete.
    public func removeSetAside() throws {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: directory.path) } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return }
        var failure: (any Error)?
        for name in names where name.hasPrefix(Self.fileName + ".corrupt-") || name.hasPrefix(".settings-") && name.hasSuffix(".tmp") {
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    public func moveAsideCorrupt() throws {
        var n = 1
        while FileManager.default.fileExists(atPath: url.path + ".corrupt-\(n)") { n += 1 }
        try FileManager.default.moveItem(at: url, to: URL(fileURLWithPath: url.path + ".corrupt-\(n)"))
    }
}
