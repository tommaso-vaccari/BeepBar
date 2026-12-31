import BeepbarCore
import Foundation

// Root ownership (#581). Nothing on a sync root is read, written, synced or recovered unless the
// root's recorded owner equals the (site, Moodle user id) validated in this process. Ownership only
// restricts: no file, baseline, choice, journal or exclusion is ever moved, deleted or reassigned.

/// What the engine may do with the configured folder.
public enum RootAuthorization: Sendable, Equatable {
    case noRoot
    /// No identity validated in this process has been checked against the folder yet.
    case unverified
    case authorized
    case needsConfirmation(RootConfirmationReason)
    case differentOwner
    /// 4.0.x recorded another account for this folder's records. Not confirmable.
    case conflictingEvidence
    case unusable
    /// The configured folder could not be opened or recovered: nothing on it is granted or written.
    /// `.retryRecovery`, a refresh or a run tries again.
    case unavailable(RootUnavailableReason)

    /// A run is accepted: it checks the folder itself, and says why it cannot use it.
    public var mayBeUsable: Bool {
        switch self {
        case .authorized, .unverified, .unavailable: true
        case .noRoot, .needsConfirmation, .differentOwner, .conflictingEvidence, .unusable: false
        }
    }

    public var ownershipMessage: BilingualText? { RootOwnershipMessages.message(self) }

    var isUnavailable: Bool { if case .unavailable = self { true } else { false } }
}

public enum RootUnavailableReason: Sendable, Equatable {
    case folderNotReachable
    case recoveryFailed
    case databaseUnavailable
}

public enum RootConfirmationReason: Sendable, Equatable {
    case folderNotEmpty
    /// The folder has records from before owners were recorded, and nothing proves whose they are.
    case unownedRecords
}

/// The question the UI asks: "is `path` yours?". `.confirmRootOwnership` takes it back unchanged.
public struct RootConfirmation: Sendable, Equatable {
    public let path: String
    public let reason: RootConfirmationReason
    /// The account that would become the owner.
    public let userID: Int64
    public let siteID: String
    public let generation: UInt64
}

public struct RootSnapshot: Sendable, Equatable {
    /// About the configured folder.
    public internal(set) var state: RootAuthorization = .noRoot
    public internal(set) var path: String?
    /// Pending question, about the configured folder or one just picked.
    public internal(set) var confirmation: RootConfirmation?
    /// Why the configured folder is not usable, and what to do; `nil` when it is, or none is configured.
    public internal(set) var message: BilingualText?
    /// Set while the folder is still `.unverified` but its files may be listed and opened, never changed
    /// (offline after a restart): the Moodle user the folder is recorded for.
    public internal(set) var readOnlyUserID: Int64?
}

/// The account 4.0.x last accepted (`materials-accepted-account-v1.json`). Only ever evidence against
/// binding a root to someone else: a match proves nothing about an account that signed in later.
public struct PriorAccount: Sendable, Equatable {
    public let siteID: String
    public let accountID: Int64

    public init(siteID: String, accountID: Int64) {
        self.siteID = siteID
        self.accountID = accountID
    }

    /// Read only. A missing, oversized, malformed or unknown-version file is "unknown" (`nil`).
    public static func read(databaseDirectory: URL) -> PriorAccount? {
        struct Record: Decodable {
            let version: Int
            let siteID: String
            let accountID: Int64
        }
        let url = databaseDirectory.appendingPathComponent("materials-accepted-account-v1.json")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= 2048,
              let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == 1, record.accountID > 0 else { return nil }
        return PriorAccount(siteID: record.siteID, accountID: record.accountID)
    }
}

/// An identity Moodle vouched for in this process, tied to the token, site and account epoch.
struct ValidatedIdentity: Sendable, Equatable {
    var owner: SyncRootOwner
    var fingerprint: String
    var accountEpoch: UInt64
}

