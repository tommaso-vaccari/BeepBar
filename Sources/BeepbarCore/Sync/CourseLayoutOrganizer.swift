#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// What «Organizza» would do to a course (sync-behavior §5.1, step 2 of the sheet).
public struct CourseLayoutPreview: Sendable, Equatable {
    public struct File: Sendable, Equatable {
        public let remoteID: String
        public let oldPath: RelativePath
        public let newPath: RelativePath
        /// The file has the user's edits ("Modifiche tue"); it moves, never overwritten.
        public let isEdited: Bool
    }

    public let rootID: UUID
    public let courseID: Int64
    public let layout: CourseLayout
    public let moveEditedFiles: Bool
    /// Tracked files that change folder («N di M file cambiano cartella»), sorted by destination
    /// so the sheet can group them.
    public let files: [File]
    /// Tracked files in the course: the M.
    public let trackedCount: Int
    /// Files that stay because of an open conflict, an entry under Da risolvere or an
    /// unfinished download; organizing again later moves them.
    public let waitingForAChoice: [RelativePath]
    /// Edited files that stay because «Sposta anche i file con le tue note» is off.
    public let keptEdited: [RelativePath]
    /// «Le date su WeBeep non distinguono le settimane di questo corso».
    public let datesDoNotSeparateWeeks: Bool
    /// Every other tracked file of the course, at the place it keeps (not on Moodle now, waiting
    /// for a choice, in *your place*, kept edited, or already where the layout puts it). With
    /// `files` it is the whole tree the sheet draws before and after («Adesso» → «Dopo»): the
    /// sheet never lists the disk itself (slice 3g, #344). Not part of `fingerprint`: it follows
    /// from the same inputs.
    public let unmoved: [RelativePath]
    let move: PendingLayoutMove
    let weekFolders: [String: String]
    let fingerprint: String
}

