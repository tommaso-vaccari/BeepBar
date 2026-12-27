import BeepbarCore
import Foundation

// The engine-level facade of the agent CLI (#600). It reads the engine's published state and never
// changes it, except to report a token Moodle no longer accepts. Nothing here runs unless a command
// does: no task, timer or polling.

/// What the CLI asks of Moodle. Enrolment (`enrolSelf`) is deliberately not part of it: until the
/// app can confirm one (#602) no CLI path can reach the call.
public protocol AgentCLIMoodle: CourseListAPI {
    func searchCourses(_ text: String, page: Int, pageSize: Int, token: String) async throws -> CourseSearchPage
    func fetchCourses(ids: [Int64], token: String) async throws -> [DiscoveredCourse]
    func fetchEnrolmentMethods(courseID: Int64, token: String) async throws -> [EnrolmentMethod]
    func fetchSelfEnrolmentInfo(instanceID: Int64, token: String) async throws -> SelfEnrolmentInfo
    func fetchContents(courseID: Int64, token: String) async throws -> RemoteCourseContents
}

extension WeBeepAPIClient: AgentCLIMoodle {}

/// A sync folder whose records may be read for the current account.
public struct AgentCLIRoot: Sendable, Equatable {
    public var id: UUID
    public var path: String

    public init(id: UUID, path: String) {
        self.id = id
        self.path = path
    }
}

/// One open conflict as `conflicts list` shows it. `path` is relative to the sync folder.
public struct AgentCLIConflict: Sendable, Equatable {
    public var id: UUID
    public var courseID: Int64?
    public var path: String
    public var detectedAt: Date

    public init(id: UUID, courseID: Int64?, path: String, detectedAt: Date) {
        self.id = id
        self.courseID = courseID
        self.path = path
        self.detectedAt = detectedAt
    }
}

/// The lecture `recordings play` asked the player to open.
public struct AgentCLIPlayedRecording: Sendable, Equatable {
    public var lessonID: String
    public var courseID: Int64?
    public var title: String

    public init(lessonID: String, courseID: Int64?, title: String) {
        self.lessonID = lessonID
        self.courseID = courseID
        self.title = title
    }
}

/// Opens a lecture in the host's player, from the position given in seconds (nil: where the user
/// stopped), for the account epoch given. It answers once the player has been asked, not once the
/// video plays. Throws `AgentCLIError`.
public typealias AgentCLIPlayer = @Sendable (_ id: String, _ at: TimeInterval?, _ accountEpoch: UInt64) async throws -> AgentCLIPlayedRecording

/// The engine's state as one command sees it.
public struct AgentCLIContext: Sendable, Equatable {
    public var language: AppLanguage
    /// "Allow agents" in Settings. Off unless the user turned it on.
    public var isAllowed: Bool
    public var siteID: String
    public var account: AccountState
    public var accountEpoch: UInt64
    /// Nil without a folder, or while the engine has not authorised it for this account.
    public var root: AgentCLIRoot?
    /// The sync folder chosen in the app, authorised or not: downloads stay outside it.
    public var configuredRootPath: String?
    /// The configured folder has not been checked against the account in this run of the app.
    public var isFolderUnverified: Bool
    /// The folder under the engine's read-only grant (`RootSnapshot.readOnlyUserID`): files to list
    /// and read, never to change.
    public var readOnlyRoot: AgentCLIRoot?
    /// Where a command that only reads may look.
    public var readableRoot: AgentCLIRoot? { root ?? readOnlyRoot }

    public init(
        language: AppLanguage, isAllowed: Bool, siteID: String, account: AccountState, accountEpoch: UInt64,
        root: AgentCLIRoot?, configuredRootPath: String? = nil, isFolderUnverified: Bool = false,
        readOnlyRoot: AgentCLIRoot? = nil
    ) {
        self.language = language
        self.isAllowed = isAllowed
        self.siteID = siteID
        self.account = account
        self.accountEpoch = accountEpoch
        self.root = root
        self.configuredRootPath = configuredRootPath
        self.isFolderUnverified = isFolderUnverified
        self.readOnlyRoot = readOnlyRoot
    }
}

