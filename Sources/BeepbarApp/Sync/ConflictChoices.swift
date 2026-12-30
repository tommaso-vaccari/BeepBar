import BeepbarCore
import BeepbarEngine
import Foundation

/// What ConflictChoices reads and changes of the app.
@MainActor protocol ConflictChoicesHost: AnyObject {
    var rootAuthorization: RootAuthorization { get }
    var database: SyncDatabase? { get }
    var rootID: UUID? { get }
    var courseListEpoch: Int { get }
    var hasStoredCredential: Bool { get }
    var conflicts: [ConflictRecord] { get set }
    var remoteChanges: [RemoteChange] { get set }
    var hasPendingModuleMoves: Bool { get set }
    var conflictChoiceFeedback: BilingualText? { get set }
    var resolvingConflictID: UUID? { get set }
    var resolvingRemoteChangeID: UUID? { get set }
    var recoveryBlocked: Bool { get }
    var isSyncActive: Bool { get }
    var engineHost: EngineHost { get }
    var status: String { get set }
    func publishSyncState(_ newState: AppSyncState)
}

/// The conflicts and moved or removed files waiting for the student: the rows the views show and
/// the choice sent to the engine.
@MainActor final class ConflictChoices {
    private unowned let host: any ConflictChoicesHost


    private var readTask: Task<Void, Never>?

#if DEBUG
    private(set) var readsForTesting = 0
    var beforeReadForTesting: (@MainActor () async -> Void)?
#endif

    init(host: any ConflictChoicesHost) {
        self.host = host
    }

    private var rootAuthorization: RootAuthorization { host.rootAuthorization }
    private var database: SyncDatabase? { host.database }
    private var rootID: UUID? { host.rootID }
    private var courseListEpoch: Int { host.courseListEpoch }
    private var hasStoredCredential: Bool { host.hasStoredCredential }
    private var conflicts: [ConflictRecord] {
        get { host.conflicts }
        set { host.conflicts = newValue }
    }
    private var remoteChanges: [RemoteChange] {
        get { host.remoteChanges }
        set { host.remoteChanges = newValue }
    }
    private var hasPendingModuleMoves: Bool {
        get { host.hasPendingModuleMoves }
        set { host.hasPendingModuleMoves = newValue }
    }
    private var conflictChoiceFeedback: BilingualText? {
        get { host.conflictChoiceFeedback }
        set { host.conflictChoiceFeedback = newValue }
    }
    private var resolvingConflictID: UUID? {
        get { host.resolvingConflictID }
        set { host.resolvingConflictID = newValue }
    }
    private var resolvingRemoteChangeID: UUID? {
        get { host.resolvingRemoteChangeID }
        set { host.resolvingRemoteChangeID = newValue }
    }
    private var recoveryBlocked: Bool { host.recoveryBlocked }
    private var isSyncActive: Bool { host.isSyncActive }
    private var engineHost: EngineHost { host.engineHost }
    private var status: String {
        get { host.status }
        set { host.status = newValue }
    }

