import Foundation

/// The ten course hues and how courses get them. One rule for the Mac and the engine, which each had a copy
/// (#1051): a hue is a position here and a stable id on disk; which colour it is belongs to each app's palette.
public enum CourseHues {
    /// In palette order. What is stored on disk: never rename or reuse one.
    public static let ids = ["blue", "violet", "magenta", "raspberry", "orange", "mustard", "olive", "emerald", "lagoon", "sky"]

    public struct Assignment: Equatable, Sendable {
        public var indices: [Int64: Int]
        /// The automatic colours allocated to courses that had none recorded: all a caller has to store.
        public var added: [Int64: Int]
    }

    /// A course keeps the colour the student chose, else the automatic one recorded for it, whatever else is
    /// added, removed or reordered. Only a course with neither gets a new one, in ascending id order: the least
    /// used by the courses present, lowest index first (so the next free one, then a wrap to the first).
    ///
    /// An index outside the palette is a hue this version does not know. As a choice it is ignored. As a recorded
    /// colour the course gets one to show, never in `added`: recording it would erase the unknown hue (#1051).
    /// Those courses are served before the new ones, so a new course with a lower id does not recolour them.
    public static func resolve(
        courseIDs: [Int64], chosen: [Int64: Int] = [:], automatic: [Int64: Int] = [:], count: Int = ids.count
    ) -> Assignment {
        func valid(_ index: Int?) -> Int? { index.flatMap { (0..<count).contains($0) ? $0 : nil } }
        var result = Assignment(indices: [:], added: [:])
        var usage = [Int](repeating: 0, count: count)
        var unknown: [Int64] = []
        var new: [Int64] = []
        for id in Set(courseIDs).sorted() {
            if let fixed = valid(chosen[id]) ?? valid(automatic[id]) {
                result.indices[id] = fixed
                usage[fixed] += 1
            } else if automatic[id] != nil {
                unknown.append(id)
            } else {
                new.append(id)
            }
        }
        func allocate(_ id: Int64) -> Int {
            let index = usage.indices.min { (usage[$0], $0) < (usage[$1], $1) }!
            usage[index] += 1
            result.indices[id] = index
            return index
        }
        for id in unknown { _ = allocate(id) }
        for id in new { result.added[id] = allocate(id) }
        return result
    }
}

/// One account's colours on one site, as 4.0.x stores them: `course id -> hue id`, both strings, so a version that
/// adds or reorders hues does not change what an old entry means. A hue id this version does not know is never
/// shown, replaced by an automatic one or dropped when something else is saved: a user who goes back and forth
/// between versions keeps it. Only the student's own choice or reset for that course replaces it.
///
/// `palette` is the order of the hues; the default is the one both apps use.
public struct CourseColorPreferences: Codable, Equatable, Sendable {
    /// What the student picked.
    public private(set) var hueIDs: [String: String]
    /// The colour each course was given the first time it was seen.
    public private(set) var automaticHueIDs: [String: String]

    public init(hueIDs: [String: String] = [:], automaticHueIDs: [String: String] = [:]) {
        self.hueIDs = hueIDs
        self.automaticHueIDs = automaticHueIDs
    }

    /// Entries written before `automaticHueIDs` existed decode with none.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hueIDs = try container.decodeIfPresent([String: String].self, forKey: .hueIDs) ?? [:]
        automaticHueIDs = try container.decodeIfPresent([String: String].self, forKey: .automaticHueIDs) ?? [:]
    }

    /// The index the student chose for `courseID`, or nil when nothing this version knows is stored.
    public func chosenIndex(for courseID: Int64, palette: [String] = CourseHues.ids) -> Int? {
        hueIDs[String(courseID)].flatMap { palette.firstIndex(of: $0) }
    }

    /// The choices of the given courses; a course without one is absent.
    public func chosen(for courseIDs: [Int64], palette: [String] = CourseHues.ids) -> [Int64: Int] {
        var result: [Int64: Int] = [:]
        for id in courseIDs { if let index = chosenIndex(for: id, palette: palette) { result[id] = index } }
        return result
    }

    /// The colour of every course, with what `recordAutomatic` has to store.
    public func assignment(for courseIDs: [Int64], palette: [String] = CourseHues.ids) -> CourseHues.Assignment {
        var automatic: [Int64: Int] = [:]
        // -1: recorded, but not a hue of this palette. Leaving the course out would read as never seen.
        for id in courseIDs { automatic[id] = automaticHueIDs[String(id)].map { palette.firstIndex(of: $0) ?? -1 } }
        return CourseHues.resolve(courseIDs: courseIDs, chosen: chosen(for: courseIDs, palette: palette), automatic: automatic, count: palette.count)
    }

    /// Records the automatic colour of the courses that have none, and nothing else.
    public mutating func recordAutomatic(for courseIDs: [Int64], palette: [String] = CourseHues.ids) {
        for (id, index) in assignment(for: courseIDs, palette: palette).added { automaticHueIDs[String(id)] = palette[index] }
    }

    /// Ignores an index outside the palette.
    public mutating func choose(_ index: Int, for courseID: Int64, palette: [String] = CourseHues.ids) {
        guard palette.indices.contains(index) else { return }
        hueIDs[String(courseID)] = palette[index]
    }

    /// Back to the automatic colour.
    public mutating func reset(courseID: Int64) { hueIDs[String(courseID)] = nil }
}
