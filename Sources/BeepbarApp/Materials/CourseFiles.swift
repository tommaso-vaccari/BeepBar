import AppKit
import BeepbarCore
import BeepbarEngine
import Foundation

/// The published values of the course files and of the Attività rows, and what reading and
/// changing them needs of the app.
@MainActor protocol CourseFilesHost: AnyObject {
    var courseMaterialsIdentity: UUID { get set }
    var courseMaterialsLoadingCourseID: Int64? { get set }
    var courseMaterialsFiles: [Int64: [CourseMaterialsFile]] { get set }
    var courseMaterialsLayouts: [Int64: CourseLayout] { get set }
    var latestMaterialsUndo: CourseMaterialsUndo? { get set }
    var materialsUndoDepth: Int { get set }
    var courseMaterialsUpdates: [ExcludedUpdate] { get set }
    var courseMaterialsProblem: CourseMaterialsFailure? { get set }
    var selectedSite: MoodleSite { get }
    var courseMaterialsBusy: Bool { get set }
    var courseMaterialsRevision: Int { get set }
    var activityItemProblems: [String: ActivityItemProblem] { get set }
    var engineHost: EngineHost { get }
    var enabledCourseIDs: Set<Int64> { get }
    var lastSyncSummary: SyncCompletionSummary? { get }
    var hasStoredCredential: Bool { get }
    var accountState: AccountState { get }
    var recoveryBlocked: Bool { get }
    var rootAuthorization: RootAuthorization { get }
    var readOnlyFolderUserID: Int64? { get }
    var database: SyncDatabase? { get }
    var rootID: UUID? { get }
    var rootURL: URL? { get }
    var isTerminating: Bool { get }
    var fileOpener: ActivityFileOpening { get }
#if DEBUG
    var beforeActivityLookupForTesting: (@MainActor () async -> Void)? { get }
#endif
    func courseHue(_ courseID: Int64) -> Int
    func refreshConflicts()
}

/// The files of a course (listing, rename, move, Trash, Annulla) and a click in Attività. The
/// engine does the work; this maps its listings for the views and keeps what the page on screen is.
@MainActor final class CourseFiles {
    private unowned let host: any CourseFilesHost

    init(host: any CourseFilesHost) {
        self.host = host
    }

    /// The engine's listings as already mapped above, so only what changed is mapped again.
    private var mirroredMaterials: MaterialsSnapshot?
    private var cachedResolver: CourseMaterialsResolver?
    private var shownCourseID: Int64?
    /// The synthetic Trash of a test; `nil` in the app.
    var fileStore: FileStore?
    /// What Home's batched read last completed for, so the next appearance can skip when nothing
    /// it depends on changed. Cleared with the identity (a different identity never matches).
    struct HomeMaterialsReadMarker: Equatable {
        let identity: UUID
        let syncedAt: Date?
        let courses: Set<Int64>
    }
    private(set) var homeMaterialsReadMarker: HomeMaterialsReadMarker?
#if DEBUG
    /// Course listings Home's batched read actually asked for (a skipped read adds none).
    private(set) var homeMaterialsCourseReadsForTesting = 0
#endif

    /// Root/account changes invalidate publications before cancelling work. Atomic Core changes
    /// already in progress finish under the lease (#348). Only memory is cleared: Undo, listings
    /// and pending actions must not reach the next account, while the exclusions in the database
    /// stay with the folder.
    /// The account or the folder is another one. The engine drops its own listings and Undo by itself;
    /// this drops what was mapped from them.
    func reset() {
        host.courseMaterialsIdentity = UUID()
        cachedResolver = nil
        shownCourseID = nil
        host.courseMaterialsLoadingCourseID = nil
        mirroredMaterials = nil
        host.courseMaterialsFiles = [:]; host.courseMaterialsLayouts = [:]; host.latestMaterialsUndo = nil; host.materialsUndoDepth = 0; host.courseMaterialsUpdates = []
        homeMaterialsReadMarker = nil
        host.courseMaterialsProblem = nil; host.courseMaterialsBusy = false
    }