    /// The rows the views show, matched to the engine's choices by id. Read only over a folder the
    /// engine confirmed; a newer read or identity drops an older one.
    @discardableResult func reload() -> Task<Void, Never>? {
        readTask?.cancel()
        // A refused folder (another account's, no folder) shows none of its rows (#918 R01). One that
        // is only unchecked or unreachable keeps them: it may well be this account's.
        if !rootAuthorization.mayBeUsable { clearRows() }
        guard rootAuthorization == .authorized, let database, let rootID else { return nil }
        let epoch = courseListEpoch
#if DEBUG
        readsForTesting += 1
#endif
        let task = Task { [weak self] in
#if DEBUG
            await self?.beforeReadForTesting?()
#endif
            let result: Result<(conflicts: [ConflictRecord], changes: [RemoteChange]), any Error>
            do { result = .success(try await PendingChoiceRecords.read(database, rootID: rootID)) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, self.courseListEpoch == epoch, self.rootID == rootID,
                  self.hasStoredCredential, self.rootAuthorization == .authorized else { return }
            guard case .success(let read) = result else { return self.reportReadFailure() }
            if self.conflicts != read.conflicts { self.conflicts = read.conflicts }
            if self.remoteChanges != read.changes { self.remoteChanges = read.changes }
        }
        readTask = task
        return task
    }

    /// The account is going away: its rows leave the screen. They stay in the database for when it
    /// comes back (#918 R01). A read under way is dropped by its epoch check in `reload`.
    func forget() {
        clearRows()
    }

    private func clearRows() {
        if !conflicts.isEmpty { conflicts = [] }
        if !remoteChanges.isEmpty { remoteChanges = [] }
    }

    /// The rows stay as they were; the failure is said, as 4.0.x. A run reports its own.
    private func reportReadFailure() {
        guard !isSyncActive else { return }
        host.publishSyncState(.failed(.local(BilingualText("Impossibile leggere le scelte in sospeso. Riprova.", "Couldn't read pending choices. Try again."))))
    }

    func apply(_ choices: ChoicesSnapshot) {
        if hasPendingModuleMoves != choices.hasPendingModuleMoves { hasPendingModuleMoves = choices.hasPendingModuleMoves }
        if conflictChoiceFeedback != choices.feedback { conflictChoiceFeedback = choices.feedback }
        reload()
    }

    func resolve(_ conflict: ConflictRecord, with resolution: ConflictResolution) {
        guard beginChoice(PendingChoice.conflictID(conflict.id), option: resolution.rawValue) else { return }
        resolvingConflictID = conflict.id
        finishChoice(PendingChoice.conflictID(conflict.id), success: resolution == .keepLocal
            ? BilingualText("Conflitto risolto: la modifica locale è stata mantenuta.", "Conflict resolved: the local change was kept.")
            : BilingualText("Conflitto risolto: la versione remota è stata installata.", "Conflict resolved: the remote version was installed."))
    }

    /// Carries out a choice about a file Moodle moved or removed; the engine checks the file again first.
    func resolve(_ change: RemoteChange, with action: RemoteChangeAction) {
        guard beginChoice(PendingChoice.changeID(change.id), option: action.rawValue) else { return }
        resolvingRemoteChangeID = change.id
        finishChoice(PendingChoice.changeID(change.id), success: nil)
    }

    /// Only the option the user picked reaches the engine, as its index in the choice.
    private func beginChoice(_ id: String, option: String) -> Bool {
        guard resolvingConflictID == nil, resolvingRemoteChangeID == nil, !recoveryBlocked, !isSyncActive,
              let choice = engineHost.engine.snapshot().choices.items.first(where: { $0.id == id }),
              let index = choice.options.firstIndex(of: option) else { return false }
        conflictChoiceFeedback = nil
        let status = engineHost.submit(.resolveChoice(choiceID: id, option: index))
        if status == .busy { conflictChoiceFeedback = WeBeepAuthenticationController.busyFolderMessage }
        return status == .ok
    }

    /// `.ok` from `submit` is not the choice done: the engine can still refuse it, and then it stays pending.
    private func finishChoice(_ id: String, success: BilingualText?) {
        let account = engineHost.engine.snapshot().account.accountEpoch
        Task { [weak self] in
            guard let self else { return }
            let owner = self.host
            defer { withExtendedLifetime(owner) {} }
            await self.engineHost.settle()
            await self.engineHost.finishChoiceWork()
            self.resolvingConflictID = nil
            self.resolvingRemoteChangeID = nil
            let snapshot = self.engineHost.engine.snapshot()
            if let feedback = snapshot.choices.feedback {
                // Also when unchanged since a previous refusal, which no change would deliver again.
                self.conflictChoiceFeedback = feedback
            } else if let success, snapshot.account.accountEpoch == account, !snapshot.choices.items.contains(where: { $0.id == id }) {
                self.status = success.text
            }
            await self.reload()?.value
        }
    }
}
