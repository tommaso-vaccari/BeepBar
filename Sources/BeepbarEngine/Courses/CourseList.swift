import BeepbarCore
import Foundation

// The courses slice (#456): the list (restored from disk, then confirmed by Moodle), its freshness
// (#98), selection (Enablement.swift), folder names (FolderNames.swift) and the root folder
// (Root/Root.swift). Everything here runs on the engine actor; the network, the disk and the sync
// database are awaited by tasks that re-enter the actor and are discarded when `CourseStamp` no
// longer matches.

/// One course as the `COURSES` read model carries it.
public struct CourseSnapshot: Sendable, Equatable {
    public let id: Int64
    /// Moodle's own short name, which can be a code and a cut name.
    public let shortName: String
    /// What the read models call `shortName`: «NAML» (`CourseAbbreviation`), or Moodle's when the name has no word.
    public let abbreviation: String
    public let displayName: String
    /// `displayName` without the archive code in front and the academic year at the end, for a heading.
    public let title: String
    /// What a sidebar calls the course: `title`, until the student renames the folder (`RecmanCourseSidebar.sidebarName`).
    public let sidebarName: String
    /// The folder under the root: the saved one, else the default.
    public let folder: String
    public internal(set) var isEnabled: Bool
    public let isVisible: Bool?
    public let startDate: Date?
    public let endDate: Date?
    public let imageURL: URL?
    /// 0-9: the colour the student chose, else the automatic one (Colors.swift). Each UI maps it to its palette.
    public internal(set) var hueIndex = 0
}

/// The `COURSES` read model.
public struct CoursesSnapshot: Sendable, Equatable {
    /// In the window's order (selected first, then by name); toggling does not reorder.
    public internal(set) var courses: [CourseSnapshot] = []
    /// `.saved` is a list read from disk that Moodle has not confirmed in this session (#98).
    public internal(set) var freshness: CourseListFreshness = .unknown
    public internal(set) var isLoading = false
    public internal(set) var loadError: BilingualText?
    public internal(set) var renamingCourseID: Int64?
    public internal(set) var renameErrors: [Int64: BilingualText] = [:]
    /// An unfinished folder rename blocks course changes until recovery (#459) settles it. The list can
    /// stay `.current` meanwhile, so runs (#457) must be refused while this is set.
    public internal(set) var recoveryBlocked = false
    /// Why the last `.setRoot` did not take effect; cleared by the next one.
    public internal(set) var rootError: BilingualText?
    /// Bumped whenever the sync folder changes. Work started for an older root is discarded.
    public internal(set) var rootEpoch: UInt64 = 0

    /// What a sync may select: the enabled courses, and only once Moodle confirmed the list in this
    /// session. A list restored from disk selects nothing (#98).
    public var selectedForSync: Set<Int64> {
        freshness == .current ? Set(courses.lazy.filter(\.isEnabled).map(\.id)) : []
    }
}

/// The start-up restore task, set from the nonisolated initializer; tests await it.
final class LaunchBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    func set(_ task: Task<Void, Never>) { lock.lock(); self.task = task; lock.unlock() }
    func get() -> Task<Void, Never>? { lock.lock(); defer { lock.unlock() }; return task }
}

