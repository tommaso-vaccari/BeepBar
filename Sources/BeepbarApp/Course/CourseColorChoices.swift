import BeepbarCore
import BeepbarEngine
import Foundation

/// What CourseColorChoices reads and changes of the app.
@MainActor protocol CourseColorHost: AnyObject {
    var engineHost: EngineHost { get }
    var siteInfo: WeBeepSiteInfo? { get }
    var selectedSite: MoodleSite { get }
    var operationDefaults: UserDefaults { get }
    var courseColorRevision: Int { get set }
}

/// The colours of the courses: the student's choices and what each course shows.
@MainActor final class CourseColorChoices {
    private unowned let host: any CourseColorHost
    /// The stored choices of `scope`, read once per scope instead of on every body.
    private var cache: (scope: CourseColorScope, preferences: CourseColorPreferences)?

    init(host: any CourseColorHost) {
        self.host = host
    }

    /// The stored choices changed: read them again and redraw what shows them.
    func forget() {
        cache = nil
        host.courseColorRevision += 1
    }

    /// Colours belong to one account on one site (`CourseColorStore`): nil while nobody is
    /// signed in, so no choice can be read for, or written to, the wrong account.
    var scope: CourseColorScope? {
        host.siteInfo.map { CourseColorScope(siteID: host.selectedSite.id, accountID: $0.userID) }
    }

    /// The palette index the student chose for each of `courseIDs` (courses without a choice
    /// are absent and keep their automatic colour).
    func chosenHues(for courseIDs: [Int64]) -> [Int64: Int] {
        guard let scope = scope else { return [:] }
        if cache?.scope != scope {
            cache = (scope, CourseColorStore(defaults: host.operationDefaults).load(scope))
        }
        return cache?.preferences.chosen(for: courseIDs) ?? [:]
    }

    /// «Colore» in the course menu. Writes only when the choice changes (`CourseColorStore`).
    func choose(_ paletteIndex: Int, for courseID: Int64) {
        guard scope != nil,
              host.engineHost.submit(.setCourseColor(id: courseID, hue: paletteIndex)) == .ok else { return }
        redraw()
    }

    /// The engine writes the choice; what is shown is read again once it has.
    private func redraw() {
        Task { [weak self] in
            guard let self else { return }
            // The controller owns this object: it stays alive across the await.
            let app = self.host
            await app.engineHost.settle()
            self.forget()
        }
    }

    /// The colour every course of `courseIDs` shows (chosen, else its automatic one), for Settings ›
    /// Aspetto's per-course list. The engine resolves and records the automatic ones.
    func resolvedHues(for courseIDs: [Int64]) -> [Int64: Int] {
        let hues = host.engineHost.viewState.courseHues
        let chosen = chosenHues(for: courseIDs)
        return Dictionary(courseIDs.compactMap { id in (hues[id] ?? chosen[id]).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// «Ripristina i colori della palette»: every selected course goes back to its automatic colour.
    func reset(_ courseIDs: [Int64]) {
        guard scope != nil, !courseIDs.isEmpty, host.engineHost.submit(.resetCourseColors) == .ok else { return }
        redraw()
    }
}
