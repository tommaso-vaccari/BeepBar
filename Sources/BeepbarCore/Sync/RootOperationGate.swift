import Foundation

public enum RootOperation: Sendable, Equatable {
    case recovering
    case syncing(UUID)
    case resolving(UUID)
    case renaming(Int64)
    case movingModule(Int64, Int64)
    /// Rinomina, Sposta in, Sposta nel Cestino and their Undo (sync-behavior §2.1, §2.2).
    case movingLocalFile(UUID)
    /// Organizza: a change of the course's layout (sync-behavior §5.1).
    case organizingCourse(Int64)
    /// A coherent, read-only Materials snapshot; sync waits for this short lease.
    case listingMaterials(UUID)
}

public enum RootOperationGateError: Error, Sendable, Equatable {
    case busy(RootOperation)
}

public actor RootOperationGate {
    private var active: RootOperation?
    private let pause: @Sendable (Duration) async throws -> Void

    public init() { pause = { try await Task.sleep(for: $0) } }

    /// `sleep` replaces the 100 ms pause of `withLease` where the caller gives none, so a test of an operation
    /// that waits needs no real time.
    init(sleep: @escaping @Sendable (Duration) async throws -> Void) { pause = sleep }

    public func acquire(_ operation: RootOperation) throws -> Lease {
        if let active { throw RootOperationGateError.busy(active) }
        active = operation
        return Lease(gate: self, operation: operation)
    }

    public func currentOperation() -> RootOperation? { active }

    fileprivate func release(_ operation: RootOperation) {
        guard active == operation else { return }
        active = nil
    }

    /// Like `withLease`, but waits for the operation in progress to end instead of failing with
    /// `busy`: a user's action on a file waits for the sync, then runs. Checks again every
    /// 100 ms while waiting, and never otherwise, so nothing runs at rest; cancelling the
    /// calling task stops the wait.
    public func withLeaseWhenFree<T: Sendable>(_ operation: RootOperation, _ body: @Sendable () async throws -> T) async throws -> T {
        let lease: Lease
        while true {
            do { lease = try acquire(operation); break }
            catch RootOperationGateError.busy { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        do {
            let result = try await body()
            await lease.release()
            return result
        } catch {
            await lease.release()
            throw error
        }
    }

    /// Sync, recovery, a choice, a course rename and a module move wait for a coherent Materials
    /// snapshot (`waitingForMaterialsListing`): it only reads and is short. Sync also waits for an
    /// Organize move in progress (`waitingForOrganize`). Every other busy operation still fails at
    /// once, so unrelated overlapping operations never queue. Cancellation stops the wait before
    /// acquiring the lease.
    ///
    /// Deadlock invariant: the waiter holds no lease while it waits, it only re-checks the gate
    /// every 100 ms, so there is no hold-and-wait. Organize itself waits with `withLeaseWhenFree`
    /// the same way (holding nothing) and its body never takes another gate lease, so "Organize
    /// waits for sync while sync waits for Organize" cannot form a cycle: whichever sees the gate
    /// free first wins and the other waits for its release. Ordering stays unfair polling, as for
    /// the Materials wait. `sleep` is the 100 ms pause, injectable so tests need no real time.
    public func withLease<T: Sendable>(
        _ operation: RootOperation,
        waitingForMaterialsListing: Bool = false,
        waitingForOrganize: Bool = false,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        _ body: @Sendable () async throws -> T
    ) async throws -> T {
        let sleep = sleep ?? pause
        let lease: Lease
        while true {
            try Task.checkCancellation()
            do { lease = try acquire(operation); break }
            catch RootOperationGateError.busy(.listingMaterials) where waitingForMaterialsListing {
                try await sleep(.milliseconds(100))
            }
            catch RootOperationGateError.busy(.organizingCourse) where waitingForOrganize {
                try await sleep(.milliseconds(100))
            }
        }
        do {
            let result = try await body()
            await lease.release()
            return result
        } catch {
            await lease.release()
            throw error
        }
    }
}

public actor Lease {
    private let gate: RootOperationGate
    private let operation: RootOperation
    private var released = false

    fileprivate init(gate: RootOperationGate, operation: RootOperation) {
        self.gate = gate
        self.operation = operation
    }

    public func release() async {
        let shouldRelease = !released
        released = true
        if shouldRelease { await gate.release(operation) }
    }
}