/// Engine-private bookkeeping of the slice; none of it is published.
struct CourseRuntime {
    /// The list in display order.
    var list: [RemoteCourseSummary] = []
    /// Folders known for the current root (saved ones and the defaults chosen for a restored list).
    var folders: [Int64: String] = [:]
    var refreshSerial: UInt64 = 0
    var rootSerial: UInt64 = 0
    var renameSerial: UInt64 = 0
    var restoreAttemptEpoch: UInt64?
    var rootTask: Task<Void, Never>?
    /// The running adoption was asked by a command and still counts in `rootChange`.
    var holdsRootChange = false
    /// The last `.loadSavedCourses`.
    var savedListTask: Task<Void, Never>?
    /// Test seam: called when the shutdown starts waiting for what was already accepted.
    var onShutdownWait: (@Sendable () -> Void)?
    var renameTask: Task<Void, Never>?
    /// The refresh in flight, so a run (#457) can wait for the list it needs.
    var refreshTask: Task<Void, Never>?
    /// What the last refresh failed with (nil when it succeeded or none ran): a run that needed the
    /// list ends with this error, as the 4.0.x run does with the one `refreshCourseList` throws.
    var lastRefreshError: (any Error)?
    /// Test seam: called at the start of `restoreScopes`, before it waits for pending scope writes.
    var beforeScopeRestore: (@Sendable () -> Void)?
    /// A root is being adopted and its records restored: course changes wait (`.busy`).
    var adoptingRoot = false
    /// Why the folder's saved names could not be read at the last attempt to open it.
    var namesError: (any Error)?
    /// The network-return watch of a course list that failed for the connection (#168).
    var watch: NetworkWatch?
    /// Scope writes run one after another through this task, so a just-ticked course's scope is in
    /// the database before anything that reads scopes starts. A run (#457) must
    /// `await awaitScopeWrites()` before it reads them; `restoreScopes` already does.
    var scopeWriteTask: Task<Void, Never>?
    /// Saved-list reads, writes and deletions in the order they were issued (actor calls from
    /// separate tasks carry no ordering promise).
    var listIO: Task<Void, Never>?
}

/// What a command did beyond its own `.courses` event.
struct CourseOutcome {
    var rejection: EngineStatus?
    var extra: [EngineEvent] = []
    static func rejected(_ status: EngineStatus) -> CourseOutcome { CourseOutcome(rejection: status) }
}

/// The account, root and site a piece of work started under. Its result is applied only if all three
/// still hold (the account epoch is #455's).
struct CourseStamp: Equatable {
    var account: UInt64
    var root: UInt64
    var site: String
    var authorization: UInt64
}

public enum CourseMessages {
    static let saveSelectionFailed = BilingualText("Impossibile salvare la selezione del corso.", "Couldn't save the course selection.")
    static let invalidFolderName = BilingualText("Nome cartella non valido.", "Invalid folder name.")
    static let renameFailed = BilingualText("Rinomina non riuscita.", "Rename failed.")
    public static let pendingRename = BilingualText(
        "La rinomina di una cartella del corso è rimasta a metà. Premi «Riprova recupero» dal menu per completarla: fino ad allora sincronizzazione e rinomine sono sospese. I tuoi file restano conservati.",
        "A course folder rename was left unfinished. Choose “Retry recovery” from the menu to complete it: until then, syncing and renaming are paused. Your files are preserved.")
    static let folderExists = BilingualText("Esiste già una cartella con questo nome.", "A folder with this name already exists.")
    static let genericLoad = BilingualText("Impossibile aggiornare i corsi. Riprova.", "Couldn't refresh courses. Try again.")
    static let rootUnusable = BilingualText(
        "Non è stato possibile usare questa cartella. Scegline un'altra.", "This folder couldn't be used. Choose another one.")
    static func timedOut(_ platform: String) -> BilingualText {
        BilingualText("\(platform) non risponde. Riprova.", "\(platform) isn't responding. Try again.")
    }
    static func loadFailed(_ platform: String) -> BilingualText {
        BilingualText("Impossibile aggiornare i corsi da \(platform). Riprova.", "Couldn't refresh courses from \(platform). Try again.")
    }
}

extension BeepbarEngine {
    /// Why the last course refresh that started failed; nil when it succeeded, is running, or none
    /// started. For a host that runs its own sync and needs the kind of failure, not only
    /// `courses.loadError`'s text. A refused or dropped refresh leaves it as it was.
    public var lastCourseRefreshError: (any Error)? { courseRuntime.lastRefreshError }

    var courseSite: MoodleSite { MoodleSite.site(id: state.settings.moodleSite) }

    var courseStamp: CourseStamp {
        CourseStamp(
            account: state.account.accountEpoch, root: state.courses.rootEpoch, site: courseSite.id,
            authorization: ownership.generation)
    }

