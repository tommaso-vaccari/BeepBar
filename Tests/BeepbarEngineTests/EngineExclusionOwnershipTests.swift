import BeepbarCore
import Foundation
import Testing

@testable import BeepbarEngine

/// Files moved to the Trash from BeepBar stay excluded with their folder and its owner (#464, #581): no
/// account transition wipes them, another account never sees them, and the record 4.0.x keeps of the
/// accepted account is left alone. Real database, real sync.
@Suite(.timeLimit(.minutes(1)))
struct EngineExclusionOwnershipTests {
    private struct Setup {
        let real: RealRun
        /// The index of the excluded file, and of the one still synced.
        let excluded: Int, other: Int
        let remoteID: String
        let accepted: Data

        var h: RunHarness { real.harness }
        var acceptedFile: URL { h.install.root.appendingPathComponent("materials-accepted-account-v1.json") }

        /// Account 1 syncs two files and moves one to the Trash from BeepBar.
        static func make() async throws -> Setup {
            let real = try await RealRun.make(files: 2, withAccess: true)
            let h = real.harness
            let accepted = Data(#"{"version":1,"siteID":"\#(MoodleSite.site(id: nil).id)","accountID":1}"#.utf8)
            try accepted.write(to: h.install.root.appendingPathComponent("materials-accepted-account-v1.json"))
            await h.runToEnd(ends: 1)
            #expect(await h.run(.showMaterials(courseID: 1)) == .ok)
            await h.until { $0.materials.files[1] != nil && $0.materials.loadingCourseID == nil }
            let file = try #require(h.snapshot.materials.files[1]?.first { $0.path.hasSuffix("file0.txt") })
            #expect(await h.run(.changeMaterial(courseID: 1, id: file.id, .trash)) == .ok)
            await h.until { !$0.materials.isBusy && $0.materials.loadingCourseID == nil }
            #expect(real.contents(0) == nil)
            let setup = Setup(real: real, excluded: 0, other: 1, remoteID: file.id, accepted: accepted)
            #expect(try await setup.exclusions(h.install.rootID) == [file.id])
            return setup
        }

        func exclusions(_ root: UUID) async throws -> [String] {
            try await h.install.database.excludedItems(rootID: root).map(\.remoteID)
        }

        func signOut() async {
            #expect(h.engine.submit(.signOut) == .ok)
            await h.until { $0.account.state == .notConnected && !$0.sync.isActive }
        }

        func signIn(_ token: String, user: Int) async {
            h.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
            h.install.api.answer(token, userID: user, .success([remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")]))
            let epoch = h.snapshot.account.accountEpoch
            let callback = URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
            #expect(h.engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
            await h.until { $0.account.accountEpoch > epoch && $0.account.state == .connected && !$0.courses.isLoading }
            await h.engine.courseRuntime.rootTask?.value
            await h.engine.settleCourseListIO()
        }

        /// The next run downloads the other file's new version and nothing else.
        func runLeavesItExcluded(version: Int) async throws {
            await h.until { $0.root.state == .authorized && !$0.courses.isLoading && !$0.sync.isActive }
            real.upstream.set(other, RunUpstream.text(other, size: 8, version: version))
            let downloads = real.upstream.downloadCount
            let ends = h.snapshot.sync.recentRuns.count
            #expect(h.engine.submit(.startSync(.all)) == .ok)
            await h.until { $0.sync.recentRuns.count > ends && !$0.sync.isActive }
            #expect(real.upstream.downloadCount == downloads + 1)
            #expect(real.contents(other) == RunUpstream.text(other, size: 8, version: version))
            #expect(real.contents(excluded) == nil, "the excluded file was downloaded again")
            #expect(try await exclusions(h.install.rootID) == [remoteID])
        }
    }

    @Test func theySurviveSignOutAndTheSameAccountSigningBackIn() async throws {
        let s = try await Setup.make()
        defer { s.real.remove() }
        await s.signOut()
        #expect(try await s.exclusions(s.h.install.rootID) == [s.remoteID])
        await s.signIn("A2", user: 1)
        try await s.runLeavesItExcluded(version: 2)
        #expect(try Data(contentsOf: s.acceptedFile) == s.accepted)
    }

    @Test func theySurviveAChangeOfSiteAndTheReturn() async throws {
        let s = try await Setup.make()
        defer { s.real.remove() }
        await s.signOut()
        await s.h.run(.updateSettings([.moodleSite("unipd-stem")]))
        await s.signIn("U", user: 1)
        #expect(s.h.snapshot.root.state == .differentOwner)
        #expect(try await s.exclusions(s.h.install.rootID) == [s.remoteID])
        await s.signOut()
        await s.h.run(.updateSettings([.moodleSite(MoodleSite.site(id: nil).id)]))
        await s.signIn("A2", user: 1)
        // The change of site turned the courses off, not the exclusions: chosen again, over a confirmed list.
        #expect(try await s.exclusions(s.h.install.rootID) == [s.remoteID])
        #expect(await s.h.run(.refreshCourses) == .ok)
        await s.h.until { $0.courses.freshness == .current && !$0.courses.isLoading }
        #expect(await s.h.run(.setCourseEnabled(id: 1, enabled: true)) == .ok)
        await s.h.engine.awaitScopeWrites()
        try await s.runLeavesItExcluded(version: 2)
        #expect(try Data(contentsOf: s.acceptedFile) == s.accepted)
    }

    @Test func anotherAccountNeitherSeesThemNorBringsThemToItsOwnFolder() async throws {
        let s = try await Setup.make()
        defer { s.real.remove() }
        let own = FileManager.default.temporaryDirectory.appendingPathComponent("EngineExclusions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: own) }
        await s.signOut()
        await s.signIn("B", user: 2)
        #expect(s.h.snapshot.root.state == .differentOwner)
        await s.h.run(.showMaterials(courseID: 1))
        #expect(s.h.snapshot.materials.files.values.flatMap { $0 } == [])
        #expect(s.h.engine.submit(.startSync(.all)) == .state)
        #expect(try await s.exclusions(s.h.install.rootID) == [s.remoteID])

        await s.h.run(.setRoot(own.path))
        await s.h.engine.courseRuntime.rootTask?.value
        await s.h.until { $0.settings.rootPath == own.path && $0.root.state == .authorized }
        let ownID = try #require(s.h.snapshot.settings.rootID)
        #expect(ownID != s.h.install.rootID)
        #expect(try await s.exclusions(ownID).isEmpty)
        #expect(try await s.exclusions(s.h.install.rootID) == [s.remoteID])
        #expect(try Data(contentsOf: s.acceptedFile) == s.accepted)
    }
}
