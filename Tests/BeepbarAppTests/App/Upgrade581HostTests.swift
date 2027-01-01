import BeepbarCore
@testable import BeepbarEngine
import Foundation
import SQLite3
import Testing
@testable import BeepbarApp

/// «A sync folder belongs to one Moodle account» (#581) over a synthetic 4.0.2 installation, with the
/// Mac adapters, the real database and the real recovery: no real data, network or account. The engine's
/// own rules are in `EngineRootOwnershipTests`; here the stored bytes are what is compared.
@Suite(.timeLimit(.minutes(1))) @MainActor struct Upgrade581HostTests {
    private static let courseList = "Application Support/Beepbar/course-list.json"
    private static let tokenPath = "Application Support/Beepbar/credential.token"
    private static let oldFolder = "Appunti di Fisica"
    private static let newFolder = "Fisica appunti"
    private static var owner: String { "\(Upgrade402Fixture.rootID.uuidString)|\(Upgrade402Fixture.siteID)|\(Upgrade402Fixture.accountID)" }
    /// What validating the account may add to a 4.0.2 installation's preferences.
    static let newPreferences: Set<String> = [
        EngineSettings.Key.legacyRootRecord, EngineSettings.Key.verifiedIdentity,
        EngineSettings.Key.savedResultRoots, EngineSettings.Key.notificationQueue,
        // Whose the notifications of this stay are (#1046); removed at sign-out.
        NotificationOwnership.key,
    ]

    private static func register(userID: Int = Upgrade402Fixture.accountID) -> String {
        MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: userID)
    }

    /// One launch of the app over `install`.
    private func launch(_ install: Upgrade402Fixture) -> EngineHost {
        var dependencies = EngineHost.Dependencies(
            defaults: install.defaults, applicationSupport: install.base.appending(path: "Application Support", directoryHint: .isDirectory),
            credentialVault: CredentialVault(read: { _ in throw CredentialStorageError.absent }, write: { _ in }))
        dependencies.network = MacNetworkStatus(source: NetworkPathSource(monitor: { _ in {} }, current: { nil }))
        dependencies.power = MacPowerStatus(lowPowerMode: { false })
        dependencies.log = MacEngineLog { _, _ in }
        dependencies.apiClient = { _ in MoodleRecordingProtocol.makeClient() }
        dependencies.downloader = { _ in MoodleRecordingProtocol.makeDownloader() }
        return EngineHost(dependencies)
    }

    /// Everything a confirmed course list sets off: the folder's ownership and recovery, the scope writes,
    /// the saved list and the pending choices.
    private func refresh(_ host: EngineHost, sourceLocation: SourceLocation = #_sourceLocation) async {
        let status = await host.refreshCourses()
        #expect(status == .ok, sourceLocation: sourceLocation)
        await quiet(host)
        // Does nothing while no folder is authorized.
        await host.engine.restoreSyncResult()
        await host.settle()
    }

    private func quiet(_ host: EngineHost) async {
        await host.settle()
        await host.engine.courseRuntime.rootTask?.value
        await host.engine.awaitScopeWrites()
        await host.engine.settleCourseListIO()
        await host.settle()
    }

    private func signIn(_ host: EngineHost, token: String, sourceLocation: SourceLocation = #_sourceLocation) async {
        let signedIn = await host.signIn(callbackURL: moodleLoginCallback(token: token))
        #expect(signedIn, sourceLocation: sourceLocation)
        await quiet(host)
    }

    private func signOut(_ host: EngineHost, sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(host.submit(.signOut) == .ok, sourceLocation: sourceLocation)
        await quiet(host)
    }

    private func stop(_ host: EngineHost) async {
        host.stop()
        await host.shutdown?.value
    }

    /// A course rename that 4.0.2 journaled and did not finish: recovery has to move the folder.
    private func interruptRename(_ install: Upgrade402Fixture) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open_v2(install.databaseFile.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let sql = "INSERT INTO pending_scope_moves(id, root_id, course_id, old_folder, new_folder, phase) VALUES ('00000000-4020-4000-8000-000000000003', '\(Upgrade402Fixture.rootID.uuidString)', 2, '\(Self.oldFolder)', '\(Self.newFolder)', 'prepared')"
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }

    /// The files of the sync folder, keyed as `Contents.files` keys them.
    private func syncFiles(_ contents: Upgrade402Fixture.Contents) -> [String: String] {
        contents.files.filter { $0.key.hasPrefix("Materiali/") }
    }

    private func renamed(_ files: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: files.map { path, value in
            (path.replacingOccurrences(of: "Materiali/\(Self.oldFolder)/", with: "Materiali/\(Self.newFolder)/"), value)
        })
    }

    /// Every file 4.0.2 left, byte for byte, except the saved course list, which a refresh rewrites.
    private func expectSameFiles(
        _ after: Upgrade402Fixture.Contents, as before: Upgrade402Fixture.Contents, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(after.files.filter { $0.key != Self.courseList } == before.files.filter { $0.key != Self.courseList }, sourceLocation: sourceLocation)
    }

    private func expectSamePreferences(
        _ after: Upgrade402Fixture.Contents, as before: Upgrade402Fixture.Contents, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        for (key, value) in before.preferences {
            #expect(after.preferences[key] == value, "\(key)", sourceLocation: sourceLocation)
        }
        let added = Set(after.preferences.keys).subtracting(before.preferences.keys)
        #expect(added.isSubset(of: Self.newPreferences), "\(added.sorted())", sourceLocation: sourceLocation)
    }

    // MARK: Signed in

    @Test func aSignedInUpgradeBindsTheFolderWithoutAskingAndKeepsEverything() async throws {
        let token = Self.register()
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        let before = try install.contents()
        let host = launch(install)

        await refresh(host)

        #expect(host.viewState.rootAuthorization == .authorized)
        // Asked once a launch, also with an id already known: the account's name is not stored.
        #expect(host.engine.snapshot().account.validatedUserID == Upgrade402Fixture.accountID)
        #expect(host.viewState.userID == Upgrade402Fixture.accountID)
        #expect(host.engine.snapshot().root.confirmation == nil)
        #expect(host.engine.snapshot().choices.items.count == 1)
        var expected = before.afterOpening.rows
        expected["root_owners"] = [Self.owner]
        let after = try install.contents()
        #expect(after.rows == expected)
        #expect(after.schema == before.afterOpening.schema)
        expectSameFiles(after, as: before)
        expectSamePreferences(after, as: before)
        await stop(host)
    }

    @Test func aSignedInUpgradeFinishesAnInterruptedRename() async throws {
        let token = Self.register()
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        try interruptRename(install)
        let before = try install.contents()
        let host = launch(install)

        await refresh(host)

        #expect(host.viewState.rootAuthorization == .authorized)
        let after = try install.contents()
        #expect(syncFiles(after) == renamed(syncFiles(before)))
        #expect(after.rows["pending_scope_moves"] == [])
        #expect(after.rows["items"]?.contains { $0.contains("\(Self.newFolder)/Materiali/Lezioni/esercizi.txt") } == true)
        #expect(after.rows["conflicts"] == before.rows["conflicts"])
        #expect(after.rows["excluded_items"] == before.rows["excluded_items"])
        #expect(after.rows["module_path_overrides"] == before.rows["module_path_overrides"])
        await stop(host)
    }

    // MARK: Signed out

    @Test func aSignedOutUpgradeAsksAndKeepsTheFilesWhenConfirmed() async throws {
        let token = Self.register()
        let install = try Upgrade402Fixture.make(.signedOut, token: token)
        defer { install.remove() }
        let before = try install.contents()

        // Not answering changes nothing, and the next launch asks again.
        let first = launch(install)
        await signIn(first, token: token)
        await refresh(first)
        #expect(first.viewState.rootAuthorization == .needsConfirmation(.unownedRecords))
        #expect(first.engine.snapshot().root.confirmation != nil)
        #expect(first.submit(.startSync(.all)) == .state)
        await stop(first)

        let declined = try install.contents()
        #expect(declined.rows == before.afterOpening.rows)
        #expect(syncFiles(declined) == syncFiles(before))

        let second = launch(install)
        await refresh(second)
        let confirmation = try #require(second.engine.snapshot().root.confirmation)
        #expect(second.submit(.confirmRootOwnership(confirmation)) == .ok)
        await quiet(second)

        #expect(second.viewState.rootAuthorization == .authorized)
        var expected = before.afterOpening.rows
        expected["root_owners"] = [Self.owner]
        let confirmed = try install.contents()
        #expect(confirmed.rows == expected)
        #expect(syncFiles(confirmed) == syncFiles(before))
        await stop(second)
    }

    // MARK: Another account

    @Test func anotherAccountIsRefusedAndTheOwnerGetsTheFolderBack() async throws {
        let token = Self.register()
        let other = Self.register(userID: Upgrade402Fixture.accountID + 1)
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }

        let first = launch(install)
        await refresh(first)
        #expect(first.viewState.rootAuthorization == .authorized)
        let choice = try #require(first.engine.snapshot().choices.items.first)
        await signOut(first)
        await stop(first)

        // Pending recovery work that only the owner may carry out.
        try interruptRename(install)
        let owned = try install.contents()
        #expect(owned.rows["root_owners"] == [Self.owner])

        let second = launch(install)
        await signIn(second, token: other)
        await refresh(second)

        #expect(second.viewState.rootAuthorization == .differentOwner)
        #expect(second.engine.snapshot().root.confirmation == nil)
        #expect(second.engine.snapshot().choices.items.isEmpty)
        #expect(second.submit(.resolveChoice(choiceID: choice.id, option: 0)) != .ok)
        #expect(second.submit(.startSync(.all)) == .state)
        #expect(second.submit(.retryRecovery) == .state)
        await quiet(second)
        let refused = try install.contents()
        #expect(refused.rows == owned.rows)
        #expect(syncFiles(refused) == syncFiles(owned))

        await signOut(second)
        await signIn(second, token: token)
        await refresh(second)

        #expect(second.viewState.rootAuthorization == .authorized)
        #expect(second.engine.snapshot().choices.items.map(\.id) == [choice.id])
        let returned = try install.contents()
        #expect(returned.rows["root_owners"] == [Self.owner])
        #expect(returned.rows["pending_scope_moves"] == [])
        #expect(syncFiles(returned) == renamed(syncFiles(owned)))
        await stop(second)
    }

    // MARK: Contradicting evidence

    @Test func aPriorAccountRecordOfSomeoneElseRefusesTheUpgrade() async throws {
        let token = Self.register()
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        try Data(#"{"accountID":\#(Upgrade402Fixture.accountID + 92),"siteID":"\#(Upgrade402Fixture.siteID)","version":1}"#.utf8)
            .write(to: install.accountFile)
        let before = try install.contents()
        let host = launch(install)

        await refresh(host)

        #expect(host.viewState.rootAuthorization == .conflictingEvidence)
        #expect(host.engine.snapshot().root.confirmation == nil)
        #expect(host.engine.snapshot().choices.items.isEmpty)
        #expect(host.submit(.startSync(.all)) == .state)
        let after = try install.contents()
        #expect(after.rows == before.afterOpening.rows)
        #expect(syncFiles(after) == syncFiles(before))
        await stop(host)
    }

    // MARK: Downgrade

    /// What 4.0.2 reads back after this version ran: the same keys and token, its schema plus one
    /// table it never looks at, and a saved course list in its format.
    @Test func goingBackToThePreviousVersionFindsItsData() async throws {
        let token = Self.register()
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        let before = try install.contents()
        let host = launch(install)
        await refresh(host)
        #expect(host.viewState.rootAuthorization == .authorized)
        await stop(host)

        let after = try install.contents()
        expectSamePreferences(after, as: before)
        #expect(after.files[Self.tokenPath] == before.files[Self.tokenPath])
        #expect(before.schema.isSubset(of: after.schema))
        #expect(after.schema == before.afterOpening.schema)
        #expect(after.rows["schema_migrations"] == before.rows["schema_migrations"])
        let list = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: install.courseListFile)) as? [String: Any])
        #expect(list["version"] as? Int == 1)
        #expect(list["savedAt"] is NSNumber)
        let identity = try #require(list["identity"] as? [String: String])
        #expect(Set(identity.keys) == ["credential", "rootID", "siteID"])
        #expect(identity["rootID"] == Upgrade402Fixture.rootID.uuidString)
        #expect(identity["siteID"] == Upgrade402Fixture.siteID)
        let courses = try #require(list["courses"] as? [[String: Any]])
        #expect(courses.compactMap { $0["id"] as? Int }.sorted() == Upgrade402Fixture.courses.map { Int($0.id) })
    }
}