    func isCurrent(_ stamp: CourseStamp) -> Bool { !state.isShutDown && stamp == courseStamp }

    /// Rebuilds the published list from `courseRuntime.list`, the folders and the selection setting.
    func rebuildCourseSnapshot() {
        let runtime = courseRuntime
        let defaults = CourseFolders.defaultFolders(for: runtime.list, saved: runtime.folders)
        let enabled = state.settings.enabledCourses
        let hues = courseHues(for: runtime.list.map(\.id))
        state.courses.courses = runtime.list.map {
            let abbreviation = CourseAbbreviation.make($0.displayName)
            let title = RecmanCourseSidebar.courseName($0)
            return CourseSnapshot(
                id: $0.id, shortName: $0.shortName, abbreviation: abbreviation.isEmpty ? $0.shortName : abbreviation, displayName: $0.displayName,
                title: title,
                sidebarName: RecmanCourseSidebar.sidebarName(courseName: title, courseDisplayName: $0.displayName, courseID: $0.id, localFolderName: runtime.folders[$0.id]),
                folder: runtime.folders[$0.id] ?? defaults[$0.id] ?? LocalPathPolicy.defaultCourseFolder($0.displayName),
                isEnabled: enabled.contains($0.id), isVisible: $0.isVisible, startDate: $0.startDate, endDate: $0.endDate,
                imageURL: $0.imageURL, hueIndex: hues[$0.id] ?? 0)
        }
    }

    // MARK: Refresh from Moodle

    /// `.refreshCourses`: asks Moodle for the enrolled courses, off the actor. A refresh already
    /// running answers this one too.
    /// While a run is active only the run's own refresh (`forRun`) is accepted: 4.0.x defers a list
    /// load asked for during a sync until it ends, and a refresh could rename folders under the run.
    /// `forCommand`: an agent command's folder check (`agentCheckFolder`), which leaves no watch behind.
    func beginRefresh(forRun: Bool = false, forCommand: Bool = false) -> CourseOutcome {
        guard let factory = platform.courseAPI else { return .rejected(.unsupported) }
        guard state.account.state == .connected else { return .rejected(.notSignedIn) }
        guard !courseRuntime.adoptingRoot, forRun || !state.sync.isActive else { return .rejected(.busy) }
        guard !state.courses.isLoading else { return CourseOutcome() }
        let token: String
        do {
            guard let stored = try platform.credentials.load() else { throw CredentialStoreError.absent }
            token = stored
        } catch {
            // As `.credentialStorageFailed`: anything but a failed write forgets the account.
            var outcome = CourseOutcome.rejected(.notSignedIn)
            if (error as? CredentialStoreError) != .write {
                loseAccount()
                outcome.extra = [.account]
            }
            return outcome
        }
        state.courses.isLoading = true
        state.courses.loadError = nil
        courseRuntime.lastRefreshError = nil
        courseRuntime.refreshSerial += 1
        let serial = courseRuntime.refreshSerial
        // A changed token never reuses the old id.
        checkReadGrant(token: token)
        revokeIdentity(unlessOf: token)
        // Asked again once a launch, as 4.0.x: the account's name and functions are not stored.
        let known = accountInfo == nil ? nil : validatedIdentity.map { Int($0.owner.userID) }
        let stamp = courseStamp
        let api = factory(courseSite)
        intake.beginWork()
        courseRuntime.refreshTask = Task { [weak self, intake] in
            defer { intake.endWork() }
            let result: Result<(userID: Int, info: WeBeepSiteInfo?, courses: [RemoteCourseSummary]), any Error>
            do {
                let info: WeBeepSiteInfo?
                let userID: Int
                if let known { (info, userID) = (nil, known) } else {
                    let validated = try await api.validateToken(token)
                    (info, userID) = (validated, validated.userID)
                }
                result = .success((userID, info, try await api.fetchCourses(userID: userID, token: token)))
            } catch {
                result = .failure(error)
            }
            await self?.finishRefresh(
                serial: serial, stamp: stamp, token: token, result: result, forRun: forRun, forCommand: forCommand)
        }
        return CourseOutcome()
    }

