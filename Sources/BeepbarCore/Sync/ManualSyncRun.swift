import Foundation

public struct PreparedSyncItem: Sendable, Equatable, Identifiable {
    public let remote: RemoteFileCandidate
    public let destination: RelativePath
    public let weekStart: String?

    public var id: String { remote.id }

    public init(remote: RemoteFileCandidate, destination: RelativePath, weekStart: String? = nil) {
        self.remote = remote
        self.destination = destination
        self.weekStart = weekStart
    }
}

public struct SyncedItem: Sendable, Equatable, Codable, Identifiable, Hashable {
    public enum Kind: Sendable, Equatable, Codable { case added, updated }

    public let id: String
    public let name: String
    public let kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public struct FailedSyncItem: Sendable, Equatable, Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let reason: String
    /// The site lists the file and does not give it (404, 410 or an isolated 403): shown and tried again at every sync, but no
    /// failure of the sync, which nobody here could repair. Nil when false: a saved summary keeps its bytes.
    public let refused: Bool?

    public init(id: String, name: String, reason: String, refused: Bool? = nil) {
        self.id = id
        self.name = name
        self.reason = reason
        self.refused = refused
    }
}

/// A tracked file whose place changed on Moodle during a sync: either moved to follow it, or left
/// where it was because the user edited it (it then waits under To resolve in Activity, see `RemoteChange`).
public struct MovedSyncItem: Sendable, Equatable, Codable, Identifiable, Hashable {
    public enum Outcome: String, Sendable, Equatable, Codable {
        case moved
        /// Edited locally since it was downloaded, so it stays where the user left it until the
        /// user chooses under To resolve in Activity. Reported by the sync that first finds the move.
        case keptEdited
    }

    public let id: String
    public let name: String
    /// The folder, relative to the course folder, where Moodle now puts the file ("" for the
    /// course folder itself).
    public let folder: String
    public let outcome: Outcome

    public init(id: String, name: String, folder: String, outcome: Outcome) {
        self.id = id
        self.name = name
        self.folder = folder
        self.outcome = outcome
    }
}

public struct CourseSyncCount: Sendable, Equatable, Codable, Identifiable {
    public let courseID: Int64
    public let courseFolder: String
    public let added: Int
    public let updated: Int
    public let items: [SyncedItem]
    public let failedItems: [FailedSyncItem]
    /// Set when the course's contents could not be read at all, so none of its files were checked.
    public let courseFailure: String?
    /// Files whose place changed on Moodle, moved or left in place.
    public let movedItems: [MovedSyncItem]

    public var id: Int64 { courseID }
    public var moved: Int { movedItems.filter { $0.outcome == .moved }.count }
    /// What keeps the sync from being complete.
    public var failures: Int { failedItems.count { $0.refused != true } + (courseFailure == nil ? 0 : 1) }
    public var total: Int { added + updated + movedItems.count + failedItems.count + (courseFailure == nil ? 0 : 1) }

    public init(courseID: Int64, courseFolder: String, added: Int, updated: Int, items: [SyncedItem] = [], failedItems: [FailedSyncItem] = [], courseFailure: String? = nil, movedItems: [MovedSyncItem] = []) {
        self.courseID = courseID
        self.courseFolder = courseFolder
        self.added = added
        self.updated = updated
        self.items = items
        self.failedItems = failedItems
        self.courseFailure = courseFailure
        self.movedItems = movedItems
    }

    /// The same course with `moved` added to its moved items.
    func addingMovedItems(_ moved: [MovedSyncItem]) -> CourseSyncCount {
        let merged = (movedItems + moved).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return CourseSyncCount(courseID: courseID, courseFolder: courseFolder, added: added, updated: updated, items: items, failedItems: failedItems, courseFailure: courseFailure, movedItems: merged)
    }

    private enum CodingKeys: String, CodingKey { case courseID, courseFolder, added, updated, items, failedItems, courseFailure, movedItems }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        courseID = try values.decode(Int64.self, forKey: .courseID)
        courseFolder = try values.decode(String.self, forKey: .courseFolder)
        added = try values.decode(Int.self, forKey: .added)
        updated = try values.decode(Int.self, forKey: .updated)
        items = try values.decodeIfPresent([SyncedItem].self, forKey: .items) ?? []
        failedItems = try values.decodeIfPresent([FailedSyncItem].self, forKey: .failedItems) ?? []
        courseFailure = try values.decodeIfPresent(String.self, forKey: .courseFailure)
        // Tolerant on purpose: a summary saved by a newer version with an outcome this one does not
        // know must not make the whole saved summary unreadable after a downgrade.
        movedItems = (try? values.decodeIfPresent([MovedSyncItem].self, forKey: .movedItems)) ?? []
    }
}