    func apply(_ materials: MaterialsSnapshot) {
        let old = mirroredMaterials
        guard materials != old else { return }
        mirroredMaterials = materials
        if materials.isBusy != old?.isBusy, host.courseMaterialsBusy != materials.isBusy { host.courseMaterialsBusy = materials.isBusy }
        if materials.problem != old?.problem { host.courseMaterialsProblem = materials.problem.map(CourseMaterialsFailure.init) }
        if materials.loadingCourseID != old?.loadingCourseID { host.courseMaterialsLoadingCourseID = materials.loadingCourseID }
        if materials.lastUndo != old?.lastUndo { host.latestMaterialsUndo = materials.lastUndo }
        if materials.undoDepth != old?.undoDepth { host.materialsUndoDepth = materials.undoDepth }
        // Merged as the files below: a listing the engine dropped stays shown, with the layout it was read in.
        // Before the files' early return, because a new layout can leave every file where it was (#1052).
        let layouts = host.courseMaterialsLayouts.merging(materials.layouts) { _, new in new }
        if layouts != host.courseMaterialsLayouts { host.courseMaterialsLayouts = layouts }
        let oldFiles = old?.files ?? [:]
        guard materials.files != oldFiles else { return }
        var files = host.courseMaterialsFiles
        for (id, listing) in materials.files where oldFiles[id] != listing { files[id] = listing.map { CourseMaterialsFile($0) } }
        if files != host.courseMaterialsFiles { host.courseMaterialsFiles = files }
        // The engine drops the listing of a course whose files moved while its page was not on screen.
        // The old one stays shown until it has been read again.
        let dropped = oldFiles.keys.filter { materials.files[$0] == nil }
        if !dropped.isEmpty, canLoad {
            host.engineHost.submit(.listMaterials(courseIDs: materials.listingCourseIDs.union(dropped).sorted()))
        }
    }

    /// Home's read of every enabled course's materials, published once, and skipped when the
    /// identity, the last sync, the enabled courses and the loaded listings are all what the
    /// previous complete read saw. The engine never lets it replace a newer listing.
    func refreshHome() async {
        let owner = host
        defer { withExtendedLifetime(owner) {} }
        guard canLoad, !Task.isCancelled else { return }
        let identity = host.courseMaterialsIdentity
        let courses = host.enabledCourseIDs
        let marker = HomeMaterialsReadMarker(identity: identity, syncedAt: host.lastSyncSummary?.completedAt, courses: courses)
        if marker == homeMaterialsReadMarker, courses.allSatisfy({ host.courseMaterialsFiles[$0] != nil }) { return }
        let batch = host.engineHost.viewState.materials.batchRevision
        guard host.engineHost.submit(.listMaterials(courseIDs: courses.sorted())) == .ok else { return }
        #if DEBUG
        homeMaterialsCourseReadsForTesting += courses.count
        #endif
        await host.engineHost.finishMaterialsReads()
        guard host.courseMaterialsIdentity == identity, !Task.isCancelled else { return }
        apply(host.engineHost.viewState.materials)
        if host.engineHost.viewState.materials.batchRevision != batch { homeMaterialsReadMarker = marker }
    }

    /// Memory-only eligibility also lets the page show placeholders before its entry task starts.
    var canLoad: Bool {
        host.hasStoredCredential && host.accountState != .notConnected && !host.recoveryBlocked
            && (host.rootAuthorization == .authorized || host.readOnlyFolderUserID != nil) && host.database != nil
    }

    /// Only a folder Moodle confirmed is changed; one open for reading lists and opens.
    var canChange: Bool { canLoad && host.rootAuthorization == .authorized }

    /// Looks up, read-only, what a click on a listed file opens.
    private func resolver() -> CourseMaterialsResolver? {
        guard canLoad, let rootID = host.rootID, let rootURL = host.rootURL, let database = host.database else { return nil }
        if let cachedResolver { return cachedResolver }
        let resolver = CourseMaterialsResolver(rootID: rootID, rootURL: rootURL, database: database, fileStore: fileStore)
        cachedResolver = resolver
        return resolver
    }

