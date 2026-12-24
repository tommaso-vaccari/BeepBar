import BeepbarCore
import Foundation

/// C signature of the observer registered with `beepbar_sync_set_observer`.
public typealias HeadlessObserverCallback = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void

/// Owns one run; the task retains this object until cancellation or completion.
///
/// Two locks with distinct roles (contract in docs/windows-c-api.md):
/// - `lock` guards `state` and `task` and is never held while foreign code runs.
///   Lock order is always `lock` then `observerLock`; nothing takes them the other way.
/// - `observerLock` is held while the observer runs. Replacing or clearing the observer, and
///   destroying the handle, take it too, so once they return no callback is running or can
///   start: the shell may free the callback context right after. The callback therefore must
///   not call back into the API, or it deadlocks on this lock.
final class HeadlessSync: @unchecked Sendable {
    private static let runs = RunRegistry()
    private let api: WeBeepAPIClient
    private let token: String
    private let courseID: Int64
    private let lock = NSLock()
    private var state: Int32 = 0
    private var task: Task<Void, Never>?
    private let observerLock = NSLock()
    private var observer: (callback: HeadlessObserverCallback, context: UnsafeMutableRawPointer?)?

    init(token: String, courseID: Int64, api: WeBeepAPIClient) {
        self.api = api
        self.token = token
        self.courseID = courseID
    }

    func start() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard state != 1, Self.runs.acquire() else { return false }
        state = 1
        task = Task { [self] in
            do {
                let site = try await api.validateToken(token)
                let courses = try await api.fetchCourses(userID: site.userID, token: token)
                try Task.checkCancellation()
                guard courses.contains(where: { $0.id == courseID }) else { throw Failure.courseUnavailable }
                // The preview ABI ends before reconciliation until #255 supplies Windows file guarantees.
                // Exercise that same stopping point when running the C fixture on another platform.
                throw Failure.unsupportedFilesystem
            } catch {
                if Task.isCancelled || error is CancellationError { finish(4) }
                else if let failure = error as? Failure, case .unsupportedFilesystem = failure { finish(5) }
                else { finish(3) }
            }
        }
        return true
    }

    func currentState() -> Int32 { lock.lock(); defer { lock.unlock() }; return state }
    func cancel() { lock.lock(); defer { lock.unlock() }; task?.cancel() }

    /// Replaces the observer; `nil` clears it. Returns only when no callback is running.
    func setObserver(_ callback: HeadlessObserverCallback?, context: UnsafeMutableRawPointer?) {
        observerLock.lock()
        defer { observerLock.unlock() }
        if let callback { observer = (callback: callback, context: context) } else { observer = nil }
    }

    /// Publishes the terminal state, then notifies the observer outside `lock`.
    ///
    /// `observerLock` is taken before `lock` is released: otherwise the shell could start and
    /// finish a newer run in that gap, and the older result would reach the observer last
    /// (principle 7). Callbacks of one handle are therefore delivered in run order.
    private func finish(_ result: Int32) {
        lock.lock()
        state = result
        task = nil
        Self.runs.release()
        observerLock.lock()
        lock.unlock()
        defer { observerLock.unlock() }
        if let observer { observer.callback(observer.context, result) }
    }

    private enum Failure: Error { case courseUnavailable, unsupportedFilesystem }
}

/// Serialize headless runs, including aliases and handles sharing a database.
private final class RunRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    func acquire() -> Bool { lock.lock(); defer { lock.unlock() }; guard !active else { return false }; active = true; return true }
    func release() { lock.lock(); defer { lock.unlock() }; active = false }
}

/// Internal: the 0.2 config parser (EngineShim.swift) reuses this check.
func absolute(_ path: String) -> Bool {
#if os(Windows)
    let bytes = Array(path.utf8)
    return (bytes.count >= 3 && ((65...90).contains(bytes[0]) || (97...122).contains(bytes[0])) && bytes[1] == 58 && (bytes[2] == 92 || bytes[2] == 47)) || path.hasPrefix("\\\\")
#else
    return path.hasPrefix("/")
#endif
}