/// Bytes currently being received into staging, summed across active downloads.
public struct SyncTransferProgress: Sendable, Equatable {
    public let received: Int64
    public let total: Int64

    public init(received: Int64, total: Int64) {
        self.received = received
        self.total = total
    }
}

/// A small locked counter avoids scheduling an actor job for every network chunk.
final class TransferProgressCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [String: (received: Int64, total: Int64)] = [:]
    func begin(_ id: String, total: Int64) {
        lock.withLock { active[id] = (0, total) }
    }

    func add(_ bytes: Int64, id: String) {
        lock.withLock {
            guard var transfer = active[id] else { return }
            transfer.received += bytes
            active[id] = transfer
        }
    }
    func end(_ id: String) {
        _ = lock.withLock { active.removeValue(forKey: id) }
    }

    func snapshot() -> SyncTransferProgress? {
        lock.withLock {
            var received: Int64 = 0
            var total: Int64 = 0
            for transfer in active.values {
                let (nextReceived, receivedOverflow) = received.addingReportingOverflow(transfer.received)
                let (nextTotal, totalOverflow) = total.addingReportingOverflow(transfer.total)
                guard !receivedOverflow, !totalOverflow else { return nil }
                received = nextReceived
                total = nextTotal
            }
            guard received > 0 else { return nil }
            return SyncTransferProgress(received: received, total: total)
        }
    }
}

private enum SyncBatchEvent: Sendable {
    case item(PreparedSyncItem, ManualSyncOutcome?, String?, Int?)
    case tick
}

public struct SyncProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let added: Int
    public let updated: Int
    public let preservedLocal: Int
    public let unchanged: Int
    public let conflicts: Int
    public let failures: Int
    public let perCourse: [CourseSyncCount]
    public let transfer: SyncTransferProgress?
    /// Excluded files Moodle updated since the last notification about them: one notification
    /// each (sync-behavior §2.2). Nothing was downloaded for them.
    public let excludedUpdates: [ExcludedUpdate]

    public var installed: Int { added + updated }
    /// Courses whose contents could not be read; each one also counts as one failure.
    public var failedCourses: Int { perCourse.filter { $0.courseFailure != nil }.count }
    /// Files moved to follow a move made on Moodle.
    public var moved: Int { perCourse.reduce(0) { $0 + $1.moved } }

    /// The same run with the files whose place changed on Moodle folded in, keyed by course id.
    /// `folders` names the course folder of a course that has no other entry yet.
    func addingMovedItems(_ moved: [Int64: [MovedSyncItem]], folders: [Int64: String]) -> SyncProgress {
        guard !moved.isEmpty else { return self }
        var byCourse = Dictionary(perCourse.map { ($0.courseID, $0) }, uniquingKeysWith: { first, _ in first })
        for (courseID, items) in moved where !items.isEmpty {
            let course = byCourse[courseID] ?? CourseSyncCount(courseID: courseID, courseFolder: folders[courseID] ?? "", added: 0, updated: 0)
            byCourse[courseID] = course.addingMovedItems(items)
        }
        let merged = byCourse.values.sorted { $0.courseFolder.localizedStandardCompare($1.courseFolder) == .orderedAscending }
        return SyncProgress(completed: completed, total: total, added: added, updated: updated, preservedLocal: preservedLocal, unchanged: unchanged, conflicts: conflicts, failures: failures, perCourse: merged, excludedUpdates: excludedUpdates)
    }

    /// The same run with `failures` courses that could not be read at all folded in.
    func addingCourseFailures(_ failures: [CourseSyncCount]) -> SyncProgress {
        guard !failures.isEmpty else { return self }
        let merged = (perCourse + failures).sorted { $0.courseFolder.localizedStandardCompare($1.courseFolder) == .orderedAscending }
        return SyncProgress(completed: completed, total: total, added: added, updated: updated, preservedLocal: preservedLocal, unchanged: unchanged, conflicts: conflicts, failures: self.failures + failures.count, perCourse: merged, excludedUpdates: excludedUpdates)
    }

    /// The same run with the excluded files Moodle updated.
    func addingExcludedUpdates(_ updates: [ExcludedUpdate]) -> SyncProgress {
        guard !updates.isEmpty else { return self }
        return SyncProgress(completed: completed, total: total, added: added, updated: updated, preservedLocal: preservedLocal, unchanged: unchanged, conflicts: conflicts, failures: failures, perCourse: perCourse, transfer: transfer, excludedUpdates: excludedUpdates + updates)
    }

    public init(completed: Int, total: Int, added: Int, updated: Int, preservedLocal: Int, unchanged: Int, conflicts: Int, failures: Int, perCourse: [CourseSyncCount] = [], transfer: SyncTransferProgress? = nil, excludedUpdates: [ExcludedUpdate] = []) {
        self.completed = completed
        self.total = total
        self.added = added
        self.updated = updated
        self.preservedLocal = preservedLocal
        self.unchanged = unchanged
        self.conflicts = conflicts
        self.failures = failures
        self.perCourse = perCourse
        self.transfer = transfer
        self.excludedUpdates = excludedUpdates
    }

    public init(completed: Int, total: Int, installed: Int, preservedLocal: Int, unchanged: Int, conflicts: Int, failures: Int) {
        self.init(completed: completed, total: total, added: installed, updated: 0, preservedLocal: preservedLocal, unchanged: unchanged, conflicts: conflicts, failures: failures)
    }
}

