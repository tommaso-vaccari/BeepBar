import Foundation
import Testing
@testable import BeepbarCore

@Suite(.serialized) struct RootOperationGateTests {
    /// Sync waits only for Materials snapshots. Cancellation stops that wait and never runs
    /// the body; other exclusive operations retain their existing immediate busy behavior.
    @Test func syncWaitsForListingAndCanCancel() async throws {
        let gate = RootOperationGate()
        let listing = try await gate.acquire(.listingMaterials(UUID()))
        let task = Task {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true) { true }
        }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await gate.currentOperation() != nil)
        await listing.release()
        let move = try await gate.acquire(.movingLocalFile(UUID()))
        await #expect(throws: RootOperationGateError.self) {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true) { true }
        }
        await move.release()
        #expect(await gate.currentOperation() == nil)
    }

    /// Lets a test control the gate's 100 ms wait: each wait reports itself and blocks until released.
    private actor WaitGate {
        private var requests = 0
        private var finished = false
        private var requestWaiters: [CheckedContinuation<Void, Never>] = []
        private var pending: [CheckedContinuation<Void, Never>] = []

        func sleep() async {
            requests += 1
            let waiters = requestWaiters
            requestWaiters = []
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { pending.append($0) }
        }

        func waitForRequest(count: Int = 1) async {
            while requests < count && !finished {
                await withCheckedContinuation { requestWaiters.append($0) }
            }
        }

        /// The operation under test ended (also when it failed instead of waiting), so a test
        /// fails on its assertions instead of hanging in `waitForRequest`.
        func finish() {
            finished = true
            let waiters = requestWaiters
            requestWaiters = []
            waiters.forEach { $0.resume() }
        }

        func releaseAll() {
            let continuations = pending
            pending = []
            continuations.forEach { $0.resume() }
        }
    }

    /// #416: a sync requested while Organize holds the lease waits, then runs once it is released.
    @Test func syncWaitsForOrganizeAndRunsAfterRelease() async throws {
        let gate = RootOperationGate()
        let waits = WaitGate()
        let organize = try await gate.acquire(.organizingCourse(7))
        let task = Task {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true, waitingForOrganize: true, sleep: { _ in await waits.sleep() }) { true }
        }
        Task { _ = try? await task.value; await waits.finish() }
        await waits.waitForRequest()
        // Still waiting: Organize holds the lease and the sync body has not run.
        #expect(await gate.currentOperation() == .organizingCourse(7))
        await organize.release()
        await waits.releaseAll()
        #expect(try await task.value)
        #expect(await gate.currentOperation() == nil)
    }

    /// Cancelling the waiting sync ends with cancellation, never runs the body, and leaves the
    /// gate to Organize until it releases.
    @Test func cancellingSyncWaitingForOrganizeLeavesTheGateConsistent() async throws {
        let gate = RootOperationGate()
        let waits = WaitGate()
        let organize = try await gate.acquire(.organizingCourse(7))
        let task = Task {
            try await gate.withLease(.syncing(UUID()), waitingForOrganize: true, sleep: { _ in await waits.sleep() }) { true }
        }
        Task { _ = try? await task.value; await waits.finish() }
        await waits.waitForRequest()
        task.cancel()
        await waits.releaseAll()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await gate.currentOperation() == .organizingCourse(7))
        await organize.release()
        #expect(await gate.currentOperation() == nil)
        let next = try await gate.acquire(.syncing(UUID()))
        await next.release()
    }

    /// Without `waitingForOrganize`, and for every other lease kind, the old fail-fast stays.
    @Test func syncStillFailsFastWhenNotWaitingForOrganize() async throws {
        let gate = RootOperationGate()
        let organize = try await gate.acquire(.organizingCourse(7))
        await #expect(throws: RootOperationGateError.busy(.organizingCourse(7))) {
            try await gate.withLease(.syncing(UUID()), waitingForMaterialsListing: true) { true }
        }
        await organize.release()
    }

    @Test func rejectsOverlappingOperationsAndReleasesTheLease() async throws {
        let gate = RootOperationGate()
        let lease = try await gate.acquire(.syncing(UUID()))

        await #expect(throws: RootOperationGateError.self) {
            try await gate.acquire(.renaming(42))
        }

        await lease.release()
        let rename = try await gate.acquire(.renaming(42))
        await rename.release()
        #expect(await gate.currentOperation() == nil)
    }

    @Test func releasesTheLeaseWhenAnOperationIsCancelled() async throws {
        let gate = RootOperationGate()
        let task = Task {
            try await gate.withLease(.syncing(UUID())) {
                try await Task.sleep(for: .seconds(30))
            }
        }

        try await Task.sleep(for: .milliseconds(10))
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(await gate.currentOperation() == nil)
    }
}
