import BeepbarCore
import Foundation

extension BeepbarEngine {
    /// `.setCourseEnabled`. Refused (`.state`) over a list Moodle has not confirmed in this session:
    /// a restored list gets no records and selects nothing (#98). Also refused while a refresh or a
    /// rename of this course runs. #457 adds the "sync active" refusal.
    func setCourseEnabled(_ id: Int64, enabled: Bool) -> CourseOutcome {
        guard let course = courseRuntime.list.first(where: { $0.id == id }) else { return .rejected(.notFound) }
        guard !state.courses.recoveryBlocked, state.courses.freshness == .current else { return .rejected(.state) }
        guard !state.courses.isLoading, state.courses.renamingCourseID != id else { return .rejected(.busy) }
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

    private func scopeWriteFailed(courseID: Int64, stamp: CourseStamp) {
        guard isCurrent(stamp) else { return }
        state.courses.renameErrors[courseID] = CourseMessages.saveSelectionFailed
        publish([.courses], rejection: nil)
    }
}