/// The configuration found at the first launch that records owners (#581): the one folder that may be
/// bound without asking, and only by the credential that was already stored then.
struct LegacyRootRecord: Codable, Equatable {
    var version = 1
    var siteID: String
    var rootID: String?
    var fingerprint: String?
    var priorSiteID: String?
    var priorAccountID: Int64?
}

/// The last validated sign-in, written whole. For showing saved data at the next launch, never for access.
struct VerifiedIdentityRecord: Codable, Equatable {
    var version = 1
    var siteID: String
    var userID: Int64
    var fingerprint: String
}

/// Read access to the folder before Moodle has confirmed the account in this process. Apart from
/// `OwnershipRuntime.grant`, so that no path that writes can pick it up.
struct ReadOnlyGrant: Equatable {
    var rootID: UUID
    var path: String
    var owner: SyncRootOwner
    var fingerprint: String
    var accountEpoch: UInt64
}

/// Engine-private; only `RootSnapshot` is published.
struct OwnershipRuntime {
    var identity: ValidatedIdentity?
    /// Bumped when an identity is revoked without an account epoch change; part of `CourseStamp`.
    var generation: UInt64 = 0
    var grant: (rootID: UUID, path: String, owner: SyncRootOwner, accountEpoch: UInt64)?
    var verdict: (state: RootAuthorization, path: String, identity: ValidatedIdentity)?
    /// Given when the host asks for the saved courses (`openReadOnlyRoot`); read it through `readOnlyRoot`.
    var readGrant: ReadOnlyGrant?
    /// The question on screen. `folder` is the directory it was asked about, `nil` when it could not be
    /// examined then.
    var pending: (confirmation: RootConfirmation, identity: ValidatedIdentity, folder: DirectoryIdentity?)?
    var confirmationSerial: UInt64 = 0
    /// Folders whose launch recovery already ran in this process.
    var recoveredRoots: Set<UUID> = []
    var legacy: LegacyRootRecord?
    /// The folder stored at launch belongs to the same sign-in as before: automatic sync may stay
    /// scheduled until the first run validates it.
    var scheduledAtLaunch: (path: String, siteID: String)?
    /// The folder last found, in this process, to be recorded for a validated account.
    var ownerMatched: (rootID: UUID, path: String, owner: SyncRootOwner)?
}

enum RootOwnershipMessages {
    static func message(_ state: RootAuthorization) -> BilingualText? {
        switch state {
        case .noRoot, .authorized: nil
        case .unverified:
            BilingualText(
                "La cartella è in attesa di verifica. Accedi, oppure aggiorna i corsi quando sei online.",
                "The folder is waiting to be checked. Sign in, or refresh the courses when online.")
        case .needsConfirmation:
            BilingualText(
                "Conferma che questa cartella è tua, oppure scegline un'altra.",
                "Confirm that this folder is yours, or choose another one.")
        case .differentOwner, .conflictingEvidence:
            BilingualText(
                "Questa cartella è collegata a un altro account. Accedi con quello originale o scegli un'altra cartella.",
                "This folder is linked to another account. Sign in with the original one or choose another folder.")
        case .unusable: CourseMessages.rootUnusable
        case .unavailable(let reason): unavailable(reason)
        }
    }

    static func unavailable(_ reason: RootUnavailableReason) -> BilingualText {
        switch reason {
        case .folderNotReachable:
            BilingualText(
                "La cartella non è raggiungibile. Ricollega il disco o controlla i permessi e riprova, oppure scegli un'altra cartella.",
                "The folder can't be reached. Reconnect the drive or check its permissions and retry, or choose another folder.")
        case .recoveryFailed:
            BilingualText(
                "Il recupero di questa cartella non è riuscito. I tuoi file restano conservati: premi «Riprova recupero».",
                "Recovering this folder didn't work. Your files are preserved: press “Retry recovery”.")
        case .databaseUnavailable:
            BilingualText(
                "Il database locale di BeepBar non è accessibile. I tuoi file restano conservati: riprova o riavvia BeepBar.",
                "BeepBar's local database can't be opened. Your files are preserved: retry or restart BeepBar.")
        }
    }

