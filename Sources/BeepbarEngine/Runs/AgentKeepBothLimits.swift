import BeepbarCore
import Foundation

// What an agent's keep-both is held to instead of a confirmation in the app (#603): a limit per
// rolling hour and a notice to the user. Both live on the engine actor and in memory only: a
// restart starts a new window and drops a notice that was still being gathered after a crash.

struct AgentResolutionRuntime {
    static let closedPerHour = 20
    /// The first resolution waits this long for others, so a loop raises one notice.
    static let noticeDelay: TimeInterval = 30

    /// One instant per conflict closed in the last hour, oldest first.
    private var closed: [Date] = []
    var noticeCount = 0
    /// The file and course of the first resolution being gathered.
    var noticeFile = ""
    var noticeCourse: String?
    var noticeTask: Task<Void, Never>?

    /// The seconds to wait when closing `count` more conflicts now would pass the limit; `nil` when it would not.
    mutating func wait(toClose count: Int, at now: Date) -> Int? {
        // A clock set backwards must not lock the command out until it catches up.
        closed.removeAll { $0 <= now.addingTimeInterval(-3_600) || $0 > now }
        let excess = closed.count + count - Self.closedPerHour
        guard excess > 0 else { return nil }
        guard excess <= closed.count else { return 3_600 }
        return max(1, Int(closed[excess - 1].addingTimeInterval(3_600).timeIntervalSince(now).rounded(.up)))
    }

    mutating func record(_ count: Int, at now: Date) {
        closed.append(contentsOf: repeatElement(now, count: count))
    }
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
        let closing = requested.map { r in choices.filter { $0.kind == .conflict && $0.path == r.path }.count } ?? 0
        if closing > 0, let wait = agentResolutions.wait(toClose: closing, at: platform.clock.now()) {
            throw AgentCLIError.rateLimited(retryAfter: wait)
        }
        let result = try await runner.keepBoth(conflictID: id, rootID: rootID, owner: owner, rootPath: rootPath, dryRun: dryRun)
        guard !dryRun, case .kept = result.outcome else { return result }
        agentResolutions.record(max(closing, 1), at: platform.clock.now())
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
