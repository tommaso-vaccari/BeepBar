import Foundation

/// The encoded JSON of each read model, kept for one (snapshot generation, inputs revision): a read at an
/// unchanged key returns the stored string without building or encoding anything (B4: encode once per
/// change, not per read). One entry per (model, arg); a newer key drops the older entries. A read older
/// than the cache's key (a slow reader holding an old snapshot) builds its document but stores nothing
/// and evicts nothing. The document's `generation` is always the snapshot's own, so a stored string
/// carries the generation of the key it is stored under.
public final class ReadModelCache: @unchecked Sendable {
    private struct Key: Hashable { let model: Int32; let arg: Int64 }
    private let lock = NSLock()
    private var current: (generation: UInt64, revision: UInt64)?
    private var entries: [Key: String?] = [:]
    private var encodes = 0

    public init() {}

    /// How many times a document was built and encoded, stale reads included (tests assert it).
    public var encodeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return encodes
    }

    /// `inputs`: what the engine cannot know; `nil` takes the engine's own, worked out only when there is something to build.
    /// `nil` for an unknown course (also cached). The build runs under the lock: it is a pure function
    /// of the arguments, so no caller can wait on anything but another build.
    public func read(_ model: ReadModelID, arg: Int64 = 0, snapshot: EngineSnapshot, inputs: PresentationInputs? = nil) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let key = (generation: snapshot.generation, revision: inputs?.revision ?? 0)
        if let current, (key.generation, key.revision) < (current.generation, current.revision) {
            encodes += 1
            return ReadModels.build(model, arg: arg, snapshot: snapshot, inputs: inputs ?? PresentationInputs(snapshot, for: model))?.compact()
        }
        if current == nil || current! != key { entries.removeAll(keepingCapacity: true); current = key }
        let entry = Key(model: model.rawValue, arg: arg)
        if let hit = entries[entry] { return hit }
        encodes += 1
        let json = ReadModels.build(model, arg: arg, snapshot: snapshot, inputs: inputs ?? PresentationInputs(snapshot, for: model))?.compact()
        entries[entry] = .some(json)
        return json
    }
}
