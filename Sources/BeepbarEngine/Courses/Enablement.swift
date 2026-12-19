import BeepbarCore
import Foundation

extension BeepbarEngine {
    /// `.setCourseEnabled`. Refused (`.state`) over a list Moodle has not confirmed in this session:
    /// a restored list gets no records and selects nothing (#98). Also refused while a refresh or a
    /// rename of this course runs, and while a run is active (as 4.0.x `setCourse` does).
    func setCourseEnabled(_ id: Int64, enabled: Bool) -> CourseOutcome {
        guard let course = courseRuntime.list.first(where: { $0.id == id }) else { return .rejected(.notFound) }
        guard !state.courses.recoveryBlocked, state.courses.freshness == .current else { return .rejected(.state) }
        guard !state.sync.isActive, !state.courses.isLoading, !courseRuntime.adoptingRoot, state.courses.renamingCourseID != id else { return .rejected(.busy) }
        var selection = state.settings.enabledCourses
        if enabled { selection.insert(id) } else { selection.remove(id) }
        var outcome = CourseOutcome()
        if updateSettings([.enabledCourses(selection)]) { outcome.extra = [.settings] }
        if let index = state.courses.courses.firstIndex(where: { $0.id == id }) { state.courses.courses[index].isEnabled = enabled }
        if let store = platform.courseScopes, let rootID = state.settings.rootID {
            let folder = courseRuntime.folders[id] ?? state.courses.courses.first(where: { $0.id == id })?.folder
                ?? LocalPathPolicy.defaultCourseFolder(course.displayName)
            courseRuntime.folders[id] = folder
            let stamp = courseStamp
            let previous = courseRuntime.scopeWriteTask
            courseRuntime.scopeWriteTask = Task { [weak self] in
                await previous?.value
                do {
                    try await store.upsertScope(SyncScope(rootID: rootID, courseID: id, displayName: course.displayName, localFolder: folder, enabled: enabled))
                } catch {
                    await self?.scopeWriteFailed(courseID: id, stamp: stamp)
                }
            }
        }
        return outcome
    }

    /// The settings only the course and root commands change: `.updateSettings` refuses them.
    nonisolated static func isCourseOwned(_ change: SettingsChange) -> Bool {
        switch change {
        case .rootPath, .rootID, .enabledCourses: true
        default: false
        }
    }

    /// 4.0.x ignores `setAutomaticSync` and `setAutomaticSyncInterval` while a sync is active.
    nonisolated static func changesAutomaticSync(_ changes: [SettingsChange]) -> Bool {
        changes.contains { if case .autoSync = $0 { true } else if case .autoSyncInterval = $0 { true } else { false } }
    }

    /// 4.0.x `selectSite`: course ids belong to one site, so the previous site's selection must not
    /// enable whatever course shares an id on the new one. Forgets the list, clears the selection and
    /// disables every scope of the root, ordered behind pending scope writes.
    func siteChanged() -> [EngineEvent] {
        forgetCourses()
        _ = updateSettings([.enabledCourses([])])
        if let store = platform.courseScopes, let rootID = state.settings.rootID {
            let previous = courseRuntime.scopeWriteTask
            courseRuntime.scopeWriteTask = Task {
                await previous?.value
                try? await store.disableAllScopes(rootID: rootID)
            }
        }
        return [.courses]
    }

    private func scopeWriteFailed(courseID: Int64, stamp: CourseStamp) {
        guard isCurrent(stamp) else { return }
        state.courses.renameErrors[courseID] = CourseMessages.saveSelectionFailed
        publish([.courses], rejection: nil)
    }
}
