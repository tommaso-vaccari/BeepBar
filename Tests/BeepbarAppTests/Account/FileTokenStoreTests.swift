import Foundation
import XCTest
import Testing
import os
@testable import BeepbarApp
import BeepbarCore
import BeepbarEngine

/// Exercises the real file system, but pointed at a unique, throwaway subdirectory of
/// Application Support so a test run can never read or clobber the developer's own stored
/// WeBeep token.
final class FileTokenStoreTests: XCTestCase {
    private let originalDirectoryName = FileTokenStore.directoryName
    private var testDirectoryName = ""

    override func setUp() {
        super.setUp()
        testDirectoryName = "BeepbarTests-\(UUID().uuidString)"
        FileTokenStore.directoryName = testDirectoryName
    }

    override func tearDown() {
        try? FileTokenStore.delete()
        if let directory = try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(testDirectoryName, isDirectory: true) {
            try? FileManager.default.removeItem(at: directory)
        }
        FileTokenStore.directoryName = originalDirectoryName
        super.tearDown()
    }

    /// The token store's default folder is the frozen Application Support folder (#56), the same
    /// one the sync database uses. `originalDirectoryName` is captured before `setUp` redirects the
    /// store, so it is the value real installs use. Guards against `directoryName` being given
    /// its own literal, e.g. the new `BeepBar` spelling, which would sign every install out on a
    /// case-sensitive volume while still passing on the default case-insensitive one.
    func testDefaultDirectoryIsTheFrozenApplicationSupportFolder() {
        XCTAssertEqual(originalDirectoryName, FileTokenStore.applicationSupportDirectoryName)
        XCTAssertEqual(originalDirectoryName, "Beepbar")
    }

    func testContainsCredentialIsFalseBeforeAnySave() throws {
        XCTAssertFalse(try FileTokenStore.containsCredential())
    }

    func testSaveThenLoadRoundTrips() throws {
        try FileTokenStore.save("a-token")

        XCTAssertTrue(try FileTokenStore.containsCredential())
        XCTAssertEqual(try FileTokenStore.load(.interactive), "a-token")
        XCTAssertEqual(try FileTokenStore.load(.nonInteractive), "a-token")
    }

    func testEngineCredentialStoreReadsAndWritesMacCredentials() throws {
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(testDirectoryName, isDirectory: true)
        let engineStore = FileCredentialStore(directory: directory)

        // The synthetic 4.0.x credential survives migration to the engine.
        try FileTokenStore.save("legacy-synthetic-token")
        XCTAssertEqual(try engineStore.load(), "legacy-synthetic-token")

        // An older app can still read a token replaced by the engine after rollback.
        try engineStore.save("engine-synthetic-token")
        XCTAssertEqual(try FileTokenStore.load(.nonInteractive), "engine-synthetic-token")
        try engineStore.delete()
        XCTAssertFalse(try FileTokenStore.containsCredential())
    }

    func testTokenAndExistingTokenAreExcludedFromBackups() throws {
        try FileTokenStore.save("synthetic-token")
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(testDirectoryName, isDirectory: true)
        let url = directory.appendingPathComponent("credential.token")
        // The attribute on disk, cleared with the system call: resource values can be stale, and a removal
        // made through them can reach the disk late and undo what the store sets (macOS 27, under load).
        let attribute = "com.apple.metadata:com_apple_backup_excludeItem"
        XCTAssertGreaterThanOrEqual(getxattr(url.path, attribute, nil, 0, 0, 0), 0)
        XCTAssertEqual(removexattr(url.path, attribute, 0), 0)
        XCTAssertTrue(try FileTokenStore.containsCredential())
        XCTAssertGreaterThanOrEqual(getxattr(url.path, attribute, nil, 0, 0, 0), 0)
    }

    func testSaveOverwritesPreviousToken() throws {
        try FileTokenStore.save("first")
        try FileTokenStore.save("second")

        XCTAssertEqual(try FileTokenStore.load(.interactive), "second")
    }

    func testLoadWithoutSaveThrowsAbsent() {
        XCTAssertThrowsError(try FileTokenStore.load(.interactive)) { error in
            XCTAssertEqual(error as? CredentialStorageError, .absent)
        }
    }

