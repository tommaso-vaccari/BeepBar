import BeepbarCore
import BeepbarEngine
import Foundation
import os
import Testing
@testable import BeepbarApp

/// Signing in again and changing university, over the controller and the engine it holds (#464).
/// Hosts no window.
@Suite(.timeLimit(.minutes(1))) @MainActor struct AccountSwitchTests {
    private static let siteKey = "io.github.tvaccari.beepbar.moodle-site.v1"

    private struct Folder {
        let url: URL
        let rootID = UUID()
        let database: SyncDatabase

        static func make() async throws -> Folder {
            let url = FileManager.default.temporaryDirectory.appending(path: "account-switch-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let folder = Folder(url: url, database: try SyncDatabase(url: url.appending(path: ".state.sqlite")))
            try await folder.database.registerRoot(id: folder.rootID, canonicalPath: url.path)
            try await folder.database.upsertScope(SyncScope(rootID: folder.rootID, courseID: 1, displayName: "Polimi course", localFolder: "Polimi course", enabled: true))
            return folder
        }

        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    /// After a relaunch with an expired sign-in the controller knows no account: the validation
    /// recorded on disk says whose the saved result is.
    @Test(arguments: [(7, true), (8, false)])
    func signingInAfterARelaunchKeepsOnlyTheSameAccountsSavedResult(user: Int, kept: Bool) async throws {
        let folder = try await Folder.make()
        defer { folder.remove() }
        let old = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let new = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: user)
        let stored = OSAllocatedUnfairLock(initialState: old)
        let vault = CredentialVault(read: { _ in stored.withLock { $0 } }, write: { token in stored.withLock { $0 = token } })
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        defaults.set(folder.rootID.uuidString, forKey: "io.github.tvaccari.beepbar.root-id.v1")
        let site = MoodleSite.site(id: nil).id
        defaults.set(try JSONSerialization.data(withJSONObject: [
            "version": 1, "siteID": site, "userID": 7,
            "fingerprint": CourseListSnapshot.credentialFingerprint(token: old, siteID: site),
        ] as [String: Any]), forKey: "io.github.tvaccari.beepbar.verified-identity.v1")
        let key = "io.github.tvaccari.beepbar.last-successful-summary.v1." + folder.rootID.uuidString
        defaults.set(Data([1, 2, 3]), forKey: key)
        let controller = WeBeepAuthenticationController(testRootURL: folder.url, rootID: folder.rootID, apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault, defaults: defaults)
        await controller.completeLoginForTesting(moodleLoginCallback(token: new))
        await controller.settleEngineForTesting()
        #expect((defaults.data(forKey: key) != nil) == kept)
    }

    /// A launch with blocked recovery: the controller shows no account while the engine holds one.
    @Test func aSiteChangeTheEngineWouldRefuseChangesNothing() async throws {
        let folder = try await Folder.make()
        defer { folder.remove() }
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        let controller = WeBeepAuthenticationController(testRootURL: folder.url, database: folder.database, rootID: folder.rootID, defaults: defaults)
        controller.clearStoredCredentialForPreview()
        controller.selectUniversity(.unipd)
        controller.selectSite(MoodleSite.unipd[0])
        await controller.waitForScopeWritesForTesting()
        #expect(controller.selectedSite == .polimi)
        #expect(controller.enabledCourseIDs == [1])
        #expect(defaults.string(forKey: Self.siteKey) == nil)
        #expect(try await folder.database.scope(rootID: folder.rootID, courseID: 1)?.enabled == true)
    }

    /// Course ids are unique within one university only: after a change, the new one's course 1 must
    /// not be synced into the old one's folder. The exclusions stay.
    @Test func changingUniversityTurnsTheCoursesOffAndKeepsTheExclusions() async throws {
        let folder = try await Folder.make()
        defer { folder.remove() }
        try await folder.database.beginExclusion(rootID: folder.rootID, ExcludedItem(remoteID: "excluded", courseID: 1, moduleID: 10,
            relativePath: try RelativePath("Polimi course/excluded.pdf"), baseSHA256: "base", remoteRevision: "v1", placement: nil,
            userPlacement: nil, localSHA256: "base", isLocallyModified: false, identity: DirectoryIdentity(device: 1, inode: 2),
            trashLocation: nil, latestRemoteRevision: "v1", remoteUpdatedAt: nil, notifiedRevision: nil, excludedAt: Date(), phase: .trashing))
        try await folder.database.completeExclusion(rootID: folder.rootID, remoteID: "excluded", at: nil, trashLocation: nil)
        // Only a folder of the university being left is written to.
        let owner = try #require(SyncRootOwner(siteID: MoodleSite.site(id: nil).id, userID: 7))
        _ = try await folder.database.bindRoot(id: folder.rootID, owner: owner)
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        let before = WeBeepAuthenticationController(testRootURL: folder.url, database: folder.database, rootID: folder.rootID, defaults: defaults)
        before.setDisconnectedForTesting()
        await before.settleEngineForTesting()
        before.selectSite(MoodleSite.unipd[0])
        #expect(before.selectedSite == MoodleSite.unipd[0])
        await before.waitForSiteChangeForTesting()
        // Before the second controller exists: it shares the database and must not race this write.
        #expect(try await folder.database.scope(rootID: folder.rootID, courseID: 1)?.enabled == false)

        let token = MoodleRecordingProtocol.register(courses: [(1, "Unipd course")], files: [1: ["unipd.pdf"]], userID: 9)
        let vault = CredentialVault(read: { _ in token }, write: { _ in })
        let after = WeBeepAuthenticationController(testRootURL: folder.url, database: folder.database, rootID: folder.rootID, apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(), credentialVault: vault, defaults: defaults, site: MoodleSite.unipd[0])
        await after.runAutomaticSyncForTesting()

        #expect(try await folder.database.scope(rootID: folder.rootID, courseID: 1)?.enabled == false)
        #expect((try? FileManager.default.subpathsOfDirectory(atPath: folder.url.appending(path: "Polimi course").path)) ?? [] == [])
        #expect(try await folder.database.excludedItems(rootID: folder.rootID).map(\.remoteID) == ["excluded"])
    }

    /// The engine takes a new sign-in before the controller does: a request with the old token that
    /// fails in between says nothing about it.
    @Test func aLateRejectionOfTheOldTokenDoesNotExpireTheNewSignIn() async throws {
        let folder = try await Folder.make()
        defer { folder.remove() }
        let old = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let new = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let stored = OSAllocatedUnfairLock(initialState: old)
        let vault = CredentialVault(read: { _ in stored.withLock { $0 } }, write: { token in stored.withLock { $0 = token } })
        let defaults = WeBeepAuthenticationController.throwawayDefaults()
        let controller = WeBeepAuthenticationController(testRootURL: folder.url, database: folder.database, rootID: folder.rootID, apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault, defaults: defaults)
        MoodleRecordingProtocol.holdCourseLists(token: old)
        controller.loadCourses()
        let load = try #require(controller.courseLoadTaskForTesting)
        await MoodleRecordingProtocol.waitUntilCourseListHeld(token: old)
        #expect(await controller.signInEngineOnlyForTesting(moodleLoginCallback(token: new)))
        MoodleRecordingProtocol.reject(token: old)
        MoodleRecordingProtocol.releaseCourseLists(token: old)
        await load.value
        await controller.settleEngineForTesting()
        #expect(controller.accountState == .connected)
        #expect(controller.isEngineConnectedForTesting)
    }

    /// The same for a stored sign-in found unreadable by a request that started before the new one.
    @Test func aLateStorageFailureDoesNotSignTheNewSignInOut() async throws {
        let folder = try await Folder.make()
        defer { folder.remove() }
        let old = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let new = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let stored = OSAllocatedUnfairLock(initialState: old)
        let vault = CredentialVault(read: { _ in stored.withLock { $0 } }, write: { token in stored.withLock { $0 = token } })
        let controller = WeBeepAuthenticationController(testRootURL: folder.url, database: folder.database, rootID: folder.rootID, apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault, defaults: WeBeepAuthenticationController.throwawayDefaults())
        let account = controller.engineAccountEpochForTesting
        #expect(await controller.signInEngineOnlyForTesting(moodleLoginCallback(token: new)))
        await controller.handleCredentialStorageErrorForTesting(.corrupt, account: account)
        #expect(controller.hasStoredCredential)
        #expect(controller.accountState == .connected)
        #expect(controller.isEngineConnectedForTesting)
    }
}
