import Foundation

/// The Webex player links (`RecordingStream.player`) found by earlier Plays, remembered so the next
/// Play of the same lecture can go straight to the stream API instead of walking Recman again.
///
/// What a hit saves: the archive entry (a single sign-on walk when the browser is new or the Mac
/// slept), the archive page probe and the preview page load, which is by far the longest part of a
/// Play (see docs/performance-plan.md, "Play to first frame"). A hit still asks Webex for a fresh
/// stream every time: the stream address is short-lived and tied to a sign-in, so it is never kept.
///
/// Invariants:
/// - Scoped to the WeBeep account and the recording: the key is `(owner, identity)`, and
///   `identity` carries academic year and course, because Recman reuses transfer ids across them.
///   A link remembered for one account is invisible to another even if the owner of the memory
///   forgot to clear it (the controller also clears it with every other per-account cache).
/// - A link is a hint, never a verdict: it expires after `timeToLive`, and the caller falls back to
///   the full lookup when Webex refuses it (`RecordingsBrowser.recoverStream` does exactly that) and
///   discards it on any failure, so a dead link costs one extra request once.
/// - Memory only: nothing is persisted, so quitting forgets every link.
/// - Bounded like the other per-account memories (`BoundedCache`).
public struct PlayerLinkMemory {
    struct Key: Hashable { let owner: Int; let identity: String }
    struct Entry { let url: URL; let storedAt: Date }

    /// How long a remembered link is trusted. Not a measured Webex limit (the loader link has no
    /// documented lifetime); it only bounds how long a link nobody confirmed is kept.
    public static let defaultTimeToLive: TimeInterval = 2 * 60 * 60

    public let timeToLive: TimeInterval
    private var entries: BoundedCache<Key, Entry>

    public init(capacity: Int, timeToLive: TimeInterval = PlayerLinkMemory.defaultTimeToLive) {
        entries = BoundedCache(capacity: capacity)
        self.timeToLive = timeToLive
    }

    public var count: Int { entries.count }

    public mutating func store(_ url: URL, owner: Int, identity: String, now: Date) {
        entries[Key(owner: owner, identity: identity)] = Entry(url: url, storedAt: now)
    }

    /// The remembered link, or nil when there is none, it expired or the clock went backwards
    /// (a stored time in the future cannot be trusted).
    public func link(owner: Int, identity: String, now: Date) -> URL? {
        guard let entry = entries[Key(owner: owner, identity: identity)] else { return nil }
        let age = now.timeIntervalSince(entry.storedAt)
        return age >= 0 && age < timeToLive ? entry.url : nil
    }

    public mutating func discard(owner: Int, identity: String) {
        entries[Key(owner: owner, identity: identity)] = nil
    }

    public mutating func removeAll() { entries.removeAll() }
}
