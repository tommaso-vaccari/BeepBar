import BeepbarCore
import Foundation

/// Which names `.renameCourseFolder` takes. Sync never applies them: a folder already named one way keeps
/// syncing whatever the rule says.
public enum FolderNameRules: Sendable {
    /// What 4.0.2 accepts on the Mac.
    case posix
    /// The ABI rule: what Windows can create.
    case windows

    public static var current: FolderNameRules {
#if os(Windows)
        .windows
#else
        .posix
#endif
    }
}

/// Course folder names: the defaults the app derives from course names (a copy of the 4.0.x
/// controller's pure functions, which the Mac switch deletes) and the rule for a name the user types.
public enum CourseFolders {
    /// The name `.renameCourseFolder` accepts, trimmed; `nil` when empty or in BeepBar's own `.beepbar`
    /// namespace. Windows also refuses a separator, `.`, `..`, a reserved device name, a character or
    /// ending it cannot create, and more than 255 UTF-16 units. On the Mac a path is refused later, as a
    /// failed rename (`isSingleComponent`), which is what 4.0.2 shows.
    public static func validatedName(_ raw: String, rules: FolderNameRules = .current) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !ReservedNamespace.isReservedTopLevelName(name) else { return nil }
        guard rules == .windows else { return name }
        guard isSingleComponent(name), name.utf16.count <= 255,
              let last = name.unicodeScalars.last, last.value != 0x2E, last.value != 0x20,
              !name.unicodeScalars.contains(where: { $0.value < 32 || "<>:\"/\\|?*".unicodeScalars.contains($0) }) else { return nil }
        let stem = String(name.unicodeScalars.prefix(while: { $0.value != 0x2E }))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ")).uppercased()
        switch stem {
        case "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$":
            return nil
        default:
            let isDevice = stem.count == 4 && (stem.hasPrefix("COM") || stem.hasPrefix("LPT")) && "123456789¹²³".contains(stem.suffix(1))
            return isDevice ? nil : name
        }
    }

    /// One folder directly under the root, on any platform. `FileStore` refuses the rest, but a rename of
    /// a course that has no folder yet only rewrites its record and never reaches it.
    static func isSingleComponent(_ name: String) -> Bool {
        name != "." && name != ".." && !name.utf8.contains(0x2F) && !name.utf8.contains(0)
    }

    /// Courses ordered as the window shows them: selected first, then by name, then by id.
    public static func orderedForDisplay(_ courses: [RemoteCourseSummary], enabledCourseIDs: Set<Int64>) -> [RemoteCourseSummary] {
        courses.sorted { lhs, rhs in
            let lhsEnabled = enabledCourseIDs.contains(lhs.id)
            let rhsEnabled = enabledCourseIDs.contains(rhs.id)
            if lhsEnabled != rhsEnabled { return lhsEnabled }
            let comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
    }

    /// The selection after a confirmed list: with records for the root, what they say (for courses
    /// that still exist); without, the current selection narrowed to the courses that exist.
    public static func restoredEnabledCourseIDs(scopes: [SyncScope], current: Set<Int64>, remoteIDs: Set<Int64>) -> Set<Int64> {
        guard !scopes.isEmpty else { return current.intersection(remoteIDs) }
        return Set(scopes.lazy.filter { $0.enabled && remoteIDs.contains($0.courseID) }.map(\.courseID))
    }

    /// What a new installation syncs: the courses that began in the last year and have not ended. Moodle
    /// dates a course by its academic year (from late July to the end of August), never by its semester, and
    /// gives the running ones no end; the age leaves out the permanent pages, which have none either.
    public static func firstSelection(of courses: [RemoteCourseSummary], now: Date) -> Set<Int64> {
        let year: TimeInterval = 366 * 86_400
        return Set(courses.lazy.filter { course in
            guard course.isVisible != false, let start = course.startDate, start <= now, now.timeIntervalSince(start) < year else { return false }
            // Moodle writes 0 for "no end".
            guard let end = course.endDate, end.timeIntervalSince1970 > 0 else { return true }
            return end > now
        }.map(\.id))
    }

    /// A distinct default folder for each course. Courses whose short folder collides fall back to
    /// their full name; courses that still collide (identical names, e.g. two "Tesi di laurea") also
    /// get their Moodle ID, then a counter if even that name is taken by a folder saved for another
    /// course. A collision is with another course's default or with a folder already `saved` for
    /// another course (a user may have renamed one onto a name another course would get). Every
    /// result must differ on disk (`PathKey`): a scope's folder is unique per root.
    public static func defaultFolders(for courses: [RemoteCourseSummary], saved: [Int64: String] = [:]) -> [Int64: String] {
        let uniqueCourses = Dictionary(courses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let savedOwners = Dictionary(grouping: saved.keys, by: { PathKey.of(saved[$0]!) }).mapValues(Set.init)
        // Each course climbs these levels only while its folder collides with another course's.
        func candidate(_ course: RemoteCourseSummary, level: Int) -> String {
            switch level {
            case 0: LocalPathPolicy.defaultCourseFolder(course.displayName)
            case 1: LocalPathPolicy.courseFolderSlug(course.displayName)
            case 2: LocalPathPolicy.courseFolder(LocalPathPolicy.courseFolderSlug(course.displayName), disambiguatedBy: course.id)
            default: LocalPathPolicy.courseFolder(LocalPathPolicy.courseFolder(LocalPathPolicy.courseFolderSlug(course.displayName), disambiguatedBy: course.id), disambiguatedBy: Int64(level - 1))
            }
        }
        // From level 2 on, a course's candidates all differ from one another, and it climbs only
        // when a folder saved for another course takes its name or when it loses the tie-break
        // between two ID-carrying names below. The bound leaves room for both: one level per
        // saved folder and one per course, past which one of its candidates must be free.
        let maximumLevel = 3 + saved.count + uniqueCourses.count
        var levels = uniqueCourses.mapValues { _ in 0 }
        while true {
            let folders = Dictionary(uniqueKeysWithValues: levels.map { id, level in (id, candidate(uniqueCourses[id]!, level: level)) })
            let groups = Dictionary(grouping: folders.keys, by: { PathKey.of(folders[$0]!) })
            let colliding = folders.keys.filter { id in
                let key = PathKey.of(folders[id]!)
                if !(savedOwners[key] ?? []).subtracting([id]).isEmpty { return true }
                let group = groups[key]!
                guard group.count > 1 else { return false }
                // A course already carrying its ID keeps its name against a name-derived one,
                // which moves aside. Between two ID-carrying names (only possible through the
                // counter, e.g. "a-5" + counter 2 against a course called "A 5" with ID 2) the
                // lowest ID keeps it, so every pass still makes progress.
                if levels[id]! < 2 { return true }
                let named = group.filter { levels[$0]! < 2 }
                return named.isEmpty && id != group.min()!
            }.filter { levels[$0]! < maximumLevel }
            // Terminates: every pass raises at least one level, and levels stop at `maximumLevel`.
            guard !colliding.isEmpty else { return folders }
            for id in colliding { levels[id]! += 1 }
        }
    }
}

// MARK: Rename (`.renameCourseFolder`)

extension BeepbarEngine {
    /// Validation is the caller's (`CourseFolders.validatedName` at `submit`); the actor re-checks the state.
    func beginRename(_ id: Int64, name: String) -> CourseOutcome {
        guard let newFolder = CourseFolders.validatedName(name) else { return .rejected(.invalidArgument) }
        guard let course = state.courses.courses.first(where: { $0.id == id }) else { return .rejected(.notFound) }
        // While a new folder is being opened it is not authorized yet.
        guard !courseRuntime.adoptingRoot else { return .rejected(.busy) }
        guard let store = platform.courseScopes, let (rootID, rootPath) = authorizedRoot else {
            return .rejected(.state)
        }
        guard !state.courses.recoveryBlocked, state.courses.freshness == .current else { return .rejected(.state) }
        guard !state.sync.isActive, !state.courses.isLoading, !courseRuntime.adoptingRoot,
              state.courses.renamingCourseID == nil, choiceRuntime.task == nil else { return .rejected(.busy) }
        state.courses.renameErrors[id] = nil
        guard CourseFolders.isSingleComponent(newFolder) else {
            state.courses.renameErrors[id] = CourseMessages.renameFailed
            return CourseOutcome()
        }
        state.courses.renamingCourseID = id
        courseRuntime.renameSerial += 1
        let serial = courseRuntime.renameSerial
        let stamp = courseStamp
        let oldFolder = course.folder
        // A just-ticked course's scope is written before the rename reads it.
        let writes = courseRuntime.scopeWriteTask
        intake.beginWork()
        courseRuntime.renameTask = Task { [weak self, intake] in
            defer { intake.endWork() }
            await writes?.value
            var failure: (any Error)?
            var pending = false
            do {
                try await store.renameFolder(rootPath: rootPath, rootID: rootID, courseID: id, from: oldFolder, to: newFolder)
            } catch {
                failure = error
                pending = error is PendingCourseFolderRenameError ? true : await store.hasPendingFolderRename(rootID: rootID)
            }
            await self?.finishRename(serial: serial, stamp: stamp, courseID: id, folder: newFolder, failure: failure, pending: pending)
        }
        return CourseOutcome()
    }

    private func finishRename(serial: UInt64, stamp: CourseStamp, courseID: Int64, folder: String, failure: (any Error)?, pending: Bool) {
        guard !state.isShutDown else { return }
        if courseRuntime.renameSerial == serial { state.courses.renamingCourseID = nil }
        guard isCurrent(stamp) else {
            platform.log.log(.info, "stale course rename discarded")
            publish([.courses], rejection: nil)
            return
        }
        if failure == nil {
            courseRuntime.folders[courseID] = folder
            rebuildCourseSnapshot()
            state.materials.files[courseID] = nil
            if materialsRuntime.openCourseID == courseID { refreshOpenMaterials() }
        } else if pending {
            state.courses.recoveryBlocked = true
            state.courses.renameErrors[courseID] = CourseMessages.pendingRename
            refreshModuleMoves()
        } else {
            state.courses.renameErrors[courseID] = (failure as? CourseRenameError) == .folderAlreadyExists
                ? CourseMessages.folderExists : CourseMessages.renameFailed
        }
        publish([.courses], rejection: nil)
    }
}
