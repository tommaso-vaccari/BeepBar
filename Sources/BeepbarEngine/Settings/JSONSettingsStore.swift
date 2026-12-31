import Foundation

/// A JSON value of any shape. The store keeps the whole file as these so a key it does not know
/// (a newer build's, a UI's) survives a rewrite untouched.
// ponytail: only the engine writes this file, so JSON edge cases are not preserved (1e400, integers above Int64, 1.0 rewritten as 1); keep raw number text if a foreign writer ever matters.
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    init(_ value: SettingValue) {
        switch value {
        case .string(let v): self = .string(v)
        case .bool(let v): self = .bool(v)
        case .int(let v): self = .int(v)
        case .double(let v): self = .double(v)
        case .data(let v): self = .object(["data": .string(v.base64EncodedString())])
        case .strings(let v): self = .array(v.map { .string($0) })
        }
    }

    /// `nil` for a shape the engine has no type for; the value stays in the file.
    var settingValue: SettingValue? {
        switch self {
        case .bool(let v): return .bool(v)
        case .int(let v): return .int(v)
        case .double(let v): return .double(v)
        case .string(let v): return .string(v)
        case .array(let items):
            let strings = items.compactMap { item -> String? in
                if case .string(let s) = item { return s }
                return nil
            }
            return strings.count == items.count ? .strings(strings) : nil
        case .object(let o):
            guard o.count == 1, case .string(let text)? = o["data"], let data = Data(base64Encoded: text) else { return nil }
            return .data(data)
        case .null: return nil
        }
    }
}

/// Settings in one JSON object (`settings.json`). Loaded once; reads are dictionary lookups under a
/// lock and never touch the disk. Writes are coalesced: the first change after a write arms one
/// timer on the engine clock, and everything changed before it fires goes out in a single atomic
/// replace. `flush()` (called on shutdown) writes at once. A failed write is logged and retried by
/// the next change or flush; the in-memory values stay authoritative.
public final class JSONSettingsStore: SettingsStore, @unchecked Sendable {
    private let file: any SettingsFile
    private let clock: any EngineClock
    private let log: any EngineLog
    private let flushDelay: TimeInterval

    private let lock = NSLock()
    private var values: [String: JSONValue] = [:]
    private var dirty = false
    /// Set when the file exists but could not be read: it may hold settings this session cannot see,
    /// so nothing is ever written over it.
    private var diskReadOnly = false
    private var timer: (id: Int, task: Task<Void, Never>)?
    private var timerCount = 0
    /// Serializes writes so a timer flush and a shutdown flush never interleave.
    private let writeLock = NSLock()

    public init(file: any SettingsFile, clock: any EngineClock, log: any EngineLog, flushDelay: TimeInterval = 0.5) {
        self.file = file
        self.clock = clock
        self.log = log
        self.flushDelay = flushDelay
        load()
    }

    private func load() {
        do {
            guard let data = try file.read() else { return }
            do {
                values = try JSONDecoder().decode([String: JSONValue].self, from: data)
            } catch {
                log.log(.error, "settings file is corrupt, using defaults: \(error)")
                do { try file.moveAsideCorrupt() } catch {
                    diskReadOnly = true  // never write over bytes we could not set aside
                    log.log(.error, "could not move the corrupt settings file aside, not saving this session: \(error)")
                }
            }
        } catch {
            diskReadOnly = true
            log.log(.error, "settings file unreadable, keeping it untouched and not saving this session: \(error)")
        }
    }

    deinit {
        timer?.task.cancel()
        write()
    }  // pending changes of a store released without `flush()`

    public func value(_ key: String) -> SettingValue? { lock.withLock { values[key]?.settingValue } }

    public func keys(withPrefix prefix: String) -> [String]? { lock.withLock { values.keys.filter { $0.hasPrefix(prefix) } } }

    public func set(_ value: SettingValue?, for key: String) {
        let new = value.map(JSONValue.init)
        lock.lock()
        if values[key] == new {
            lock.unlock()
            return
        }
        values[key] = new
        dirty = true
        guard timer == nil, !diskReadOnly else {
            lock.unlock()
            return
        }
        timerCount += 1
        let id = timerCount
        let clock = clock, delay = flushDelay
        timer = (id, Task { [weak self] in
            do { try await clock.sleep(until: clock.now().addingTimeInterval(delay)) } catch { return }
            self?.timerFired(id)
        })
        lock.unlock()
    }

    public func flush() { _ = commit() }

    public func commit() -> Bool {
        let pending = lock.withLock { () -> Task<Void, Never>? in
            defer { timer = nil }
            return timer?.task
        }
        pending?.cancel()
        return write()
    }

    public func eraseSetAside() -> Bool {
        // A write under way uses the same temporary names.
        writeLock.lock()
        defer { writeLock.unlock() }
        do { try file.removeSetAside() } catch {
            log.log(.error, "copies of the settings file not deleted: \(error)")
            return false
        }
        return true
    }

    private func timerFired(_ id: Int) {
        let mine = lock.withLock { () -> Bool in
            guard timer?.id == id else { return false }
            timer = nil
            return true
        }
        if mine { write() }
    }

    @discardableResult
    private func write() -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        let snapshot = lock.withLock { () -> [String: JSONValue]? in
            guard dirty, !diskReadOnly else { return nil }
            dirty = false
            return values
        }
        // A failed read can hide keys we were asked to erase, even if set(nil) saw no change (#918).
        guard let snapshot else { return !diskReadOnly }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try file.replace(with: try encoder.encode(snapshot))
            return true
        } catch {
            lock.withLock { dirty = true }
            log.log(.error, "could not write the settings file: \(error)")
            return false
        }
    }
}