    private func finishRefresh(
        serial: UInt64, stamp: CourseStamp, token: String, result: Result<(userID: Int, info: WeBeepSiteInfo?, courses: [RemoteCourseSummary]), any Error>,
        forRun: Bool, forCommand: Bool
    ) async {
        func isLive() -> Bool { serial == courseRuntime.refreshSerial && isCurrent(stamp) }
        guard isLive() else {
            platform.log.log(.info, "stale course refresh discarded")
            return
        }
        var events: [EngineEvent] = []
        var folderAuthorized = false
        switch result {
        case .success(let fetched):
            recordIdentity(userID: fetched.userID, token: token)
            if let info = fetched.info { accountInfo = info }
            folderAuthorized = await resolveOwnership()
            guard serial == courseRuntime.refreshSerial, isCurrent(stamp) else {
                platform.log.log(.info, "stale course refresh discarded")
                return
            }
            // The list was answered: the failure episode is over.
            stopCourseWatch()
            let selection: Bool
            do {
                // A list is not confirmed over folder names that exist and cannot be read.
                if rootAuthorization.isUnavailable, let error = courseRuntime.namesError { throw error }
                selection = try await restoreScopes(for: fetched.courses, stamp: stamp)
            } catch {
                guard serial == courseRuntime.refreshSerial, isCurrent(stamp) else { return }
                if error is PendingCourseFolderRenameError {
                    state.courses.recoveryBlocked = true
                    refreshModuleMoves()
                }
                courseRuntime.lastRefreshError = error
                state.courses.loadError = CourseMessages.genericLoad
                state.courses.isLoading = false
                publish([.courses], rejection: nil)
                return
            }
            guard serial == courseRuntime.refreshSerial, isCurrent(stamp) else {
                platform.log.log(.info, "stale course refresh discarded")
                return
            }
            if selection { events.append(.settings) }
            courseRuntime.list = CourseFolders.orderedForDisplay(fetched.courses, enabledCourseIDs: state.settings.enabledCourses)
            state.courses.freshness = .current
            state.courses.isLoading = false
            state.courses.loadError = nil
            courseListConfirmed()
            rebuildCourseSnapshot()
            if state.account.state == .expired {
                // Moodle accepted the token again.
                if updateSettings([.credentialExpired(false)]) && !events.contains(.settings) { events.append(.settings) }
                state.account.state = .connected
                events.append(.account)
            }
            saveConfirmedCourseList(fetched.courses, token: token)
        case .failure(let error):
            // No list, but the records may have changed behind the engine (the host's own recovery
            // finishes a pending rename): a later switch must not write an old name back (#183).
            await rereadFolderNames(stamp: stamp)
            guard isLive() else {
                platform.log.log(.info, "stale course refresh discarded")
                return
            }
            state.courses.isLoading = false
            courseRuntime.lastRefreshError = error
            if error is CancellationError {
                publish([.courses], rejection: nil)
                return
            }
            let platformName = courseSite.platformName
            // One watch per failure episode: a connection failure keeps it, anything else ends it.
            var lostConnection = false
            switch error {
            case let error as WeBeepAPIError where error == .invalidToken:
                if state.account.state == .connected {
                    if updateSettings([.credentialExpired(true)]) { events.append(.settings) }
                    state.account.state = .expired
                    events.append(.account)
                }
            case let error as WeBeepAPIError where error == .network(.timedOut):
                state.courses.loadError = CourseMessages.timedOut(platformName)
                lostConnection = true
            case let error as WeBeepAPIError:
                state.courses.loadError = CourseMessages.loadFailed(platformName)
                if case .network = error { lostConnection = true }
            default:
                state.courses.loadError = CourseMessages.genericLoad
            }
            // Only a connection failure can end when the network comes back; a server error or a
            // malformed answer waits for the refresh command (4.0.x `loadCourses`). A refresh made by a
            // run starts no watch: an automatic run's retry is the schedule's watch.
            if !lostConnection {
                stopCourseWatch()
            } else if courseRuntime.watch != nil {
                replayMissedChange(.courses)
            } else if !forRun {
                // A command nobody is looking at leaves nothing waiting for the network.
                if !forCommand || listVisibility.visible || listVisibility.askedByHost { startCourseWatch() }
            } else if listVisibility.visible {
                listVisibility.wantsRefresh = true
            }
        }
        events.append(.courses)
        publish(events, rejection: nil)
        if folderAuthorized { await rootWasAuthorized() }
    }