private func create(_ root: UnsafePointer<CChar>?, _ database: UnsafePointer<CChar>?, _ token: UnsafePointer<CChar>?, _ courseID: Int64, _ folder: UnsafePointer<CChar>?, api: WeBeepAPIClient) -> UnsafeMutableRawPointer? {
    guard let root, let database, let token, let folder, courseID > 0,
          let rootText = String(validatingCString: root), let databaseText = String(validatingCString: database),
          let tokenText = String(validatingCString: token), let folderText = String(validatingCString: folder),
          absolute(rootText), absolute(databaseText), !tokenText.isEmpty,
          !folderText.contains("/"), !folderText.contains("\\"), (try? RelativePath(folderText)) != nil else { return nil }
    return Unmanaged.passRetained(HeadlessSync(token: tokenText, courseID: courseID, api: api)).toOpaque()
}

/// ABI version, `major << 16 | minor`; keep in step with `BEEPBAR_ABI_VERSION` in BeepbarHeadless.h.
/// Became 0.2 with the first 0.2 export (#463 slice 1); both values changed together in that PR.
@_cdecl("beepbar_abi_version")
public func beepbarABIVersion() -> UInt32 { (0 << 16) | 3 }

@_cdecl("beepbar_sync_create")
public func beepbarSyncCreate(_ root: UnsafePointer<CChar>?, _ database: UnsafePointer<CChar>?, _ token: UnsafePointer<CChar>?, _ courseID: Int64, _ folder: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
#if os(Windows)
    return create(root, database, token, courseID, folder, api: WeBeepAPIClient())
#else
    // macOS and Linux build the DLL consumer fixture for verification. Windows is the product.
    return nil
#endif
}

#if DEBUG
/// Test-only local fixture; no release build accepts an alternate endpoint.
@_cdecl("beepbar_test_create")
public func beepbarTestCreate(_ root: UnsafePointer<CChar>?, _ database: UnsafePointer<CChar>?, _ token: UnsafePointer<CChar>?, _ courseID: Int64, _ folder: UnsafePointer<CChar>?, _ port: UInt16) -> UnsafeMutableRawPointer? {
    guard port > 0, let endpoint = URL(string: "http://127.0.0.1:\(port)/metadata") else { return nil }
    let policy = WeBeepServerPolicy(endpoint: endpoint, siteURL: WeBeepServerPolicy.production.siteURL, scheme: "http", host: "127.0.0.1", port: Int(port))
    return create(root, database, token, courseID, folder, api: WeBeepAPIClient(policy: policy))
}
#endif

private func sync(_ handle: UnsafeMutableRawPointer) -> HeadlessSync { Unmanaged<HeadlessSync>.fromOpaque(handle).takeUnretainedValue() }
@_cdecl("beepbar_sync_start")
public func beepbarSyncStart(_ handle: UnsafeMutableRawPointer?) -> Int32 { guard let handle else { return 0 }; return sync(handle).start() ? 1 : 0 }
@_cdecl("beepbar_sync_state")
public func beepbarSyncState(_ handle: UnsafeMutableRawPointer?) -> Int32 { guard let handle else { return -1 }; return sync(handle).currentState() }
@_cdecl("beepbar_sync_cancel")
public func beepbarSyncCancel(_ handle: UnsafeMutableRawPointer?) { if let handle { sync(handle).cancel() } }
@_cdecl("beepbar_sync_set_observer")
public func beepbarSyncSetObserver(_ handle: UnsafeMutableRawPointer?, _ callback: HeadlessObserverCallback?, _ context: UnsafeMutableRawPointer?) {
    if let handle { sync(handle).setObserver(callback, context: context) }
}
/// Clears the observer first, so no callback reaches a shell that has already freed its context.
@_cdecl("beepbar_sync_destroy")
public func beepbarSyncDestroy(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    let run = sync(handle)
    run.setObserver(nil, context: nil)
    run.cancel()
    Unmanaged<HeadlessSync>.fromOpaque(handle).release()
}