    static func isUnavailable(_ message: BilingualText) -> Bool {
        [RootUnavailableReason.folderNotReachable, .recoveryFailed, .databaseUnavailable].contains { unavailable($0) == message }
    }

    static let unfinishedFolder = BilingualText(
        "Questa cartella ha un'operazione rimasta a metà che non si può completare ora, quindi non è stata scelta. I tuoi file restano conservati.",
        "This folder has an unfinished operation that can't be completed now, so it wasn't chosen. Your files are preserved.")
}

extension BeepbarEngine {
    // MARK: Identity

    /// The identity validated for the current account and site, if any.
    var validatedIdentity: ValidatedIdentity? {
        guard let identity = ownership.identity, state.account.state != .notConnected,
              identity.accountEpoch == state.account.accountEpoch, identity.owner.siteID == courseSite.id else { return nil }
        return identity
    }

    func fingerprint(_ token: String) -> String {
        CourseListSnapshot.credentialFingerprint(token: token, siteID: courseSite.id)
    }

    /// Moodle vouched for `token` as `userID`, under the current epoch and site.
    func recordIdentity(userID: Int, token: String) {
        guard let owner = SyncRootOwner(siteID: courseSite.id, userID: Int64(userID)) else {
            ownership.identity = nil
            return
        }
        let identity = ValidatedIdentity(owner: owner, fingerprint: fingerprint(token), accountEpoch: state.account.accountEpoch)
        ownership.identity = identity
        if let grant = ownership.readGrant, grant.owner != owner { dropReadGrant() }
        let record = VerifiedIdentityRecord(siteID: owner.siteID, userID: owner.userID, fingerprint: identity.fingerprint)
        if storedRecord(VerifiedIdentityRecord.self, EngineSettings.Key.verifiedIdentity) != record {
            store(record, EngineSettings.Key.verifiedIdentity)
        }
    }

    /// `token` is the stored one now. Whom Moodle named for another one says nothing about it.
    func revokeIdentity(unlessOf token: String) {
        if let identity = validatedIdentity, identity.fingerprint != fingerprint(token) { revokeIdentity() }
        if let saved = recordingsRuntime.savedOwner, saved.fingerprint != fingerprint(token) { recordingsRuntime.savedOwner = nil }
    }

    /// The stored token is not the one that was validated: its identity is unknown until asked again.
    func revokeIdentity() {
        dropReadGrant()
        guard ownership.identity != nil else { return }
        ownership.identity = nil
        ownership.generation += 1
    }

    /// The account is gone.
    func forgetIdentity() {
        dropReadGrant()
        ownership.identity = nil
        ownership.grant = nil
        ownership.verdict = nil
        ownership.pending = nil
        ownership.scheduledAtLaunch = nil
        platform.settings.set(nil, for: EngineSettings.Key.verifiedIdentity)
    }

    // MARK: Authorization

    /// The only way to the folder: its recorded owner is the identity validated in this process.
    var authorizedRoot: (id: UUID, path: String)? {
        guard let grant = ownership.grant, let identity = validatedIdentity, grant.owner == identity.owner,
              grant.accountEpoch == identity.accountEpoch, grant.rootID == state.settings.rootID,
              grant.path == state.settings.rootPath else { return nil }
        return (grant.rootID, grant.path)
    }

    /// The folder for the listings alone, while nothing authorizes it. Only `readableRoot` reads this.
    var readOnlyRoot: (id: UUID, path: String)? {
        guard let grant = ownership.readGrant, grant.accountEpoch == state.account.accountEpoch,
              state.account.state != .notConnected, !state.courses.recoveryBlocked, grant.owner.siteID == courseSite.id,
              grant.rootID == state.settings.rootID, grant.path == state.settings.rootPath,
              validatedIdentity.map({ $0.owner == grant.owner }) ?? true, rootAuthorization == .unverified else { return nil }
        return (grant.rootID, grant.path)
    }

    /// Where a listing may read. Everything that writes asks `authorizedRoot`.
    var readableRoot: (id: UUID, path: String)? { authorizedRoot ?? readOnlyRoot }

