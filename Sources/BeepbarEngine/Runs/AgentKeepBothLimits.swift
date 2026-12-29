import BeepbarCore
import Foundation

// What an agent's keep-both is held to instead of a confirmation in the app (#603): a limit per
// rolling hour and a notice to the user. Both live on the engine actor and in memory only: a
// restart starts a new window and drops a notice that was still being gathered after a crash.

/// At most `limit` actions of an agent in any hour. Also what `sync` is held to (#386).
struct RollingHourLimit {
    let limit: Int
    /// One instant per action of the last hour, oldest first.
    private var taken: [Date] = []

    init(_ limit: Int) { self.limit = limit }

    /// The seconds to wait when taking `count` more now would pass the limit; `nil` when it would not.
    mutating func wait(toTake count: Int, at now: Date) -> Int? {
        // A clock set backwards must not lock the command out until it catches up.
        taken.removeAll { $0 <= now.addingTimeInterval(-3_600) || $0 > now }
        let excess = taken.count + count - limit
        guard excess > 0 else { return nil }
        guard excess <= taken.count else { return 3_600 }
        return max(1, Int(taken[excess - 1].addingTimeInterval(3_600).timeIntervalSince(now).rounded(.up)))
    }

    mutating func record(_ count: Int, at now: Date) {
        taken.append(contentsOf: repeatElement(now, count: count))
    }
}

struct AgentResolutionRuntime {
    static let closedPerHour = 20
    /// The first resolution waits this long for others, so a loop raises one notice.
    static let noticeDelay: TimeInterval = 30

    var closed = RollingHourLimit(closedPerHour)
    var noticeCount = 0
    /// The file and course of the first resolution being gathered.
    var noticeFile = ""
    var noticeCourse: String?
    var noticeTask: Task<Void, Never>?
}

extension BeepbarEngine {
    /// The runner's keep-both within the hourly limit. The caller holds the engine's slot, or asks
    /// for a dry run, which counts nothing.
    func limitedKeepBoth(
        _ id: UUID, runner: any SyncRunner, rootID: UUID, owner: SyncRootOwner, rootPath: String, dryRun: Bool, stamp: CourseStamp
    ) async throws -> KeepBothResult {
        let choices = try await runner.pendingChoices(rootID: rootID).choices
        let requested = choices.first { $0.id == PendingChoice.conflictID(id) }
        // Every open conflict of the file is closed together, and each counts.
        let sameFile = requested.map { r in choices.filter { $0.kind == .conflict && $0.path == r.path }.map(\.id) } ?? []
        let closing = sameFile.count
        if closing > 0, let wait = agentResolutions.closed.wait(toTake: closing, at: platform.clock.now()) {
            throw AgentCLIError.rateLimited(retryAfter: wait)
        }
        var result = try await runner.keepBoth(conflictID: id, rootID: rootID, owner: owner, rootPath: rootPath, dryRun: dryRun)
        guard case .kept = result.outcome else { return result }
        result.alsoClosed = sameFile.filter { $0 != requested?.id }
        guard !dryRun else { return result }
        agentResolutions.closed.record(max(closing, 1), at: platform.clock.now())
        if let requested, isCurrent(stamp) {
            gatherAgentNotice(path: requested.path, courseID: requested.courseID)
        }
        return result
    }

    private func gatherAgentNotice(path: String, courseID: Int64?) {
        guard state.settings.notificationsEnabled else { return }
        agentResolutions.noticeCount += 1
        guard agentResolutions.noticeTask == nil else { return }
        agentResolutions.noticeFile = path.split(separator: "/").last.map(String.init) ?? path
        agentResolutions.noticeCourse = state.courses.courses.first { $0.id == courseID }?.displayName
        // Counted as work, so a quitting host waits and the shutdown can still queue the notice.
        intake.beginWork()
        let clock = platform.clock
        let deadline = clock.now().addingTimeInterval(AgentResolutionRuntime.noticeDelay)
        agentResolutions.noticeTask = Task { [weak self, intake] in
            defer { intake.endWork() }
            guard (try? await clock.sleep(until: deadline)) != nil else { return }
            await self?.publishAgentNotice()
        }
    }

    private func publishAgentNotice() {
        // Cancelled after its wait ended: what is gathered now belongs to another notice.
        guard !Task.isCancelled else { return }
        let events = takeAgentNotice()
        if !events.isEmpty { publish(events, rejection: nil) }
    }

    /// Queues what has been gathered and returns the events to publish.
    func takeAgentNotice() -> [EngineEvent] {
        let count = agentResolutions.noticeCount
        let file = agentResolutions.noticeFile
        let course = agentResolutions.noticeCourse
        dropAgentNotice()
        guard count > 0, state.settings.notificationsEnabled else { return [] }
        enqueueAgentNotice(count: count, file: file, course: course)
        return [.notification]
    }

    func dropAgentNotice() {
        agentResolutions.noticeTask?.cancel()
        agentResolutions.noticeTask = nil
        agentResolutions.noticeCount = 0
    }
}
