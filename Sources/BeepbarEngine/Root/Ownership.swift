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

/// Engine-private; only `RootSnapshot` is published.
struct OwnershipRuntime {
    var identity: ValidatedIdentity?
    /// Bumped when an identity is revoked without an account epoch change; part of `CourseStamp`.
    var generation: UInt64 = 0
    var grant: (rootID: UUID, path: String, owner: SyncRootOwner, accountEpoch: UInt64)?
    var verdict: (state: RootAuthorization, path: String, identity: ValidatedIdentity)?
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
        }
    }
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
        let record = VerifiedIdentityRecord(siteID: owner.siteID, userID: owner.userID, fingerprint: identity.fingerprint)
        if storedRecord(VerifiedIdentityRecord.self, EngineSettings.Key.verifiedIdentity) != record {
            store(record, EngineSettings.Key.verifiedIdentity)
        }
    }

    /// The stored token is not the one that was validated: its identity is unknown until asked again.
    func revokeIdentity() {
        guard ownership.identity != nil else { return }
        ownership.identity = nil
        ownership.generation += 1
    }

    /// The account is gone.
    func forgetIdentity() {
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

    var rootAuthorization: RootAuthorization {
        if authorizedRoot != nil { return .authorized }
        guard let path = state.settings.rootPath else { return .noRoot }
        if let verdict = ownership.verdict, verdict.path == path, verdict.identity == validatedIdentity { return verdict.state }
        return .unverified
    }

    /// Authorized, or not yet checked: a run validates first and then decides.
    var rootMayBeUsable: Bool { rootAuthorization == .authorized || rootAuthorization == .unverified }

    var rootAllowsSchedule: Bool {
        switch rootAuthorization {
        case .authorized: return true
        case .unverified:
            guard let launch = ownership.scheduledAtLaunch else { return false }
            return state.account.accountEpoch == 0 && launch.path == state.settings.rootPath && launch.siteID == courseSite.id
        default: return false
        }
    }

    var currentConfirmation: RootConfirmation? {
        guard let pending = ownership.pending, pending.identity == validatedIdentity else { return nil }
        return pending.confirmation
    }

    var rootSnapshot: RootSnapshot {
        let authorization = rootAuthorization
        return RootSnapshot(
            state: authorization, path: state.settings.rootPath, confirmation: currentConfirmation,
            message: RootOwnershipMessages.message(authorization))
    }

    func grantRoot(id: UUID, path: String, identity: ValidatedIdentity) {
        ownership.grant = (id, path, identity.owner, identity.accountEpoch)
        ownership.verdict = nil
        ownership.pending = nil
        if state.courses.rootError == CourseMessages.rootUnusable { state.courses.rootError = nil }
        // Bound: the recorded owner decides from now on.
        if ownership.legacy?.rootID == id.uuidString { retireLegacyRecord(keepEvidence: false) }
    }

    /// A blocked answer about the configured folder, held until the identity or the folder changes.
    func setVerdict(_ blocked: RootAuthorization) {
        guard let identity = validatedIdentity, let path = state.settings.rootPath else { return }
        ownership.grant = nil
        ownership.verdict = (blocked, path, identity)
        courseRuntime.folders = [:]
    }

    /// The configured folder shows the reason in `root`; a folder just picked, in `rootError`.
    func refuseRoot(_ blocked: RootAuthorization, path: String) {
        if path == state.settings.rootPath {
            setVerdict(blocked)
        } else {
            state.courses.rootError = RootOwnershipMessages.message(blocked)
        }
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
        publish([.courses], rejection: nil)
    }

    /// Checks the configured folder against the validated identity, once per identity and folder
    /// (the answer is cached), in line behind any folder adoption.
    /// True when the folder became usable here: the caller publishes and then calls
    /// `rootWasAuthorized`.
    func resolveOwnership() async -> Bool {
        let previous = courseRuntime.rootTask
        let wasAuthorized = authorizedRoot != nil
        let task = Task { [weak self] () -> Void in
            await previous?.value
            await self?.resolveConfiguredRoot()
        }
        courseRuntime.rootTask = task
        await task.value
        return !wasAuthorized && authorizedRoot != nil
    }

    private func resolveConfiguredRoot() async {
        guard !state.isShutDown, let identity = validatedIdentity, let store = platform.courseScopes,
              let path = state.settings.rootPath, rootAuthorization == .unverified else { return }
        guard let rootID = state.settings.rootID else {
            // Picked while no identity was validated: adopted now.
            guard let access = platform.rootAccess else { return }
            let serial = courseRuntime.rootSerial
            guard let root = try? await access.resolve(pickedPath: path) else {
                guard serial == courseRuntime.rootSerial, validatedIdentity == identity else { return }
                return ownershipUnknown()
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
            return ownershipUnknown()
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

    /// The folder could not be asked about (a busy database, a drive not there yet). Not a verdict:
    /// nothing is granted, and the next refresh or run asks again.
    private func ownershipUnknown() {
        state.courses.rootError = CourseMessages.rootUnusable
        publish([.courses], rejection: nil)
    }

    /// Recovers the folder, once per launch, before it is granted: nothing can run, rename or write
    /// on it earlier. Unresolved work grants it already blocked, in the same actor turn, so retry and
    /// abandon can reach it. A recovery that could not run grants nothing.
    private func recoverThenGrant(
        rootID: UUID, path: String, identity: ValidatedIdentity, store: any CourseScopeStore, isLive: () -> Bool
    ) async {
        if !ownership.recoveredRoots.contains(rootID) {
            let resolved: Bool
            do {
                resolved = try await store.recoverRoot(rootID: rootID, rootPath: path)
            } catch {
                guard isLive() else { return }
                platform.log.log(.error, "launch recovery failed errorType=\(String(reflecting: type(of: error)))")
                return ownershipUnknown()
            }
            // Signed out or another folder meanwhile: recovery asks again for whoever comes next.
            guard isLive() else { return }
            ownership.recoveredRoots.insert(rootID)
            if !resolved { state.courses.recoveryBlocked = true }
        }
        grantRoot(id: rootID, path: path, identity: identity)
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

    /// 4.0.x accepted another account for this folder's records.
    func contradicts(rootID: UUID, _ identity: ValidatedIdentity) -> Bool {
        guard let record = ownership.legacy, record.rootID == rootID.uuidString,
              let site = record.priorSiteID, let account = record.priorAccountID else { return false }
        return site != identity.owner.siteID || account != identity.owner.userID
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
