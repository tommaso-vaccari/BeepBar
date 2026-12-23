import Foundation

/// The host's course list on screen (#464): 4.0.x `refreshOnWindowOpen`, `loadCourses`, `endOperation`
/// and `windowClosed`. Nothing here runs while the list is not visible, with two exceptions for a folder
/// change, as in 4.0.x: a dropped `.refreshCourses` is made again, and a new folder that needs a list
/// confirmed by Moodle (the saved one on screen, or records that cannot be read) asks for it. A host derives 4.0.x
/// `isPreparingCourseList` as: visible, connected, not recovery blocked, not loading, list not
/// `.current`, and a sync active.
struct CourseListVisibility {
    var visible = false
    /// A refresh is due as soon as one is allowed; the age of the list is judged then.
    var wantsRefresh = false
    /// The request in flight or owed came from `.refreshCourses`: it is owed whether the list is visible
    /// or not. Cleared once nothing is.
    var askedByHost = false
    /// A folder change dropped the request in flight: it is made again, however recent the list is.
    var replacementDue = false
    /// When Moodle last answered with this account's list on this site.
    var confirmation: (at: Date, epoch: UInt64, siteID: String)?
}

extension BeepbarEngine {
    /// How long a confirmed list answers for itself when it becomes visible again.
    static var courseListLifetime: TimeInterval { 300 }

    /// `.setCourseListVisible`. Hiding the list forgets a waiting refresh and ends the network watch
    /// (#168); only becoming visible brings either back. `publish` starts the refresh.
    func setCourseListVisible(_ visible: Bool) {
        listVisibility.visible = visible
        listVisibility.wantsRefresh = visible
        // Until Moodle answers, and for good offline, the saved list is what there is to show.
        if visible {
            readSavedCourseList()
        } else {
            if !listVisibility.askedByHost { listVisibility.replacementDue = false }
            stopCourseWatch()
        }
    }

    func courseListConfirmed() {
        listVisibility.confirmation = (platform.clock.now(), state.account.accountEpoch, courseSite.id)
    }

    /// Called by `switchRoot` before it retires the refresh in flight, whose answer is then ignored.
    func replaceDroppedCourseRefresh() {
        guard state.courses.isLoading, listVisibility.visible || listVisibility.askedByHost else { return }
        listVisibility.replacementDue = true
    }

    /// A list loaded across a rename or an Organize move would write the course records it read before
    /// it, old folder name included: the engine's own refreshes wait for them.
    var isChangingCourseFolders: Bool { state.courses.renamingCourseID != nil || state.isMovingFolders }

    /// Called by `publish`: holds a due refresh while a sync or a folder adoption is going (#98) or course
    /// folders are changing, then starts it unless the list still answers for itself. Returns what changed.
    func startDueCourseRefresh() -> [EngineEvent] {
        if !state.courses.isLoading, !listVisibility.replacementDue { listVisibility.askedByHost = false }
        guard listVisibility.visible || listVisibility.replacementDue, !state.isShutDown, !intake.isShuttingDown else { return [] }
        guard !state.sync.isActive, !courseRuntime.adoptingRoot else {
            // A list still waiting for the network is asked for again when the sync ends (4.0.x `endOperation`).
            if courseRuntime.watch != nil { listVisibility.wantsRefresh = true }
            return []
        }
        guard !isChangingCourseFolders else { return [] }
        let replacement = listVisibility.replacementDue
        guard replacement || listVisibility.wantsRefresh else { return [] }
        listVisibility.replacementDue = false
        listVisibility.wantsRefresh = false
        // An explicit refresh is accepted with recovery blocked; one of the list's own is not.
        guard state.account.state == .connected, !state.courses.isLoading,
              !state.courses.recoveryBlocked || listVisibility.askedByHost,
              replacement || courseListIsDue else { return [] }
        let outcome = beginRefresh()
        // An unreadable credential takes the account with it: the list on screen goes too.
        return outcome.rejection == nil || !outcome.extra.isEmpty ? [.courses] + outcome.extra : []
    }

    private var courseListIsDue: Bool {
        guard state.courses.freshness == .current, state.courses.loadError == nil, let confirmed = listVisibility.confirmation,
              confirmed.epoch == state.account.accountEpoch, confirmed.siteID == courseSite.id else { return true }
        let age = platform.clock.now().timeIntervalSince(confirmed.at)
        return age < 0 || age >= Self.courseListLifetime
    }
}