    /// Takes the folder names the database holds now, for the courses that already have one.
    /// A failed read keeps the names as they are.
    private func rereadFolderNames(stamp: CourseStamp) async {
        guard !courseRuntime.folders.isEmpty else { return }
        await courseRuntime.scopeWriteTask?.value
        guard isCurrent(stamp), let store = platform.courseScopes, let rootID = authorizedRoot?.id,
              let scopes = try? await store.scopes(rootID: rootID), isCurrent(stamp) else { return }
        var changed = false
        for scope in scopes where !scope.localFolder.isEmpty {
            guard let known = courseRuntime.folders[scope.courseID], known != scope.localFolder else { continue }
            courseRuntime.folders[scope.courseID] = scope.localFolder
            changed = true
        }
        if changed { rebuildCourseSnapshot() }
    }

    /// Reconciles a confirmed list with the root's records: renames folders of courses whose name
    /// changed (generated names only), refreshes stored names, creates the records of a root that has
    /// none, and narrows the selection. Returns whether the selection setting changed. Folders reach
    /// `courseRuntime.folders` only if `stamp` still holds afterwards.
    func restoreScopes(
        for courses: [RemoteCourseSummary], stamp: CourseStamp, root: (id: UUID, path: String)? = nil
    ) async throws -> Bool {
        courseRuntime.beforeScopeRestore?()
        await courseRuntime.scopeWriteTask?.value
        guard isCurrent(stamp) else { return false }
        // `root` is the folder `openRoot` is about to grant.
        guard let store = platform.courseScopes, let (rootID, rootPath) = root ?? authorizedRoot else { return false }
        let scopes = try await store.scopes(rootID: rootID)
        guard isCurrent(stamp) else { return false }
        // Unfinished local work: the records are only read until recovery has settled it.
        if state.courses.recoveryBlocked {
            courseRuntime.folders = Dictionary(
                scopes.compactMap { $0.localFolder.isEmpty ? nil : ($0.courseID, $0.localFolder) }, uniquingKeysWith: { first, _ in first })
            return false
        }
        let remoteIDs = Set(courses.map(\.id))
        let scopesByCourse = Dictionary(scopes.map { ($0.courseID, $0) }, uniquingKeysWith: { first, _ in first })
        let defaults = CourseFolders.defaultFolders(
            for: courses, saved: Dictionary(scopes.map { ($0.courseID, $0.localFolder) }, uniquingKeysWith: { first, _ in first }))
        // Only on a new installation, the same on macOS and Windows (#872, #891): every confirmed list with a
        // folder stores the selection (below), as 4.0.x did, so an absent key means that nobody has chosen
        // yet, and neither an upgrade nor an emptied selection is ever filled.
        let isFirst = scopes.isEmpty && platform.settings.value(EngineSettings.Key.enabledCourses) == nil
        var selection = isFirst && !platform.offersCoursePicker
            ? CourseFolders.firstSelection(of: courses, now: platform.clock.now())
            : CourseFolders.restoredEnabledCourseIDs(scopes: scopes, current: state.settings.enabledCourses, remoteIDs: remoteIDs)
        // #1064. A stored scope, even disabled, wins over the new-course preference.
        // Persist additions here so manual-only and Data Saver keep their normal scheduling.
        var additions: Set<Int64> = []
        if platform.offersCoursePicker, !courses.isEmpty,
           let user = state.account.userID ?? ownership.identity.map({ Int($0.owner.userID) }) {
            let key = EngineSettings.Key.courseEnrollment(site: courseSite.id, user: user, root: rootID)
            if isFirst {
                platform.settings.set(.string("pending"), for: key)
            } else if case .strings(let baseline)? = platform.settings.value(key) {
                additions = remoteIDs.subtracting(scopesByCourse.keys).subtracting(baseline.compactMap(Int64.init))
                selection.formUnion(additions)
            }
        }
        var folders: [Int64: String] = [:]
        for course in courses {
            if let scope = scopesByCourse[course.id], !scope.localFolder.isEmpty {
                let replacement = LocalPathPolicy.generatedCourseFolderReplacement(
                    storedFolder: scope.localFolder, storedCourseName: scope.displayName, currentCourseName: course.displayName,
                    courseID: course.id, currentDefaultFolder: defaults[course.id])
                if let replacement {
                    guard isCurrent(stamp) else { return false }
                    pauseHomeRead()
                    defer { homeMaterials.renaming = false }
                    do {
                        try await store.renameFolder(rootPath: rootPath, rootID: rootID, courseID: course.id, from: scope.localFolder, to: replacement)
                        // The paths read before name the old folder.
                        if isCurrent(stamp) { filesMoved(course.id) }
                        folders[course.id] = replacement
                        guard isCurrent(stamp) else { return false }
                        try await store.upsertScope(SyncScope(
                            rootID: rootID, courseID: course.id, displayName: course.displayName, localFolder: replacement, enabled: scope.enabled))
                    } catch {
                        folders[course.id] = scope.localFolder
                        if await store.hasPendingFolderRename(rootID: rootID) { throw PendingCourseFolderRenameError() }
                    }
                } else {
                    folders[course.id] = scope.localFolder
                    if scope.displayName != course.displayName {
                        guard isCurrent(stamp) else { return false }
                        try? await store.upsertScope(SyncScope(
                            rootID: rootID, courseID: course.id, displayName: course.displayName, localFolder: scope.localFolder,
                            enabled: scope.enabled, managedDirectory: scope.managedDirectory))
                    }
                }
            } else {
                let folder = defaults[course.id] ?? LocalPathPolicy.defaultCourseFolder(course.displayName)
                folders[course.id] = folder
                if scopes.isEmpty || additions.contains(course.id) {
                    guard isCurrent(stamp) else { return false }
                    do {
                        try await store.upsertScope(SyncScope(
                            rootID: rootID, courseID: course.id, displayName: course.displayName, localFolder: folder,
                            enabled: selection.contains(course.id)))
                    } catch {
                        if additions.contains(course.id) { selection.remove(course.id) }
                        state.courses.renameErrors[course.id] = CourseMessages.saveSelectionFailed
                    }
                }
            }
        }
        guard isCurrent(stamp) else { return false }
        courseRuntime.folders.merge(folders) { _, new in new }
        // The persisted list is repaired even when the in-memory set is unchanged (a missing or
        // noncanonical value), once: the write below is skipped when `updateSettings` just wrote it.
        // Not over the empty list of someone who has yet to join a course: their first selection is still to come.
        if isFirst, courses.isEmpty { return false }
        let changed = updateSettings([.enabledCourses(selection)])
        let canonical = SettingValue.strings(selection.map(String.init).sorted())
        if platform.settings.value(EngineSettings.Key.enabledCourses) != canonical {
            platform.settings.set(canonical, for: EngineSettings.Key.enabledCourses)
        }
        return changed
    }

