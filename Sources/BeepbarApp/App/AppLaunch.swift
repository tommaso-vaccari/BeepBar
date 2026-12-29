import BeepbarCore
import BeepbarEngine
import Foundation

/// What the launch found of the stored credential.
enum LaunchCredential: Sendable {
    case present
    case absent
    case unavailable(CredentialStorageError)

    /// Whether the launch found no usable credential: absent, or unreadable as absent or corrupt
    /// (what the app treats as signed out). A write error is not one.
    var isGone: Bool {
        switch self {
        case .present, .unavailable(.write): false
        case .absent, .unavailable(.absent), .unavailable(.corrupt): true
        }
    }
}

/// What the launch does to the app.
@MainActor protocol LaunchTarget: AnyObject {
    var hasBootstrapped: Bool { get set }
    var bootstrapAccountEpoch: UInt64 { get }
    /// What is on screen while the database opens.
    func prepareForLaunch()
    func adoptDatabase(_ database: SyncDatabase)
    func waitForOrganizeMove() async
    /// The lists and the saved course list of an account that is gone.
    func forgetAccountContent()
    func pruneExpiredCourseList()
    func showStoredCredential()
    func showNoCredential()
    func handleCredentialStorageError(_ error: CredentialStorageError, account: UInt64) async
    func showLaunchFailure(_ message: BilingualText)
}

/// The launch of the app: open the database, then act on the stored credential. The folder's
/// recovery, its saved result and the pending choices are the engine's.
@MainActor enum AppLaunch {
    /// The returned task ends when the launch does; the target is held weakly until the database
    /// is open. `openDatabase` runs off the main actor when the closure does.
    static func begin(_ target: any LaunchTarget, credential: LaunchCredential,
                      openDatabase: @escaping @Sendable () async throws -> SyncDatabase) -> Task<Void, Never> {
        target.prepareForLaunch()
        return Task { [weak target] in
            let trace = PerformanceTrace.shared.begin("bootstrap.total", category: .bootstrap)
            defer { PerformanceTrace.shared.end("bootstrap.total", category: .bootstrap, state: trace) }
            defer { target?.hasBootstrapped = true }
            do {
                // Opened off the main actor, on the handle the engine shares.
                let opened = try await openDatabase()
                guard let target else { return }
                target.adoptDatabase(opened)
                await apply(credential, to: target)
                BeepbarLog.lifecycle.notice("Bootstrap completed")
            } catch {
                BeepbarLog.lifecycle.error("Bootstrap failed errorType=\(String(reflecting: type(of: error)), privacy: .public)")
                target?.showLaunchFailure(BilingualText("Impossibile preparare lo stato locale. Riapri BeepBar.", "Couldn't prepare the local state. Reopen BeepBar."))
            }
        }
    }

    private static func apply(_ credential: LaunchCredential, to target: any LaunchTarget) async {
        let account = target.bootstrapAccountEpoch
        await target.waitForOrganizeMove()
        // A launch without a credential deletes the saved course list whether or not a pending
        // operation blocks recovery, as documented (#98). An expired list is pruned at every launch
        // with a credential: no sync may run to enforce the age limit.
        if credential.isGone { target.forgetAccountContent() } else { target.pruneExpiredCourseList() }
        switch credential {
        case .present: target.showStoredCredential()
        case .absent: target.showNoCredential()
        case .unavailable(let error): await target.handleCredentialStorageError(error, account: account)
        }
    }
}
