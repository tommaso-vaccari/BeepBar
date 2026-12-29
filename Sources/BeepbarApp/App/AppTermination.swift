import AppKit
import Foundation
import os

/// The quit of "Esci" (drain first, then `terminate`) and the timed waits it needs.
@MainActor final class AppTermination {
    /// True once "Esci" has finished its shutdown work and is about to call `NSApp.terminate`.
    /// `applicationShouldTerminate` then answers `.terminateNow` without waiting again (see
    /// `terminationReply`). Lives here rather than on `AppDelegate` because `NSApp.delegate` is
    /// SwiftUI's adaptor proxy, not our delegate object.
    private(set) var drained = false
    private(set) var inProgress = false

    /// The shutdown work of "Esci", done *before* `NSApp.terminate` is called.
    ///
    /// Why not just call `NSApp.terminate(nil)` and let `applicationShouldTerminate` wait with
    /// `.terminateLater`, as a quit from outside does: the menu's quit runs inside a main-queue job
    /// (the `Task { @MainActor in … }` hop that `StatusItemController` must use, issue #30). When
    /// `terminate` is called from inside a main-queue job and the delegate answers
    /// `.terminateLater`, AppKit spins a nested run loop that never runs main-actor work, so the
    /// task it waits for, the 5-second fallback and every later menu action all stall, and BeepBar
    /// never quits. `DispatchQueue.main.async` hangs the same way; only `perform(_:afterDelay:)`
    /// escapes, and it is banned on that path (issue #30). Verified with `scripts/probes/quit-probe`.
    ///
    /// So "Esci" winds the sync down first, here, while the main actor is free, waiting at most
    /// `timeout` as the outside path does, then sets `menuQuitDrained` so that `terminate` is
    /// answered `.terminateNow` with nothing left pending. Returns `false` when a quit is already
    /// on its way, so a second click on "Esci" does nothing.
    func drain(timeout: Duration, shutDown: () -> Task<Void, Never>?) async -> Bool {
        guard !inProgress else { return false }
        inProgress = true
        if let syncTask = shutDown() {
            BeepbarLog.lifecycle.notice("Menu quit waiting for active synchronization")
            await Self.wait(for: syncTask, atMost: timeout)
        }
        drained = true
        return true
    }

    /// What `applicationShouldTerminate` answers. After "Esci" has drained (`menuQuitDrained`) it
    /// is always `.terminateNow`, even if the sync outlived the timeout: answering `.terminateLater`
    /// on that path is exactly what hangs (`prepareForMenuQuit()`). A quit from outside waits for a
    /// sync still winding down; AppKit runs main-actor work while it waits on that path.
    nonisolated static func terminationReply(menuQuitDrained: Bool, hasPendingSync: Bool) -> NSApplication.TerminateReply {
        if menuQuitDrained { return .terminateNow }
        return hasPendingSync ? .terminateLater : .terminateNow
    }

    /// Waits until `task` finishes or `timeout` passes, whichever comes first. `task.value` ignores
    /// cancellation, so a task group would wait for the whole task; two unstructured tasks racing
    /// to resume one continuation stop at the first.
    nonisolated static func wait(for task: Task<Void, Never>, atMost timeout: Duration) async {
        let gate = FirstResume()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.arm(continuation)
            Task { await task.value; gate.resume() }
            Task { try? await Task.sleep(for: timeout); gate.resume() }
        }
    }

    /// `wait(for:atMost:)` that also cancels its timer when `task` finishes first, so a follow-up
    /// that ends in seconds leaves no sleeping task behind for the rest of the hold (#187). Kept
    /// apart from `wait(for:atMost:)`, which the quit path uses and `scripts/probes/quit-probe.sh` covers.
    /// It also ends when the waiting task is cancelled, without cancelling `task`: a dropped
    /// schedule gets its `completion` at once even when the follow-up keeps running (RB-001).
    nonisolated static func waitReleasingTimer(for task: Task<Void, Never>, atMost timeout: Duration) async {
        let gate = FirstResume()
        var timer: Task<Void, Never>?
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.arm(continuation)
                // A cancellation before `arm` found nothing to resume: checked again once armed.
                if Task.isCancelled { gate.resume(); return }
                Task { await task.value; gate.resume() }
                timer = Task { try? await Task.sleep(for: timeout); gate.resume() }
            }
        } onCancel: { gate.resume() }
        timer?.cancel()
    }
}

/// Resumes one continuation once, whichever caller comes first (`WeBeepAuthenticationController.wait`).
private final class FirstResume: Sendable {
    private let continuation = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation.withLock { $0 = continuation }
    }

    func resume() {
        let pending = continuation.withLock { value -> CheckedContinuation<Void, Never>? in
            defer { value = nil }
            return value
        }
        pending?.resume()
    }
}