    // MARK: The saved list

    func enqueueCourseListIO<Value: Sendable>(_ work: @escaping @Sendable (CourseListSnapshotStore) async -> Value) -> Task<Value, Never>? {
        guard let store = platform.courseListCache else { return nil }
        let previous = courseRuntime.listIO
        intake.beginWork()
        let task = Task { [intake] () -> Value in
            defer { intake.endWork() }
            await previous?.value
            return await work(store)
        }
        courseRuntime.listIO = Task { _ = await task.value }
        return task
    }

    /// Resolves once every saved-list read, write and deletion issued so far has finished.
    func settleCourseListIO() async { await courseRuntime.listIO?.value }

    /// Resolves once the start-up restore and every saved-list operation it issued have finished.
    func settleLaunch() async {
        await launchBox.get()?.value
        await courseRuntime.savedListTask?.value
        await settleCourseListIO()
    }

    /// Saves a list Moodle just confirmed, without waiting: the store writes only when the list
    /// changed or a day has passed, and refuses it if the account was forgotten meanwhile.
    func saveConfirmedCourseList(_ courses: [RemoteCourseSummary], token: String) {
        guard let rootID = state.settings.rootID else { return }
        let identity = CourseListSnapshot.Identity(siteID: courseSite.id, rootID: rootID, token: token)
        let epoch = Int(state.account.accountEpoch)
        let now = platform.clock.now()
        let log = platform.log
        _ = enqueueCourseListIO { store in
            do { try await store.save(courses, identity: identity, epoch: epoch, now: now) } catch {
                log.log(.error, "saved course list not written errorType=\(String(reflecting: type(of: error)))")
            }
        }
    }