    /// `readableRoot` for a host that reads the sync database itself (`beepbar conflicts`): its rows
    /// are keyed by folder alone, so one account's rows stay under an id that another account's
    /// BeepBar still holds (#918 R01, A09-F01). `nil`: nothing of that folder may be shown. The read
    /// grant is opened first, or the owner loses the listing offline before any window asked for it.
    public func listableRootID() async -> UUID? {
        await openReadOnlyRoot()
        return readableRoot?.id
    }

    /// The read access ends without an authorization taking its place: what it listed goes too.
    func dropReadGrant() {
        guard ownership.readGrant != nil else { return }
        ownership.readGrant = nil
        purgeMaterials()
    }

    /// The stored token was read again: another one than the grant was made for ends it.
    func checkReadGrant(token: String) {
        guard let grant = ownership.readGrant, grant.fingerprint != fingerprint(token) else { return }
        dropReadGrant()
        publish([.courses], rejection: nil)
    }

    /// When the host asks for the saved courses, before Moodle answers: the files 4.0.x would list offline, and only them. All of it is
    /// read from the database and the settings; nothing is registered, recovered or written. The stored
    /// token is the last validated one, its user is the folder's recorded owner and no journal holds an
    /// interrupted operation (4.0.x ran the recovery before it listed: here it waits for Moodle, and so
    /// do the files).
    func openReadOnlyRoot() async {
        guard !state.isShutDown, !intake.isClosing, authorizedRoot == nil, readOnlyRoot == nil,
              state.account.state != .notConnected, let store = platform.courseScopes,
              let rootID = state.settings.rootID, let path = state.settings.rootPath,
              let record = storedRecord(VerifiedIdentityRecord.self, EngineSettings.Key.verifiedIdentity),
              record.version == 1, record.siteID == courseSite.id,
              let token = (try? platform.credentials.load()) ?? nil, record.fingerprint == fingerprint(token),
              let owner = SyncRootOwner(siteID: record.siteID, userID: record.userID) else { return }
        let stamp = courseStamp
        do {
            // A quit waits for the read in flight and asks for no other.
            guard try await store.rootID(rootPath: path) == rootID, !intake.isClosing,
                  try await store.rootOwner(rootID: rootID) == owner, !intake.isClosing,
                  try await !store.hasPendingRecovery(rootID: rootID) else { return }
        } catch {
            platform.log.log(.error, "folder not opened for reading errorType=\(String(reflecting: type(of: error)))")
            return
        }
        // Everything above read the database only. The listings that follow read the folder (#918 C3).
        guard await platform.rootAnswers(path) else { return }
        guard !state.isShutDown, !intake.isClosing, isCurrent(stamp), authorizedRoot == nil else { return }
        ownership.readGrant = ReadOnlyGrant(
            rootID: rootID, path: path, owner: owner, fingerprint: record.fingerprint, accountEpoch: state.account.accountEpoch)
        guard readOnlyRoot != nil else { ownership.readGrant = nil; return }
        publish([.courses], rejection: nil)
    }

    var rootAuthorization: RootAuthorization {
        if authorizedRoot != nil { return .authorized }
        guard let path = state.settings.rootPath else { return .noRoot }
        if let verdict = ownership.verdict, verdict.path == path, verdict.identity == validatedIdentity { return verdict.state }
        return .unverified
    }

    /// A run validates the folder first and then decides.
    var rootMayBeUsable: Bool { rootAuthorization.mayBeUsable }

    var rootAllowsSchedule: Bool {
        switch rootAuthorization {
        case .authorized: return true
        // Not checked: the launch's schedule stays, and each run checks the folder first.
        case .unverified: return launchScheduleHolds
        // Not openable now: each run tries again. After a new sign-in (4.0.x keeps the schedule) only
        // for a folder already found to be this account's; one whose owner was never read, as when
        // the database does not open, waits for a refresh or a manual run.
        case .unavailable:
            if launchScheduleHolds { return true }
            guard let matched = ownership.ownerMatched else { return false }
            return matched.owner == validatedIdentity?.owner && matched.rootID == state.settings.rootID
                && matched.path == state.settings.rootPath
        default: return false
        }
    }

