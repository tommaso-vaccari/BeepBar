import Foundation

/// The encoded JSON of each read model, kept per generation: a read at an unchanged generation
/// returns the stored string without building or encoding anything (B4: encode once per change, not
/// per read). One entry per (model, arg); `COURSE(id)` entries are dropped when the generation
/// moves, so the cache never holds more than the models read since the last change.
public final class ReadModelCache: @unchecked Sendable {
    private struct Key: Hashable { let model: Int32; let arg: Int64 }
    private let lock = NSLock()
    private var generation: UInt64?
    private var entries: [Key: String?] = [:]
    /// How many times a document was built and encoded (tests assert it).
    public private(set) var encodeCount = 0

    public init() {}

    /// `build` runs only when no entry exists for this generation. A `nil` document (unknown course) is
    /// cached too.
    public func read(_ model: ReadModelID, arg: Int64 = 0, generation current: UInt64, build: () -> ReadModelJSON?) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if generation != current { entries.removeAll(keepingCapacity: true); generation = current }
        let key = Key(model: model.rawValue, arg: arg)
        if let hit = entries[key] { return hit }
        encodeCount += 1
        let json = build()?.compact()
        entries[key] = .some(json)
        return json
    }
}
