import Foundation

// The course colours (#460). The engine knows ten hues by position and by stable id; which colour each one
// is belongs to every UI's palette (`AppPalette` on the Mac). Stored format and key are those of 4.0.x
// (`CourseColorStore`), so a choice made there is kept.

/// The ten hues and how courses get them (4.0.x `CoursePalette`).
enum CourseHues {
    /// In palette order. What is stored on disk: never rename, reorder or reuse one.
    static let ids = ["blue", "violet", "magenta", "raspberry", "orange", "mustard", "olive", "emerald", "lagoon", "sky"]

    struct Assignment: Equatable {
        var indices: [Int64: Int]
        /// The automatic colours allocated just now: all a caller has to store.
        var added: [Int64: Int]
    }

    /// A course keeps the colour the student chose, else the automatic one recorded for it, whatever else is
    /// added, removed or reordered. Only a course with neither gets a new one, in ascending id order: the least
    /// used by the courses present, lowest index first (so the next free one, then a wrap to the first).
    static func resolve(courseIDs: [Int64], chosen: [Int64: Int] = [:], automatic: [Int64: Int] = [:]) -> Assignment {
        func valid(_ index: Int?) -> Int? { index.flatMap { ids.indices.contains($0) ? $0 : nil } }
        var indices: [Int64: Int] = [:]
        var usage = [Int](repeating: 0, count: ids.count)
        var pending: [Int64] = []
        for id in Set(courseIDs).sorted() {
            if let fixed = valid(chosen[id]) ?? valid(automatic[id]) {
                indices[id] = fixed
                usage[fixed] += 1
            } else {
                pending.append(id)
            }
        }
        var added: [Int64: Int] = [:]
        for id in pending {
            let index = usage.indices.min { (usage[$0], $0) < (usage[$1], $1) }!
            usage[index] += 1
            indices[id] = index
            added[id] = index
        }
        return Assignment(indices: indices, added: added)
    }
}

/// One account's colours on one site, as 4.0.x stores them: `course id -> hue id`, both strings. A hue id this
/// version does not know is ignored for its course and kept when another choice is saved.
struct CourseColorPreferences: Codable, Equatable {
    var hueIDs: [String: String] = [:]
    /// The colour each course was given the first time it was seen.
    var automaticHueIDs: [String: String] = [:]

    init() {}

    /// Entries written before `automaticHueIDs` existed decode with none.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hueIDs = try container.decodeIfPresent([String: String].self, forKey: .hueIDs) ?? [:]
        automaticHueIDs = try container.decodeIfPresent([String: String].self, forKey: .automaticHueIDs) ?? [:]
    }

    static func indices(_ stored: [String: String], for courseIDs: [Int64]) -> [Int64: Int] {
        var result: [Int64: Int] = [:]
        for id in courseIDs { result[id] = stored[String(id)].flatMap { CourseHues.ids.firstIndex(of: $0) } }
        return result
    }
}

/// Reads and writes one account's entry. An entry that cannot be decoded is never replaced: colours are then
/// automatic and a choice is not saved.
struct CourseColorStore {
    let settings: any SettingsStore
    /// Course ids repeat across sites and accounts, so the entry belongs to both.
    let key: String

    init(settings: any SettingsStore, siteID: String, userID: Int) {
        self.settings = settings
        key = "\(EngineSettings.Key.courseColorsPrefix)\(siteID).\(userID)"
    }

    /// `nil` when an entry exists and cannot be read.
    func load() -> CourseColorPreferences? {
        switch settings.value(key) {
        case nil: CourseColorPreferences()
        case .data(let data)?: try? PropertyListDecoder().decode(CourseColorPreferences.self, from: data)
        default: nil
        }
    }

    /// Writes only when something changed; `false` when the entry is unreadable or cannot be written.
    @discardableResult
    func update(_ change: (inout CourseColorPreferences) -> Void) -> Bool {
        guard let before = load() else { return false }
        var preferences = before
        change(&preferences)
        guard preferences != before else { return true }
        guard let data = try? PropertyListEncoder().encode(preferences) else { return false }
        settings.set(.data(data), for: key)
        return true
    }

    /// Every course's colour. Writes once when a course is seen for the first time, never otherwise.
    func resolve(_ courseIDs: [Int64]) -> [Int64: Int] {
        let stored = load() ?? CourseColorPreferences()
        let assignment = CourseHues.resolve(
            courseIDs: courseIDs, chosen: CourseColorPreferences.indices(stored.hueIDs, for: courseIDs),
            automatic: CourseColorPreferences.indices(stored.automaticHueIDs, for: courseIDs))
        if !assignment.added.isEmpty {
            update { for (id, index) in assignment.added { $0.automaticHueIDs[String(id)] = CourseHues.ids[index] } }
        }
        return assignment.indices
    }
}

extension BeepbarEngine {
    /// `nil` until the account's id is known: at launch Moodle has not answered yet (as 4.0.x `courseColorScope`).
    private var courseColors: CourseColorStore? {
        (state.account.userID ?? ownership.identity.map { Int($0.owner.userID) }).map {
            CourseColorStore(settings: platform.settings, siteID: courseSite.id, userID: $0)
        }
    }

    /// The colour of every listed course. Without a known account the automatic ones, not recorded.
    func courseHues(for courseIDs: [Int64]) -> [Int64: Int] {
        courseColors?.resolve(courseIDs) ?? CourseHues.resolve(courseIDs: courseIDs).indices
    }

    /// `.setCourseColor`. Allowed during a run: it touches no file.
    func setCourseColor(_ id: Int64, hue: Int) -> CourseOutcome {
        guard CourseHues.ids.indices.contains(hue) else { return .rejected(.invalidArgument) }
        guard courseRuntime.list.contains(where: { $0.id == id }) else { return .rejected(.notFound) }
        guard let courseColors else { return .rejected(.state) }
        guard courseColors.update({ $0.hueIDs[String(id)] = CourseHues.ids[hue] }) else { return .rejected(.io) }
        rebuildCourseSnapshot()
        return CourseOutcome()
    }

    /// `.resetCourseColors`: the selected courses, the ones Settings lists, go back to their automatic colour.
    func resetCourseColors() -> CourseOutcome {
        guard let courseColors else { return .rejected(.state) }
        let selected = state.courses.courses.filter(\.isEnabled).map { String($0.id) }
        guard courseColors.update({ for id in selected { $0.hueIDs[id] = nil } }) else { return .rejected(.io) }
        rebuildCourseSnapshot()
        return CourseOutcome()
    }
}
