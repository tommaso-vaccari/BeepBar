import BeepbarCore
import Foundation

extension BeepbarEngine {
    /// `.setCourseEnabled`. Refused (`.state`) over a list Moodle has not confirmed in this session:
    /// a restored list gets no records and selects nothing (#98). Also refused while a refresh or a
    /// rename of this course runs, and while a run is active (as 4.0.x `setCourse` does).
    func setCourseEnabled(_ id: Int64, enabled: Bool) -> CourseOutcome {
        guard let course = courseRuntime.list.first(where: { $0.id == id }) else { return .rejected(.notFound) }
        if let refusal = selectionRefusal(id) { return .rejected(refusal) }
        var selection = state.settings.enabledCourses
        if enabled { selection.insert(id) } else { selection.remove(id) }
        var outcome = CourseOutcome()
        if updateSettings([.enabledCourses(selection)]) { outcome.extra = [.settings] }
        if let index = state.courses.courses.firstIndex(where: { $0.id == id }) { state.courses.courses[index].isEnabled = enabled }
        if let store = platform.courseScopes, let rootID = authorizedRoot?.id {
            let folder = courseRuntime.folders[id] ?? state.courses.courses.first(where: { $0.id == id })?.folder
                ?? LocalPathPolicy.defaultCourseFolder(course.displayName)
            courseRuntime.folders[id] = folder
            let stamp = courseStamp
            let previous = courseRuntime.scopeWriteTask
            intake.beginWork()
            courseRuntime.scopeWriteTask = Task { [weak self, intake] in
                defer { intake.endWork() }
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

    /// Why the selection of this course cannot change right now; `nil` when it can.
    func selectionRefusal(_ id: Int64) -> EngineStatus? {
        guard !state.courses.recoveryBlocked, state.courses.freshness == .current else { return .state }
        guard !state.sync.isActive, !state.courses.isLoading, !courseRuntime.adoptingRoot, state.courses.renamingCourseID != id else { return .busy }
        // A configured folder that is not this account's, or not checked yet, takes no change (#581).
        if state.settings.rootID != nil, authorizedRoot == nil { return .state }
        return nil
    }

    /// The settings only the course and root commands change: `.updateSettings` refuses them.
    nonisolated static func isCourseOwned(_ change: SettingsChange) -> Bool {
        switch change {
        case .rootPath, .rootID, .enabledCourses: true
        default: false
        }
    }

    /// Whether the batch leaves `site`. Only its last site counts: settings apply in order.
    nonisolated static func changesSite(_ changes: [SettingsChange], from site: String?) -> Bool {
        // A double optional: `.moodleSite(nil)` names the default site and is not "no site".
        var newSite: String?? = nil
        for case .moodleSite(let v) in changes { newSite = .some(v) }
        guard let newSite else { return false }
        return MoodleSite.site(id: newSite).id != MoodleSite.site(id: site).id
    }

    /// 4.0.x ignores `setAutomaticSync` and `setAutomaticSyncInterval` while a sync is active.
    nonisolated static func changesAutomaticSync(_ changes: [SettingsChange]) -> Bool {
        changes.contains { if case .autoSync = $0 { true } else if case .autoSyncInterval = $0 { true } else { false } }
    }

    /// 4.0.x `selectSite`: course ids belong to one site, so the previous site's selection must not
    /// enable whatever course shares an id on the new one. Forgets the list, clears the selection and
    /// turns the courses of the configured folder off in its records, keeping folders and exclusions. Only
    /// a folder of the university being left is written to (#581): one with no recorded owner waits for a
    /// confirmation, which only its own university is offered (`contradicts`, #823), and another
    /// university's selection is not the one being given up.
    func siteChanged(from previousSite: String) -> [EngineEvent] {
        forgetCourses()
        _ = updateSettings([.enabledCourses([])])
        disableConfiguredRootScopes(ownedOn: previousSite)
        return [.courses]
    }

    /// Chained on `scopeWriteTask`, so it lands after the selections already submitted and before any
    /// later read of the records.
    private func disableConfiguredRootScopes(ownedOn siteID: String) {
        guard let store = platform.courseScopes, let rootID = state.settings.rootID else { return }
        let previous = courseRuntime.scopeWriteTask
        intake.beginWork()
        courseRuntime.scopeWriteTask = Task { [platform, intake] in
            defer { intake.endWork() }
            await previous?.value
            do {
                guard try await store.rootOwner(rootID: rootID)?.siteID == siteID else { return }
                try await store.disableScopes(rootID: rootID)
            } catch {
                platform.log.log(.error, "course selection of the previous site not cleared errorType=\(String(reflecting: type(of: error)))")
            }
        }
    }

    private func scopeWriteFailed(courseID: Int64, stamp: CourseStamp) {
        guard isCurrent(stamp) else { return }
        state.courses.renameErrors[courseID] = CourseMessages.saveSelectionFailed
        publish([.courses], rejection: nil)
    }
}