    func testDeleteRemovesStoredCredential() throws {
        try FileTokenStore.save("a-token")
        try FileTokenStore.delete()

        XCTAssertFalse(try FileTokenStore.containsCredential())
        XCTAssertThrowsError(try FileTokenStore.load(.interactive))
    }

    func testDeleteRemovesOrphanedCredentialTempFile() throws {
        try FileTokenStore.save("a-token")
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(testDirectoryName, isDirectory: true)
        let tempURL = directory.appendingPathComponent(".credential-\(UUID().uuidString).tmp")
        try Data("a-token".utf8).write(to: tempURL)

        try FileTokenStore.delete()

        XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path))
        XCTAssertFalse(try FileTokenStore.containsCredential())
    }

    func testDeletionAttemptsEverySecretAfterAFailure() throws {
        for primaryFails in [false, true] {
            try FileTokenStore.save("synthetic-token")
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                .appendingPathComponent(testDirectoryName, isDirectory: true)
            let orphan = directory.appendingPathComponent(".credential-crash.tmp")
            try Data("synthetic-leftover".utf8).write(to: orphan)
            var attempted: Set<String> = []
            XCTAssertThrowsError(try FileTokenStore.delete { url in
                attempted.insert(url.lastPathComponent)
                if (url.lastPathComponent == "credential.token") == primaryFails { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.removeItem(at: url)
            })
            XCTAssertEqual(attempted, ["credential.token", orphan.lastPathComponent])
            XCTAssertEqual(try FileTokenStore.containsCredential(), primaryFails)
            XCTAssertEqual(FileManager.default.fileExists(atPath: orphan.path), !primaryFails)
            try FileTokenStore.delete()
        }
    }

    func testDeleteReportsFailureAndKeepsStoredCredential() throws {
        try FileTokenStore.save("a-token")

        XCTAssertThrowsError(try FileTokenStore.delete(removeFile: { _ in throw CocoaError(.fileWriteNoPermission) }))

        XCTAssertEqual(try FileTokenStore.load(.interactive), "a-token")
    }

    func testSignOutFailureKeepsAccountConnected() async throws {
        try FileTokenStore.save("a-token")

        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(testDirectoryName, isDirectory: true)
        let controller = await WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory,
            credentials: FileCredentialStore(directory: directory, removeFile: { _ in throw CocoaError(.fileWriteNoPermission) }))
        await controller.signOut()
        await MainActor.run {
            XCTAssertTrue(controller.hasStoredCredential)
            XCTAssertEqual(controller.accountState, .connected)
            if case .failed(.local) = controller.syncState {} else { XCTFail("Sign-out failure should be visible") }
        }
        XCTAssertEqual(try FileTokenStore.load(.interactive), "a-token")
    }

    func testSavedFileHasOwnerOnlyPermissions() throws {
        try FileTokenStore.save("a-token")
        XCTAssertEqual(try filePermissions(), 0o600)
    }

    func testOverwrittenFileKeepsOwnerOnlyPermissions() throws {
        try FileTokenStore.save("first")
        try FileTokenStore.save("second")
        XCTAssertEqual(try filePermissions(), 0o600)
    }

    func testDirectoryIsCreatedWithOwnerOnlyPermissions() throws {
        try FileTokenStore.save("a-token")
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(testDirectoryName, isDirectory: true)

        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue

        XCTAssertEqual(permissions, 0o700)
    }

    func testDirectoryPermissionsAreReassertedEvenIfCreatedByAnotherComponentFirst() throws {
        // Mirrors what actually happens at boot: BootstrapService creates the shared "Beepbar"
        // Application Support directory (for the sync database) with default permissions before
        // FileTokenStore ever touches it.
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(testDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        try FileTokenStore.save("a-token")

        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(permissions, 0o700)
    }

    func testEmptyFileContentsAreNotReportedAsAStoredCredential() throws {
        let fileURL = try makeFile(contents: Data())
        _ = fileURL

        XCTAssertFalse(try FileTokenStore.containsCredential())
        XCTAssertThrowsError(try FileTokenStore.load(.interactive)) { error in
            XCTAssertEqual(error as? CredentialStorageError, .corrupt)
        }
    }

    private func filePermissions() throws -> Int? {
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(testDirectoryName, isDirectory: true)
        let fileURL = directory.appendingPathComponent("credential.token")
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue
    }

    @discardableResult
    private func makeFile(contents: Data) throws -> URL {
        let directory = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(testDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("credential.token")
        FileManager.default.createFile(atPath: fileURL.path, contents: contents)
        return fileURL
    }
}

/// Real callback decoding and API validation use a local URLProtocol and an in-memory vault.
/// These failures must never read or write the installed application's token.
struct LoginFeedbackTests {
    @Test(arguments: ["invalid", "network", "save"]) @MainActor
    func rejectedLoginShowsReasonAndRetryClearsIt(_ mode: String) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginFeedbackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let storage = LoginTokenMemory()
        let vault = CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { token in
            if token == "save" { throw CredentialStorageError.write }
            storage.record(token)
        })
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, apiClient: WeBeepAPIClient(session: session), credentialVault: vault)
        controller.setDisconnectedForTesting()
        await controller.completeLoginForTesting(callback(mode))
        let feedback = try #require(controller.authenticationFeedback)
        #expect(feedback.english.contains(mode == "invalid" ? "isn't valid" : "wasn't saved"))
        #expect(!feedback.italian.isEmpty)
        #expect(!controller.hasStoredCredential)
        #expect(!controller.isAuthenticating)
        #expect(storage.saved == nil)
        await controller.completeLoginForTesting(callback("good"))
        #expect(controller.authenticationFeedback == nil)
        #expect(controller.hasStoredCredential)
        #expect(storage.saved == "good")
        #expect(!controller.isAuthenticating)
        #expect(!controller.isLoadingCourses)
        #expect(controller.courseLoadError == nil)
    }

    @Test @MainActor func disconnectClearsAuthenticationFailure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginFeedbackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let vault = CredentialVault(read: { _ in "previous" }, write: { _ in })
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, apiClient: WeBeepAPIClient(session: session), credentialVault: vault)
        // A rejected replacement token leaves the existing account connected.
        await controller.completeLoginForTesting(callback("invalid"))
        #expect(controller.authenticationFeedback != nil)
        #expect(controller.hasStoredCredential)
        controller.setDisconnectedForTesting()
        #expect(controller.authenticationFeedback == nil)
    }

    @Test(arguments: ["validation", "storage"]) @MainActor
    func siteSelectionWaitsForAuthenticationToFinish(_ phase: String) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginFeedbackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let gate = LoginSuspension()
        let token = UUID().uuidString
        if phase == "validation" { LoginFeedbackProtocol.suspensions.withLock { $0[token] = gate } }
        defer { _ = LoginFeedbackProtocol.suspensions.withLock { $0.removeValue(forKey: token) } }
        let vault = CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { _ in
            gate.pause()
            throw CredentialStorageError.write
        })
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, apiClient: WeBeepAPIClient(session: session), credentialVault: vault)
        controller.setDisconnectedForTesting()
        await controller.settleEngineForTesting()
        let login = Task { await controller.completeLoginForTesting(callback(token)) }
        var started = gate.started.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(controller.isAuthenticating)
        #expect(controller.validateConnection() == nil)
        controller.selectUniversity(.unipd)
        #expect(controller.selectedSite == .polimi)
        controller.selectSite(MoodleSite.unipd[1])
        #expect(controller.selectedSite == .polimi)
        #expect(controller.apiHostForTesting == MoodleSite.polimi.serverPolicy.host)
        gate.open()
        await login.value
        #expect(!controller.isAuthenticating)
        #expect(!controller.hasStoredCredential)
        #expect(controller.authenticationFeedback != nil)
        controller.selectUniversity(.unipd)
        #expect(controller.selectedSite == MoodleSite.unipd[0])
        controller.selectSite(MoodleSite.unipd[1])
        #expect(controller.selectedSite == MoodleSite.unipd[1])
        #expect(controller.apiHostForTesting == MoodleSite.unipd[1].serverPolicy.host)
    }

    @Test(arguments: ["success", "invalid"]) @MainActor
    func verificationSerializesAccountActions(_ outcome: String) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginFeedbackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let gate = LoginSuspension(outcome: outcome)
        let token = UUID().uuidString
        LoginFeedbackProtocol.suspensions.withLock { $0[token] = gate }
        defer { _ = LoginFeedbackProtocol.suspensions.withLock { $0.removeValue(forKey: token) } }
        let vault = CredentialVault(read: { _ in token }, write: { _ in Issue.record("Verification must not replace the token") })
        let absentTokenRoot = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: absentTokenRoot) }
        #expect(!FileManager.default.fileExists(atPath: absentTokenRoot.path))
        var deletionAttempted = false
        let controller = WeBeepAuthenticationController(testRootURL: absentTokenRoot, apiClient: WeBeepAPIClient(session: session), credentialVault: vault, deleteCredential: {
            deletionAttempted = true
            throw CredentialStorageError.write
        })
        let verification = try #require(controller.validateConnection())
        var started = gate.started.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(controller.isVerifying)
        await controller.signOut()
        #expect(!deletionAttempted)
        #expect(controller.hasStoredCredential)
        controller.startLogin()
        #expect(!controller.isAuthenticating)
        #expect(controller.validateConnection() == nil)
        controller.selectUniversity(.unipd)
        controller.selectSite(MoodleSite.unipd[1])
        #expect(controller.selectedSite == .polimi)
        #expect(controller.apiHostForTesting == MoodleSite.polimi.serverPolicy.host)
        gate.open()
        await verification.value
        #expect(!controller.isVerifying)
        #expect(controller.hasStoredCredential)
        #expect(controller.accountState == (outcome == "success" ? .connected : .expired))
        #expect(controller.selectedSite == .polimi)
        // After the terminal result a disconnect reaches the injected deletion hook.
        await controller.signOut()
        #expect(deletionAttempted)
        #expect(controller.hasStoredCredential)
    }

    /// A successful sign-in invalidates SQL after earlier writes, before the held course refresh.
    @Test @MainActor func successfulLoginClearsPreparedStatementsAfterPendingScopeWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginFeedbackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let gate = LoginSuspension(outcome: "success", coursesOnly: true)
        defer { gate.open() }
        let token = UUID().uuidString
        LoginFeedbackProtocol.suspensions.withLock { $0[token] = gate }
        defer { _ = LoginFeedbackProtocol.suspensions.withLock { $0.removeValue(forKey: token) } }
        let vault = CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { _ in })
        let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, apiClient: WeBeepAPIClient(session: session), credentialVault: vault)
        controller.setDisconnectedForTesting()
        await controller.settleEngineForTesting()
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.yield() }
        let write = Task {
            for await _ in release.stream { break }
            try? await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
        }
        controller.setScopeWriteTaskForTesting(write)
        let login = Task { await controller.completeLoginForTesting(callback(token)) }
        var started = gate.started.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(controller.hasStoredCredential)
        #expect(await database.statementCacheCounters().cached > 0)
        release.continuation.yield()
        await controller.waitForScopeWritesForTesting()
        #expect(await database.statementCacheCounters().cached == 0)
        gate.open()
        await login.value
        #expect(try await database.scope(rootID: rootID, courseID: 1)?.enabled == true)
    }

    @Test @MainActor func successfulCallbackWaitsForSpawnedCourseRefresh() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginFeedbackProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let gate = LoginSuspension(outcome: "success", coursesOnly: true)
        let token = UUID().uuidString
        LoginFeedbackProtocol.suspensions.withLock { $0[token] = gate }
        defer { _ = LoginFeedbackProtocol.suspensions.withLock { $0.removeValue(forKey: token) } }
        let vault = CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { _ in })
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, apiClient: WeBeepAPIClient(session: session), credentialVault: vault)
        controller.setDisconnectedForTesting()
        var callbackFinished = false
        let login = Task {
            await controller.completeLoginForTesting(callback(token))
            callbackFinished = true
        }
        var started = gate.started.stream.makeAsyncIterator()
        _ = await started.next()
        // Drain ready main-actor continuations while the actual course request remains suspended.
        for _ in 0..<10 { await Task.yield() }
        #expect(controller.hasStoredCredential)
        #expect(controller.isLoadingCourses)
        #expect(!callbackFinished)
        gate.open()
        await login.value
        #expect(callbackFinished)
        #expect(!controller.isLoadingCourses)
        #expect(controller.courseLoadError == nil)
    }

    @Test @MainActor func browserPhaseBlocksSiteChangesUntilCallback() async throws {
        let vault = CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { _ in Issue.record("Malformed callback must not save a token") })
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, credentialVault: vault)
        controller.setDisconnectedForTesting()
        await controller.settleEngineForTesting()
        controller.startLogin()
        #expect(controller.isAuthenticating)
        controller.selectUniversity(.unipd)
        controller.selectSite(MoodleSite.unipd[1])
        #expect(controller.selectedSite == .polimi)
        #expect(controller.apiHostForTesting == MoodleSite.polimi.serverPolicy.host)
        #expect(controller.validateConnection() == nil)
        await controller.completeLoginForTesting(URL(string: "moodlemobile://invalid")!)
        #expect(!controller.isAuthenticating)
        #expect(controller.authenticationFeedback != nil)
        controller.selectUniversity(.unipd)
        #expect(controller.selectedSite == MoodleSite.unipd[0])
        controller.selectSite(MoodleSite.unipd[1])
        #expect(controller.selectedSite == MoodleSite.unipd[1])
    }

    private func callback(_ token: String) -> URL {
        let payload = Data("site:::\(token)".utf8).base64EncodedString()
        return URL(string: "moodlemobile://token=\(payload)")!
    }
}

