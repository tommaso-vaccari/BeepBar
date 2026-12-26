import Foundation

/// Whose course colours these are: the Moodle site and the account on it. Course IDs repeat
/// across sites and accounts, so a choice made for one account is never shown to another
/// (the rule `RecordingsStudyState` follows for the watchlist).
nonisolated struct CourseColorScope: Equatable, Hashable, Sendable {
    let siteID: String
    let accountID: Int

    var defaultsKey: String { "\(CourseColorStore.keyPrefix)\(siteID).\(accountID)" }
}

/// The colours a student picked, for one `CourseColorScope`.
///
/// Stored as `courseID -> hue id` (strings, see `CourseHue.id`), not as palette positions, so a
/// future version can add or reorder hues without changing what an old choice means. Values this
/// version does not know are kept as they are and ignored when resolving: that course falls back
/// to its automatic colour, nothing else changes, and saving another choice does not erase the
/// unknown one (a user who goes back and forth between versions keeps their choice).
nonisolated struct CourseColorPreferences: Codable, Equatable, Sendable {
    /// What the student picked.
    private(set) var hueIDs: [String: String] = [:]
    /// The colour each course was given automatically the first time it was seen, so it never
    /// changes when other courses come and go (`CoursePalette.resolve`).
    private(set) var automaticHueIDs: [String: String] = [:]

    init(hueIDs: [String: String] = [:], automaticHueIDs: [String: String] = [:]) {
        self.hueIDs = hueIDs
        self.automaticHueIDs = automaticHueIDs
    }

    /// Entries written before `automaticHueIDs` existed decode with none.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hueIDs = try container.decodeIfPresent([String: String].self, forKey: .hueIDs) ?? [:]
        automaticHueIDs = try container.decodeIfPresent([String: String].self, forKey: .automaticHueIDs) ?? [:]
    }

    /// The recorded automatic colours as palette indices (unknown hues are skipped).
    func automatic(for courseIDs: [Int64]) -> [Int64: Int] {
        var result: [Int64: Int] = [:]
        for id in courseIDs { if let index = automaticHueIDs[String(id)].flatMap(CoursePalette.index(ofHue:)) { result[id] = index } }
        return result
    }

    mutating func recordAutomatic(_ added: [Int64: Int]) {
        for (id, index) in added where CoursePalette.hues.indices.contains(index) { automaticHueIDs[String(id)] = CoursePalette.hues[index].id }
    }

    /// The palette index chosen for `courseID`, or nil when nothing valid is stored.
    func chosenIndex(for courseID: Int64) -> Int? {
        hueIDs[String(courseID)].flatMap(CoursePalette.index(ofHue:))
    }

    /// Choices for the given courses, ready for `CoursePalette.resolve`.
    func chosen(for courseIDs: [Int64]) -> [Int64: Int] {
        var result: [Int64: Int] = [:]
        for id in courseIDs { if let index = chosenIndex(for: id) { result[id] = index } }
        return result
    }

    mutating func choose(paletteIndex: Int, for courseID: Int64) {
        guard CoursePalette.hues.indices.contains(paletteIndex) else { return }
        hueIDs[String(courseID)] = CoursePalette.hues[paletteIndex].id
    }

    /// Back to the automatic colour.
    mutating func reset(courseID: Int64) { hueIDs[String(courseID)] = nil }
}

/// Reads and writes `CourseColorPreferences` in `UserDefaults`, one entry per account and site.
///
/// Compatibility: before this feature nothing is stored, and a missing, unreadable or
/// wrong-typed entry reads as empty, so an upgrade (or a skipped release) shows the automatic
/// colours and creates nothing. Nothing is written until the student chooses a colour. Reading
/// never throws and never deletes: an entry this version cannot decode is left untouched.
nonisolated struct CourseColorStore {
    static let keyPrefix = "io.github.tvaccari.beepbar.course-colors.v1."

    let defaults: UserDefaults
    /// Called with the defaults key after every real write, so a test can count writes instead of
    /// comparing bytes (a rewrite of identical bytes would otherwise go unnoticed). Nil in the app.
    var writeObserver: (@Sendable (String) -> Void)?

    init(defaults: UserDefaults, writeObserver: (@Sendable (String) -> Void)? = nil) {
        self.defaults = defaults
        self.writeObserver = writeObserver
    }

    private func decode(_ scope: CourseColorScope) -> CourseColorPreferences? {
        guard let data = defaults.data(forKey: scope.defaultsKey) else { return CourseColorPreferences() }
        return try? PropertyListDecoder().decode(CourseColorPreferences.self, from: data)
    }

    func load(_ scope: CourseColorScope) -> CourseColorPreferences { decode(scope) ?? CourseColorPreferences() }

    /// The palette index of every course, allocating a colour to each course seen for the first
    /// time and recording it.
    ///
    /// Write rule: exactly one write, and only when at least one course has no recorded colour
    /// (a course with a chosen colour needs none). So an upgrading user's first call writes once;
    /// any later call with the same courses, a subset (removal, filtering) or courses that are
    /// already recorded writes nothing. A write per launch can only happen if each launch shows a
    /// course never seen before, i.e. cost stays proportional to new courses. An unreadable stored
    /// entry is left untouched (the colours are then computed but not recorded).
    func resolve(courseIDs: [Int64], in scope: CourseColorScope) -> [Int64: Int] {
        let preferences = load(scope)
        let assignment = CoursePalette.resolve(courseIDs: courseIDs, chosen: preferences.chosen(for: courseIDs), automatic: preferences.automatic(for: courseIDs))
        if !assignment.added.isEmpty { update(scope) { $0.recordAutomatic(assignment.added) } }
        return assignment.indices
    }

    /// Writes only when the choice changes the stored value. An entry that exists but cannot be
    /// decoded is not replaced (the original is preserved, as for the watchlist), so a choice
    /// made while it is unreadable is reported as not saved.
    @discardableResult
    func choose(paletteIndex: Int, for courseID: Int64, in scope: CourseColorScope) -> Bool {
        update(scope) { $0.choose(paletteIndex: paletteIndex, for: courseID) }
    }

    @discardableResult
    func reset(courseID: Int64, in scope: CourseColorScope) -> Bool {
        update(scope) { $0.reset(courseID: courseID) }
    }

    @discardableResult
    private func update(_ scope: CourseColorScope, _ change: (inout CourseColorPreferences) -> Void) -> Bool {
        guard var preferences = decode(scope) else { return false }
        let before = preferences
        change(&preferences)
        guard preferences != before, let data = try? PropertyListEncoder().encode(preferences) else { return false }
        defaults.set(data, forKey: scope.defaultsKey)
        writeObserver?(scope.defaultsKey)
        return true
    }

    /// Drops the colours other accounts saved on `siteID`: called when the signed-in account
    /// changes, like the other per-account stores, so a previous account's choices do not linger
    /// on the disk. Other sites are left alone.
    func forget(notOwnedBy accountID: Int, on siteID: String) {
        let keep = CourseColorScope(siteID: siteID, accountID: accountID).defaultsKey
        let sitePrefix = Self.keyPrefix + siteID + "."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(sitePrefix) && key != keep {
            defaults.removeObject(forKey: key)
        }
    }
}