public enum SyncDownloadError: Error, Sendable, Equatable {
    case authorizationRejected(Int)
}

public actor ManualSyncRun {
    private let rootID: UUID
    private let database: SyncDatabase
    private let fileStore: FileStore
    private let gate: RootOperationGate
    private let maximumConcurrentDownloads: Int
    private let downloader: RemoteDownloader
    private let networkAccess: NetworkAccess
    /// The one of a coordinator's run, already used by its metadata phase. Nil for a run started on its own:
    /// each start then has a fresh one, so that a reused actor asks the server again (#906).
    private let sharedRefusal: ServerRefusal?
    /// Standalone runs have no way to verify a 403 and retain the original fail-closed policy.
    private let authorizationClient: WeBeepAPIClient?
    /// Tests only: awaited before (`false`) and after (`true`) the next file is handed to a worker.
    private let aroundNextRequest: (@Sendable (_ queued: Bool) async -> Void)?

    public init(rootID: UUID, database: SyncDatabase, fileStore: FileStore, gate: RootOperationGate, downloader: RemoteDownloader, networkAccess: NetworkAccess, maximumConcurrentDownloads: Int = 3) {
        self.init(rootID: rootID, database: database, fileStore: fileStore, gate: gate, downloader: downloader, networkAccess: networkAccess, maximumConcurrentDownloads: maximumConcurrentDownloads, refusal: nil)
    }

    /// `refusal` is shared with the metadata phase of the same run.
    init(rootID: UUID, database: SyncDatabase, fileStore: FileStore, gate: RootOperationGate, downloader: RemoteDownloader, networkAccess: NetworkAccess, maximumConcurrentDownloads: Int, refusal: ServerRefusal?, authorizationClient: WeBeepAPIClient? = nil, aroundNextRequest: (@Sendable (_ queued: Bool) async -> Void)? = nil) {
        sharedRefusal = refusal
        self.authorizationClient = authorizationClient
        self.aroundNextRequest = aroundNextRequest
        self.rootID = rootID
        self.database = database
        self.fileStore = fileStore
        self.gate = gate
        self.maximumConcurrentDownloads = maximumConcurrentDownloads
        self.downloader = downloader
        self.networkAccess = networkAccess
    }

    public func start(items: [PreparedSyncItem], token: String, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        let runID = UUID()
        return try await gate.withLease(.syncing(runID)) {
            try await self.startWithinLease(items: items, token: token, progress: progress)
        }
    }

    public func startWithinLease(items: [PreparedSyncItem], token: String, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        let normalizedDestinations = items.map(\.destination.comparisonKey)
        guard Set(items.map(\.id)).count == items.count, Set(normalizedDestinations).count == items.count else { throw SyncDatabaseError.execution }
        let refusal = sharedRefusal ?? ServerRefusal()
        do {
            return try await execute(items: items, token: token, refusal: refusal, progress: progress)
        } catch {
            // Another request in flight may fail first: the run still ends for the refusal (#866).
            if !Task.isCancelled, let refused = refusal.error { throw refused }
            throw error
        }
    }

    private func execute(items: [PreparedSyncItem], token: String, refusal: ServerRefusal, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        let trace = PerformanceTrace.shared.begin("sync.downloadBatch", category: .sync)
        defer { PerformanceTrace.shared.end("sync.downloadBatch", category: .sync, state: trace) }
        var completed = 0
        var added = 0
        var updated = 0
        var preservedLocal = 0
        var unchanged = 0
        var conflicts = 0
        var failures = 0
        var perCourseAdded: [Int64: Int] = [:]
        var perCourseUpdated: [Int64: Int] = [:]
        var perCourseFolder: [Int64: String] = [:]
        var perCourseItems: [Int64: [SyncedItem]] = [:]
        var perCourseFailures: [Int64: [FailedSyncItem]] = [:]
        var sawForbidden = false
        var serviceFailures = 0
        var firstServiceStatus: Int?
        let transferProgress = TransferProgressCounters()
        try await withThrowingTaskGroup(of: SyncBatchEvent.self) { group in
            var next = 0
            var sawBytes = false
            func enqueue(_ item: PreparedSyncItem) {
                group.addTask { [rootID, database, fileStore, downloader, networkAccess] in
                    do {
                        let engine = ManualSyncEngine(rootID: rootID, database: database, fileStore: fileStore, downloader: downloader, networkAccess: networkAccess)
                        return .item(item, try await engine.sync(file: item.remote, destination: item.destination, token: token, transferProgress: transferProgress, weekStart: item.weekStart, refusal: refusal), nil, nil)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as WeBeepAPIError {
                        // Only the run's refusal, stopping a request before it started: it ends the run, and
                        // the file is not one that "could not be saved" (#907).
                        throw error
                    } catch let error as RemoteDownloadError {
                        switch error {
                        case .network(let failure):
                            throw WeBeepAPIError.network(failure)
                        // Ends the run: the files still to come, and the retries they would bring, are what
                        // the server asked not to get. What is installed stays, the rest is discarded. The
                        // downloader has already recorded it (#907).
                        case .throttled(let throttle):
                            throw WeBeepAPIError.throttled(throttle)
                        case .transport(let status) where status == 401:
                            return .item(item, nil, nil, status)
                        case .transport(let status) where status == 403 || status == 404 || status == 410:
                            return .item(item, nil, tr("Il sito lo elenca ma non lo dà (errore \(status)). BeepBar riprova a ogni sincronizzazione.",
                                                       "The site lists it but does not give it (error \(status)). BeepBar tries again at every sync."), status)
                        case .transport(let status) where status >= 500:
                            return .item(item, nil, tr("Errore del server (\(status)).", "Server error (\(status))."), status)
                        case .unsupportedFile:
                            return .item(item, nil, tr("Formato non supportato.", "Unsupported format."), nil)
                        case .missingURL, .invalidSize:
                            return .item(item, nil, tr("Metadati del file non validi.", "Invalid file metadata."), nil)
                        case .unsafeURL, .unexpectedRedirect:
                            return .item(item, nil, tr("Indirizzo di download non sicuro.", "Unsafe download address."), nil)
                        case .invalidResponse:
                            return .item(item, nil, tr("Risposta di download non valida.", "Invalid download response."), nil)
                        case .tooLarge:
                            return .item(item, nil, tr("File troppo grande.", "File too large."), nil)
                        default:
                            return .item(item, nil, tr("Download non riuscito.", "Download failed."), nil)
                        }
                    } catch FileStoreError.fileInUse {
                        return .item(item, nil, tr("Il file è aperto in un altro programma: chiudilo e sincronizza di nuovo.", "The file is open in another program: close it and sync again."), nil)
                    } catch {
                        return .item(item, nil, tr("Impossibile salvare il file.", "Could not save the file."), nil)
                    }
                }
            }
            while next < min(maximumConcurrentDownloads, items.count) { enqueue(items[next]); next += 1 }
            if next > 0 { group.addTask { try await Task.sleep(for: .milliseconds(200)); return .tick } }
            while let event = try await group.next() {
                try Task.checkCancellation()
                guard case let .item(item, outcome, failureReason, serviceStatus) = event else {
                    let transfer = transferProgress.snapshot()
                    sawBytes = sawBytes || (transfer?.received ?? 0) > 0
                    if completed > 0 || sawBytes {
                        await progress(SyncProgress(completed: completed, total: items.count, added: added, updated: updated, preservedLocal: preservedLocal, unchanged: unchanged, conflicts: conflicts, failures: failures, transfer: transfer))
                    }
                    group.addTask { try await Task.sleep(for: .milliseconds(200)); return .tick }
                    continue
                }
                // Only the group consumer validates, before scheduling a replacement request.
                // A second denial is not isolated. Never walk a whole blocked site (#983).
                if serviceStatus == 401 {
                    if sawForbidden { throw WeBeepAPIError.transport(401) }
                    throw SyncDownloadError.authorizationRejected(401)
                }
                if serviceStatus == 403 {
                    guard let authorizationClient else { throw SyncDownloadError.authorizationRejected(403) }
                    guard !sawForbidden else { throw WeBeepAPIError.transport(403) }
                    try refusal.check()
                    do { _ = try await authorizationClient.validateToken(token) }
                    catch WeBeepAPIError.throttled(let throttle) {
                        refusal.record(.throttled(throttle))
                        throw WeBeepAPIError.throttled(throttle)
                    }
                    try Task.checkCancellation()
                    sawForbidden = true
                }
                completed += 1
                let courseID = item.remote.courseID
                switch outcome {
                case .installedNew?:
                    added += 1
                    perCourseAdded[courseID, default: 0] += 1
                    perCourseFolder[courseID] = Self.courseFolder(for: item.destination)
                    perCourseItems[courseID, default: []].append(Self.syncedItem(for: item, kind: .added))
                case .installedReplacing?:
                    updated += 1
                    perCourseUpdated[courseID, default: 0] += 1
                    perCourseFolder[courseID] = Self.courseFolder(for: item.destination)
                    perCourseItems[courseID, default: []].append(Self.syncedItem(for: item, kind: .updated))
                case .adoptedRemoteBaseline?: unchanged += 1
                case .preservedLocal?: preservedLocal += 1
                case .unchanged?, .skipped?: unchanged += 1
                case .conflict?: conflicts += 1
                case nil:
                    let refused = serviceStatus.map { $0 < 500 } ?? false
                    if !refused { failures += 1 }
                    perCourseFolder[courseID] = Self.courseFolder(for: item.destination)
                    perCourseFailures[courseID, default: []].append(Self.failedItem(for: item, reason: failureReason ?? tr("Errore sconosciuto.", "Unknown error."), refused: refused))
                    if let serviceStatus, !refused {
                        serviceFailures += 1
                        firstServiceStatus = firstServiceStatus ?? serviceStatus
                    }
                }
                if next < items.count {
                    await aroundNextRequest?(false)
                    enqueue(items[next]); next += 1
                    await aroundNextRequest?(true)
                }
                await progress(SyncProgress(completed: completed, total: items.count, added: added, updated: updated, preservedLocal: preservedLocal, unchanged: unchanged, conflicts: conflicts, failures: failures, transfer: transferProgress.snapshot()))
                if completed == items.count { group.cancelAll(); break }
            }
        }
        try Task.checkCancellation()
        // Local skips and unchanged files do not prove download access.
        if sawForbidden && added == 0 && updated == 0 { throw WeBeepAPIError.transport(403) }
        if !items.isEmpty, serviceFailures == items.count { throw WeBeepAPIError.transport(firstServiceStatus ?? 503) }
        return SyncProgress(completed: completed, total: items.count, added: added, updated: updated, preservedLocal: preservedLocal, unchanged: unchanged, conflicts: conflicts, failures: failures, perCourse: Self.snapshotPerCourse(added: perCourseAdded, updated: perCourseUpdated, folders: perCourseFolder, items: perCourseItems, failures: perCourseFailures))
    }

    static func courseFolder(for destination: RelativePath) -> String {
        destination.value.split(separator: "/", maxSplits: 1).first.map(String.init) ?? destination.value
    }

    static func syncedItem(for item: PreparedSyncItem, kind: SyncedItem.Kind) -> SyncedItem {
        let name = item.destination.value.split(separator: "/").last.map(String.init) ?? item.destination.value
        return SyncedItem(id: item.id, name: name, kind: kind)
    }

    static func failedItem(for item: PreparedSyncItem, reason: String, refused: Bool = false) -> FailedSyncItem {
        let name = item.destination.value.split(separator: "/").last.map(String.init) ?? item.destination.value
        return FailedSyncItem(id: item.id, name: name, reason: reason, refused: refused ? true : nil)
    }

    static func snapshotPerCourse(added: [Int64: Int], updated: [Int64: Int], folders: [Int64: String], items: [Int64: [SyncedItem]], failures: [Int64: [FailedSyncItem]] = [:]) -> [CourseSyncCount] {
        let ids = Set(added.keys).union(updated.keys).union(failures.keys)
        return ids.map { id in
            let sortedItems = (items[id] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let sortedFailures = (failures[id] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return CourseSyncCount(courseID: id, courseFolder: folders[id] ?? "", added: added[id] ?? 0, updated: updated[id] ?? 0, items: sortedItems, failedItems: sortedFailures)
        }.sorted { $0.courseFolder.localizedStandardCompare($1.courseFolder) == .orderedAscending }
    }
}
