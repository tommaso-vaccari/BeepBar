import Foundation

public enum RootOperation: Sendable, Equatable {
    case recovering
    case syncing(UUID)
    case resolving(UUID)
    case renaming(Int64)
    case movingModule(Int64, Int64)
    /// Rinomina, Sposta in, Sposta nel Cestino and their Undo (wave 5 sync rules).
    case movingLocalFile(UUID)
    /// Organizza: a change of the course's layout (wave 5 sync rules §3.2).
    case organizingCourse(Int64)
    /// A coherent, read-only Materials snapshot; sync waits for this short lease.
    case listingMaterials(UUID)
}

public enum RootOperationGateError: Error, Sendable, Equatable {
    case busy(RootOperation)
}

public actor RootOperationGate {
    private var active: RootOperation?

    public init() {}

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

    /// Sync may wait for a coherent Materials snapshot without turning unrelated overlapping
    /// operations into queued syncs. Cancellation stops the wait before acquiring the lease.
    public func withLease<T: Sendable>(_ operation: RootOperation, waitingForMaterialsListing: Bool = false, _ body: @Sendable () async throws -> T) async throws -> T {
        let lease: Lease
        while true {
            try Task.checkCancellation()
            do { lease = try acquire(operation); break }
            catch RootOperationGateError.busy(.listingMaterials) where waitingForMaterialsListing {
                try await Task.sleep(nanoseconds: 100_000_000)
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