public struct AgentCLIDependencies: Sendable {
    public var context: @Sendable () -> AgentCLIContext
    public var token: @Sendable () throws -> String?
    public var now: @Sendable () -> Date
    public var moodle: @Sendable (MoodleSite) -> any AgentCLIMoodle
    /// Where sync keeps each file of the root, by `RemoteFileCandidate.id`.
    public var syncedFiles: @Sendable (AgentCLIRoot) async throws -> [String: Baseline]
    /// Every folder the sync database has ever registered.
    public var registeredRoots: @Sendable () async throws -> [String]
    /// Moodle refused the token; the epoch is the one it was read under.
    public var tokenRejected: @Sendable (UInt64) -> Void
    /// Where downloads go: the folder chosen in Settings, else the host's default.
    public var exportFolder: @Sendable () -> URL
    public var downloader: @Sendable (MoodleSite) -> RemoteDownloader
    /// The bytes downloaded in the last day, as the CLI itself wrote them.
    public var loadUsage: @Sendable () -> Data?
    public var saveUsage: @Sendable (Data) -> Void
    /// `nil`: nothing is logged.
    public var logFile: URL?
    /// Changes one course's selection by the rules of the menu, or with the last argument false
    /// only says what would happen. The third is the account epoch the request belongs to.
    public var selectCourse: @Sendable (Int64, Bool, UInt64, Bool) async -> (EngineStatus, changed: Bool)
    /// The engine's settings as published; only `AgentCLISetting` of them is ever answered.
    public var settings: @Sendable () -> EngineSettings
    /// Writes one setting through the engine, or with the last argument false only says what would
    /// happen. The second is the account epoch the request belongs to.
    public var changeSetting: @Sendable (SettingsChange, UInt64, Bool) async -> (EngineStatus, changed: Bool)
    public var sync: AgentCLISyncHost
    /// The open conflicts of the root, from the sync database.
    public var conflicts: @Sendable (AgentCLIRoot) async throws -> [AgentCLIConflict]
    /// Keep-both behind the engine's gates, for the account epoch given; with the last argument
    /// true only its preview. Throws `AgentCLIError`.
    public var keepBoth: @Sendable (UUID, UInt64, Bool) async throws -> KeepBothResult
    /// `nil`: the host cannot ask the user, so nothing can enrol (#602).
    public var enrolmentHost: AgentCLIEnrolmentHost? { registeredHost.flatMap { $0.isAvailable() ? $0 : nil } }
    /// The same host, also while it cannot ask: for what is not a question to the user.
    let registeredHost: AgentCLIEnrolmentHost?
    /// The courses joined through the CLI, as the CLI itself wrote them.
    public var loadJoined: @Sendable () -> Data?
    public var saveJoined: @Sendable (Data) -> Void
    /// The courses and the recordings as the engine last published them.
    public var recordings: @Sendable () -> (courses: CoursesSnapshot, recordings: RecordingsSnapshot)?
    /// `nil`: the host has no player to open.
    public var player: AgentCLIPlayer?
    /// Asks for the read-only grant of an unverified folder: the database and the settings, no network.
    public var openReadOnlyFolder: @Sendable () async -> Void
    /// Checks an unverified folder for the account epoch given, and returns once there is an answer
    /// or the engine's time limit passed. Throws `AgentCLIError` when the check could not be made.
    public var checkFolder: @Sendable (UInt64) async throws -> Void

