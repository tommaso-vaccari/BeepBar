import Foundation

/// The settings keys of the recordings, as 4.0.x wrote them. The only place that spells them.
public enum RecordingsKey {
    private static let prefix = "io.github.tvaccari.beepbar."
    public static let enabled = prefix + "recordings-enabled.v1"
    /// Set while a listing-cache deletion has not been confirmed.
    public static let listingsDeletionPending = prefix + "recordings-listing-cache-deletion-pending.v1"
    /// Set by the Mac beside `sessionDiscarded`, and left alone by a deletion that failed.
    public static let sessionDeletionPending = prefix + "recordings-session-deletion-pending.v1"
    public static let sessionDiscarded = prefix + "recordings-session-discarded.v1"
    /// The lectures already seen, before the history was kept per account (#106).
    public static let acknowledged = prefix + "recordings-acknowledged.v1"
    public static let baselined = prefix + "recordings-baselined.v1"
    public static let historyNamespace = prefix + "recordings-history-namespace.v2"
    /// The files of a forgotten history are still to delete (the Mac's `studyDeletionPendingKey`).
    public static let historyDeletionPending = prefix + "study-deletion-pending.v1"
    /// Accounts whose rows in the history are still to erase ("Erase study data", #916). Nothing of theirs is
    /// read or written before they are gone.
    public static let accountErasurePending = prefix + "recordings-account-erasure-pending.v1"
    /// Where the student stopped in each lecture.
    public static let resume = prefix + "recordings-resume.v1"
    public static let summaries = prefix + "recordings-watch-summary.v1"
    public static let enhancedAudio = prefix + "recordings-enhanced-audio"
    public static let enhancedAudioKind = prefix + "recordings-enhanced-audio-kind"
    public static let expiryNotice = prefix + "recordings-expiry-notice.v1"
    /// The account whose student removed the address: the one of the WeBeep profile is not taken again.
    public static let emailDeclined = prefix + "recordings-email-declined.v1"
    public static func study(_ owner: Int) -> String { prefix + "recordings-study.v1.\(owner)" }
    public static let addedPrefix = prefix + "recordings-manual.v1."
    public static func added(_ owner: Int) -> String { addedPrefix + String(owner) }
    /// Where the value of `key` waits while another account's is in it (`RecordingsAccountSlot`).
    public static func parkedPrefix(_ key: String) -> String { key + ".account." }
}

/// `resume` and `summaries` hold one account's value each, with its `owner` inside, and 4.0.x and 4.1.0 read them
/// there. Sign-out keeps them (#916), so another account that writes moves the value aside instead of over it.
/// The account that used the key last is therefore where an older version looks for it: no migration.
public enum RecordingsAccountSlot {
    private struct Owned: Decodable { let owner: Int }

    /// `nil` for a value nobody can be told to own (damaged, or none).
    private static func owner(of data: Data?) -> Int? {
        data.flatMap { try? PropertyListDecoder().decode(Owned.self, from: $0) }?.owner
    }

    /// The value of `owner`, wherever it is. Another account's is never returned.
    public static func data(_ key: String, owner: Int, read: (String) -> Data?) -> Data? {
        let current = read(key)
        if self.owner(of: current) == owner { return current }
        let parked = read(RecordingsKey.parkedPrefix(key) + String(owner))
        return self.owner(of: parked) == owner ? parked : nil
    }

    /// `value` is `owner`'s. The other account's is moved aside first: a process that ends in between loses neither.
    public static func store(_ value: Data, in key: String, owner: Int, read: (String) -> Data?, write: (String, Data?) -> Void) {
        let current = read(key)
        if let other = self.owner(of: current), other != owner { write(RecordingsKey.parkedPrefix(key) + String(other), current) }
        write(key, value)
        let parked = RecordingsKey.parkedPrefix(key) + String(owner)
        if read(parked) != nil { write(parked, nil) }
    }

    /// Removes what is `owner`'s, and a value that cannot be told to be anybody's.
    public static func remove(_ key: String, owner: Int, read: (String) -> Data?, write: (String, Data?) -> Void) {
        if let current = read(key), self.owner(of: current) ?? owner == owner { write(key, nil) }
        let parked = RecordingsKey.parkedPrefix(key) + String(owner)
        if read(parked) != nil { write(parked, nil) }
    }
}

/// What `RecordingsKey.summaries` holds: one account's counts and minimal next-lecture targets,
/// by "code-year".
public struct StoredWatchSummaries: Codable, Equatable {
    public let owner: Int
    public let courses: [String: CourseWatchSummary]

    private enum CodingKeys: String, CodingKey { case owner, courses }

    public init(owner: Int, courses: [String: CourseWatchSummary]) {
        self.owner = owner
        self.courses = courses
    }

    public init(owner: Int, summaries: [RecmanCourseKey: CourseWatchSummary]) {
        self.init(owner: owner, courses: Dictionary(uniqueKeysWithValues: summaries.map {
            (Self.courseID(courseCode: $0.key.courseCode, academicYear: $0.key.academicYear), $0.value)
        }))
    }

    public static func courseID(courseCode: String, academicYear: Int) -> String { "\(courseCode)-\(academicYear)" }

    public var summaries: [RecmanCourseKey: CourseWatchSummary] {
        var result: [RecmanCourseKey: CourseWatchSummary] = [:]
        for (id, summary) in courses {
            // The year is after the last dash, whatever the code contains.
            guard let dash = id.lastIndex(of: "-"), let year = Int(id[id.index(after: dash)...]),
                  let key = RecmanCourseKey(courseCode: String(id[..<dash]), academicYear: year) else { continue }
            result[key] = summary
        }
        return result
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        owner = try values.decode(Int.self, forKey: .owner)
        courses = try values.decode([String: StoredCourseWatchSummary].self, forKey: .courses).mapValues(\.summary)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(owner, forKey: .owner)
        try values.encode(courses.mapValues { StoredCourseWatchSummary($0) }, forKey: .courses)
    }
}