    /// The page receives closures bound to this root/account epoch, never a mutable root path.
    func source(courseID: Int64) -> CourseMaterialsSource? {
        guard let resolver = resolver() else { return nil }
        let identity = host.courseMaterialsIdentity
        // The course's own colour (the sidebar's resolved hue, the one every screen reads), so the
        // file and folder glyphs are tinted like the course instead of always the first hue.
        let hue = host.courseHue(courseID)
        var mutate: (@MainActor (CourseMaterialsCommand) async -> Void)?
        if canChange {
            mutate = { [weak self] command in await self?.perform(command, identity: identity, courseID: courseID) }
        }
        return CourseMaterialsSource(files: host.courseMaterialsFiles[courseID] ?? [], hueIndex: hue, identity: identity,
            resolve: { [weak self] file in
                guard self?.host.courseMaterialsIdentity == identity else { return .missing }
                let result = await resolver.resolve(file)
                guard self?.host.courseMaterialsIdentity == identity else { return .missing }
                return result
            }, mutate: mutate, busy: host.courseMaterialsBusy, failure: host.courseMaterialsProblem,
            undo: host.latestMaterialsUndo, undoDepth: host.materialsUndoDepth,
            excludedUpdates: host.courseMaterialsUpdates.filter { $0.courseID == courseID },
            platformName: host.selectedSite.platformName)
    }

    /// The page of a course appeared, or asks to read its files again.
    func refresh(courseID: Int64? = nil) async {
        let owner = host
        defer { withExtendedLifetime(owner) {} }
        guard let course = courseID ?? shownCourseID ?? host.enabledCourseIDs.sorted().first,
              canLoad, !Task.isCancelled else { return }
        shownCourseID = course
        let identity = host.courseMaterialsIdentity
        host.courseMaterialsLoadingCourseID = course
        guard host.engineHost.submit(.showMaterials(courseID: course)) == .ok else {
            host.courseMaterialsLoadingCourseID = nil
            return
        }
        await host.engineHost.finishMaterialsReads()
        guard host.courseMaterialsIdentity == identity, shownCourseID == course, !Task.isCancelled else { return }
        apply(host.engineHost.viewState.materials)
        host.courseMaterialsLoadingCourseID = mirroredMaterials?.loadingCourseID
    }

    /// Only the page on screen is read again after a sync. Leaving it cancels an action still
    /// waiting for the folder.
    func pageDisappeared(courseID: Int64? = nil) {
        guard courseID == nil || shownCourseID == courseID else { return }
        shownCourseID = nil
        host.courseMaterialsLoadingCourseID = nil
        host.engineHost.submit(.showMaterials(courseID: nil))
    }

    /// One visible action at a time; the engine owns the wait, every point-of-action check and Undo.
    /// Cancellation is forwarded to the engine rather than merely hiding its eventual result.
    /// `false` when the command did not run: refused here, or the engine busy.
    @discardableResult
    func perform(_ command: CourseMaterialsCommand, identity: UUID, courseID: Int64? = nil) async -> Bool {
        let owner = host
        defer { withExtendedLifetime(owner) {} }
        guard host.courseMaterialsIdentity == identity, !host.courseMaterialsBusy, !Task.isCancelled, canChange else { return false }
        func change(_ file: CourseMaterialsFile, _ change: MaterialChange) -> EngineCommand? {
            let owner = courseID ?? host.courseMaterialsFiles.first { $0.value.contains { $0.id == file.id } }?.key
            return owner.map { .changeMaterial(courseID: $0, id: file.id, change) }
        }
        let request: EngineCommand?
        switch command {
        case .rename(let file, let name, let confirmed): request = change(file, .rename(name, extensionConfirmed: confirmed))
        case .move(let file, let folder):
            // The engine takes a folder of the file's own course.
            request = folder.components.first == file.rootPath?.components.first
                ? change(file, .move(toFolder: folder.components.dropFirst().joined(separator: "/"))) : nil
        case .trash(let file): request = change(file, .trash)
        case .downloadAgain(let id):
            let owner = courseID ?? host.courseMaterialsFiles.first { $0.value.contains { $0.id == id } }?.key
            request = owner.map { .changeMaterial(courseID: $0, id: id, .downloadAgain) }
        case .undo(let record):
            guard record == host.latestMaterialsUndo else { return false }
            request = .undoMaterialChange
        }
        host.courseMaterialsProblem = nil
        let status = request.map { host.engineHost.submit($0) } ?? .notFound
        guard status == .ok else {
            if status == .notFound { host.courseMaterialsProblem = .local(.changed) }
            else if status != .busy { host.courseMaterialsProblem = .unavailable }
            return status != .busy
        }
        host.courseMaterialsBusy = true
        // Listings are about to change.
        host.courseMaterialsRevision &+= 1
        let engineHost = host.engineHost
        let done = Task { [engineHost] in await engineHost.finishMaterialsAction() }
        await withTaskCancellationHandler { await done.value } onCancel: {
            Task { @MainActor [engineHost] in engineHost.submit(.cancelMaterialChange) }
        }
        guard host.courseMaterialsIdentity == identity else { return true }
        apply(host.engineHost.viewState.materials)
        // A course that is not on screen is read again by the request `applyMaterials` just made.
        // A cancelled action does not wait for it: the read waits for the folder, which a sync may
        // still hold, and the page would stay busy until the sync ends.
        if !Task.isCancelled {
            await host.engineHost.finishMaterialsReads()
            guard host.courseMaterialsIdentity == identity else { return true }
            apply(host.engineHost.viewState.materials)
        }
        host.courseMaterialsBusy = mirroredMaterials?.isBusy == true
        host.courseMaterialsProblem = mirroredMaterials?.problem.map { CourseMaterialsFailure($0) }
        // A move, Undo or recovery may have moved an open conflict (#367). Refresh Activity.
        host.refreshConflicts()
        return true
    }