    public init(
        context: @escaping @Sendable () -> AgentCLIContext,
        token: @escaping @Sendable () throws -> String?,
        now: @escaping @Sendable () -> Date,
        moodle: @escaping @Sendable (MoodleSite) -> any AgentCLIMoodle,
        syncedFiles: @escaping @Sendable (AgentCLIRoot) async throws -> [String: Baseline],
        registeredRoots: @escaping @Sendable () async throws -> [String],
        tokenRejected: @escaping @Sendable (UInt64) -> Void,
        exportFolder: @escaping @Sendable () -> URL,
        downloader: @escaping @Sendable (MoodleSite) -> RemoteDownloader,
        loadUsage: @escaping @Sendable () -> Data?,
        saveUsage: @escaping @Sendable (Data) -> Void,
        logFile: URL?,
        selectCourse: @escaping @Sendable (Int64, Bool, UInt64, Bool) async -> (EngineStatus, changed: Bool),
        settings: @escaping @Sendable () -> EngineSettings,
        changeSetting: @escaping @Sendable (SettingsChange, UInt64, Bool) async -> (EngineStatus, changed: Bool),
        sync: AgentCLISyncHost,
        conflicts: @escaping @Sendable (AgentCLIRoot) async throws -> [AgentCLIConflict],
        keepBoth: @escaping @Sendable (UUID, UInt64, Bool) async throws -> KeepBothResult,
        enrolmentHost: AgentCLIEnrolmentHost?,
        loadJoined: @escaping @Sendable () -> Data? = { nil },
        saveJoined: @escaping @Sendable (Data) -> Void = { _ in },
        recordings: @escaping @Sendable () -> (courses: CoursesSnapshot, recordings: RecordingsSnapshot)? = { nil },
        player: AgentCLIPlayer? = nil,
        openReadOnlyFolder: @escaping @Sendable () async -> Void = {},
        checkFolder: @escaping @Sendable (UInt64) async throws -> Void = { _ in }
    ) {
        self.context = context
        self.token = token
        self.now = now
        self.moodle = moodle
        self.syncedFiles = syncedFiles
        self.registeredRoots = registeredRoots
        self.tokenRejected = tokenRejected
        self.exportFolder = exportFolder
        self.downloader = downloader
        self.loadUsage = loadUsage
        self.saveUsage = saveUsage
        self.logFile = logFile
        self.selectCourse = selectCourse
        self.settings = settings
        self.changeSetting = changeSetting
        self.sync = sync
        self.conflicts = conflicts
        self.keepBoth = keepBoth
        registeredHost = enrolmentHost
        self.loadJoined = loadJoined
        self.saveJoined = saveJoined
        self.recordings = recordings
        self.player = player
        self.openReadOnlyFolder = openReadOnlyFolder
        self.checkFolder = checkFolder
    }
}