private final class LoginTokenMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var saved: String? { lock.withLock { value } }
    func record(_ token: String) { lock.withLock { value = token } }
}

/// Holds a login at a chosen point until the test calls `open()`.
private final class LoginSuspension: @unchecked Sendable {
    let outcome: String
    let coursesOnly: Bool
    init(outcome: String = "network", coursesOnly: Bool = false) {
        self.outcome = outcome
        self.coursesOnly = coursesOnly
    }
    let started = AsyncStream<Void>.makeStream()
    private let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var isOpen = false
    private var held: [@Sendable () -> Void] = []

    /// Parks the calling thread: only for the credential vault's write, which runs on a
    /// cooperative-pool thread (`CredentialVault` is an actor and its write is synchronous, so
    /// this one can't be made non-blocking without changing that API). It parks one pool thread,
    /// never the URL loading thread. Never call it from `URLProtocol.startLoading` (see `hold(_:)`).
    func pause() {
        started.continuation.yield()
        release.wait()
    }

    /// Keeps `answer` until `open()` without blocking. Every custom `URLProtocol` in the process
    /// starts on one shared CFNetwork thread (`com.apple.CFNetwork.CustomProtocols`): a wait in
    /// `startLoading` stalls every other test's mocked request, and the 10 s course-picture request
    /// of `aCoursePictureArrivingAfterAnAccountChangeIsDropped` timed out on CI (a0c311b) while
    /// one of these logins waited for the busy main actor.
    func hold(_ answer: @escaping @Sendable () -> Void) {
        started.continuation.yield()
        let now = lock.withLock { () -> Bool in
            if isOpen { return true }
            held.append(answer)
            return false
        }
        if now { answer() }
    }