/// «Organizza» a course: «Come su WeBeep», «Per modulo» or «Per settimana» (sync-behavior §5.1).
///
/// Only tracked files move. Files the user does not track and folders the user made never
/// move; a file in *your place* stays; a file with *your name* keeps it. The preview is checked
/// again under the root's gate before anything moves, the moves are journaled (`pending_layout_moves`)
/// and a crash is completed at the next start (`LayoutMoveRecovery`).
public actor CourseLayoutOrganizer {
    private let rootID: UUID
    private let database: SyncDatabase
    private let fileStore: FileStore
    private let gate: RootOperationGate
    private let apiClient: WeBeepAPIClient
    private let interruption: (@Sendable (JournalStep) throws -> Void)?

    public init(rootID: UUID, database: SyncDatabase, fileStore: FileStore, gate: RootOperationGate, apiClient: WeBeepAPIClient) {
        self.init(rootID: rootID, database: database, fileStore: fileStore, gate: gate, apiClient: apiClient, interruption: nil)
    }

    /// Tests interrupt real apply after durable steps; never fabricate the journal being tested.
    init(rootID: UUID, database: SyncDatabase, fileStore: FileStore, gate: RootOperationGate, apiClient: WeBeepAPIClient, interruption: (@Sendable (JournalStep) throws -> Void)?) {
        self.interruption = interruption
        self.rootID = rootID
        self.database = database
        self.fileStore = fileStore
        self.gate = gate
        self.apiClient = apiClient
    }

    public func preview(courseID: Int64, courseFolder: String, to layout: CourseLayout, contents: RemoteCourseContents, moveEditedFiles: Bool = true, validate: @escaping @Sendable () async throws -> Void = {}) async throws -> CourseLayoutPreview {
        try await gate.withLeaseWhenFree(.organizingCourse(courseID)) {
            try await validate()
            try await self.settleJournals()
            try await validate()
            return try await self.makePreview(courseID: courseID, courseFolder: courseFolder, layout: layout, contents: contents, moveEditedFiles: moveEditedFiles, now: Date())
        }
    }

    /// Step 3: moves the files. Fails with `planChanged`, moving nothing, when Moodle or the
    /// disk changed since the preview; with `unresolvedMove` when a file could not be moved
    /// (nothing was overwritten, the next start settles it).
    ///
    /// `progress` is called with (files moved, files to move) after each file, from the
    /// organizer's executor, so the sheet's step 3 bar says how far the move really is (slice 3g).
    /// It is never called for a plan rejected before the journal is written.
    /// `journal`, when supplied, must validate and reserve identity admission without a
    /// suspension between them, then write the journal; the reservation lasts through recovery.
    public func apply(_ preview: CourseLayoutPreview, courseFolder: String, token: String, validate: @escaping @Sendable () async throws -> Void = {}, journal: (@Sendable (PendingLayoutMove) async throws -> Void)? = nil, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws {
        guard preview.rootID == rootID else { throw ModulePathMigrationError.planChanged }
        try await gate.withLeaseWhenFree(.organizingCourse(preview.courseID)) {
            // Admission must happen inside the lease: an account can change while waiting.
            try await validate()
            try await self.settleJournals()
            try await validate()
            let contents = try await self.apiClient.fetchContents(courseID: preview.courseID, token: token)
            try await validate()
            let fresh = try await self.makePreview(courseID: preview.courseID, courseFolder: courseFolder, layout: preview.layout, contents: contents, moveEditedFiles: preview.moveEditedFiles, now: Date())
            try await validate()
            guard fresh.fingerprint == preview.fingerprint else { throw ModulePathMigrationError.planChanged }
            if preview.layout == .week {
                _ = try await self.database.decideWeekFolders(rootID: self.rootID, courseID: preview.courseID, fresh.weekFolders)
            }
            // Revalidate after the week-folder write suspension, before creating the journal.
            // Once journaled, recovery must finish the atomic move even if identity changes.
            try await validate()
            // The app admits identity changes and this journal on the same actor. A final
            // async validate alone leaves a gap before the database actor runs (#344).
            if let journal { try await journal(fresh.move) }
            else { try await self.database.beginLayoutMove(fresh.move) }
            guard try await LayoutMoveRecovery.recover(fresh.move, database: self.database, fileStore: self.fileStore, progress: progress, interruption: self.interruption) else { throw ModulePathMigrationError.unresolvedMove }
        }
    }

    private func settleJournals() async throws {
        guard try await database.hasPendingModuleMoves(rootID: rootID) == false else { throw ModulePathMigrationError.pendingRecovery }
        guard try await database.pendingScopeMoves(rootID: rootID).isEmpty else { throw PendingCourseFolderRenameError() }
        try await RemoteMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        try await LocalMoveJournal.recover(rootID: rootID, database: database, fileStore: fileStore)
        guard try await LayoutMoveRecovery.recoverAll(rootID: rootID, database: database, fileStore: fileStore).isEmpty else { throw ModulePathMigrationError.unresolvedMove }
    }

    func makePreview(courseID: Int64, courseFolder: String, layout: CourseLayout, contents: RemoteCourseContents, moveEditedFiles: Bool, now: Date) async throws -> CourseLayoutPreview {
        let observed = contents.sections.flatMap(\.modules).flatMap(\.files)
        try await database.recordFirstObservations(rootID: rootID, files: observed, at: now)
        let listed = observed.filter(\.isSupported)
        let byID = Dictionary(listed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let initialBaselines = try await database.baselines(rootID: rootID)
        let conflicts = try await database.conflicts(rootID: rootID)
        let pending = try await database.pendingOperations(rootID: rootID)
        let changes = try await database.remoteChanges(rootID: rootID)
        let initialOverrides = try await database.modulePathOverrides(rootID: rootID, courseID: courseID)
        // Recognize Finder renames before planning, including Organize before the next sync.
        let recognized = try await LocalMoveRecognition.follow(rootID: rootID, database: database, fileStore: fileStore,
            fetched: [(0, listed)], targets: [SyncTarget(courseID: courseID, localFolder: courseFolder)],
            baselines: initialBaselines, overrides: [courseID: initialOverrides],
            unsettled: Set(conflicts.map(\.remoteID) + pending.map(\.remoteID) + changes.map(\.remoteID)),
            reservedPaths: Set(conflicts.flatMap { [$0.relativePath.comparisonKey, $0.incomingPath.comparisonKey] } + pending.map(\.destination.comparisonKey)))
        let baselines = recognized.baselines
        let course = try? LocalPathPolicy.courseDirectoryComponent(courseFolder)
        let tracked = baselines.values
            .filter { $0.courseID == courseID || ($0.courseID == nil && course.map { PathKey.of($0) } == $0.relativePath.components.first.map(PathKey.of)) }
            .sorted { $0.remoteID < $1.remoteID }
        let overrides = recognized.overrides[courseID] ?? [:]
        let storedWeeks = try await database.weekStarts(rootID: rootID)
        let firstSeen = try await database.firstSeenDates(rootID: rootID)
        var weekFolders = try await database.weekFolders(rootID: rootID, courseID: courseID)

        var weekOf: [String: String] = [:]
        var waiting: [RelativePath] = []
        var keptEdited: [RelativePath] = []
        var planned: [(Baseline, RelativePath, FileSnapshotState, Bool)] = []
        for baseline in tracked {
            guard let file = byID[baseline.remoteID] else { continue } // not on Moodle now: stays
            if layout == .week {
                weekOf[baseline.remoteID] = storedWeeks[baseline.remoteID] ?? WeekLayout.weekStart(of: WeekLayout.date(of: file, firstSeen: firstSeen[baseline.remoteID] ?? now, now: now))
            }
            if try await database.hasPendingChoice(rootID: rootID, remoteID: baseline.remoteID)
                || conflicts.contains(where: { $0.remoteID == baseline.remoteID }) {
                waiting.append(baseline.relativePath)
                continue
            }
            if baseline.userPlacement == .placed { continue }
            var destination: RelativePath
            do {
                if let week = weekOf[baseline.remoteID] {
                    let folder = weekFolders[week] ?? WeekLayout.folderName(weekStart: week)
                    weekFolders[week] = folder
                    destination = try LocalPathPolicy.destination(courseFolder: courseFolder, file: file, weekFolder: folder)
                } else {
                    destination = try LocalPathPolicy.destination(courseFolder: courseFolder, file: file, moduleFolderOverride: overrides[file.moduleID]?.localFolder)
                }
                if baseline.userPlacement == .renamed {
                    destination = try RelativePath((destination.components.dropLast() + [baseline.relativePath.components.last!]).joined(separator: "/"))
                }
            } catch { throw ModulePathMigrationError.invalidFolder }
            guard destination != baseline.relativePath else { continue }
            let source = try await fileStore.snapshotRegularFile(baseline.relativePath)
            var edited = false
            if case .present(let snapshot) = source { edited = snapshot.sha256 != baseline.sha256 }
            if edited && !moveEditedFiles {
                keptEdited.append(baseline.relativePath)
                continue
            }
            planned.append((baseline, destination, source, edited))
        }

        // Destinations: a place another tracked file keeps, or another moving file takes, gets a
        // number; a place held by something BeepBar does not track blocks the whole operation.
        let moving = Set(planned.map { $0.0.remoteID })
        var reserved = Set(tracked.filter { !moving.contains($0.remoteID) }.map(\.relativePath.comparisonKey))
        reserved.formUnion(conflicts.flatMap { [$0.relativePath.comparisonKey, $0.incomingPath.comparisonKey] })
        let vacated = Set(planned.map { $0.0.relativePath.comparisonKey })
        var files: [CourseLayoutPreview.File] = []
        var moveFiles: [PendingLayoutMoveFile] = []
        for (baseline, preferred, source, edited) in planned {
            var destination = preferred
            var suffix = 1
            while reserved.contains(destination.comparisonKey) || vacated.contains(destination.comparisonKey) {
                suffix += 1
                guard suffix < 1000, let next = try? LocalPathPolicy.destinationByAddingSuffix(suffix, to: preferred) else { throw ModulePathMigrationError.normalizedPathCollision(preferred.value) }
                destination = next
            }
            // Validate the final path, after collision numbering, before any journal or move.
            try await fileStore.validateLayoutDestination(destination)
            if try await fileStore.migrationDestinationIsOccupied(destination) { throw ModulePathMigrationError.destinationOccupied(destination.value) }
            reserved.insert(destination.comparisonKey)
            files.append(.init(remoteID: baseline.remoteID, oldPath: baseline.relativePath, newPath: destination, isEdited: edited))
            moveFiles.append(PendingLayoutMoveFile(remoteID: baseline.remoteID, oldPath: baseline.relativePath, newPath: destination, source: source, weekStart: weekOf[baseline.remoteID], requiresUnchangedContents: !moveEditedFiles))
        }
        // Files that keep their place still get their week now, so it is fixed from here on.
        for (remoteID, week) in weekOf.sorted(by: { $0.key < $1.key }) where !moving.contains(remoteID) && storedWeeks[remoteID] == nil {
            guard let baseline = baselines[remoteID] else { continue }
            moveFiles.append(PendingLayoutMoveFile(remoteID: remoteID, oldPath: baseline.relativePath, newPath: baseline.relativePath, source: .missing, weekStart: week))
        }
        let unmoved = tracked.filter { !moving.contains($0.remoteID) }.map(\.relativePath).sorted { $0.value < $1.value }
        let usedWeeks = Set(weekOf.values)
        let decidedFolders = weekFolders.filter { usedWeeks.contains($0.key) }
        files.sort { ($0.newPath.value, $0.remoteID) < ($1.newPath.value, $1.remoteID) }
        let move = PendingLayoutMove(rootID: rootID, courseID: courseID, layout: layout, files: moveFiles)
        return CourseLayoutPreview(
            rootID: rootID, courseID: courseID, layout: layout, moveEditedFiles: moveEditedFiles, files: files,
            trackedCount: tracked.count, waitingForAChoice: waiting.sorted { $0.value < $1.value }, keptEdited: keptEdited.sorted { $0.value < $1.value },
            datesDoNotSeparateWeeks: layout == .week && WeekLayout.datesDoNotSeparateWeeks(Array(weekOf.values)),
            unmoved: unmoved, move: move, weekFolders: decidedFolders, fingerprint: Self.fingerprint(layout: layout, files: moveFiles, waiting: waiting, kept: keptEdited))
    }

    /// What the plan depends on: every file's places and the identity and contents it was seen
    /// with. A different answer at `apply` means Moodle or the disk changed.
    static func fingerprint(layout: CourseLayout, files: [PendingLayoutMoveFile], waiting: [RelativePath], kept: [RelativePath]) -> String {
        var text = layout.rawValue
        for file in files {
            text += "\n\(file.remoteID)|\(file.oldPath.value)|\(file.newPath.value)|\(file.weekStart ?? "")|\(file.requiresUnchangedContents)|"
            if case .present(let snapshot) = file.source { text += "\(snapshot.device):\(snapshot.inode):\(snapshot.sha256)" }
        }
        text += "\n" + waiting.map(\.value).sorted().joined(separator: "|") + "\n" + kept.map(\.value).sorted().joined(separator: "|")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