    /// `perform` for a page that shows the failure itself (Home's file rows). The failure is returned
    /// and taken off the course pages, which otherwise showed it at their next visit, on any course,
    /// while Home said nothing (#918 A11-F01).
    func performReportingFailure(_ command: CourseMaterialsCommand, identity: UUID, courseID: Int64? = nil) async -> CourseMaterialsFailure? {
        let earlier = host.courseMaterialsProblem
        guard await perform(command, identity: identity, courseID: courseID) else {
            // Nothing ran (a cancelled task, a superseded Undo, the engine busy): another action's
            // failure stays where it was.
            if host.courseMaterialsIdentity == identity { host.courseMaterialsProblem = earlier }
            return nil
        }
        // Home cancels its task when it goes away: it can no longer show the failure, so the course
        // pages keep it.
        guard !Task.isCancelled, host.courseMaterialsIdentity == identity, let problem = host.courseMaterialsProblem else { return nil }
        host.courseMaterialsProblem = nil
        return problem
    }

    /// A click on a file in Attività (`showInFinder` for the context menu's "Mostra nel Finder").
    /// The file is looked up by its remote id in the sync database now, not when the sync ran, so
    /// a file a later sync moved still opens. What is at that path is checked by `FileStore`,
    /// off the main actor and without following symbolic links; see `ActivityFilePolicy` for what
    /// opens and what is only shown in Finder.
    func open(id: String, name: String, showInFinder: Bool) async {
        let owner = host
        defer { withExtendedLifetime(owner) {} }
        // Captured together before any await, so a folder change during the lookup can't apply
        // one folder's path to another.
        guard let database = host.database, let rootID = host.rootID, let rootURL = host.rootURL else { report(.unavailable, for: id); return }
#if DEBUG
        await host.beforeActivityLookupForTesting?()
#endif
        let action: ActivityFileAction
        do {
            let trackedPath = try await database.baseline(rootID: rootID, remoteID: id)?.relativePath
            let fileState: OpenableFileState
            if let trackedPath {
                let store: FileStore
                do { store = try FileStore(root: rootURL) } catch {
                    guard host.rootID == rootID else { return }
                    report(.folderUnavailable, for: id)
                    return
                }
                fileState = try await store.openableFileState(trackedPath)
            } else {
                fileState = .missing
            }
            action = ActivityFilePolicy.action(trackedPath: trackedPath, root: rootURL, fileState: fileState)
        } catch {
            guard host.rootID == rootID else { return }
            report(.unavailable, for: id)
            return
        }
        guard host.rootID == rootID else { return }
        switch action {
        case .open(let url):
            host.activityItemProblems[id] = nil
            if showInFinder { host.fileOpener.reveal(url) } else { host.fileOpener.open(url) }
        case .reveal(let url):
            host.activityItemProblems[id] = nil
            host.fileOpener.reveal(url)
        case .missing:
            report(.missing, for: id)
        case .unreadable:
            report(.unreadable, for: id)
        }
    }

    /// Shows the problem on the row and announces it to VoiceOver on every click, including a
    /// repeated one on a row that already shows it (the row itself doesn't change then).
    private func report(_ problem: ActivityItemProblem, for id: String) {
        host.activityItemProblems[id] = problem
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [.announcement: problem.message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