    /// Lets the held login go on, whichever way it was held.
    func open() {
        release.signal()
        let pending = lock.withLock { () -> [@Sendable () -> Void] in
            isOpen = true
            defer { held = [] }
            return held
        }
        pending.forEach { $0() }
    }
}

private final class LoginFeedbackProtocol: URLProtocol, @unchecked Sendable {
    static let suspensions = OSAllocatedUnfairLock(initialState: [String: LoginSuspension]())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        let token = body.split(separator: "&").first { $0.hasPrefix("wstoken=") }.map { String($0.dropFirst(8)) } ?? ""
        let suspension = Self.suspensions.withLock { $0[token] }
        if let suspension, !suspension.coursesOnly || body.contains("core_enrol_get_users_courses") {
            // Never wait here: `hold(_:)` explains why. The answer goes out when the test opens it.
            let this = self
            suspension.hold { this.answer(body: body, suspension: suspension, held: true) }
            return
        }
        answer(body: body, suspension: suspension, held: false)
    }

    /// The local Moodle's answer. `held` says this request was the one the suspension held: the
    /// "network" outcome fails only that request, so the other calls under `coursesOnly` still go through.
    private func answer(body: String, suspension: LoginSuspension?, held: Bool) {
        if held, suspension?.outcome == "network" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if body.contains("wstoken=network") {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        let json: String
        if body.contains("wstoken=invalid") || suspension?.outcome == "invalid" { json = #"{"exception":"invalidtoken","errorcode":"invalidtoken"}"# }
        else if body.contains("core_enrol_get_users_courses") { json = "[]" }
        else { json = #"{"userid":7,"siteurl":"https://webeep.polimi.it","functions":[{"name":"core_enrol_get_users_courses"},{"name":"core_course_get_contents"}]}"# }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
