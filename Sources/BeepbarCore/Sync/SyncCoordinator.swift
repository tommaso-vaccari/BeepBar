import Foundation

public struct SyncTarget: Sendable, Equatable {
    public let courseID: Int64
    public let localFolder: String

    public init(courseID: Int64, localFolder: String) {
        self.courseID = courseID
        self.localFolder = localFolder
    }
}

public enum SyncCoordinatorMode: Sendable {
    case manual
    case automatic

    var metadataConcurrency: Int { self == .manual ? 3 : 2 }
    var downloadConcurrency: Int { self == .manual ? 3 : 2 }
}

public actor SyncCoordinator {
    private let rootID: UUID
    private let rootURL: URL
    private let database: SyncDatabase
    let fileStore: FileStore
    private let gate: RootOperationGate
    private let apiClient: WeBeepAPIClient
    private let downloader: RemoteDownloader
    private let platformName: String
    /// See `RejectedContentCandidates`. The app creates a coordinator per run, so the memory is
    /// shared by default (keyed by root) and outlives this instance.
    private let rejectedContentCandidates: RejectedContentCandidates
    /// Told once per run, after every contents request, the `url` modules each course returned
    /// (`RemoteCourseContents.links`), so recordings linked on the course page need no request of
    /// their own. Every course whose contents were read is in it; `isComplete` says whether its list
    /// is whole, so a partial read never looks like a course that dropped its links. Only a
    /// nonempty batch is published, before planning. A later download failure or cancellation
    /// cannot invalidate the course metadata already read (#918).
    private let linkedContent: (@Sendable ([Int64: RemoteCourseLinks]) async -> Void)?
    /// Whether the run records an excluded file's revision as notified itself, before its caller has
    /// shown it (4.0.x). A host that acknowledges after delivery passes `false`, gets the updates in
    /// `SyncProgress.excludedUpdates` and records them with `SyncDatabase.recordExcludedChanges(notified:)`
    /// once they are delivered (#410): a run cancelled or discarded before that leaves the revision
    /// pending, so the next run reports it again.
    private let acknowledgesExcludedUpdates: Bool
    /// Tests only (#866): see `ServerRefusal`, and the parent's two points around queueing a request.
    private var refusalProbe: (@Sendable (_ stopped: Bool) -> Void)?
    private var aroundNextRequest: (@Sendable (_ queued: Bool) async -> Void)?

    func probeServerRefusal(_ probe: @escaping @Sendable (_ stopped: Bool) -> Void, aroundNextRequest: @escaping @Sendable (_ queued: Bool) async -> Void) {
        refusalProbe = probe
        self.aroundNextRequest = aroundNextRequest
    }

    /// `platformName` is how the user knows the site ("WeBeep", "Moodle"); it only appears in the
    /// reason shown for a course whose contents could not be read.
    public init(rootID: UUID, rootURL: URL, database: SyncDatabase, gate: RootOperationGate, apiClient: WeBeepAPIClient, downloader: RemoteDownloader, platformName: String = "Moodle", fileStore: FileStore? = nil, linkedContent: (@Sendable ([Int64: RemoteCourseLinks]) async -> Void)? = nil, acknowledgesExcludedUpdates: Bool = true) throws {
        try self.init(rootID: rootID, rootURL: rootURL, database: database, gate: gate, apiClient: apiClient, downloader: downloader, platformName: platformName, fileStore: fileStore, rejectedContentCandidates: .shared, linkedContent: linkedContent, acknowledgesExcludedUpdates: acknowledgesExcludedUpdates)
    }

    init(rootID: UUID, rootURL: URL, database: SyncDatabase, gate: RootOperationGate, apiClient: WeBeepAPIClient, downloader: RemoteDownloader, platformName: String = "Moodle", fileStore: FileStore? = nil, rejectedContentCandidates: RejectedContentCandidates, linkedContent: (@Sendable ([Int64: RemoteCourseLinks]) async -> Void)? = nil, acknowledgesExcludedUpdates: Bool = true) throws {
        self.acknowledgesExcludedUpdates = acknowledgesExcludedUpdates
        self.linkedContent = linkedContent
        self.rejectedContentCandidates = rejectedContentCandidates
        self.rootID = rootID
        self.rootURL = rootURL
        self.database = database
        self.fileStore = try fileStore ?? FileStore(root: rootURL)
        self.gate = gate
        self.apiClient = apiClient
        self.downloader = downloader
        self.platformName = platformName
    }

    /// `networkAccess` limits the downloads only; reading course contents is small and always
    /// allowed. It has no default on purpose: the caller decides for every run (manual runs and
    /// automatic runs with "Risparmio dati" off use `.unrestricted`, automatic runs with it on use
    /// `.dataSaver`), so a manual run can never inherit an automatic run's limits by accident.
    public func synchronize(targets: [SyncTarget], token: String, mode: SyncCoordinatorMode, networkAccess: NetworkAccess, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        let trace = PerformanceTrace.shared.begin("sync.run", category: .sync)
        defer { PerformanceTrace.shared.end("sync.run", category: .sync, state: trace) }
        let runID = UUID()
        return try await gate.withLease(.syncing(runID), waitingForMaterialsListing: true, waitingForOrganize: true) {
            try await self.synchronizeWithinLease(targets: targets, token: token, mode: mode, networkAccess: networkAccess, progress: progress)
        }
    }

    private func synchronizeWithinLease(targets: [SyncTarget], token: String, mode: SyncCoordinatorMode, networkAccess: NetworkAccess, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        try Task.checkCancellation()
        guard try await database.hasPendingModuleMoves(rootID: rootID) == false else { throw SyncDatabaseError.execution }
        // An unfinished course-folder rename blocks the run before any folder is created: the
        // targets may still name the old folder. Settled only by launch recovery; see
        // `PendingCourseFolderRenameError` (#183).
        guard try await database.pendingScopeMoves(rootID: rootID).isEmpty else { throw PendingCourseFolderRenameError() }
        guard !targets.isEmpty else { return SyncProgress(completed: 0, total: 0, installed: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0) }
        // Before any baseline is read: a move interrupted by a crash is completed or dropped first.
        try await RemoteMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        try await LocalMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        try await ExclusionJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        // A change of layout interrupted by a crash is completed (or given up) before planning.
        try await LayoutMoveRecovery.recoverAll(rootID: rootID, database: database, fileStore: fileStore)
        try await ensureManagedDirectories(targets)
        // One per run: no request starts after a throttle, in either phase (#866).
        let refusal = ServerRefusal(probe: refusalProbe)
        let prepared: PreparedRun
        do {
            let trace = PerformanceTrace.shared.begin("sync.metadata", category: .sync)
            defer { PerformanceTrace.shared.end("sync.metadata", category: .sync, state: trace) }
            do {
                prepared = try await prepareItems(targets: targets, token: token, concurrency: mode.metadataConcurrency, refusal: refusal)
            } catch {
                // As in `ManualSyncRun`: another request's failure does not replace the refusal (#866).
                if !Task.isCancelled, let refused = refusal.error { throw refused }
                throw error
            }
        }
        // Legacy/older-version baselines may lack a week. Repair only the missing set,
        // even on the no-work branch; steady-state runs perform no writes or per-file queries.
        let missingWeeks = prepared.newWeekStarts.filter { prepared.baselines[$0.key] != nil }
        try await database.recordWeekStarts(rootID: rootID, missingWeeks)
        let work: [PreparedSyncItem]
        do {
            let trace = PerformanceTrace.shared.begin("sync.planning", category: .sync)
            defer { PerformanceTrace.shared.end("sync.planning", category: .sync, state: trace) }
            work = try await itemsRequiringReconciliation(prepared.items, baselines: prepared.baselines, checked: prepared.checkedPaths)
        }
        let courseFolders = Dictionary(targets.map { ($0.courseID, $0.localFolder) }, uniquingKeysWith: { first, _ in first })
        // Courses Moodle refused still have to reach the summary, or a run where every other
        // course is unchanged would report a clean sync. Files moved to follow Moodle too.
        guard !work.isEmpty else {
            let moved = try await recordRemoteChanges(prepared)
            return await SyncProgress(completed: 0, total: 0, added: 0, updated: 0, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0)
                .addingCourseFailures(prepared.failedCourses)
                .addingMovedItems(moved, folders: courseFolders)
                .addingExcludedUpdates(reportExcludedUpdates(prepared))
        }
        let runner = ManualSyncRun(rootID: rootID, database: database, fileStore: fileStore, gate: gate, downloader: downloader, networkAccess: networkAccess, maximumConcurrentDownloads: mode.downloadConcurrency, refusal: refusal, authorizationClient: apiClient, aroundNextRequest: aroundNextRequest)
        do {
            let result = try await runner.startWithinLease(items: work, token: token, hasBaseline: !prepared.baselines.isEmpty, progress: progress)
            // Files first downloaded by this run get the placement they were downloaded with, so a
            // move made on Moodle before the next run is followed. Best effort: the run itself
            // succeeded, and a placement that is not recorded now is recorded, without moving
            // anything, by the next run.
            let placements = Dictionary(work.map { ($0.remote.id, RemotePlacement($0.remote)) }, uniquingKeysWith: { first, _ in first })
            try? await database.recordRemotePlacements(rootID: rootID, placements, onlyIfMissing: true)
            let moved = try await recordRemoteChanges(prepared)
            return await result
                .addingCourseFailures(prepared.failedCourses)
                .addingMovedItems(moved, folders: courseFolders)
                .addingExcludedUpdates(reportExcludedUpdates(prepared))
        } catch SyncDownloadError.authorizationRejected(let status) {
            do {
                _ = try await apiClient.validateToken(token)
            } catch WeBeepAPIError.invalidToken {
                throw WeBeepAPIError.invalidToken
            }
            throw WeBeepAPIError.transport(status)
        }
    }

    /// Everything the metadata phase decided, handed to the download phase and to the summary.
    private struct PreparedRun {
        let items: [PreparedSyncItem]
        let baselines: [String: Baseline]
        let failedCourses: [CourseSyncCount]
        /// Files moved to follow Moodle in this run, by course.
        let moved: [Int64: [MovedSyncItem]]
        /// Courses Moodle listed in full this run: only their entries under To resolve in Activity are replaced.
        let readCourseIDs: Set<Int64>
        /// The entries those courses need now (see `RemoteChange`).
        let changes: [RemoteChange]
        /// Tracked paths already looked at this run (true: a regular file is there), so
        /// reconciliation does not look at them a second time.
        let checkedPaths: [RelativePath: Bool]
        /// Excluded files Moodle updated, not yet notified (sync-behavior §2.2).
        let excludedUpdates: [ExcludedUpdate]
        /// Weeks given this run to files of courses organized «Per settimana» (sync-behavior §5.1).
        let newWeekStarts: [String: String]
    }

    /// The week folder of every listed file of the courses organized «Per settimana»: the week
    /// stored for the file, or the one its date gives now; each week's folder name decided once
    /// (sync-behavior §5.1). Returns the folders by remote id, and the weeks not stored yet.
    private func weekFolders(fetched: [(Int, [RemoteFileCandidate])], targets: [SyncTarget]) async throws -> (byID: [String: String], newWeeks: [String: String]) {
        let weekCourses = Set(try await database.scopes(rootID: rootID).filter { $0.layout == .week }.map(\.courseID))
        guard !weekCourses.isEmpty else { return ([:], [:]) }
        let stored = try await database.weekStarts(rootID: rootID)
        let firstSeen = try await database.firstSeenDates(rootID: rootID)
        let now = Date()
        var byID: [String: String] = [:]
        var newWeeks: [String: String] = [:]
        for courseID in weekCourses.sorted() {
            var weekOf: [String: String] = [:]
            for (_, files) in fetched { for file in files where file.courseID == courseID {
                let week = stored[file.id] ?? WeekLayout.weekStart(of: WeekLayout.date(of: file, firstSeen: firstSeen[file.id] ?? now, now: now))
                weekOf[file.id] = week
                if stored[file.id] == nil { newWeeks[file.id] = week }
            } }
            guard !weekOf.isEmpty else { continue }
            var folders = try await database.weekFolders(rootID: rootID, courseID: courseID)
            let missing = Dictionary(Set(weekOf.values).filter { folders[$0] == nil }.map { ($0, WeekLayout.folderName(weekStart: $0)) }, uniquingKeysWith: { first, _ in first })
            if !missing.isEmpty { folders = try await database.decideWeekFolders(rootID: rootID, courseID: courseID, missing) }
            for (id, week) in weekOf { byID[id] = folders[week] }
        }
        return (byID, newWeeks)
    }

    /// Records the revisions reported in this run as notified, once the run has succeeded, and
    /// returns them for the summary. Best effort: a revision not recorded now is reported again
    /// by the next run rather than lost.
    private func reportExcludedUpdates(_ prepared: PreparedRun) async -> [ExcludedUpdate] {
        guard !prepared.excludedUpdates.isEmpty else { return [] }
        guard acknowledgesExcludedUpdates else { return prepared.excludedUpdates }
        let notified = Dictionary(prepared.excludedUpdates.map { ($0.remoteID, $0.revision) }, uniquingKeysWith: { _, last in last })
        try? await database.recordExcludedChanges(rootID: rootID, updated: [:], notified: notified, transferred: [:], forgotten: [])
        return prepared.excludedUpdates
    }

    /// What the files moved to the Trash from BeepBar mean for this run (sync-behavior §2.2), before
    /// anything else is planned:
    /// - a baseline for the same file wins (an older version downloaded it again): the exclusion goes;
    /// - the file put back at its place by hand (same identity): tracked again with its baseline,
    ///   which the rest of the run then treats as usual;
    /// - Moodle no longer lists it, in a course read in full: the exclusion moves to a re-upload
    ///   with the same contents (one each side, as in §4.2), or is forgotten;
    /// - Moodle lists a newer revision: recorded, and reported once per revision;
    /// - every file still excluded leaves `fetched`: no download, no reserved name, nothing in Novità.
    /// Exclusions of courses not in this run stay as they are.
    private func applyExclusions(fetched: inout [(Int, [RemoteFileCandidate])], listings: [Int64: CourseListing], baselines: inout [String: Baseline], deferredIDs: Set<String>) async throws -> [ExcludedUpdate] {
        let all = try await database.excludedItems(rootID: rootID).filter { $0.phase == .excluded }
        guard !all.isEmpty else { return [] }
        var forgotten: Set<String> = []
        var remaining: [String: ExcludedItem] = [:]
        for item in all {
            if baselines[item.remoteID] != nil { forgotten.insert(item.remoteID) } else { remaining[item.remoteID] = item }
        }
        let identities = try await fileStore.regularFileIdentities(remaining.values.map(\.relativePath))
        let trackedPaths = Set(baselines.values.map(\.relativePath.comparisonKey))
        for item in remaining.values.sorted(by: { $0.remoteID < $1.remoteID }) where identities[item.relativePath] == item.identity && !trackedPaths.contains(item.relativePath.comparisonKey) {
            try await database.restoreExcluded(rootID: rootID, item, at: item.relativePath, identity: item.identity)
            baselines[item.remoteID] = item.baseline(at: item.relativePath)
            remaining.removeValue(forKey: item.remoteID)
        }
        var listed: [String: RemoteFileCandidate] = [:]
        for (_, files) in fetched { for file in files { listed[file.id] = file } }

        var transferred: [String: String] = [:]
        var newByHash: [Int64: [String: [RemoteFileCandidate]]] = [:]
        for file in listed.values where baselines[file.id] == nil && remaining[file.id] == nil && !deferredIDs.contains(file.id) && Self.isContentHash(file.observedRevision) {
            newByHash[file.courseID, default: [:]][file.observedRevision, default: []].append(file)
        }
        let vanished = remaining.values.filter { item in
            guard listed[item.remoteID] == nil, let courseID = item.courseID, let listing = listings[courseID], !listing.remoteIDs.contains(item.remoteID) else { return false }
            return listing.isComplete && item.moduleID.map { !listing.modulesWithDroppedEntries.contains($0) } ?? true
        }
        // Tracked files that vanished count too: one each side, or it is ambiguous (§4.2).
        var vanishedByHash: [Int64: [String: Int]] = [:]
        for item in vanished { vanishedByHash[item.courseID ?? 0, default: [:]][item.latestRemoteRevision, default: 0] += 1 }
        for baseline in baselines.values where listed[baseline.remoteID] == nil {
            guard let courseID = baseline.courseID, let listing = listings[courseID], listing.isComplete, !listing.remoteIDs.contains(baseline.remoteID) else { continue }
            vanishedByHash[courseID, default: [:]][baseline.remoteRevision, default: 0] += 1
        }
        for item in vanished.sorted(by: { $0.remoteID < $1.remoteID }) {
            let courseID = item.courseID ?? 0
            remaining.removeValue(forKey: item.remoteID)
            if Self.isContentHash(item.latestRemoteRevision), vanishedByHash[courseID]?[item.latestRemoteRevision] == 1,
               let twins = newByHash[courseID]?[item.latestRemoteRevision], twins.count == 1, let twin = twins.first, remaining[twin.id] == nil {
                transferred[item.remoteID] = twin.id
                remaining[twin.id] = item.transferred(to: twin.id)
            } else {
                forgotten.insert(item.remoteID)
            }
        }

        var updated: [String: String] = [:]
        var updates: [ExcludedUpdate] = []
        for item in remaining.values.sorted(by: { $0.remoteID < $1.remoteID }) {
            guard let file = listed[item.remoteID] else { continue }
            var latest = item.latestRemoteRevision
            if file.observedRevision != latest {
                updated[item.remoteID] = file.observedRevision
                latest = file.observedRevision
            }
            if latest != item.remoteRevision, latest != item.notifiedRevision {
                updates.append(ExcludedUpdate(remoteID: item.remoteID, courseID: item.courseID, fileName: item.relativePath.components.last ?? file.filename, revision: latest))
            }
        }
        try await database.recordExcludedChanges(rootID: rootID, updated: updated, notified: [:], transferred: transferred, forgotten: forgotten)
        let skipped = Set(remaining.keys)
        fetched = fetched.map { index, files in (index, files.filter { !skipped.contains($0.id) }) }
        return updates
    }

    /// Replaces the entries of the courses this run read, once the run has succeeded: a run that
    /// throws or is cancelled leaves the previous entries as they were. Returns the moved files to
    /// report, including each edited file that newly waits under To resolve in Activity because Moodle moved it.
    private func recordRemoteChanges(_ prepared: PreparedRun) async throws -> [Int64: [MovedSyncItem]] {
        let created = try await database.reconcileRemoteChanges(rootID: rootID, courseIDs: prepared.readCourseIDs, desired: prepared.changes)
        var moved = prepared.moved
        for change in created where change.kind == .moved {
            guard let target = change.targetPath else { continue }
            moved[change.courseID, default: []].append(Self.movedItem(id: change.remoteID, at: target, outcome: .keptEdited))
        }
        return moved
    }

    /// What Moodle listed for one course, beyond the files that can be downloaded: used to tell a
    /// file that is gone from one Moodle only hid from this run.
    private struct CourseListing {
        let remoteIDs: Set<String>
        let modulesWithDroppedEntries: Set<Int64>
        let isComplete: Bool
    }

    private func ensureManagedDirectories(_ targets: [SyncTarget]) async throws {
        let scopes = try await database.scopes(rootID: rootID)
        let scopesByCourse = Dictionary(scopes.map { ($0.courseID, $0) }, uniquingKeysWith: { first, _ in first })
        for target in targets {
            try Task.checkCancellation()
            let result = try await fileStore.ensureTopLevelDirectory(target.localFolder)
            // A folder that was already there (a root chosen again, a folder the user made first)
            // is adopted the first time it is synced into, or renaming the course could never
            // prove it is the same directory later on.
            // A freshly created folder always records the target (this also repairs a legacy scope
            // saved without a folder); adoption only applies to the folder the scope already names.
            guard let scope = scopesByCourse[target.courseID] else { continue }
            if result.created || (scope.managedDirectory == nil && scope.localFolder == target.localFolder) {
                try await database.upsertScope(SyncScope(rootID: rootID, courseID: scope.courseID, displayName: scope.displayName, localFolder: target.localFolder, enabled: scope.enabled, managedDirectory: result.identity))
            }
        }
    }

    /// Only unanimous, nonempty metadata may rename an override. Keep the saved name when
    /// Moodle disagrees, rather than letting response order pick it; each changed module writes once.
    package static func moduleOverrideRenames(files: [RemoteFileCandidate], overrides: [Int64: [Int64: ModulePathOverride]]) -> [Int64: [Int64: String]] {
        var names: [Int64: [Int64: Set<String>]] = [:]
        for file in files where overrides[file.courseID]?[file.moduleID] != nil {
            names[file.courseID, default: [:]][file.moduleID, default: []].insert(file.moduleName)
        }
        var changes: [Int64: [Int64: String]] = [:]
        for (course, modules) in names {
            for (module, candidates) in modules {
                guard candidates.count == 1, let name = candidates.first, !name.isEmpty,
                      name != overrides[course]?[module]?.lastKnownName else { continue }
                changes[course, default: [:]][module] = name
            }
        }
        return changes
    }

    private func prepareItems(targets: [SyncTarget], token: String, concurrency: Int, refusal: ServerRefusal) async throws -> PreparedRun {
        try await withThrowingTaskGroup(of: (Int, Result<RemoteCourseContents, WeBeepAPIError>).self) { group in
            var next = 0
            var fetched: [(Int, [RemoteFileCandidate])] = []
            var listings: [Int64: CourseListing] = [:]
            var failedIndices: [(Int, WeBeepAPIError)] = []
            var linkedByCourse: [Int64: RemoteCourseLinks] = [:]
            func enqueue(_ index: Int) {
                let target = targets[index]
                group.addTask { [apiClient] in
                    try Task.checkCancellation()
                    try refusal.check()
                    let contents: RemoteCourseContents
                    do {
                        contents = try await apiClient.fetchContents(courseID: target.courseID, token: token)
                    } catch let error as WeBeepAPIError where Self.isCourseScoped(error) {
                        return (index, .failure(error))
                    } catch WeBeepAPIError.throttled(let throttle) {
                        refusal.record(.throttled(throttle))
                        throw WeBeepAPIError.throttled(throttle)
                    }
                    try Task.checkCancellation()
                    return (index, .success(contents))
                }
            }
            while next < min(concurrency, targets.count) { enqueue(next); next += 1 }
            while let (index, result) = try await group.next() {
                switch result {
                case .success(let contents):
                    linkedByCourse[targets[index].courseID] = RemoteCourseLinks(links: contents.links, isComplete: contents.linksAreComplete)
                    let files = contents.sections.flatMap(\.modules).flatMap(\.files)
                    try await database.recordFirstObservations(rootID: rootID, files: files)
                    fetched.append((index, files.filter(\.isSupported)))
                    // Files Moodle lists but Beepbar cannot download still count as listed: they are
                    // not removed (a file that became an external link stays where it is).
                    listings[targets[index].courseID] = CourseListing(remoteIDs: Set(files.map(\.id)), modulesWithDroppedEntries: contents.modulesWithDroppedEntries, isComplete: contents.isComplete)
                case .failure(let error): failedIndices.append((index, error))
                }
                if next < targets.count {
                    await aroundNextRequest?(false)
                    enqueue(next); next += 1
                    await aroundNextRequest?(true)
                }
            }
            if !linkedByCourse.isEmpty, let linkedContent { await linkedContent(linkedByCourse) }
            failedIndices.sort { $0.0 < $1.0 }
            // One course the site refuses (no longer enrolled, hidden, restricted) is that course's
            // problem. When every course fails with an error about the site or the connection (a
            // server error, a captive portal answering with HTML), the site is the problem.
            if let first = failedIndices.first, fetched.isEmpty, failedIndices.allSatisfy({ Self.isSiteLevel($0.1) }) {
                throw first.1
            }
            let reason = tr("Corso non accessibile su \(platformName).", "Course not accessible on \(platformName).")
            let failedCourses = failedIndices.map { index, _ in
                CourseSyncCount(courseID: targets[index].courseID, courseFolder: targets[index].localFolder, added: 0, updated: 0, courseFailure: reason)
            }
            let allFiles = fetched.flatMap { $0.1 }
            try Self.validateUniqueRemoteIDs(allFiles)
            try await database.backfillModuleOwnership(rootID: rootID, files: allFiles)
            // This is the authoritative snapshot: recovery ran before metadata and ownership
            // backfill must finish before planning can trust course/module identity.
            var currentBaselines: [String: Baseline]
            do {
                let trace = PerformanceTrace.shared.begin("sync.baselines", category: .database)
                defer { PerformanceTrace.shared.end("sync.baselines", category: .database, state: trace) }
                currentBaselines = try await database.baselines(rootID: rootID)
            }
            for file in allFiles {
                guard let baseline = currentBaselines[file.id] else { continue }
                guard (baseline.courseID == nil && baseline.moduleID == nil)
                        || (baseline.courseID == file.courseID && baseline.moduleID == file.moduleID) else {
                    throw SyncDatabaseError.execution
                }
            }
            var deferredIDs: Set<String> = []
            var deferredLegacyIDs: Set<String> = []
            var baselineIDsByPath: [RelativePath: [String]]?
            var overridesByCourse: [Int64: [Int64: ModulePathOverride]] = [:]
            for target in targets {
                overridesByCourse[target.courseID] = try await database.modulePathOverrides(rootID: rootID, courseID: target.courseID)
            }
            for (index, files) in fetched.sorted(by: { $0.0 < $1.0 }) {
                for file in files where currentBaselines[file.id] == nil {
                    let places = try LocalPathPolicy.destinations(courseFolder: targets[index].localFolder, file: file)
                    if baselineIDsByPath == nil {
                        var indexed: [RelativePath: [String]] = [:]
                        for (remoteID, baseline) in currentBaselines {
                            indexed[baseline.relativePath, default: []].append(remoteID)
                        }
                        baselineIDsByPath = indexed
                    }
                    let legacyIDs = places.flatMap { baselineIDsByPath?[$0] ?? [] }.filter { Self.isLegacyRemoteID($0, for: file) }
                    guard legacyIDs.count == 1, let legacyID = legacyIDs.first else { continue }
                    guard let migrated = try await database.migrateLegacyBaseline(rootID: rootID, legacyRemoteID: legacyID, remoteID: file.id, courseID: file.courseID, moduleID: file.moduleID) else {
                        deferredIDs.insert(file.id)
                        deferredLegacyIDs.insert(legacyID)
                        continue
                    }
                    currentBaselines.removeValue(forKey: legacyID)
                    currentBaselines[file.id] = migrated
                    for place in places { baselineIDsByPath?[place]?.removeAll { $0 == legacyID } }
                }
            }
            let excludedUpdates = try await applyExclusions(fetched: &fetched, listings: listings, baselines: &currentBaselines, deferredIDs: deferredIDs)
            let openChanges = Dictionary(try await database.remoteChanges(rootID: rootID).map { ($0.remoteID, $0) }, uniquingKeysWith: { first, _ in first })
            let openConflicts = try await database.conflicts(rootID: rootID)
            let pendingOperations = try await database.pendingOperations(rootID: rootID)
            let unsettled = Set(openConflicts.map(\.remoteID)).union(pendingOperations.map(\.remoteID))
            // Before Moodle's moves are followed and before any destination is chosen: a file the
            // user renamed or moved in Finder is where its baseline must point from now on.
            let local = try await LocalMoveRecognition.follow(rootID: rootID, database: database, fileStore: fileStore, fetched: fetched, targets: targets, baselines: currentBaselines, overrides: overridesByCourse, unsettled: unsettled.union(deferredLegacyIDs).union(deferredIDs), reservedPaths: Set(openConflicts.flatMap { [$0.relativePath.comparisonKey, $0.incomingPath.comparisonKey] } + pendingOperations.map(\.destination.comparisonKey)), rejectedContentCandidates: rejectedContentCandidates)
            currentBaselines = local.baselines
            overridesByCourse = local.overrides
            let weeks = try await weekFolders(fetched: fetched, targets: targets)
            let renamedOverrides = Self.moduleOverrideRenames(files: allFiles, overrides: overridesByCourse)
            for courseID in renamedOverrides.keys.sorted() {
                for moduleID in renamedOverrides[courseID]!.keys.sorted() {
                    try Task.checkCancellation()
                    try await database.updateModulePathOverrideName(rootID: rootID, courseID: courseID, moduleID: moduleID, name: renamedOverrides[courseID]![moduleID]!)
                }
            }
            // Before any destination is chosen: a file that follows Moodle keeps its new path as its
            // destination for the rest of the run, and the paths reserved below are the new ones.
            let followed = try await followRemoteMoves(fetched: fetched, targets: targets, baselines: currentBaselines, overrides: overridesByCourse, weekFolders: weeks.byID, skipping: deferredIDs, unsettled: unsettled, openChanges: openChanges)
            currentBaselines = followed.baselines
            var moved = followed.moved
            var changes = followed.changes
            let vanished = try await vanishedFiles(listings: listings, fetched: fetched, baselines: currentBaselines, excluding: unsettled.union(deferredLegacyIDs), deferredIDs: deferredIDs, openChanges: openChanges)
            changes += vanished.changes
            deferredIDs.formUnion(vanished.held)
            let detachedPaths = try await database.detachedPaths(rootID: rootID)
            var items: [PreparedSyncItem] = []
            // A baseline still claimed by a remote item owns its path whether or not the local file
            // survives, so a newcomer resolving to the same name gets a suffix instead of colliding.
            // Unclaimed (ghost) baselines only keep their name while a regular file is still there.
            let claimedIDs = Set(fetched.flatMap { $0.1.map(\.id) }).union(deferredLegacyIDs)
            var reservedPaths: Set<String> = []
            var ghostPaths: [RelativePath] = []
            for (remoteID, baseline) in currentBaselines {
                if claimedIDs.contains(remoteID) {
                    reservedPaths.insert(baseline.relativePath.comparisonKey)
                } else {
                    ghostPaths.append(baseline.relativePath)
                }
            }
            for path in try await fileStore.existingRegularFiles(ghostPaths) {
                reservedPaths.insert(path.comparisonKey)
            }
            for (index, files) in fetched.sorted(by: { $0.0 < $1.0 }) {
                for file in files where !deferredIDs.contains(file.id) {
                    try Task.checkCancellation()
                    var destination: RelativePath
                    if let baseline = currentBaselines[file.id] {
                        destination = baseline.relativePath
                    } else {
                        let override = overridesByCourse[file.courseID]?[file.moduleID]?.localFolder
                        let weekFolder = weeks.byID[file.id]
                        let places = try LocalPathPolicy.destinations(courseFolder: targets[index].localFolder, file: file, moduleFolderOverride: override, weekFolder: weekFolder)
                        let preferred = places[0]
                        let reupload = vanished.reuploads[file.id]
                        // In «Per settimana» a re-upload stays where the user's copy is, even if
                        // the new copy's date falls in another week (sync-behavior §5.1).
                        if let reupload, places.contains(where: { $0.comparisonKey == reupload.ghost.relativePath.comparisonKey }) || reupload.ghost.userPlacement != nil || weekFolder != nil {
                            // Uploaded again in the very same place: the file already there is it,
                            // edited or not, so it just changes identity. Downloading the new copy
                            // onto an edited one would open a conflict about contents that did not
                            // change on Moodle. A file the user renamed or moved stays where the
                            // user's copy is, wherever the new copy belongs (sync-behavior §2.1, §5.1).
                            destination = reupload.ghost.relativePath
                            if let adopted = try await adoptReupload(file, ghost: reupload.ghost, snapshot: nil, at: destination, weekStart: weeks.newWeeks[file.id]) {
                                currentBaselines.removeValue(forKey: reupload.ghost.remoteID)
                                currentBaselines[file.id] = adopted
                            }
                        } else if let reupload {
                            destination = try await freeDownloadPath(preferred, reserving: &reservedPaths)
                            if reupload.isModified {
                                // The new copy is downloaded; the user's edited copy waits under To resolve in Activity.
                                changes.append(RemoteChange(rootID: rootID, courseID: file.courseID, remoteID: reupload.ghost.remoteID, kind: .reuploaded, relativePath: reupload.ghost.relativePath, targetPath: destination, newRemoteID: file.id, localSHA256: reupload.localSHA256, isLocallyModified: true))
                            } else if let adopted = try await adoptReuploadAtFreePath(file, ghost: reupload.ghost, snapshot: reupload.snapshot, preferred: preferred, destination: &destination, reserving: &reservedPaths, weekStart: weeks.newWeeks[file.id]) {
                                currentBaselines.removeValue(forKey: reupload.ghost.remoteID)
                                currentBaselines[file.id] = adopted
                                if adopted.relativePath != reupload.ghost.relativePath {
                                    moved[file.courseID, default: []].append(Self.movedItem(id: file.id, at: adopted.relativePath, outcome: .moved))
                                }
                            } else {
                                // It could not be moved: the new copy is downloaded and the old one is
                                // treated as removed from Moodle.
                                changes.append(RemoteChange(rootID: rootID, courseID: file.courseID, remoteID: reupload.ghost.remoteID, kind: .removed, relativePath: reupload.ghost.relativePath, localSHA256: reupload.localSHA256, isLocallyModified: false))
                            }
                        } else if let detached = detachedPaths[file.id], !reservedPaths.contains(detached.comparisonKey),
                                  (try? await fileStore.containsRegularFile(detached)) == true {
                            destination = detached
                            reservedPaths.insert(detached.comparisonKey)
                        } else {
                            destination = try await freeDownloadPath(preferred, reserving: &reservedPaths)
                        }
                    }
                    items.append(PreparedSyncItem(remote: file, destination: destination, weekStart: weeks.newWeeks[file.id]))
                }
            }
            try validateNoDestinationCollisions(items)
            return PreparedRun(items: items, baselines: currentBaselines, failedCourses: failedCourses, moved: moved, readCourseIDs: Set(listings.keys), changes: changes, checkedPaths: local.checkedPaths, excludedUpdates: excludedUpdates, newWeekStarts: weeks.newWeeks)
        }
    }

    private func freeDownloadPath(_ preferred: RelativePath, reserving paths: inout Set<String>) async throws -> RelativePath {
        for _ in 0..<1000 {
            try Task.checkCancellation()
            let candidate = try LocalPathPolicy.uniqueDestination(preferred, reserving: &paths)
            if !(try await fileStore.downloadDestinationIsOccupied(candidate)) { return candidate }
        }
        throw SyncDatabaseError.execution
    }

    /// Moves tracked files that Moodle moved to another section, or whose module it renamed, so the
    /// local folders keep matching Moodle (see `RemoteMovePolicy` for what counts as a move).
    ///
    /// Local files are never overwritten or lost:
    /// - A file whose contents are still exactly what was downloaded follows Moodle. When its new
    ///   place is taken by a file that is moving away too, the moves are ordered, and files that
    ///   swapped places are exchanged in one atomic rename. When it is taken by any other file, it
    ///   arrives with a number, as a download would (`Slide (1).pdf`).
    /// - A file edited since stays where it is and gets an entry under To resolve in Activity; nothing is recorded,
    ///   so every sync re-checks the move and the entry closes by itself if Moodle moves it back.
    /// - A file with an open conflict or an unfinished download is skipped, so it follows the move
    ///   once that is settled.
    ///
    /// Every rename is journaled first (`PendingRemoteMove`), so a crash between the rename and the
    /// baseline update is completed by `RemoteMoveJournal.recover` at the next run.
    private func followRemoteMoves(fetched: [(Int, [RemoteFileCandidate])], targets: [SyncTarget], baselines: [String: Baseline], overrides: [Int64: [Int64: ModulePathOverride]], weekFolders: [String: String], skipping: Set<String>, unsettled: Set<String>, openChanges: [String: RemoteChange]) async throws -> (baselines: [String: Baseline], moved: [Int64: [MovedSyncItem]], changes: [RemoteChange]) {
        let placements = try await database.remotePlacements(rootID: rootID)
        var firstPlacements: [String: RemotePlacement] = [:]
        var changedPlacements: [String: RemotePlacement] = [:]
        var planned: [(file: RemoteFileCandidate, baseline: Baseline, target: RelativePath)] = []
        for (index, files) in fetched {
            let courseFolder = targets[index].localFolder
            for file in files where !skipping.contains(file.id) {
                guard let baseline = baselines[file.id] else { continue }
                let override = overrides[file.courseID]?[file.moduleID]?.localFolder
                // A name the path rules reject stays where it is; the download step reports it.
                guard let decision = try? RemoteMovePolicy.decide(baselinePath: baseline.relativePath, recorded: placements[file.id], file: file, courseFolder: courseFolder, moduleFolderOverride: override, userPlacement: baseline.userPlacement, weekFolder: weekFolders[file.id]) else { continue }
                switch decision {
                case .unchanged:
                    break
                case .record:
                    if placements[file.id] == nil { firstPlacements[file.id] = RemotePlacement(file) } else { changedPlacements[file.id] = RemotePlacement(file) }
                case .move(let target):
                    planned.append((file, baseline, target))
                }
            }
        }
        var state = MoveState(current: baselines)
        var changes: [RemoteChange] = []
        if !planned.isEmpty {
            // Who owns each path, so a file never moves onto another tracked file or an open conflict.
            for (remoteID, baseline) in baselines { state.owners[baseline.relativePath.comparisonKey] = remoteID }
            for conflict in try await database.conflicts(rootID: rootID) where state.owners[conflict.relativePath.comparisonKey] == nil {
                state.owners[conflict.relativePath.comparisonKey] = conflict.remoteID
            }
            var movers: [Mover] = []
            for plan in planned.sorted(by: { $0.file.id < $1.file.id }) {
                try Task.checkCancellation()
                let id = plan.file.id
                guard !unsettled.contains(id) else { continue }
                let placement = RemotePlacement(plan.file)
                let old = plan.baseline.relativePath
                // Only the letter case changed: on a case-insensitive disk it is the same place.
                if plan.target.comparisonKey == old.comparisonKey { changedPlacements[id] = placement; continue }
                // An entry already asks the user about this very move: keep it without reading the
                // file again, so a sync with nothing new hashes nothing. The action re-checks it.
                if let open = openChanges[id], open.kind == .moved, open.relativePath == old, open.targetPath == plan.target, open.placement == placement,
                   !(try await fileStore.existingRegularFiles([old]).isEmpty) {
                    changes.append(open)
                    continue
                }
                let source: FileSnapshotState
                // Unreadable right now (permissions, an evicted cloud file, an I/O error): nothing
                // is recorded, so the move is tried again next run instead of being forgotten.
                do { source = try await fileStore.snapshotRegularFile(old) } catch is CancellationError { throw CancellationError() } catch { continue }
                switch source {
                case .missing:
                    // Nothing to move: the user deleted it, and it is downloaded again in its new
                    // place. Only the baseline follows: to that place when it is free, or already
                    // holds exactly the downloaded contents untracked (a move finished before a
                    // crash), and otherwise to a numbered name, as a download would. Never onto a
                    // path another tracked file owns, even with identical contents: two baselines
                    // on one path would make every later run fail its collision check.
                    if state.owners[plan.target.comparisonKey].map({ $0 != id }) ?? false {
                        // Another tracked file holds the place, possibly one about to leave it (two
                        // sections swapped). There is no local copy to keep, so the baseline is
                        // dropped and the file is downloaded as new once the moves are done: it gets
                        // its own name if the place was freed, a number otherwise. One statement, so
                        // no crash or cancel can leave two baselines on one path.
                        try await database.forgetBaseline(rootID: rootID, remoteID: id, at: old)
                        state.current.removeValue(forKey: id)
                        if state.owners[old.comparisonKey] == id { state.owners.removeValue(forKey: old.comparisonKey) }
                        continue
                    }
                    var destination = plan.target
                    if case .present(let there)? = try? await fileStore.snapshotRegularFile(plan.target) {
                        if there.sha256 != plan.baseline.sha256 { destination = try await numberedFreePath(for: plan.target, owners: state.owners) }
                    } else if try await fileStore.downloadDestinationIsOccupied(plan.target) {
                        destination = try await numberedFreePath(for: plan.target, owners: state.owners)
                    }
                    try Task.checkCancellation()
                    let step = PendingRemoteMove(batchID: UUID(), remoteID: id, from: old, to: destination, sha256: plan.baseline.sha256, placement: placement)
                    guard (try? await database.commitRemoteMoves(rootID: rootID, [step])) != nil else { continue }
                    state.record(step, baseline: plan.baseline)
                case .present(let snapshot):
                    guard snapshot.sha256 == plan.baseline.sha256 else {
                        changes.append(RemoteChange(rootID: rootID, courseID: plan.file.courseID, remoteID: id, kind: .moved, relativePath: old, targetPath: plan.target, placement: placement, localSHA256: snapshot.sha256, isLocallyModified: true))
                        continue
                    }
                    movers.append(Mover(id: id, courseID: plan.file.courseID, baseline: plan.baseline, from: old, target: plan.target, snapshot: snapshot, placement: placement))
                }
            }
            try await perform(movers, state: &state)
        }
        try await database.recordRemotePlacements(rootID: rootID, firstPlacements, onlyIfMissing: true)
        try await database.recordRemotePlacements(rootID: rootID, changedPlacements, onlyIfMissing: false)
        return (state.current, state.moved, changes)
    }

    /// A file that follows a move made on Moodle; its contents are still what was downloaded.
    private struct Mover {
        let id: String
        let courseID: Int64
        let baseline: Baseline
        /// Where the file is now; changes when it steps aside during a swap.
        var from: RelativePath
        let target: RelativePath
        let snapshot: FileSnapshot
        let placement: RemotePlacement
    }

    /// The bookkeeping of a batch of moves: baselines, who owns each path, and what to report.
    private struct MoveState {
        var current: [String: Baseline]
        var owners: [String: String] = [:]
        var moved: [Int64: [MovedSyncItem]] = [:]

        init(current: [String: Baseline]) { self.current = current }

        mutating func record(_ step: PendingRemoteMove, baseline: Baseline) {
            if owners[step.from.comparisonKey] == step.remoteID { owners.removeValue(forKey: step.from.comparisonKey) }
            owners[step.to.comparisonKey] = step.remoteID
            current[step.remoteID] = baseline.moved(to: step.to, userPlacement: baseline.userPlacement)
        }
    }

    /// Carries out the moves of unedited files in an order where none lands on another's place:
    /// first every move whose place is free, then (numbered) every move blocked by a file that is
    /// not moving, and when only moves waiting on each other remain, the files that swapped places
    /// are exchanged. A move that fails (the file changed meanwhile) leaves that file where it is,
    /// to be tried again next run.
    private func perform(_ movers: [Mover], state: inout MoveState) async throws {
        var pending = movers
        while !pending.isEmpty {
            try Task.checkCancellation()
            var free: Int?
            var blocked: Int?
            for (index, mover) in pending.enumerated() {
                let owner = state.owners[mover.target.comparisonKey]
                if owner == nil || owner == mover.id {
                    if try await fileStore.downloadDestinationIsOccupied(mover.target) { blocked = blocked ?? index } else { free = index; break }
                } else if !pending.contains(where: { $0.id == owner }) {
                    blocked = blocked ?? index
                }
            }
            if let index = free ?? blocked {
                let mover = pending.remove(at: index)
                let destination = free == nil ? try await numberedFreePath(for: mover.target, owners: state.owners) : mover.target
                try await move(mover, to: destination, state: &state)
                continue
            }
            // Every remaining file waits for another one to leave: a cycle, such as two sections
            // whose names were swapped. Exchange the first file with the one holding its place.
            let mover = pending.removeFirst()
            guard let holderID = state.owners[mover.target.comparisonKey], let holderIndex = pending.firstIndex(where: { $0.id == holderID }) else { continue }
            let holder = pending[holderIndex]
            let batch = UUID()
            let holderArrives = holder.target.comparisonKey == mover.from.comparisonKey
            // Paths as they are spelled on disk, which may differ in letter case from the targets.
            let first = PendingRemoteMove(batchID: batch, remoteID: mover.id, from: mover.from, to: holder.from, sha256: mover.snapshot.sha256, placement: mover.placement)
            let second = PendingRemoteMove(batchID: batch, remoteID: holder.id, from: holder.from, to: mover.from, sha256: holder.snapshot.sha256, placement: holderArrives ? holder.placement : nil)
            try await database.beginRemoteMoves(rootID: rootID, [first, second])
            do {
                try await fileStore.swapRegularFiles(mover.from, expected: mover.snapshot, with: holder.from, expected: holder.snapshot)
            } catch FileStoreError.unsupported {
                // This volume cannot exchange two files: the first one takes a numbered name, which
                // frees the cycle for the others.
                try await database.discardRemoteMoves(rootID: rootID, remoteIDs: [mover.id, holder.id])
                try await move(mover, to: try await numberedFreePath(for: mover.target, owners: state.owners), state: &state)
                continue
            } catch FileStoreError.mutationNotDurable {
                throw FileStoreError.mutationNotDurable
            } catch {
                try await database.discardRemoteMoves(rootID: rootID, remoteIDs: [mover.id, holder.id])
                continue
            }
            try await database.commitRemoteMoves(rootID: rootID, [first, second])
            state.record(first, baseline: mover.baseline)
            state.record(second, baseline: holder.baseline)
            state.owners[first.to.comparisonKey] = mover.id
            state.moved[mover.courseID, default: []].append(Self.movedItem(id: mover.id, at: first.to, outcome: .moved))
            if holderArrives {
                pending.remove(at: holderIndex)
                state.moved[holder.courseID, default: []].append(Self.movedItem(id: holder.id, at: second.to, outcome: .moved))
            } else {
                pending[holderIndex].from = second.to
            }
        }
    }

    private func move(_ mover: Mover, to destination: RelativePath, state: inout MoveState) async throws {
        var candidate = destination
        for _ in 0..<1000 {
            try Task.checkCancellation()
            let step = PendingRemoteMove(batchID: UUID(), remoteID: mover.id, from: mover.from, to: candidate, sha256: mover.snapshot.sha256, placement: mover.placement)
            try await database.beginRemoteMoves(rootID: rootID, [step])
            do {
                try await fileStore.moveRegularFile(from: mover.from, to: candidate, expected: mover.snapshot)
            } catch FileStoreError.destinationExists {
                // A Finder write can take a name after selection. Retry the same numbered rule
                // while each atomic rename still refuses to replace the newly arrived file.
                try await database.discardRemoteMoves(rootID: rootID, remoteIDs: [mover.id])
                candidate = try await numberedFreePath(for: mover.target, owners: state.owners)
                continue
            } catch FileStoreError.mutationNotDurable {
                throw FileStoreError.mutationNotDurable
            } catch {
                try await database.discardRemoteMoves(rootID: rootID, remoteIDs: [mover.id])
                if error is CancellationError { throw error }
                return
            }
            try await database.commitRemoteMoves(rootID: rootID, [step])
            state.record(step, baseline: mover.baseline)
            try? await fileStore.removeEmptyParentDirectories(of: mover.from)
            state.moved[mover.courseID, default: []].append(Self.movedItem(id: mover.id, at: candidate, outcome: .moved))
            return
        }
    }

    /// `path` with the first number (`Slide (1).pdf`, `Slide (2).pdf`, …) that no tracked file,
    /// open conflict or file on disk holds: the rule downloads follow for a name already taken.
    private func numberedFreePath(for path: RelativePath, owners: [String: String]) async throws -> RelativePath {
        for suffix in 1...999 {
            let candidate = try LocalPathPolicy.destinationByAddingSuffix(suffix, to: path)
            if owners[candidate.comparisonKey] == nil, !(try await fileStore.downloadDestinationIsOccupied(candidate)) { return candidate }
        }
        throw SyncDatabaseError.execution
    }

    static func movedItem(id: String, at path: RelativePath, outcome: MovedSyncItem.Outcome) -> MovedSyncItem {
        MovedSyncItem(id: id, name: path.components.last ?? path.value, folder: path.components.dropFirst().dropLast().joined(separator: "/"), outcome: outcome)
    }

    /// A tracked file Moodle no longer lists, uploaded again elsewhere with the same contents.
    private struct Reupload {
        let ghost: Baseline
        /// Set when the file was read now; absent when an open entry was carried over.
        let snapshot: FileSnapshot?
        let localSHA256: String
        let isModified: Bool
    }

    /// Finds the tracked files Moodle no longer lists, in courses it listed in full this run, and
    /// decides what each needs (sections 4.2 and 4.3 of the sync behavior document):
    /// - uploaded again elsewhere with the same contents: returned in `reuploads`, keyed by the
    ///   new file's id, so the download step moves an unedited copy there instead of downloading a
    ///   second one, or asks the user about an edited one;
    /// - otherwise an entry "removed from Moodle". A file is never deleted by a sync.
    ///
    /// `held` are the new files that wait because the old copy cannot be read now.
    ///
    /// A file only counts as gone when Moodle listed its course in full and its module had no
    /// unreadable entry, and never while it has an open conflict or an unfinished download.
    /// Baselines from older versions with no course recorded are skipped: they cannot be told
    /// apart from files the current path rules no longer recognize.
    private func vanishedFiles(listings: [Int64: CourseListing], fetched: [(Int, [RemoteFileCandidate])], baselines: [String: Baseline], excluding: Set<String>, deferredIDs: Set<String>, openChanges: [String: RemoteChange]) async throws -> (changes: [RemoteChange], reuploads: [String: Reupload], held: Set<String>) {
        var changes: [RemoteChange] = []
        var candidates: [Baseline] = []
        for baseline in baselines.values.sorted(by: { $0.remoteID < $1.remoteID }) {
            // Ids in the old download-URL format belong to baselines the current rules have not
            // matched yet (see `isLegacyRemoteID`): absent from the listing by construction.
            guard let courseID = baseline.courseID, let listing = listings[courseID],
                  !listing.remoteIDs.contains(baseline.remoteID), !excluding.contains(baseline.remoteID),
                  !baseline.remoteID.contains(":/webservice/pluginfile.php/"), !baseline.remoteID.contains(":/pluginfile.php/") else { continue }
            guard listing.isComplete, let moduleID = baseline.moduleID, !listing.modulesWithDroppedEntries.contains(moduleID) else {
                // Not knowable this run: whatever the user was asked stays as it was.
                if let open = openChanges[baseline.remoteID] { changes.append(open) }
                continue
            }
            candidates.append(baseline)
        }
        guard !candidates.isEmpty else { return (changes, [:], []) }
        // A file the user deleted or moved away needs nothing.
        let present = try await fileStore.existingRegularFiles(candidates.map(\.relativePath))
        let ghosts = candidates.filter { present.contains($0.relativePath) }

        // Files new to this run, by course and Moodle content hash.
        var newFiles: [Int64: [String: [RemoteFileCandidate]]] = [:]
        for (_, files) in fetched {
            for file in files where baselines[file.id] == nil && !deferredIDs.contains(file.id) && Self.isContentHash(file.observedRevision) {
                newFiles[file.courseID, default: [:]][file.observedRevision, default: []].append(file)
            }
        }
        var ghostsByHash: [Int64: [String: Int]] = [:]
        for ghost in ghosts where Self.isContentHash(ghost.remoteRevision) {
            ghostsByHash[ghost.courseID ?? 0, default: [:]][ghost.remoteRevision, default: 0] += 1
        }
        var reuploads: [String: Reupload] = [:]
        var held: Set<String> = []
        for ghost in ghosts {
            try Task.checkCancellation()
            let courseID = ghost.courseID ?? 0
            let open = openChanges[ghost.remoteID].flatMap { $0.relativePath == ghost.relativePath ? $0 : nil }
            // An edited copy already waiting for a choice about its re-uploaded twin, whose new copy
            // was downloaded by an earlier run: the question stands while the twin is on Moodle.
            if let open, open.kind == .reuploaded, let twin = open.newRemoteID, listings[courseID]?.remoteIDs.contains(twin) == true {
                changes.append(RemoteChange(id: open.id, rootID: rootID, courseID: courseID, remoteID: ghost.remoteID, kind: .reuploaded, relativePath: ghost.relativePath, targetPath: baselines[twin]?.relativePath ?? open.targetPath, newRemoteID: twin, localSHA256: open.localSHA256, isLocallyModified: true, detectedAt: open.detectedAt))
                continue
            }
            // Matched only when exactly one vanished file and one new file share the contents, in
            // the same course. Anything else is ambiguous: Beepbar does not guess.
            if let twins = newFiles[courseID]?[ghost.remoteRevision], twins.count == 1, ghostsByHash[courseID]?[ghost.remoteRevision] == 1, let twin = twins.first {
                let state: FileSnapshotState
                // Unreadable right now, as in `followRemoteMoves` (on Windows, open in Word): the
                // next run decides. Until then the new copy is not downloaded beside this one.
                do { state = try await fileStore.snapshotRegularFile(ghost.relativePath) } catch is CancellationError { throw CancellationError() } catch {
                    held.insert(twin.id)
                    if let open { changes.append(open) }
                    continue
                }
                if case .present(let snapshot) = state {
                    let isModified = snapshot.sha256 != ghost.sha256
                    reuploads[twin.id] = Reupload(ghost: ghost, snapshot: isModified ? nil : snapshot, localSHA256: snapshot.sha256, isModified: isModified)
                }
                continue
            }
            if let open, open.kind == .removed {
                changes.append(open)
                continue
            }
            let state: FileSnapshotState
            do { state = try await fileStore.snapshotRegularFile(ghost.relativePath) } catch is CancellationError { throw CancellationError() } catch {
                if let open { changes.append(open) }
                continue
            }
            guard case .present(let snapshot) = state else { continue }
            changes.append(RemoteChange(rootID: rootID, courseID: courseID, remoteID: ghost.remoteID, kind: .removed, relativePath: ghost.relativePath, localSHA256: snapshot.sha256, isLocallyModified: snapshot.sha256 != ghost.sha256))
        }
        return (changes, reuploads, held)
    }

    /// Moves the unedited copy of a vanished file to where Moodle's re-upload of it belongs and
    /// hands its baseline to the new file, so it is not downloaded a second time. Returns nil,
    /// having changed nothing, when that is not possible; the new file is then downloaded as usual.
    ///
    /// `snapshot` is required to move the file; it may be nil when `destination` is where the file
    /// already is.
    private func adoptReuploadAtFreePath(_ file: RemoteFileCandidate, ghost: Baseline, snapshot: FileSnapshot?, preferred: RelativePath, destination: inout RelativePath, reserving paths: inout Set<String>, weekStart: String?) async throws -> Baseline? {
        for _ in 0..<1000 {
            try Task.checkCancellation()
            do { return try await adoptReupload(file, ghost: ghost, snapshot: snapshot, at: destination, weekStart: weekStart) }
            catch FileStoreError.destinationExists { destination = try await freeDownloadPath(preferred, reserving: &paths) }
        }
        return nil
    }

    private func adoptReupload(_ file: RemoteFileCandidate, ghost: Baseline, snapshot: FileSnapshot?, at destination: RelativePath, weekStart: String?) async throws -> Baseline? {
        if destination != ghost.relativePath {
            guard let snapshot else { return nil }
            if try await fileStore.downloadDestinationIsOccupied(destination) { throw FileStoreError.destinationExists }
            let step = PendingRemoteMove(batchID: UUID(), remoteID: ghost.remoteID, from: ghost.relativePath, to: destination, sha256: snapshot.sha256, placement: RemotePlacement(file))
            try await database.beginRemoteMoves(rootID: rootID, [step])
            do { try await fileStore.moveRegularFile(from: ghost.relativePath, to: destination, expected: snapshot) }
            catch FileStoreError.mutationNotDurable { throw FileStoreError.mutationNotDurable }
            catch {
                try await database.discardRemoteMoves(rootID: rootID, remoteIDs: [ghost.remoteID])
                if error is CancellationError { throw error }
                if case FileStoreError.destinationExists = error { throw error }
                return nil
            }
            try await database.commitRemoteMoves(rootID: rootID, [step])
        }
        let adopted = Baseline(remoteID: file.id, relativePath: destination, sha256: ghost.sha256, remoteRevision: file.observedRevision, courseID: file.courseID, moduleID: file.moduleID, userPlacement: ghost.userPlacement)
        guard try await database.transferBaseline(rootID: rootID, from: ghost.remoteID, at: destination, to: adopted, placement: RemotePlacement(file), weekStart: weekStart) else { return nil }
        if destination != ghost.relativePath { try? await fileStore.removeEmptyParentDirectories(of: ghost.relativePath) }
        return adopted
    }

    /// Moodle's content hash (SHA-1, or SHA-256 on newer sites), as opposed to the date-and-size
    /// revision used when a site does not report one. Only a real hash proves identical contents.
    static func isContentHash(_ revision: String) -> Bool {
        (revision.utf8.count == 40 || revision.utf8.count == 64) && revision.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }

    /// `checked` holds paths whose presence this run already read (`followLocalMoves`); only the
    /// others are looked at, so tracking identities costs a run with nothing new no extra lookup.
    private func itemsRequiringReconciliation(_ items: [PreparedSyncItem], baselines: [String: Baseline], checked: [RelativePath: Bool]) async throws -> [PreparedSyncItem] {
        func hasCurrentBaseline(_ item: PreparedSyncItem) -> Bool {
            baselines[item.remote.id]?.remoteRevision == item.remote.observedRevision
        }
        let current = items.filter(hasCurrentBaseline).map(\.destination)
        var present = Set(current.filter { checked[$0] == true })
        present.formUnion(try await fileStore.existingRegularFiles(current.filter { checked[$0] == nil }))
        return items.filter { !(hasCurrentBaseline($0) && present.contains($0.destination)) }
    }

    private func validateNoDestinationCollisions(_ items: [PreparedSyncItem]) throws {
        var identifiersByPath: [String: [String]] = [:]
        for item in items {
            identifiersByPath[item.destination.comparisonKey, default: []].append(item.remote.id)
        }
        guard identifiersByPath.values.allSatisfy({ $0.count == 1 }) else { throw SyncDatabaseError.execution }
    }

    /// Errors that describe one course's contents rather than the account or the connection. A
    /// rejected token, a lost network, a refused authorization or a server that asks for fewer requests
    /// still stop the whole run.
    private static func isCourseScoped(_ error: WeBeepAPIError) -> Bool {
        switch error {
        case .invalidToken, .network, .throttled: false
        case .transport(let status): status != 401 && status != 403
        case .invalidResponse, .unexpectedRedirect, .responseTooLarge, .malformedPayload, .unexpectedSite, .missingRequiredFunction: true
        }
    }

    /// Errors that say nothing about the course itself: the server failed or something other than
    /// Moodle answered. A Moodle exception or a 4xx is about the course.
    private static func isSiteLevel(_ error: WeBeepAPIError) -> Bool {
        switch error {
        case .transport(let status): status >= 500
        case .invalidResponse, .unexpectedRedirect: true
        default: false
        }
    }

    static func validateUniqueRemoteIDs(_ files: [RemoteFileCandidate]) throws {
        guard Set(files.map(\.id)).count == files.count else { throw SyncDatabaseError.execution }
    }

    private static func isLegacyRemoteID(_ remoteID: String, for file: RemoteFileCandidate) -> Bool {
        let prefix = "\(file.courseID):\(file.moduleID):"
        guard remoteID.hasPrefix(prefix) else { return false }
        let path = remoteID.dropFirst(prefix.count)
        return path.hasPrefix("/webservice/pluginfile.php/") || path.hasPrefix("/pluginfile.php/")
    }
}