/// One per engine. Moodle requests go out one at a time, within `AgentCLIThrottle`, and what they
/// answer is kept in memory for `cacheLifetime`, for the account and site it was read for only.
public actor AgentCLI {
    /// Settings key of "Allow agents"; absent means off.
    public static let allowedSettingsKey = EngineSettings.Key.agentAccess
    /// Long enough for a listing over more courses than one minute of requests can read to finish
    /// on a second try.
    static let cacheLifetime: TimeInterval = 300
    static let cacheCapacity = 256
    /// Bound on the listed rows kept, over every cached course.
    static let cachedRowsCapacity = 20_000

    struct Scope: Equatable {
        var siteID: String
        var accountEpoch: UInt64
    }

    struct Session {
        let scope: Scope
        let context: AgentCLIContext
        let token: String
        let api: any AgentCLIMoodle
    }

    enum Key: Hashable {
        case userID
        case enrolled
        case search(String, page: Int)
        case course(Int64)
        case enrolment(Int64)
        case selfEnrolment(Int64)
        case listing(Int64)
    }

    /// One course as listed, with what a download needs for each of its files.
    struct Listing: Sendable {
        let rows: [MaterialRow]
        /// By `RemoteFileCandidate.id`.
        let files: [String: RemoteFileCandidate]

        init(courseID: Int64, contents: RemoteCourseContents) {
            rows = MaterialCatalog.rows(courseID: courseID, contents: contents)
            let all = contents.sections.flatMap { $0.modules.flatMap(\.files) } + contents.pageFiles
            files = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    struct Entry {
        let value: any Sendable
        let fetchedAt: Date
        /// Rows held, for `cachedRowsCapacity`; 0 for anything else.
        let weight: Int
    }

    let dependencies: AgentCLIDependencies
    var scope: Scope?
    /// Download operations of this account, oldest first.
    var operations: [DownloadOperation] = []
    private var api: (any AgentCLIMoodle)?
    var cache: [Key: Entry] = [:]
    var throttle = AgentCLIThrottle()
    /// Enrolments asked in this run of the app, oldest first.
    var enrolments: [Enrolment] = []
    /// When a confirmation was asked, over the last hour, whatever the account.
    var confirmationsAsked: [Date] = []
    /// Set by `shutdown()`. Checked right before anything that outlives its command is started.
    private(set) var isShutDown = false
    private var isRequesting = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(dependencies: AgentCLIDependencies) {
        self.dependencies = dependencies
    }

    /// The engine is going: downloads stop and pending dialogs are cancelled. For good: a command
    /// still on the actor, or one that arrives later, starts nothing.
    public func shutdown() {
        isShutDown = true
        dropOperations()
        dropEnrolments()
    }

    /// All forms accepted by the engine grammar.
    public static let commandSyntax = AgentCLICommand.Form.allCases.map(\.usage)

    /// Forms reached through the Mac's agent access switch.
    public static let agentCommandSyntax = AgentCLICommand.Form.allCases.compactMap(\.macAgentUsage)

    /// For a host that already has a command set of its own (the Mac's 4.0 one): whether these
    /// arguments name something only the agent grammar has. Arguments the host's grammar accepts
    /// stay the host's, so it asks this after refusing them. Malformed ones count too: the engine
    /// answers what is wrong with them.
    public static func isAgentOnly(_ arguments: [String]) -> Bool {
        let words = arguments.filter { $0 != "--json" }
        guard let verb = words.first else { return false }
        let next = words.dropFirst().first
        return switch verb {
        case "materials", "download", "operations", "settings": true
        case "courses": ["search", "info", "enrol", "leave", "joined", "enable", "disable"].contains(next)
        case "conflicts": ["list", "resolve"].contains(next)
        case "recordings": next == "play"
        case "sync": next == "cancel" || words.contains("--course")
        default: false
        }
    }

    /// `argvJSON` is a JSON array of strings, the arguments after the program name.
    public func execute(argvJSON: Data) async -> AgentCLIResponse {
        do { return await execute(try AgentCLICommand.arguments(fromJSON: argvJSON)) }
        catch { return .failure(AgentCLIError(error), language: dependencies.context().language) }
    }

    public func execute(_ arguments: [String]) async -> AgentCLIResponse {
        let context = dependencies.context()
        var session: Session?
        do {
            guard !isShutDown else { throw AgentCLIError.cancelled }
            let command = try AgentCLICommand(arguments)
            guard context.isAllowed else { throw AgentCLIError.agentAccessDisabled }
            // Where the app cannot ask the user (#602) no enrolment is possible, whatever the account.
            switch command {
            case .enrol, .leaveCourse:
                if dependencies.enrolmentHost == nil { throw AgentCLIError.enrolmentUnavailable }
            default: break
            }
            var current = try open(context)
            session = current
            current = try await preparingFolder(for: command, in: current)
            session = current
            let response: AgentCLIResponse
            switch command {
            case .searchCourses(let text, let paging): response = try await searchCourses(text, paging: paging, in: current)
            case .courseInfo(let id): response = try await courseInfo(id, in: current)
            case .materials(let request): response = try await materials(request, in: current)
            case .download(let request): response = try await download(request, in: current)
            case .operations(let id, let wait): response = try await operationReport(id: id, wait: wait, in: current)
            case .sync(let courseID, let wait): response = try await sync(courseID: courseID, wait: wait, in: current)
            case .cancelSync(let id): response = try await cancelSync(id, in: current)
            case .status: response = status()
            case .runs(let id): response = try runs(id: id)
            case .settings: response = settingsList()
            case .setSetting(let setting, let value, let dryRun):
                response = try await setSetting(setting, to: value, dryRun: dryRun, in: current)
            case .listConflicts(let paging): response = try await conflictList(paging, in: current)
            case .listRecordings(let courseID, let paging): response = try recordingList(courseID: courseID, paging)
            case .playRecording(let id, let at): response = try await play(id, at: at, in: current)
            case .keepBoth(let id, let dryRun): response = try await keepBoth(id, dryRun: dryRun, in: current)
            case .enrol(let id, let dryRun): response = try await enrol(id, dryRun: dryRun, in: current)
            case .leaveCourse(let id, let dryRun): response = try await leave(id, dryRun: dryRun, in: current)
            case .joinedCourses: response = try await joinedCourses(in: current)
            case .selectCourse(let id, let enabled, let dryRun):
                response = try await selectCourse(id, enabled: enabled, dryRun: dryRun, in: current)
            }
            switch command {
            // A sync that ends by expiring the sign-in still answers how it ended.
            case .sync:
                guard scope(of: dependencies.context()) == current.scope else { throw AgentCLIError.stateChanged }
            // The conflict is closed and the copies are written: saying anything else would be false,
            // and a retry would only answer `not_found`.
            case .keepBoth(_, false): break
            default: try requireCurrent(current)
            }
            log(command, outcome: "exit \(response.exitCode)", context: context)
            return response
        } catch let error as CLIArgumentError {
            return .failure(error, language: context.language)
        } catch {
            var failure = AgentCLIError(error)
            if let session {
                // What failed under another account or site says nothing about this one.
                if scope(of: dependencies.context()) != session.scope { failure = .stateChanged }
                else if failure == .signInExpired { dependencies.tokenRejected(session.scope.accountEpoch) }
            }
            if let command = try? AgentCLICommand(arguments) { log(command, outcome: failure.code, context: context) }
            return .failure(failure, language: context.language)
        }
    }

    /// The host forwards each `.account` event of the engine here, so that a sign-out or another account
    /// stops the download in transfer at once instead of at the next file or command (#662). Events that
    /// leave the account and site as they were change nothing.
    public func accountChanged() {
        // Before the first command there is nothing to stop.
        if scope != nil { move(to: scope(of: dependencies.context())) }
    }

    // MARK: Session

    func scope(of context: AgentCLIContext) -> Scope {
        Scope(siteID: context.siteID, accountEpoch: context.accountEpoch)
    }

    /// Nothing asked for another account or site stays: what was cached, downloading or waiting for the user.
    private func move(to next: Scope) {
        guard scope != next else { return }
        scope = next
        cache = [:]
        api = nil
        dropOperations()
        dropEnrolments()
    }

    private func open(_ context: AgentCLIContext) throws -> Session {
        let next = scope(of: context)
        move(to: next)
        guard context.account == .connected else {
            cache = [:]
            throw AgentCLIError.signInExpired
        }
        let token: String?
        do { token = try dependencies.token() } catch { throw AgentCLIError.credentialUnavailable }
        guard let token else { throw AgentCLIError.signInExpired }
        let client = api ?? dependencies.moodle(MoodleSite.site(id: context.siteID))
        api = client
        return Session(scope: next, context: context, token: token, api: client)
    }

    /// The session to run `command` in. Until something verifies it, which a Mac that has not opened
    /// its window may never do, the folder refuses every command that needs it: such a command has it
    /// checked first. Only `unverified` leads here; every other state keeps its refusal (#581).
    private func preparingFolder(for command: AgentCLICommand, in session: Session) async throws -> Session {
        guard session.context.isFolderUnverified else { return session }
        switch command {
        case .sync, .setSetting, .selectCourse, .keepBoth:
            try await dependencies.checkFolder(session.scope.accountEpoch)
        case .listConflicts, .materials, .download:
            // The read-only grant answers these without the network.
            await dependencies.openReadOnlyFolder()
            if dependencies.context().readOnlyRoot == nil {
                do { try await dependencies.checkFolder(session.scope.accountEpoch) } catch {
                    // `materials` and `download` answered without the folder's files before, and still do.
                    if case .listConflicts = command { throw error }
                    if Task.isCancelled { throw error }
                }
            }
        // `sync cancel` only stops a run, which needs no folder.
        default: return session
        }
        guard !isShutDown else { throw AgentCLIError.cancelled }
        try requireCurrent(session)
        let context = dependencies.context()
        guard context.configuredRootPath == session.context.configuredRootPath else { throw AgentCLIError.stateChanged }
        return Session(scope: session.scope, context: context, token: session.token, api: session.api)
    }

    func requireCurrent(_ session: Session) throws {
        let context = dependencies.context()
        guard scope(of: context) == session.scope, context.account == .connected, context.isAllowed else {
            throw AgentCLIError.stateChanged
        }
    }

    // MARK: Requests

    /// The cached answer, or one request for it. Requests wait their turn, and a command that waited
    /// takes what the one before it fetched.
    func fetch<Value: Sendable>(
        _ key: Key, in session: Session, refresh: Bool = false, weight: (Value) -> Int = { _ in 0 },
        _ load: @Sendable (any AgentCLIMoodle, String) async throws -> Value
    ) async throws -> (value: Value, fetchedAt: Date) {
        if !refresh, let hit: (Value, Date) = cached(key, in: session) { return hit }
        await acquire()
        defer { release() }
        if !refresh, let hit: (Value, Date) = cached(key, in: session) { return hit }
        try Task.checkCancellation()
        try requireCurrent(session)
        guard !isShutDown else { throw AgentCLIError.cancelled }
        try throttle.record(at: dependencies.now())
        let value = try await load(session.api, session.token)
        try requireCurrent(session)
        let fetchedAt = dependencies.now()
        store(Entry(value: value, fetchedAt: fetchedAt, weight: weight(value)), for: key)
        return (value, fetchedAt)
    }

    private func cached<Value>(_ key: Key, in session: Session) -> (Value, Date)? {
        guard scope == session.scope, let entry = cache[key], isFresh(entry, at: dependencies.now()),
              let value = entry.value as? Value else { return nil }
        return (value, entry.fetchedAt)
    }

    private func isFresh(_ entry: Entry, at now: Date) -> Bool {
        let age = now.timeIntervalSince(entry.fetchedAt)
        return age >= 0 && age < Self.cacheLifetime
    }

    /// Drops what expired, then the oldest entries until both bounds hold.
    private func store(_ entry: Entry, for key: Key) {
        let now = dependencies.now()
        cache = cache.filter { isFresh($0.value, at: now) }
        cache[key] = entry
        var rows = cache.values.reduce(0) { $0 + $1.weight }
        while cache.count > 1, cache.count > Self.cacheCapacity || rows > Self.cachedRowsCapacity,
              let oldest = cache.filter({ $0.key != key }).min(by: { $0.value.fetchedAt < $1.value.fetchedAt }) {
            cache[oldest.key] = nil
            rows -= oldest.value.weight
        }
    }

    func acquire() async {
        if !isRequesting {
            isRequesting = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if waiting.isEmpty { isRequesting = false }
        else { waiting.removeFirst().resume() }
    }

    // MARK: Commands

    func enrolledCourses(in session: Session, refresh: Bool = false) async throws -> (value: [RemoteCourseSummary], fetchedAt: Date) {
        // The user id cannot change under one sign-in, so `--refresh` does not ask for it again.
        let user = try await fetch(.userID, in: session) { try await $0.validateToken($1).userID }.value
        return try await fetch(.enrolled, in: session, refresh: refresh) { try await $0.fetchCourses(userID: user, token: $1) }
    }

    private func searchCourses(_ text: String, paging: AgentCLIPaging, in session: Session) async throws -> AgentCLIResponse {
        // Moodle pages are fixed: the asked window is in at most two of them.
        let size = WeBeepAPIClient.maxCourseSearchPageSize
        let first = paging.offset / size
        let last = (paging.offset + paging.limit - 1) / size
        var courses: [DiscoveredCourse] = []
        var total = 0
        var fetchedAt: Date?
        for page in first...last {
            let answer = try await fetch(.search(text, page: page), in: session) {
                try await $0.searchCourses(text, page: page, pageSize: size, token: $1)
            }
            total = answer.value.total
            courses += answer.value.courses
            fetchedAt = min(fetchedAt ?? answer.fetchedAt, answer.fetchedAt)
            if (page + 1) * size >= total { break }
        }
        let window = courses.dropFirst(paging.offset - first * size).prefix(paging.limit)
        let enrolled = Set(try await enrolledCourses(in: session).value.map(\.id))
        let next = paging.offset + paging.limit
        return .success([
            "items": window.map { Self.fields($0, enrolled: enrolled.contains($0.id)) },
            "total": total,
            "nextOffset": next < total ? next as Any : NSNull(),
            "fetchedAt": Self.text(fetchedAt ?? dependencies.now()),
        ])
    }

    /// Self enrolment instances asked for their details; a course has one or two.
    private static let maximumEnrolmentDetails = 5

    /// The course, which Moodle may hide from the user.
    func discoveredCourse(_ id: Int64, in session: Session) async throws -> (value: DiscoveredCourse, fetchedAt: Date) {
        let course = try await fetch(.course(id), in: session) { try await $0.fetchCourses(ids: [id], token: $1) }
        guard let found = course.value.first(where: { $0.id == id }) else { throw AgentCLIError.notFound }
        return (found, course.fetchedAt)
    }

    /// The course's enrolment methods, the self enrolment ones with whether they ask for a key.
    func enrolmentDetails(_ id: Int64, in session: Session) async throws -> (value: [EnrolmentDetail], fetchedAt: Date) {
        let methods = try await fetch(.enrolment(id), in: session) { api, token in
            try await api.fetchEnrolmentMethods(courseID: id, token: token).map { EnrolmentDetail(method: $0, keyRequired: nil) }
        }
        var details = methods.value
        var asked = 0
        for index in details.indices where details[index].method.type == "self" && asked < Self.maximumEnrolmentDetails {
            asked += 1
            let instance = details[index].method.id
            do {
                details[index].keyRequired = try await fetch(.selfEnrolment(instance), in: session) {
                    try await $0.fetchSelfEnrolmentInfo(instanceID: instance, token: $1)
                }.value.keyRequired
            } catch is CourseDiscoveryError {
                // The method is listed; whether it takes a key stays unknown (`null`).
            }
        }
        return (details, methods.fetchedAt)
    }

    private func courseInfo(_ id: Int64, in session: Session) async throws -> AgentCLIResponse {
        let course = try await discoveredCourse(id, in: session)
        let enrolled = try await enrolledCourses(in: session).value.contains { $0.id == id }
        let details = try await enrolmentDetails(id, in: session)
        var fields = Self.fields(course.value, enrolled: enrolled)
        fields["url"] = MoodleSite.site(id: session.scope.siteID).baseURL.appending(path: "course/view.php").absoluteString + "?id=\(id)"
        return .success([
            "course": fields,
            "enrolment": details.value.map(Self.fields),
            "fetchedAt": Self.text(min(course.fetchedAt, details.fetchedAt)),
        ])
    }

    func listing(_ courseID: Int64, in session: Session, refresh: Bool = false) async throws -> (value: Listing, fetchedAt: Date) {
        try await fetch(.listing(courseID), in: session, refresh: refresh, weight: { $0.rows.count }) {
            Listing(courseID: courseID, contents: try await $0.fetchContents(courseID: courseID, token: $1))
        }
    }

    private func selectCourse(_ id: Int64, enabled: Bool, dryRun: Bool, in session: Session) async throws -> AgentCLIResponse {
        let (status, changed) = await dependencies.selectCourse(id, enabled, session.scope.accountEpoch, !dryRun)
        switch status {
        case .ok: break
        case .notFound: throw AgentCLIError.notEnrolled
        case .busy: throw AgentCLIError.busy
        case .io: throw AgentCLIError.saveFailed
        default: throw AgentCLIError.notReady
        }
        var payload: [String: Any] = ["courseId": String(id), "enabled": enabled, "changed": changed]
        if dryRun {
            payload["dryRun"] = true
            payload["confirmationRequired"] = false
        }
        return .success(payload)
    }

    /// Read from the database, so it answers during a sync too.
    private func conflictList(_ paging: AgentCLIPaging, in session: Session) async throws -> AgentCLIResponse {
        guard let root = session.context.readableRoot else { throw AgentCLIError.notReady }
        let conflicts: [AgentCLIConflict]
        do { conflicts = try await dependencies.conflicts(root) } catch { throw AgentCLIError.conflictFailed }
        guard dependencies.context().readableRoot == root else { throw AgentCLIError.stateChanged }
        let items: [[String: Any]] = conflicts
            .sorted { ($0.detectedAt, $0.id.uuidString) < ($1.detectedAt, $1.id.uuidString) }
            .dropFirst(paging.offset).prefix(paging.limit)
            .map {
                [
                    "id": PendingChoice.conflictID($0.id), "courseId": $0.courseID.map { String($0) as Any } ?? NSNull(),
                    "path": $0.path, "detectedAt": Self.text($0.detectedAt),
                ]
            }
        let next = paging.offset + items.count
        return .success(["items": items, "total": conflicts.count, "nextOffset": next < conflicts.count ? next as Any : NSNull()])
    }

    private func play(_ id: String, at: Int?, in session: Session) async throws -> AgentCLIResponse {
        guard let player = dependencies.player else { throw AgentCLIError.playerUnavailable }
        let played = try await player(id, at.map(TimeInterval.init), session.scope.accountEpoch)
        return .success([
            "outcome": "opening", "lessonId": played.lessonID, "courseId": played.courseID.map { String($0) as Any } ?? NSNull(),
            "title": Self.displayName(played.title), "startAt": at.map { $0 as Any } ?? NSNull(),
        ])
    }

    private func keepBoth(_ id: UUID, dryRun: Bool, in session: Session) async throws -> AgentCLIResponse {
        let result = try await dependencies.keepBoth(id, session.scope.accountEpoch, dryRun)
        let copies: [RelativePath]
        switch result.outcome {
        case .kept(let paths): copies = paths
        case .localChanged(let left): throw AgentCLIError.localChanged(copies: left.map(\.value))
        case .copyChanged(let left): throw AgentCLIError.copyChanged(copies: left.map(\.value))
        case .notOpen: throw AgentCLIError.notFound
        case .unfinished: throw AgentCLIError.downloadUnfinished
        case .notOwned: throw AgentCLIError.notReady
        }
        var payload: [String: Any] = [
            "id": PendingChoice.conflictID(id), "path": result.path.map { $0 as Any } ?? NSNull(),
            "copies": copies.map(\.value), "alsoClosed": result.alsoClosed, "changed": true,
        ]
        if dryRun {
            payload["dryRun"] = true
            payload["confirmationRequired"] = false
        }
        return .success(payload)
    }

    private func materials(_ request: AgentCLIMaterialsRequest, in session: Session) async throws -> AgentCLIResponse {
        let enrolled = try await enrolledCourses(in: session, refresh: request.refresh)
        let known = Set(enrolled.value.map(\.id))
        var ids = request.courseIDs
        if ids.isEmpty { ids = known.sorted() }
        guard ids.allSatisfy(known.contains) else { throw AgentCLIError.notEnrolled }
        var rows: [MaterialRow] = []
        var fetchedAt = ids.isEmpty ? enrolled.fetchedAt : Date.distantFuture
        for id in ids.sorted() {
            let course = try await listing(id, in: session, refresh: request.refresh)
            rows += course.value.rows
            fetchedAt = min(fetchedAt, course.fetchedAt)
        }
        let page = MaterialSearch.search(rows, query: request.query)
        let paths = await localPaths(of: page.items.map(\.row), in: session)
        let next = page.offset + page.items.count
        return .success([
            "items": page.items.map { Self.fields($0, localPath: paths[$0.row.id]) },
            "total": page.total,
            "nextOffset": next < page.total ? next as Any : NSNull(),
            "fetchedAt": Self.text(fetchedAt),
        ])
    }

    /// Where the listed files are in the sync folder, by row id: one database read, and one check
    /// per row shown. A folder that cannot be read only leaves `localPath` empty.
    private func localPaths(of rows: [MaterialRow], in session: Session) async -> [String: String] {
        guard let root = session.context.readableRoot, rows.contains(where: { $0.remoteID != nil }),
              let synced = try? await dependencies.syncedFiles(root),
              dependencies.context().readableRoot == root else { return [:] }
        let folder = URL(fileURLWithPath: root.path, isDirectory: true)
        var paths: [String: String] = [:]
        for row in rows where !row.isAmbiguous {
            guard let remoteID = row.remoteID, let relative = synced[remoteID]?.relativePath else { continue }
            let path = folder.appendingPathComponent(relative.value).path
            if FileManager.default.fileExists(atPath: path) { paths[row.id] = path }
        }
        return paths
    }

    // MARK: Output

    struct EnrolmentDetail: Sendable {
        let method: EnrolmentMethod
        var keyRequired: Bool?
    }

    static func text(_ date: Date) -> String { date.ISO8601Format() }

    private static func fields(_ course: DiscoveredCourse, enrolled: Bool) -> [String: Any] {
        var fields: [String: Any] = [
            "id": String(course.id), "shortName": displayName(course.shortName), "name": displayName(course.displayName),
            "teachers": displayNames(course.teachers), "enrolmentMethods": course.enrolmentMethods, "enrolled": enrolled,
        ]
        fields["category"] = course.categoryName.map(displayName)
        fields["startDate"] = course.startDate.map(text)
        fields["endDate"] = course.endDate.map(text)
        return fields
    }

    private static func fields(_ detail: EnrolmentDetail) -> [String: Any] {
        var fields: [String: Any] = ["method": detail.method.type, "keyRequired": detail.keyRequired.map { $0 as Any } ?? NSNull()]
        fields["name"] = detail.method.name.map(displayName)
        switch detail.method.availability {
        case .available:
            fields["available"] = true
        case .unavailable(let block):
            fields["available"] = false
            fields["reason"] = switch block {
            case .notYetOpen: "not_yet_open"
            case .closed: "closed"
            case .full: "full"
            case .notPermitted: "not_permitted"
            case .unspecified: "unspecified"
            }
        }
        return fields
    }

    private static func fields(_ match: MaterialMatch, localPath: String?) -> [String: Any] {
        let row = match.row
        var fields: [String: Any] = [
            "id": row.id, "courseId": String(row.courseID), "section": displayName(row.sectionName), "module": displayName(row.moduleName),
            "kind": row.kind.rawValue, "folderPath": row.folderPath, "downloadable": row.downloadable,
            "matchedIn": match.matchedIn.map(\.rawValue),
            "fileName": row.fileName.map { displayName($0) as Any } ?? NSNull(),
            "type": row.type.map { $0 as Any } ?? NSNull(),
            "size": row.size.map { $0 as Any } ?? NSNull(),
            "modifiedAt": row.modifiedAt.map { text($0) as Any } ?? NSNull(),
            "localPath": localPath.map { $0 as Any } ?? NSNull(),
        ]
        fields["url"] = row.linkURL?.absoluteString
        if row.isAmbiguous { fields["ambiguous"] = true }
        return fields
    }
}
