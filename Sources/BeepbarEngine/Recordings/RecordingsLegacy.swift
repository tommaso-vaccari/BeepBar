import BeepbarCore
import Foundation

// What 4.0.x left behind that the engine's own formats do not cover (#488). None of it exists on Windows.

extension RecordingsKey {
    /// The lectures already seen, before the history was kept per account (#106).
    static let acknowledged = "io.github.tvaccari.beepbar.recordings-acknowledged.v1"
    static let baselined = "io.github.tvaccari.beepbar.recordings-baselined.v1"
    /// Set by the Mac beside `sessionDiscarded`, and left alone by a deletion that failed.
    static let sessionDeletionPending = "io.github.tvaccari.beepbar.recordings-session-deletion-pending.v1"
}

extension BeepbarEngine {
    /// At launch, before anything reads the session: a deletion the Mac still owed is owed by the engine too.
    func adoptPendingSessionDeletion() {
        guard platform.settings.value(RecordingsKey.sessionDeletionPending) == .bool(true) else { return }
        platform.settings.set(.bool(true), for: RecordingsKey.sessionDiscarded)
    }

    /// The file is gone, or holds a newer session: both flags go, or 4.0.x would delete that session after a rollback.
    func forgetSessionDeletion() {
        platform.settings.set(nil, for: RecordingsKey.sessionDiscarded)
        platform.settings.set(nil, for: RecordingsKey.sessionDeletionPending)
    }

    /// The old history names no account: only the saved session can say that it is `owner`'s. It is read now, before
    /// any sign-in can replace the file.
    func claimLegacyHistory(owner: Int) {
        recordingsRuntime.legacyHistory = nil
        let settings = platform.settings
        guard settings.value(RecordingsKey.acknowledged) != nil || settings.value(RecordingsKey.baselined) != nil else { return }
        // A session that should be gone vouches for nobody.
        guard settings.value(RecordingsKey.sessionDiscarded) != .bool(true), let vault = recordingsVault() else { return dropLegacyHistory() }
        let epoch = vault.epoch
        let read = vault.load(now: platform.clock.now())
        recordingsRuntime.legacyHistory = (owner, Task { [weak self] in
            let outcome = await read.value
            guard vault.epoch == epoch else { return false }
            switch outcome {
            case .session(let saved) where saved.ownerUserID == owner: return true
            // Kept: a disk error says nothing about whose it is.
            case .unreadable: return false
            case .session, .none, .undecodable:
                await self?.dropLegacyHistory()
                return false
            }
        })
    }

    /// `nil` unless it is `owner`'s. Once a history call that was given it has succeeded, it is imported:
    /// `dropLegacyHistory`.
    func legacyHistory(owner: Int) async -> RecordingsSeenStore.Legacy? {
        guard let claim = recordingsRuntime.legacyHistory, claim.owner == owner, await claim.isOwners.value else { return nil }
        func strings(_ key: String) -> [String] {
            if case .strings(let list)? = platform.settings.value(key) { list } else { [] }
        }
        return .init(ids: strings(RecordingsKey.acknowledged), baselines: strings(RecordingsKey.baselined))
    }

    /// Imported, or nobody's to import. The Mac removes the keys too.
    func dropLegacyHistory() {
        recordingsRuntime.legacyHistory = nil
        platform.settings.set(nil, for: RecordingsKey.acknowledged)
        platform.settings.set(nil, for: RecordingsKey.baselined)
    }
}