    private var launchScheduleHolds: Bool {
        guard let launch = ownership.scheduledAtLaunch else { return false }
        return state.account.accountEpoch == 0 && launch.path == state.settings.rootPath && launch.siteID == courseSite.id
    }

    var currentConfirmation: RootConfirmation? {
        guard let pending = ownership.pending, pending.identity == validatedIdentity else { return nil }
        return pending.confirmation
    }

    var rootSnapshot: RootSnapshot {
        let authorization = rootAuthorization
        return RootSnapshot(
            state: authorization, path: state.settings.rootPath, confirmation: currentConfirmation,
            message: authorization.ownershipMessage,
            readOnlyUserID: readOnlyRoot != nil ? ownership.readGrant?.owner.userID : nil)
    }

    /// The only way a grant is made. The folder's saved names are in memory first, and the records
    /// reconciled when a list Moodle confirmed is on screen, so nothing computes a target, writes a
    /// scope or renames on names the folder does not have. When they cannot be read nothing is
    /// granted. Runs in `rootTask`. The caller publishes and checks that the account still holds.
    @discardableResult
    func openRoot(id: UUID, path: String, identity: ValidatedIdentity) async -> Bool {
        guard let store = platform.courseScopes else { return false }
        let stamp = courseStamp
        func isLive() -> Bool {
            isCurrent(stamp) && validatedIdentity == identity && state.settings.rootID == id && state.settings.rootPath == path
        }
        var selectionChanged = false
        var reconciled = false
        do {
            // Again when a list was confirmed while the records were being read.
            repeat {
                if state.courses.freshness == .current, !courseRuntime.list.isEmpty {
                    let list = courseRuntime.list
                    do {
                        selectionChanged = try await restoreScopes(for: list, stamp: stamp, root: (id, path))
                    } catch is PendingCourseFolderRenameError {
                        guard isLive() else { return false }
                        // Blocked: read only from here on.
                        state.courses.recoveryBlocked = true
                        // Recovery publishes the names again before it lifts the block.
                        _ = try? await restoreScopes(for: list, stamp: stamp, root: (id, path))
                    }
                    reconciled = true
                } else {
                    await awaitScopeWrites()
                    let scopes = try await store.scopes(rootID: id)
                    guard isLive() else { return false }
                    courseRuntime.folders.merge(
                        scopes.compactMap { $0.localFolder.isEmpty ? nil : ($0.courseID, $0.localFolder) }) { _, new in new }
                }
                guard isLive() else { return false }
            } while !reconciled && state.courses.freshness == .current && !courseRuntime.list.isEmpty
        } catch {
            guard isLive() else { return false }
            platform.log.log(.error, "folder names not restored errorType=\(String(reflecting: type(of: error)))")
            courseRuntime.namesError = error
            rootUnavailable(Self.unavailableReason(error, path: path, otherwise: .databaseUnavailable))
            return false
        }
        ownership.grant = (id, path, identity.owner, identity.accountEpoch)
        // Replaced, not dropped: the listings on screen stay until they are read again.
        ownership.readGrant = nil
        ownership.ownerMatched = (id, path, identity.owner)
        ownership.verdict = nil
        ownership.pending = nil
        if let error = state.courses.rootError,
           error == CourseMessages.rootUnusable || RootOwnershipMessages.isUnavailable(error) { state.courses.rootError = nil }
        if case .failed(.local(let message)) = state.sync.phase, RootOwnershipMessages.isUnavailable(message) {
            state.sync.phase = .readyUnchecked
        }
        // Bound: the recorded owner decides from now on.
        if ownership.legacy?.rootID == id.uuidString { retireLegacyRecord(keepEvidence: false) }
        rebuildCourseSnapshot()
        refreshModuleMoves()
        // Granted: a command can work on the folder from here.
        settleRootChange()
        if selectionChanged { publish([.settings], rejection: nil) }
        return true
    }

