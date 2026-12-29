import BeepbarCore
import Foundation

// The folder check an agent command asks for. A Mac that has not opened its window has verified no
// folder (`RootAuthorization.unverified`), and only a course refresh or a run does: the command
// starts that same refresh, or joins the one going, and waits for it. There is no second way to
// verify a folder (#581), and nothing here grants, confirms or rebinds one.

/// What one waiting command asked about.
struct AgentFolderCheck: Equatable {
    var accountEpoch: UInt64
    var path: String
}

extension BeepbarEngine {
    /// How long a command waits for the check. The refresh itself goes on and ends on its own.
    static var agentFolderCheckLimit: TimeInterval { 30 }

    /// Returns once the folder's state answers the command: verified, refused, or still unverified
    /// after the time limit, when the command's own gate says `not_ready`. Throws what else the
    /// command has to answer. Does nothing unless the folder is unverified.
    func agentCheckFolder(accountEpoch: UInt64) async throws {
        guard !state.isShutDown, !intake.isShuttingDown, state.account.accountEpoch == accountEpoch,
              state.account.state == .connected, let path = state.settings.rootPath,
              rootAuthorization == .unverified else { return }
        let check = AgentFolderCheck(accountEpoch: accountEpoch, path: path)
        // A run or a folder adoption under way verifies it itself: only waited for.
        if !state.courses.isLoading, !courseRuntime.adoptingRoot, !state.sync.isActive, !isChangingCourseFolders {
            let outcome = beginRefresh(forCommand: true)
            publish(outcome.extra + [.courses], rejection: nil)
        }
        // A run makes its own refresh, maybe after this: its failure is this command's too.
        let refreshes = state.courses.isLoading || state.sync.isActive
        await agentAwaitFolderCheck(check)
        try Task.checkCancellation()
        guard !state.isShutDown, !intake.isShuttingDown else { throw AgentCLIError.cancelled }
        guard platform.settings.value(EngineSettings.Key.agentAccess) == .bool(true) else {
            throw AgentCLIError.agentAccessDisabled
        }
        guard state.account.accountEpoch == accountEpoch, state.settings.rootPath == path else { throw AgentCLIError.stateChanged }
        if state.account.state == .expired { throw AgentCLIError.signInExpired }
        if refreshes, rootAuthorization == .unverified, let error = courseRuntime.lastRefreshError { throw AgentCLIError(error) }
    }

    private func agentFolderCheckEnded(_ check: AgentFolderCheck) -> Bool {
        if state.isShutDown || intake.isShuttingDown { return true }
        if state.account.accountEpoch != check.accountEpoch || state.settings.rootPath != check.path { return true }
        if platform.settings.value(EngineSettings.Key.agentAccess) != .bool(true) { return true }
        guard !state.courses.isLoading, !courseRuntime.adoptingRoot else { return false }
        return rootAuthorization != .unverified || !state.sync.isActive
    }

    /// Resumed by the publish that ends the check, by the time limit or by cancellation.
    private func agentAwaitFolderCheck(_ check: AgentFolderCheck) async {
        guard !agentFolderCheckEnded(check) else { return }
        let waiter = UUID()
        let clock = platform.clock
        let deadline = clock.now().addingTimeInterval(Self.agentFolderCheckLimit)
        // On the actor, so it cannot fire before the waiter below is registered.
        let limit = Task { [weak self] in
            try await clock.sleep(until: deadline)
            await self?.dropFolderWaiter(waiter)
        }
        defer { limit.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() }
                else { folderWaiters[waiter] = (check, continuation) }
            }
        } onCancel: {
            Task { await self.dropFolderWaiter(waiter) }
        }
    }

    private func dropFolderWaiter(_ waiter: UUID) {
        folderWaiters.removeValue(forKey: waiter)?.continuation.resume()
    }

    /// Called by every publish.
    func resumeFolderWaiters() {
        for (waiter, entry) in folderWaiters where agentFolderCheckEnded(entry.check) {
            folderWaiters[waiter] = nil
            entry.continuation.resume()
        }
    }
}
