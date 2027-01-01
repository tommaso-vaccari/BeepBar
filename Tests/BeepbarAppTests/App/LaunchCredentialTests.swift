import BeepbarEngine
import Foundation
import os
import Testing
@testable import BeepbarCore
@testable import BeepbarApp

/// The app's launch (`AppLaunch`) over a signed-in 4.0.2 installation (`Upgrade402Fixture`), with
/// the stored credential present, gone and unreadable (#464). What stays and what goes is 4.0.2's
/// `applyBootstrap`; where the folder ownership contract (#581) differs, the contract wins: the
/// exclusions are never deleted and a result shows only once the account is confirmed.
@MainActor struct LaunchCredentialTests {
    @Test func aPresentCredentialBringsBackTheAccountAndOnlyBindsTheFolder() async throws {
        let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
        defer { MoodleRecordingProtocol.revoke(token: token) }
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        // Where the test controller looks for the account record; see `Upgrade402OpenTests`.
        let testAccountFolder = install.syncFolder.appending(path: ".beepbar/materials-account-identity")
        try FileManager.default.createDirectory(at: testAccountFolder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: install.accountFile, to: testAccountFolder.appending(path: install.accountFile.lastPathComponent))
        let before = try install.contents()

        let controller = try await launch(install) { token }
        #expect(controller.hasStoredCredential)
        #expect(controller.accountState == .connected)
        #expect(offersSignOut(controller))
        await controller.refreshOnWindowOpen().value
        await settle(controller)

        #expect(controller.lastSyncSummary?.added == 2)
        #expect(controller.courses.map(\.id).sorted() == [1, 2, 3])
        #expect(controller.courseFolders == Upgrade402Fixture.folders)
        #expect(controller.enabledCourseIDs == Upgrade402Fixture.enabledCourseIDs)
        var expected = before.afterOpening
        expected.rows["root_owners"] = [
            "\(Upgrade402Fixture.rootID.uuidString)|\(Upgrade402Fixture.siteID)|\(Upgrade402Fixture.accountID)",
        ]
        try expect(install, holds: expected)
    }

    @Test func anExpiredCredentialAsksForTheSignInAndKeepsEverything() async throws {
        let install = try Upgrade402Fixture.make(.expiredCredential)
        defer { install.remove() }
        let before = try install.contents()
        let token = install.token

        let controller = try await launch(install) { token }

        #expect(controller.hasStoredCredential)
        #expect(controller.accountState == .expired)
        #expect(controller.syncState == .failed(.authenticationExpired))
        #expect(offersSignOut(controller))
        try expect(install, holds: before.afterOpening)
    }

    /// No credential, or one that cannot be decoded: the account is gone, with its saved list and
    /// results. Folders, selection, files and exclusions stay.
    @Test(arguments: [CredentialStorageError.absent, .corrupt])
    func aCredentialThatIsGoneRetiresTheAccountAndKeepsTheExclusions(_ error: CredentialStorageError) async throws {
        let install = try Upgrade402Fixture.make(.signedIn)
        defer { install.remove() }
        let before = try install.contents()

        let controller = try await launch(install) { throw error }

        #expect(!controller.hasStoredCredential)
        #expect(controller.accountState == .notConnected)
        #expect(controller.syncState == .loginRequired)
        #expect(!offersSignOut(controller))
        expectNoAccountOnScreen(controller)

        var expected = before.afterOpening
        let list = String(install.courseListFile.path.dropFirst(install.base.path.count + 1))
        #expect(expected.files.removeValue(forKey: list) != nil)
        #expect(expected.preferences.removeValue(forKey: install.summaryKey) != nil)
        #expect(expected.preferences.removeValue(forKey: install.reconciliationKey) != nil)
        #expect(expected.rows["excluded_items"]?.count == 1)
        try expect(install, holds: expected)
    }

    /// The credential may still be there: nothing of the account is thrown away.
    @Test func anUnreadableCredentialReportsItAndKeepsEverything() async throws {
        let install = try Upgrade402Fixture.make(.signedIn)
        defer { install.remove() }
        let before = try install.contents()

        let controller = try await launch(install) { throw CredentialStorageError.write }

        #expect(!controller.hasStoredCredential)
        #expect(controller.accountState == .notConnected)
        #expect(controller.syncState == .failed(.credentialUnavailable))
        #expect(offersSignOut(controller))
        #expect(AccountPresentation.showsSignIn(accountState: controller.accountState))
        #expect(controller.menuPanelInputs().menuAction == .retryCredentialStorage)
        expectNoAccountOnScreen(controller)
        try expect(install, holds: before.afterOpening)
    }