    /// The account goes (sign-out, a new sign-in, the stored credential gone): the list and its saved
    /// copy go with it, and a refresh, restore or save still running for it is dropped. The caller
    /// has already bumped the account epoch. `keepingSavedSyncResults` is a new sign-in to the same account:
    /// the saved results stay. What is on screen always goes; `restoreSyncResult` shows a saved one again
    /// once the folder is authorized for the account.
    func forgetCourses(keepingSavedSyncResults: Bool = false) {
        stopCourseWatch()
        listVisibility.wantsRefresh = false
        listVisibility.replacementDue = false
        listVisibility.askedByHost = false
        listVisibility.confirmation = nil
        forgetCourseImages()
        courseRuntime.refreshSerial += 1
        courseRuntime.list = []
        courseRuntime.folders = [:]
        state.courses.courses = []
        state.courses.freshness = .unknown
        state.courses.isLoading = false
        state.courses.loadError = nil
        state.courses.renameErrors = [:]
        state.courses.rootError = nil
        // What the old account's runs showed or left to announce is not the new account's (#457, #410).
        state.sync.excludedUpdates = []
        state.sync.reportedExcludedUpdates = []
        runtime.excludedStamp = nil
        // The old account's conflicts and changes are not the new account's.
        purgeChoices()
        retireOrganize()
        closeModuleFolders()
        dropSyncResult()
        if !keepingSavedSyncResults { clearSavedSyncResults() }
        let epoch = Int(state.account.accountEpoch)
        let log = platform.log
        _ = enqueueCourseListIO { store in
            do { try await store.delete(retiringEpochsBelow: epoch) } catch {
                log.log(.error, "saved course list not deleted errorType=\(String(reflecting: type(of: error)))")
            }
        }
    }

    /// Local work at start, never the network: ages out an expired file and deletes the list of an
    /// account that is gone. Showing the saved list waits for the host
    /// (`.loadSavedCourses`, `.setCourseListVisible`).
    func launchCourses() async {
        guard platform.courseListCache != nil else { return }
        let now = platform.clock.now()
        _ = enqueueCourseListIO { store in _ = await store.removeIfExpired(now: now) }
        if state.account.state == .notConnected, !credentialUnreadable {
            let epoch = Int(state.account.accountEpoch)
            _ = enqueueCourseListIO { store in try? await store.delete(retiringEpochsBelow: epoch) }
        }
    }

