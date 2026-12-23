import Foundation

/// The host's course list on screen (#464): 4.0.x `refreshOnWindowOpen`, `loadCourses`, `endOperation`
/// and `windowClosed`. Nothing here runs while the list is not visible. A host derives 4.0.x
/// `isPreparingCourseList` as: visible, connected, not recovery blocked, not loading, list not
/// `.current`, and a sync active.
struct CourseListVisibility {
    var visible = false
    /// A refresh is due as soon as one is allowed; the age of the list is judged then.
    var wantsRefresh = false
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
        if !visible { stopCourseWatch() }
    }

    func courseListConfirmed() {
        listVisibility.confirmation = (platform.clock.now(), state.account.accountEpoch, courseSite.id)
    }

    /// Called by `publish`: holds a due refresh while a sync or a folder adoption is going (#98), then
    /// starts it unless the list still answers for itself. Returns the events of a refresh it started.
    func startDueCourseRefresh() -> [EngineEvent] {
        guard listVisibility.visible, !state.isShutDown, !intake.isShuttingDown else { return [] }
        guard !state.sync.isActive, !courseRuntime.adoptingRoot else {
            // A list still waiting for the network is asked for again when the sync ends (4.0.x `endOperation`).
            if courseRuntime.watch != nil { listVisibility.wantsRefresh = true }
            return []
        }
        guard listVisibility.wantsRefresh else { return [] }
        listVisibility.wantsRefresh = false
        guard state.account.state == .connected, !state.courses.recoveryBlocked, !state.courses.isLoading,
              courseListIsDue else { return [] }
        let outcome = beginRefresh()
        return outcome.rejection == nil ? [.courses] : outcome.extra
    }

    private var courseListIsDue: Bool {
        guard state.courses.freshness == .current, state.courses.loadError == nil, let confirmed = listVisibility.confirmation,
              confirmed.epoch == state.account.accountEpoch, confirmed.siteID == courseSite.id else { return true }
        let age = platform.clock.now().timeIntervalSince(confirmed.at)
        return age < 0 || age >= Self.courseListLifetime
    }
}
