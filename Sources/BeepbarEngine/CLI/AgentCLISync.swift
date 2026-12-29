import BeepbarCore
import Foundation

// `sync`, `status` and `runs` (#386). A sync started here is the menu's "Sync now": the same path,
// the same rules, and every choice it leaves pending stays for the app. Nothing here can accept a
// choice, confirm a folder or settle a removal. Outcomes and reasons are the words of the Mac
// terminal API (`docs/cli.md`).

/// The engine's sync state as `status` and `runs` see it.
public struct AgentCLISyncState: Sendable, Equatable {
    public var phase: EngineSyncState = .starting
    public var activeRunID: UUID?
    public var progress: SyncProgress?
    public var pendingChoiceCount = 0
    /// Finished runs of the current account and folder, oldest first.
    public var runs: [RunEnd] = []

    public init() {}
}

public enum AgentCLISyncStart: Sendable, Equatable {
    case started(UUID)
    case alreadyRunning(UUID)
    case refused(AgentCLIError)
}

/// What the sync commands ask of the engine.
public struct AgentCLISyncHost: Sendable {
    public var state: @Sendable () -> AgentCLISyncState
    /// One enabled course, or nil for all of them, for the account epoch given.
    public var start: @Sendable (Int64?, UInt64) async -> AgentCLISyncStart
    /// Stops the named run if it is the one going. Throws `AgentCLIError`.
    public var cancel: @Sendable (UUID, UInt64) async throws -> Void
    /// Returns when the run is over, or the calling task is cancelled. Nil: it left no record,
    /// because the account or the folder changed under it.
    public var ended: @Sendable (UUID) async -> RunEnd?

    public init(
        state: @escaping @Sendable () -> AgentCLISyncState,
        start: @escaping @Sendable (Int64?, UInt64) async -> AgentCLISyncStart,
        cancel: @escaping @Sendable (UUID, UInt64) async throws -> Void,
        ended: @escaping @Sendable (UUID) async -> RunEnd?
    ) {
        self.state = state
        self.start = start
        self.cancel = cancel
        self.ended = ended
    }
}

extension AgentCLI {
    func sync(courseID: Int64?, wait: Bool, in session: Session) async throws -> AgentCLIResponse {
        guard session.context.root != nil else { throw AgentCLIError.notReady }
        switch await dependencies.sync.start(courseID, session.scope.accountEpoch) {
        case .refused(let error): throw error
        case .alreadyRunning(let id):
            return .success(["outcome": "already_running", "runId": id.uuidString], exitCode: 1)
        case .started(let id):
            guard wait else { return .success(["outcome": "started", "runId": id.uuidString]) }
            let end = await dependencies.sync.ended(id)
            // Cancelling the command leaves the sync running.
            try Task.checkCancellation()
            guard let end else {
                return .success(["outcome": "superseded", "reason": "identity_changed", "runId": id.uuidString], exitCode: 4)
            }
            return .success(Self.fields(end), exitCode: Self.exitCode(end))
        }
    }

    func cancelSync(_ id: UUID, in session: Session) async throws -> AgentCLIResponse {
        // Stopping a run changes nothing in the folder, and a run can be going while it is still
        // being verified: no check, no network.
        guard session.context.root != nil || session.context.isFolderUnverified else { throw AgentCLIError.notReady }
        try await dependencies.sync.cancel(id, session.scope.accountEpoch)
        return .success(["outcome": "cancelling", "runId": id.uuidString])
    }

    func status() -> AgentCLIResponse {
        let state = dependencies.sync.state()
        return .success([
            "state": ReadModels.phase(state.phase),
            "runId": state.activeRunID.map { $0.uuidString as Any } ?? NSNull(),
            "progress": state.progress.map { ["completed": $0.completed, "total": $0.total] as Any } ?? NSNull(),
            "pendingChoiceCount": state.pendingChoiceCount,
            "lastRun": state.runs.last.map { Self.fields($0) as Any } ?? NSNull(),
        ])
    }

    func runs(id: UUID?) throws -> AgentCLIResponse {
        var runs = Array(dependencies.sync.state().runs.reversed())
        if let id {
            runs = runs.filter { $0.operationID == id }
            guard !runs.isEmpty else { throw AgentCLIError.notFound }
        }
        return .success(["items": runs.map(Self.fields), "total": runs.count, "nextOffset": NSNull()])
    }