    @Test func retryBringsBackTheAccountOnceTheCredentialIsReadable() async throws {
        let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
        defer { MoodleRecordingProtocol.revoke(token: token) }
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        let readable = OSAllocatedUnfairLock(initialState: false)
        let controller = try await launch(install) {
            guard readable.withLock({ $0 }) else { throw CredentialStorageError.write }
            return token
        }

        await controller.validateConnection()?.value
        #expect(controller.syncState == .failed(.credentialUnavailable))

        readable.withLock { $0 = true }
        await controller.validateConnection()?.value
        await settle(controller)

        #expect(controller.hasStoredCredential)
        #expect(controller.accountState == .connected)
        #expect(controller.syncState != .failed(.credentialUnavailable))
        #expect(!controller.credentialUnreadable)
        #expect(controller.courses.map(\.id).sorted() == [1, 2, 3])
    }

    @Test func offlineARetryWithAnExpiredSignInShowsTheSavedList() async throws {
        let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
        defer { MoodleRecordingProtocol.revoke(token: token) }
        MoodleRecordingProtocol.setOffline(token: token, true)
        let install = try Upgrade402Fixture.make(.expiredCredential, token: token)
        defer { install.remove() }
        let readable = OSAllocatedUnfairLock(initialState: false)
        let controller = try await launch(install) {
            guard readable.withLock({ $0 }) else { throw CredentialStorageError.write }
            return token
        }

        await controller.refreshOnWindowOpen(refreshPendingChoices: false).value
        readable.withLock { $0 = true }
        await controller.validateConnection()?.value
        await settle(controller)

        #expect(controller.hasStoredCredential)
        #expect(controller.accountState == .expired)
        #expect(controller.courses.map(\.id).sorted() == [1, 2, 3])
        if case .saved = controller.courseListFreshness {} else { Issue.record("expected the saved list: \(controller.courseListFreshness)") }
    }

    /// Signing out is the way out of a credential that never becomes readable (#857): it is deleted
    /// without being read, and only the account goes.
    @Test func signingOutDeletesACredentialThatCannotBeRead() async throws {
        let install = try Upgrade402Fixture.make(.signedIn)
        defer { install.remove() }
        let before = try install.contents()
        let deletions = OSAllocatedUnfairLock(initialState: 0)
        let controller = try await launch(install, delete: { deletions.withLock { $0 += 1 } }) { throw CredentialStorageError.write }
        #expect(deletions.withLock { $0 } == 0)

        await controller.signOut()
        await settle(controller)

        #expect(deletions.withLock { $0 } == 1)
        #expect(controller.accountState == .notConnected)
        #expect(controller.syncState == .loginRequired)
        #expect(controller.menuPanelInputs().menuAction == .signIn)
        #expect(!offersSignOut(controller))
        let after = try install.contents()
        let list = String(install.courseListFile.path.dropFirst(install.base.path.count + 1))
        #expect(after.files.filter { $0.key != list } == before.files.filter { $0.key != list })
        #expect(after.rows == before.afterOpening.rows)

        let other = try #require(MoodleSite.all.first { $0.id != Upgrade402Fixture.siteID })
        controller.selectSite(other)
        #expect(controller.selectedSite == other)
    }

    /// The account reads "not connected" before and after, so only the unreadable credential tells
    /// that nothing was deleted.
    @Test func aFailedDeletionOfAnUnreadableCredentialSaysSoAndKeepsTheWayOut() async throws {
        let install = try Upgrade402Fixture.make(.signedIn)
        defer { install.remove() }
        let before = try install.contents()
        let deletions = OSAllocatedUnfairLock(initialState: 0)
        let controller = try await launch(install, delete: {
            deletions.withLock { $0 += 1 }
            throw CredentialStorageError.write
        }) { throw CredentialStorageError.write }

        for attempt in 1...2 {
            await controller.signOut()
            await settle(controller)
            #expect(deletions.withLock { $0 } == attempt)
            #expect(controller.syncState == .failed(.local(BilingualText("Impossibile eliminare il token salvato. Riprova a disconnetterti.", "Couldn't remove the stored token. Try disconnecting again."))))
            #expect(controller.menuPanelInputs().menuAction == .retryCredentialStorage)
            #expect(offersSignOut(controller))
        }
        try expect(install, holds: before.afterOpening)
    }

