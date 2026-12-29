import Foundation

// Copy of `Sources/BeepbarApp/Shell/ShellSyncState.swift` (`ShellSyncState` and `resolve` only), over the
// engine's `EngineSyncState`. DUPLICATION for #464: the Mac switch deletes the app's copy. The
// presentation half (`ShellSyncPresentation`: copy, tone, banners) is not moved: tones are visual and
// the text is per UI; the read model carries the state id and the facts.

public enum ShellSyncState: String, CaseIterable, Equatable, Sendable {
    case ok, syncing, pending, polimi, webeep, offline, saver, incomplete, nofolder, norec, caughtup

    public struct Inputs: Equatable, Sendable {
        public var syncState: EngineSyncState
        public var isSyncActive = false
        public var dataSaverPaused = false
        public var pendingChoices = 0
        public var recordingsEnabled = false
        public var polimiSignInNeeded = false
        public var lessonsToWatch: Int?

        public init(syncState: EngineSyncState, isSyncActive: Bool = false, dataSaverPaused: Bool = false, pendingChoices: Int = 0,
                    recordingsEnabled: Bool = false, polimiSignInNeeded: Bool = false, lessonsToWatch: Int? = nil) {
            self.syncState = syncState; self.isSyncActive = isSyncActive; self.dataSaverPaused = dataSaverPaused
            self.pendingChoices = pendingChoices; self.recordingsEnabled = recordingsEnabled
            self.polimiSignInNeeded = polimiSignInNeeded; self.lessonsToWatch = lessonsToWatch
        }
    }

    /// Same precedence as the Mac (see the app's copy for the rationale of each rung).
    public static func resolve(_ inputs: Inputs) -> ShellSyncState {
        switch inputs.syncState {
        case .syncing, .checking, .cancelling: return .syncing
        default: break
        }
        if inputs.isSyncActive { return .syncing }
        switch inputs.syncState {
        case .needsFolder: return .nofolder
        case .loginRequired, .failed(.authenticationExpired), .failed(.credentialUnavailable): return .webeep
        default: break
        }
        if inputs.pendingChoices > 0 { return .pending }
        if case .conflicts = inputs.syncState { return .pending }
        if inputs.recordingsEnabled && inputs.polimiSignInNeeded { return .polimi }
        if case .failed(.connectivity) = inputs.syncState { return .offline }
        if inputs.dataSaverPaused { return .saver }
        switch inputs.syncState {
        case .partial, .failed, .recoveryBlocked: return .incomplete
        default: break
        }
        guard inputs.recordingsEnabled else { return .norec }
        let summary: SyncCompletionSummary? = if case .synced(let value) = inputs.syncState { value } else { nil }
        if let summary, summary.added == 0, summary.updated == 0, inputs.lessonsToWatch == 0 { return .caughtup }
        return .ok
    }
}

/// What the menu bar / tray icon shows: the semantic id of the Mac's `MenuBarIconState` (copy of
/// `MenuBarIconState.from`, DUPLICATION for #464).
public enum TrayIconState: String, Sendable, Equatable, CaseIterable {
    case idle, syncing, cancelling, needsYou, retrying, dimmed

    /// 0...1 progress of a determinate run, nil while unknown; carried next to `.syncing`.
    public static func from(_ syncState: EngineSyncState, dataSaverPaused: Bool, pendingChoices: Bool, recordingsSignInExpired: Bool) -> TrayIconState {
        if dataSaverPaused { return .dimmed }
        let base: TrayIconState = switch syncState {
        case .checking, .syncing: .syncing
        case .cancelling: .cancelling
        case .partial: .retrying
        case .failed(let failure): switch failure {
            case .connectivity: .dimmed
            case .serviceUnavailable, .partialSync: .retrying
            case .authenticationExpired, .incompatibleResponse, .credentialUnavailable, .local: .needsYou
            }
        case .conflicts, .recoveryBlocked, .loginRequired, .needsFolder: .needsYou
        case .starting, .readyUnchecked, .synced: .idle
        }
        switch base {
        case .syncing, .cancelling: return base
        case .idle, .needsYou, .retrying, .dimmed: break
        }
        if pendingChoices { return .needsYou }
        if base == .idle && recordingsSignInExpired { return .needsYou }
        return base
    }
}
