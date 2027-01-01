import BeepbarCore
import Foundation

// The course colours (#460). Which hue a course gets, and the stored format, are `CourseHues` and
// `CourseColorPreferences` in Core, one rule for the Mac and the engine (#1051). The key is that of 4.0.x, so a
// choice made there is kept.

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
        // A value of a type the store does not know reads as nil too, but its key is there (#1051). The keys are
        // listed only while the account has no entry.
        case nil: settings.keys(withPrefix: key)?.contains(key) == true ? nil : CourseColorPreferences()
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

    /// Every course's colour. Never writes: it runs each time the course list is published (#1051).
    func hues(for courseIDs: [Int64]) -> [Int64: Int] {
        (load() ?? CourseColorPreferences()).assignment(for: courseIDs).indices
    }

    /// The course list was read: records a colour for the courses that have none. Writes once when a course is seen
    /// for the first time, never otherwise.
    func reconcile(_ courseIDs: [Int64]) { update { $0.recordAutomatic(for: courseIDs) } }
}

extension BeepbarEngine {
    /// `nil` until the account's id is known: at launch Moodle has not answered yet (as 4.0.x `courseColorScope`).
    private var courseColors: CourseColorStore? {
        (state.account.userID ?? ownership.identity.map { Int($0.owner.userID) }).map {
            CourseColorStore(settings: platform.settings, siteID: courseSite.id, userID: $0)
        }
    }

    /// The colour of every listed course. Without a known account the automatic ones.
    func courseHues(for courseIDs: [Int64]) -> [Int64: Int] {
        courseColors?.hues(for: courseIDs) ?? CourseHues.resolve(courseIDs: courseIDs).indices
    }

    /// A list was adopted, from Moodle or the saved one: its new courses keep the colour they get now. Nothing is
    /// recorded before the account is known.
    func recordCourseHues() { courseColors?.reconcile(courseRuntime.list.map(\.id)) }

    /// `.setCourseColor`. Allowed during a run: it touches no file.
    func setCourseColor(_ id: Int64, hue: Int) -> CourseOutcome {
        guard CourseHues.ids.indices.contains(hue) else { return .rejected(.invalidArgument) }
        guard courseRuntime.list.contains(where: { $0.id == id }) else { return .rejected(.notFound) }
        guard let courseColors else { return .rejected(.state) }
        let listed = courseRuntime.list.map(\.id)
        // The colours on screen are recorded first: one still unrecorded would be worked out again around the
        // choice, and another course would change colour. One write for both.
        guard courseColors.update({
            $0.recordAutomatic(for: listed)
            $0.choose(hue, for: id)
        }) else { return .rejected(.io) }
        rebuildCourseSnapshot()
        return CourseOutcome()
    }

    /// `.resetCourseColors`: the selected courses, the ones Settings lists, go back to their automatic colour.
    func resetCourseColors() -> CourseOutcome {
        guard let courseColors else { return .rejected(.state) }
        let selected = state.courses.courses.filter(\.isEnabled).map(\.id)
        let listed = courseRuntime.list.map(\.id)
        // A course that always had a choice has no automatic colour yet: it is given and recorded here, in the same
        // write, or it would change with the next choice.
        guard courseColors.update({
            for id in selected { $0.reset(courseID: id) }
            $0.recordAutomatic(for: listed)
        }) else { return .rejected(.io) }
        rebuildCourseSnapshot()
        return CourseOutcome()
    }
}