    /// The saved list, asked for by `.loadSavedCourses` or by the list becoming visible, and with it the
    /// read-only access to the folder: only a host that shows something makes the database open. One
    /// read at a time. Not awaited: the commands behind it must be able to make the read stale.
    func readSavedCourseList() {
        let previous = courseRuntime.savedListTask
        intake.beginWork()
        courseRuntime.savedListTask = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            // A database that did not open leaves both for the next ask.
            guard await self?.restoreSavedCourseList() == true else { return }
            await self?.openReadOnlyRoot()
        }
    }

    /// Shows the list saved at an earlier launch while nothing is on screen. Only a list saved for
    /// this site, this folder and this very sign-in is accepted. Folders come from the database,
    /// read only: a saved list records nothing and selects nothing (`restoreScopes` does that once
    /// Moodle has answered). Anything that changes meanwhile makes the result stale, and it is dropped.
    /// `false` only when the folder's records could not be read.
    func restoreSavedCourseList() async -> Bool {
        guard platform.courseListCache != nil, state.courses.freshness == .unknown, courseRuntime.list.isEmpty,
              courseRuntime.restoreAttemptEpoch != state.account.accountEpoch, state.account.state != .notConnected,
              let rootID = state.settings.rootID else { return true }
        let stamp = courseStamp
        courseRuntime.restoreAttemptEpoch = stamp.account
        // A token that cannot be read shows nothing; the refresh that follows reports it.
        guard let token = (try? platform.credentials.load()) ?? nil else { return true }
        let identity = CourseListSnapshot.Identity(siteID: stamp.site, rootID: rootID, token: token)
        let now = platform.clock.now()
        guard let read = enqueueCourseListIO({ await $0.load(expecting: identity, now: now) }) else { return true }
        let outcome = await read.value
        guard case .restored(let snapshot) = outcome else {
            if case .discarded(let reason) = outcome { platform.log.log(.info, "saved course list discarded reason=\(reason)") }
            return true
        }
        var scopes: [SyncScope] = []
        let verified = storedRecord(VerifiedIdentityRecord.self, EngineSettings.Key.verifiedIdentity)
        let owner = verified.flatMap { $0.siteID == stamp.site && $0.fingerprint == identity.credential ? SyncRootOwner(siteID: $0.siteID, userID: $0.userID) : nil }
        // The folder's records are read only when this very sign-in was validated as its owner before
        // (#581); otherwise the list shows default folder names.
        if let store = platform.courseScopes, let owner {
            // Without the database the list would show folder names it does not have: nothing then,
            // and the next time the host asks it is read again.
            await awaitScopeWrites()
            do {
                if try await store.rootOwner(rootID: rootID) == owner { scopes = try await store.scopes(rootID: rootID) }
            } catch {
                platform.log.log(.error, "saved course list folders not read errorType=\(String(reflecting: type(of: error)))")
                if courseRuntime.restoreAttemptEpoch == stamp.account { courseRuntime.restoreAttemptEpoch = nil }
                return false
            }
        }
        guard isCurrent(stamp), courseRuntime.list.isEmpty, state.courses.freshness == .unknown else { return true }
        let saved = Dictionary(scopes.compactMap { $0.localFolder.isEmpty ? nil : ($0.courseID, $0.localFolder) }, uniquingKeysWith: { first, _ in first })
        let summaries = snapshot.summaries
        let defaults = CourseFolders.defaultFolders(for: summaries, saved: saved)
        for course in summaries {
            // A folder opened meanwhile has already put its names there.
            courseRuntime.folders[course.id] = saved[course.id] ?? courseRuntime.folders[course.id]
                ?? defaults[course.id] ?? LocalPathPolicy.defaultCourseFolder(course.displayName)
        }
        courseRuntime.list = CourseFolders.orderedForDisplay(summaries, enabledCourseIDs: state.settings.enabledCourses)
        state.courses.freshness = .saved(snapshot.savedAt)
        if let owner { recordingsRuntime.savedOwner = (owner, identity.credential, stamp) }
        rebuildCourseSnapshot()
        publish(owner == nil ? [.courses] : [.courses, .recordings], rejection: nil)
        return true
    }

    /// Resolves once every scope write issued so far has finished. A run (#457) awaits this before it
    /// reads scopes, so a course ticked just before is already recorded.
    func awaitScopeWrites() async { await courseRuntime.scopeWriteTask?.value }
}

extension BeepbarEngine {
    func setOnShutdownWait(_ tap: (@Sendable () -> Void)?) { courseRuntime.onShutdownWait = tap }
    func setBeforeScopeRestore(_ tap: (@Sendable () -> Void)?) { courseRuntime.beforeScopeRestore = tap }
}
