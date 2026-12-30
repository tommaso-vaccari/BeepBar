#if os(Windows)
import BeepbarCore
import Foundation

/// The Polimi session of the recordings between launches (the Mac's `RecordingsSessionStore`): the vault's bytes
/// encrypted with DPAPI for the current user. The date of the sign-in is inside, so that the ten days cannot be
/// extended by touching the file.
public struct DPAPIRecordingsSession: Sendable {
    public static let fileName = "recordings-session.dpapi"
    public static let maximumAge: TimeInterval = 10 * 24 * 60 * 60
    private static let tempPrefix = ".recordings-session-"
    private static let tempSuffix = ".tmp"
    private static let dateLength = MemoryLayout<UInt64>.size

    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    private var url: URL { directory.appendingPathComponent(Self.fileName) }

    /// Empty when the file is there and cannot be decrypted: the vault calls it undecodable and drops it. Throws when
    /// it cannot be read, which says nothing about the session.
    public func load(now: Date = Date()) throws -> Data? {
        guard let blob = try read() else { return nil }
        guard let (created, bytes) = Self.open(blob) else { return Data() }
        guard Self.expiration(created, now: now) > now else {
            try delete()
            return nil
        }
        return bytes
    }

    public func expirationDate(now: Date = Date()) throws -> Date? {
        try read().flatMap(Self.open).map { Self.expiration($0.created, now: now) }
    }

    public func save(_ data: Data, newSignIn: Bool = false, now: Date = Date()) throws {
        let previous = newSignIn ? nil : (try? read()).flatMap { $0 }.flatMap(Self.open)?.created
        let created = previous.flatMap { Self.expiration($0, now: now) > now ? $0 : nil } ?? now
        var plain = withUnsafeBytes(of: created.timeIntervalSince1970.bitPattern.littleEndian) { Data($0) }
        plain.append(data)
        guard let blob = DPAPICredentialStore.protect(plain) else { throw CocoaError(.fileWriteUnknown) }
        try PrivateFile.ensureDirectory(directory)
        try? sweep()
        try PrivateFile.replace(url, with: blob, temporaryName: "\(Self.tempPrefix)\(UUID().uuidString)\(Self.tempSuffix)")
    }

    /// The session and every leftover temporary file, attempting all; throws the first failure.
    public func delete() throws {
        if try FileCredentialStore.isAbsent(directory) { return }
        let session = Result { if try !FileCredentialStore.isAbsent(url) { try FileManager.default.removeItem(at: url) } }
        try sweep()
        try session.get()
    }

    public var storage: RecmanSessionVault.Storage {
        .init(load: { try load() }, save: { try save($0, newSignIn: $1) }, delete: { try delete() }, expirationDate: { try expirationDate() })
    }

    private func read() throws -> Data? {
        if try FileCredentialStore.isAbsent(url) { return nil }
        return try Data(contentsOf: url)
    }

    private func sweep() throws {
        var failure: (any Error)?
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasPrefix(Self.tempPrefix) && name.hasSuffix(Self.tempSuffix) {
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    /// A date after `now` means that the clock went back: expired, as on the Mac.
    private static func expiration(_ created: Date, now: Date) -> Date {
        created > now ? now : created.addingTimeInterval(maximumAge)
    }

    private static func open(_ blob: Data) -> (created: Date, bytes: Data)? {
        guard let plain = DPAPICredentialStore.unprotect(blob), plain.count >= dateLength else { return nil }
        let bits = plain.prefix(dateLength).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let seconds = Double(bitPattern: bits)
        guard seconds.isFinite else { return nil }
        return (Date(timeIntervalSince1970: seconds), Data(plain.dropFirst(dateLength)))
    }
}
#endif