    static func unavailableReason(_ error: any Error, path: String, otherwise: RootUnavailableReason) -> RootUnavailableReason {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: path) else { return .folderNotReachable }
        if case SyncDatabaseError.open = error { return .databaseUnavailable }
        return otherwise
    }

    /// The configured folder could not be opened. Not a verdict on its owner: nothing is granted, and
    /// the next refresh, run or retry tries again. The names on screen stay.
    func rootUnavailable(_ reason: RootUnavailableReason) {
        guard let identity = validatedIdentity, let path = state.settings.rootPath else { return }
        dropReadGrant()
        ownership.grant = nil
        ownership.verdict = (.unavailable(reason), path, identity)
        state.courses.rootError = RootOwnershipMessages.unavailable(reason)
        settleRootChange()
        publish([.courses], rejection: nil)
    }

    /// A blocked answer about the configured folder, held until the identity or the folder changes.
    func setVerdict(_ blocked: RootAuthorization) {
        guard let identity = validatedIdentity, let path = state.settings.rootPath else { return }
        dropReadGrant()
        ownership.grant = nil
        ownership.verdict = (blocked, path, identity)
        courseRuntime.folders = [:]
        // An earlier failure to open this folder no longer describes it.
        if let error = state.courses.rootError, RootOwnershipMessages.isUnavailable(error) { state.courses.rootError = nil }
    }

    /// The configured folder shows the reason in `root`; a folder just picked, in `rootError`.
    func refuseRoot(_ blocked: RootAuthorization, path: String) {
        if ownership.pending?.confirmation.path == path { ownership.pending = nil } // answered: asking again would be refused again
        if path == state.settings.rootPath {
            setVerdict(blocked)
        } else {
            state.courses.rootError = RootOwnershipMessages.message(blocked)
        }
        settleRootChange()
        publish([.courses], rejection: nil)
    }

    func askConfirmation(
        _ reason: RootConfirmationReason, path: String, identity: ValidatedIdentity, folder: DirectoryIdentity?
    ) {
        ownership.confirmationSerial += 1
        let confirmation = RootConfirmation(
            path: path, reason: reason, userID: identity.owner.userID, siteID: identity.owner.siteID,
            generation: ownership.confirmationSerial)
        ownership.pending = (confirmation, identity, folder)
        if path == state.settings.rootPath { setVerdict(.needsConfirmation(reason)) }
        settleRootChange()
        publish([.courses], rejection: nil)
    }

    /// Checks the configured folder against the validated identity, once per identity and folder
    /// (the answer is cached), in line behind any folder adoption.
    /// True when the folder became usable here: the caller publishes and then calls
    /// `rootWasAuthorized`.
    func resolveOwnership() async -> Bool {
        let previous = courseRuntime.rootTask
        let wasAuthorized = authorizedRoot != nil
        intake.beginWork()
        let task = Task { [weak self, intake] () -> Void in
            defer { intake.endWork() }
            await previous?.value
            await self?.resolveConfiguredRoot()
        }
        courseRuntime.rootTask = task
        await task.value
        return !wasAuthorized && authorizedRoot != nil
    }

    private func resolveConfiguredRoot() async {
        courseRuntime.namesError = nil
        guard !state.isShutDown, !intake.isClosing, let identity = validatedIdentity, let store = platform.courseScopes,
              let path = state.settings.rootPath, rootAuthorization == .unverified || rootAuthorization.isUnavailable else { return }
        // Asked before the folder is touched: a recovery on a dead drive never returns, and whoever picks
        // another folder waits behind it (#918 C3).
        let asked = courseRuntime.rootSerial
        let answers = await platform.rootAnswers(path)
        guard !state.isShutDown, !intake.isClosing, asked == courseRuntime.rootSerial, validatedIdentity == identity,
              state.settings.rootPath == path, rootAuthorization == .unverified || rootAuthorization.isUnavailable else { return }
        // The folder is not read again for the reason: `unavailableReason` would block on it.
        guard answers else { return rootUnavailable(.folderNotReachable) }
        guard let rootID = state.settings.rootID else {
            // Picked while no identity was validated: adopted now.
            guard let access = platform.rootAccess else { return }
            let serial = courseRuntime.rootSerial
            let root: AccessibleRoot
            do { root = try await access.resolve(pickedPath: path) } catch {
                guard serial == courseRuntime.rootSerial, validatedIdentity == identity else { return }
                // Refused for what it is: trying again cannot help, another folder can.
                return error is RootRefusal ? refuseRoot(.unusable, path: path) : rootUnavailable(.folderNotReachable)
            }
            await adopt(root, serial: serial, confirmation: nil)
            return
        }
        let stamp = courseStamp
        let serial = courseRuntime.rootSerial
        func isLive() -> Bool {
            isCurrent(stamp) && state.settings.rootID == rootID && validatedIdentity == identity && serial == courseRuntime.rootSerial
        }
        do {
            // The record decides for its own folder only.
            let registered = try await store.rootID(rootPath: path)
            guard isLive() else { return }
            guard registered == rootID else { return refuseRoot(.unusable, path: path) }
            let recorded = try await store.rootOwner(rootID: rootID)
            guard isLive() else { return }
            if let recorded {
                guard recorded == identity.owner else { return refuseRoot(.differentOwner, path: path) }
                await recoverThenGrant(rootID: rootID, path: path, identity: identity, store: store, isLive: isLive)
            } else if contradicts(rootID: rootID, identity) {
                return refuseRoot(.conflictingEvidence, path: path)
            } else if matchesLegacyCandidate(rootID: rootID, identity) {
                let bound = try await store.bindRoot(id: rootID, owner: identity.owner) { [weak self] in
                    await self?.validatedIdentity == identity
                }
                guard isLive(), let bound else { return }
                guard bound == .owned(rootID) else { return await askAboutConfiguredRoot(path: path, identity: identity) }
                await recoverThenGrant(rootID: rootID, path: path, identity: identity, store: store, isLive: isLive)
            } else {
                return await askAboutConfiguredRoot(path: path, identity: identity)
            }
        } catch {
            guard isLive() else { return }
            platform.log.log(.error, "root owner not read errorType=\(String(reflecting: type(of: error)))")
            return rootUnavailable(Self.unavailableReason(error, path: path, otherwise: .databaseUnavailable))
        }
    }

    /// Asks about the folder the configured path resolves to now (a bookmark may know where it went).
    private func askAboutConfiguredRoot(path: String, identity: ValidatedIdentity) async {
        let stamp = courseStamp
        let root = try? await platform.rootAccess?.resolve(pickedPath: path)
        guard isCurrent(stamp), validatedIdentity == identity, state.settings.rootPath == path else { return }
        askConfirmation(
            .unownedRecords, path: path, identity: identity,
            folder: FileStore.directoryIdentity(atPath: root?.path ?? path))
    }

    /// Recovers the folder, once per launch, before it is granted: nothing can run, rename or write
    /// on it earlier. Unresolved work grants it already blocked, in the same actor turn, so retry and
    /// abandon can reach it. A recovery that could not run grants nothing.
    private func recoverThenGrant(
        rootID: UUID, path: String, identity: ValidatedIdentity, store: any CourseScopeStore, isLive: () -> Bool
    ) async {
        ownership.ownerMatched = (rootID, path, identity.owner)
        if !ownership.recoveredRoots.contains(rootID) {
            guard !intake.isClosing else { return }
            let resolved: Bool
            do {
                resolved = try await store.recoverRoot(rootID: rootID, rootPath: path)
            } catch {
                guard isLive() else { return }
                platform.log.log(.error, "launch recovery failed errorType=\(String(reflecting: type(of: error)))")
                return rootUnavailable(Self.unavailableReason(error, path: path, otherwise: .recoveryFailed))
            }
            // Signed out or another folder meanwhile: recovery asks again for whoever comes next.
            guard isLive() else { return }
            ownership.recoveredRoots.insert(rootID)
            if !resolved { state.courses.recoveryBlocked = true }
        }
        await openRoot(id: rootID, path: path, identity: identity)
    }

    /// What waited for the folder: its pending moves and its saved result and choices.
    func rootWasAuthorized() async {
        refreshModuleMoves()
        refreshOpenMaterials()
        await restoreSyncResult()
    }

    // MARK: The upgrade record

    /// At the first launch that records owners, before any command runs.
    static func loadLegacyRecord(platform: EnginePlatform, settings: EngineSettings, token: String?) -> LegacyRootRecord? {
        if let value = platform.settings.value(EngineSettings.Key.legacyRootRecord) {
            // A record this build cannot read binds nothing.
            guard case .data(let data) = value, let record = try? JSONDecoder().decode(LegacyRootRecord.self, from: data),
                  record.version == 1 else { return nil }
            // Another token stored since: the upgrade's sign-in no longer binds, even if it comes back.
            guard let stored = record.fingerprint, let token,
                  stored != CourseListSnapshot.credentialFingerprint(token: token, siteID: record.siteID) else { return record }
            var retired = record
            retired.fingerprint = nil
            if let data = try? JSONEncoder().encode(retired) { platform.settings.set(.data(data), for: EngineSettings.Key.legacyRootRecord) }
            return retired
        }
        let site = MoodleSite.site(id: settings.moodleSite).id
        let prior = platform.priorAccount?()
        // Without a configured root and a stored credential there is nothing to bind silently.
        let rootID = settings.rootID?.uuidString
        let fingerprint = rootID == nil ? nil : token.map { CourseListSnapshot.credentialFingerprint(token: $0, siteID: site) }
        let record = LegacyRootRecord(
            siteID: site, rootID: rootID, fingerprint: fingerprint, priorSiteID: prior?.siteID, priorAccountID: prior?.accountID)
        if let data = try? JSONEncoder().encode(record) { platform.settings.set(.data(data), for: EngineSettings.Key.legacyRootRecord) }
        return record
    }

    func matchesLegacyCandidate(rootID: UUID, _ identity: ValidatedIdentity) -> Bool {
        guard let record = ownership.legacy, record.rootID == rootID.uuidString else { return false }
        return record.fingerprint == identity.fingerprint && record.siteID == identity.owner.siteID
    }

    /// The folder's records are of another university than `identity`'s, or 4.0.x accepted another
    /// account for them. Course ids are unique within one university only, so confirming such a folder
    /// would enable, rename and exclude another course's files (#823).
    func contradicts(rootID: UUID, _ identity: ValidatedIdentity) -> Bool {
        guard let record = ownership.legacy, record.rootID == rootID.uuidString else { return false }
        // What 4.0.x really accepted decides alone when it is known: it wrote the site and account at
        // every sign-in and kept them at sign-out. `record.siteID` is only what the picker showed at
        // the first launch of this build, and 4.0.x let it change while signed out: read first, it
        // refused a folder to its own university for good (#823).
        if let site = record.priorSiteID, let account = record.priorAccountID {
            return site != identity.owner.siteID || account != identity.owner.userID
        }
        // Without that, the university selected when the folder was found configured, without an owner.
        return record.siteID != identity.owner.siteID
    }

    /// The credential may no longer bind silently. The evidence against other accounts stays until the
    /// folder has an owner.
    func retireLegacyRecord(keepEvidence: Bool) {
        guard var record = ownership.legacy else { return }
        record.fingerprint = nil
        if !keepEvidence {
            record.priorSiteID = nil
            record.priorAccountID = nil
        }
        guard record != ownership.legacy else { return }
        ownership.legacy = record
        store(record, EngineSettings.Key.legacyRootRecord)
    }

    // MARK: Settings records

    func storedRecord<Record: Decodable>(_ type: Record.Type, _ key: String) -> Record? {
        guard case .data(let data)? = platform.settings.value(key) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func store(_ record: some Encodable, _ key: String) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        platform.settings.set(.data(data), for: key)
    }
}