    /// What Settings and the account menu ask.
    /// «Verifica» must not replace the last sync's result: it published `.readyUnchecked` and the new
    /// files disappeared until the next sync; offline it put an error in the icon (#918, step 1).
    @Test(arguments: [false, true]) func aCheckKeepsTheLastSyncResult(offline: Bool) async throws {
        let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
        defer { MoodleRecordingProtocol.revoke(token: token) }
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        let controller = try await launch(install) { token }
        await controller.refreshOnWindowOpen().value
        await settle(controller)
        let summary = try #require(controller.lastSyncSummary)
        let state = controller.syncState

        MoodleRecordingProtocol.setOffline(token: token, offline)
        await controller.validateConnection()?.value
        await settle(controller)

        #expect(controller.lastSyncSummary == summary)
        #expect(controller.syncState == state)
        #expect((controller.verificationMessage != nil) == offline)

        // An error of the app is shown over the result without hiding it.
        controller.publishSyncState(.failed(.local(WeBeepAuthenticationController.busyFolderMessage)))
        #expect(controller.lastSyncSummary == summary)
        controller.followEngine()
        #expect(controller.syncState == state)

        // A file's warning belongs to the result on screen: it stays with the same one and goes with another.
        controller.activityItemProblems = ["file": .unavailable]
        controller.followEngine()
        #expect(!controller.activityItemProblems.isEmpty)

        // The next sync takes an error of the app off the screen (#918, step 1).
        MoodleRecordingProtocol.setOffline(token: token, false)
        controller.publishSyncState(.failed(.local(WeBeepAuthenticationController.busyFolderMessage)))
        await controller.runAutomaticSyncForTesting()
        await controller.waitForSyncForTesting()
        await settle(controller)
        if case .failed(let failure) = controller.syncState { Issue.record("the app's error survived a sync: \(failure)") }

        controller.followEngine(.readyUnchecked)
        #expect(controller.activityItemProblems.isEmpty)

        // Nothing said about one account's check reaches the next one.
        MoodleRecordingProtocol.setOffline(token: token, true)
        await controller.validateConnection()?.value
        await settle(controller)
        #expect(controller.verificationMessage != nil)
        await controller.signOut()
        await settle(controller)
        #expect(controller.verificationMessage == nil)
        if case .failed(let failure) = controller.syncState { Issue.record("an error survived the sign-out: \(failure)") }
    }

    /// A sign-in that comes back while folders are moving ends, and says why (A09-F02).
    @Test func aSignInDuringAFolderMoveDoesNotStayOpen() async throws {
        let token = MoodleRecordingProtocol.register(courses: Upgrade402Fixture.courses, userID: Upgrade402Fixture.accountID)
        defer { MoodleRecordingProtocol.revoke(token: token) }
        let install = try Upgrade402Fixture.make(.signedIn, token: token)
        defer { install.remove() }
        let controller = try await launch(install) { token }
        controller.isAuthenticating = true
        controller.setFoldersMovingForTesting(true)

        _ = controller.completeLogin(.failure(.cancelled))

        #expect(!controller.isAuthenticating)
        #expect(controller.authenticationFeedback == WeBeepAuthenticationController.busyFolderMessage)
    }

    private func offersSignOut(_ controller: WeBeepAuthenticationController) -> Bool {
        AccountPresentation.showsSignOut(hasStoredCredential: controller.hasStoredCredential, credentialUnreadable: controller.credentialUnreadable)
    }

    /// Nothing of an account reaches the window or the menu, its recordings included.
    private func expectNoAccountOnScreen(_ controller: WeBeepAuthenticationController, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(controller.siteInfo == nil, sourceLocation: sourceLocation)
        #expect(controller.courses.isEmpty, sourceLocation: sourceLocation)
        #expect(controller.courseListFreshness == .unknown, sourceLocation: sourceLocation)
        #expect(controller.lastSyncSummary == nil, sourceLocation: sourceLocation)
        #expect(controller.menuBarSnapshot.recordingLines.isEmpty, sourceLocation: sourceLocation)
    }

    /// The install holds `expected`, the engine's own preference keys aside.
    private func expect(
        _ install: Upgrade402Fixture, holds expected: Upgrade402Fixture.Contents, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        var contents = try install.contents()
        let added = Set(contents.preferences.keys).subtracting(expected.preferences.keys)
        for key in added.intersection(Upgrade581HostTests.newPreferences) { contents.preferences[key] = nil }
        #expect(contents == expected, sourceLocation: sourceLocation)
    }

    /// The app's launch over the install, run to its end, with `credential` as the vault's read.
    private func launch(
        _ install: Upgrade402Fixture, delete: @escaping () throws -> Void = {},
        credential: @escaping @Sendable () throws -> String
    ) async throws -> WeBeepAuthenticationController {
        let support = install.support
        // One handle for the engine and the app's launch, as the app shares it.
        let database = try SyncDatabase(url: install.databaseFile)
        let controller = WeBeepAuthenticationController(
            testRootURL: install.syncFolder, database: database, rootID: Upgrade402Fixture.rootID,
            apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(),
            credentialVault: CredentialVault(read: { _ in try credential() }, write: { _ in }),
            deleteCredential: delete, defaults: install.defaults,
            courseListStore: CourseListSnapshotStore { support },
            launchDatabase: { database }
        )
        await controller.waitForBootstrap()
        await settle(controller)
        return controller
    }

    private func settle(_ controller: WeBeepAuthenticationController) async {
        await controller.settleCoursesForTesting()
        await controller.waitForCourseListWriteForTesting()
        await controller.waitForScopeWritesForTesting()
    }
}