    static func outcome(_ end: RunEnd) -> (outcome: String, reason: String?) {
        switch end.outcome {
        case .completed(let conflicts, let failures):
            (conflicts > 0 || failures > 0 || (end.pendingChoiceCount ?? 0) > 0 ? "completed_with_issues" : "completed", nil)
        case .cancelled: ("cancelled", nil)
        case .serviceFailure(let failure):
            switch failure {
            case .authenticationExpired: ("failed", "sign_in_expired")
            case .connectivity: ("failed", "offline")
            case .serviceUnavailable: ("failed", "service_unavailable")
            case .incompatibleResponse: ("failed", "incompatible_response")
            }
        case .pendingChoicesUnreadable: ("failed", "pending_choices_unreadable")
        case .localFailure: ("failed", "local_failure")
        case .pausedMidRun(let pause):
            switch pause {
            case .dataSaver(.hotspot): ("paused", "hotspot")
            case .dataSaver(.lowDataMode): ("paused", "low_data_mode")
            case .metered: ("paused", "metered")
            }
        case .unconfigured: ("blocked", "unconfigured")
        case .deferredWhileBusy: ("blocked", "folder_busy")
        case .credentialUnavailable: ("blocked", "credential_unavailable")
        }
    }

    static func exitCode(_ end: RunEnd) -> Int32 {
        switch outcome(end).outcome {
        case "completed": 0
        case "completed_with_issues": 3
        case "cancelled": 4
        default: 1
        }
    }

    static func fields(_ end: RunEnd) -> [String: Any] {
        let (outcome, reason) = outcome(end)
        var fields: [String: Any] = ["runId": end.operationID.uuidString, "trigger": end.trigger.rawValue, "outcome": outcome]
        fields["reason"] = reason
        fields["finishedAt"] = end.finishedAt.map(text)
        fields["pendingChoiceCount"] = end.pendingChoiceCount
        if let summary = end.summary {
            fields["counts"] = [
                "added": summary.added, "updated": summary.updated, "moved": summary.perCourse.reduce(0) { $0 + $1.moved },
                "unchanged": summary.unchanged, "preservedLocal": summary.preservedLocal,
                "conflicts": summary.conflicts, "failures": summary.failures,
            ]
        }
        return fields
    }
}

extension BeepbarEngine {
    nonisolated func agentSyncState() -> AgentCLISyncState {
        let snapshot = snapshot()
        var state = AgentCLISyncState()
        state.phase = snapshot.sync.phase
        state.activeRunID = snapshot.sync.activeOperationID
        state.progress = snapshot.sync.progress
        state.pendingChoiceCount = snapshot.choices.items.count
        state.runs = snapshot.sync.recentRuns.filter {
            $0.accountEpoch == snapshot.account.accountEpoch && $0.rootID == snapshot.settings.rootID
        }
        return state
    }

    /// `sync` for the agent CLI: what `.startSync` does, with an answer.
    func agentStartSync(courseID: Int64?, accountEpoch: UInt64) -> AgentCLISyncStart {
        guard !state.isShutDown, !intake.isClosing, state.account.accountEpoch == accountEpoch,
              state.root.state == .authorized else { return .refused(.notReady) }
        if let id = state.sync.activeOperationID { return .alreadyRunning(id) }
        if let courseID, !state.settings.enabledCourses.contains(courseID) {
            let unknown = state.courses.freshness == .current && !state.courses.courses.contains { $0.id == courseID }
            return .refused(unknown ? .notEnrolled : .notSelected)
        }
        guard !state.courses.recoveryBlocked else { return .refused(.notReady) }
        guard !state.choices.isBusy, !rootChange.isPending else { return .refused(.busy) }
        let now = platform.clock.now()
        if let wait = agentSyncStarts.wait(toTake: 1, at: now) { return .refused(.rateLimited(retryAfter: wait)) }
        let outcome = beginStartSync(courseID.map(SyncRunScope.course) ?? .all)
        if let rejection = outcome.rejection { return .refused(rejection == .busy ? .busy : .notReady) }
        guard let id = state.sync.activeOperationID else { return .refused(.notReady) }
        // Only a run that started counts.
        agentSyncStarts.record(1, at: now)
        stopNetworkWatch()
        publish(outcome.extra + [.syncStatus], rejection: nil)
        return .started(id)
    }

    func agentCancelSync(_ id: UUID, accountEpoch: UInt64) throws {
        guard !state.isShutDown, state.account.accountEpoch == accountEpoch else { throw AgentCLIError.stateChanged }
        guard state.sync.activeOperationID == id else { throw AgentCLIError.notFound }
        stopNetworkWatch()
        _ = cancelRun()
        publish([.syncStatus], rejection: nil)
    }

    /// Waits for the run `id` to stop being the active one. No timer: the publish that retires the
    /// run resumes the wait.
    func agentAwaitRun(_ id: UUID) async -> RunEnd? {
        if state.sync.activeOperationID == id {
            let waiter = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled { continuation.resume() }
                    else { runWaiters[waiter] = (id, continuation) }
                }
            } onCancel: {
                Task { await self.dropRunWaiter(waiter) }
            }
        }
        return state.sync.recentRuns.last { $0.operationID == id }
    }

    private func dropRunWaiter(_ waiter: UUID) {
        runWaiters.removeValue(forKey: waiter)?.continuation.resume()
    }

    /// Called by every publish.
    func resumeRunWaiters() {
        for (waiter, entry) in runWaiters where entry.run != state.sync.activeOperationID {
            runWaiters[waiter] = nil
            entry.continuation.resume()
        }
    }
}
