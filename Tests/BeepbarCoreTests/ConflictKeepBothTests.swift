import Foundation
import Testing
@testable import BeepbarCore

struct ConflictKeepBothTests {
    private struct Crash: Error {}

    @Test func savesMoodlesVersionNextToTheUntouchedFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let before = try await fixture.store.regularFileIdentity(fixture.path)

        #expect(try await fixture.keepBoth() == .kept(copies: [try RelativePath("Course/notes (1).txt")]))

        #expect(fixture.contents("notes.txt") == "local")
        #expect(try await fixture.store.regularFileIdentity(fixture.path) == before)
        #expect(fixture.contents("notes (1).txt") == "remote")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        let baseline = try #require(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file"))
        #expect(baseline.relativePath == fixture.path)
        #expect(baseline.sha256 == fixture.conflict.remoteSHA256)
        #expect(baseline.remoteRevision == "2")
        #expect(try await fixture.store.conflictArtifact(at: fixture.conflict.incomingPath) == nil)

        #expect(try await fixture.keepBoth() == .notOpen)
        #expect(fixture.names() == ["notes (1).txt", "notes.txt"])
    }

    @Test(arguments: KeepBothStep.allCases)
    func anInterruptionLeavesTheFileIntactAndARepeatFinishes(_ step: KeepBothStep) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let interrupted = fixture.resolver { reached in if reached == step { throw Crash() } }

        await #expect(throws: Crash.self) { _ = try await fixture.keepBoth(interrupted) }

        #expect(fixture.contents("notes.txt") == "local")
        #expect(fixture.names() == (step == .staged ? ["notes.txt"] : ["notes (1).txt", "notes.txt"]))
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty == (step == .resolved))

        let report = try await RecoveryCoordinator(rootID: fixture.rootID, database: fixture.database, fileStore: fixture.store).recover()
        #expect(report.unresolved.isEmpty)
        #expect(try fixture.stages().isEmpty)

        let repeated = try await fixture.keepBoth()
        #expect(repeated == (step == .resolved ? .notOpen : .kept(copies: [try RelativePath("Course/notes (1).txt")])))
        #expect(fixture.names() == ["notes (1).txt", "notes.txt"])
        #expect(fixture.contents("notes.txt") == "local")
        #expect(fixture.contents("notes (1).txt") == "remote")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")?.sha256 == fixture.conflict.remoteSHA256)
    }

    @Test func neverTakesANameInUseOrTracked() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try fixture.write("mine", to: "NOTES (1).TXT")
        try FileManager.default.createDirectory(at: fixture.url("notes (2).txt"), withIntermediateDirectories: false)
        // Tracked, but missing from disk: the next sync downloads it there again.
        try await fixture.database.upsertBaseline(rootID: fixture.rootID, baseline: Baseline(remoteID: "other", relativePath: RelativePath("Course/notes (3).txt"), sha256: "x", remoteRevision: "1"))

        #expect(try await fixture.keepBoth() == .kept(copies: [try RelativePath("Course/notes (4).txt")]))

        #expect(fixture.contents("NOTES (1).TXT") == "mine")
        #expect(fixture.contents("notes (4).txt") == "remote")
        #expect(fixture.contents("notes (3).txt") == nil)
    }

    @Test func shortensANameThatTheNumberWouldMakeTooLong() throws {
        let long = String(repeating: "è", count: 125) + ".pdf"
        let copy = try ConflictResolver.copyPath(for: RelativePath("Course/\(long)"), suffix: 12)
        let name = try #require(copy.components.last)
        #expect(name.utf8.count <= 255)
        #expect(name.hasSuffix(" (12).pdf"))
    }

    @Test func refusesWhenTheFileChangedSinceItWasRead() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try fixture.write("local again", to: "notes.txt")

        #expect(try await fixture.keepBoth() == .localChanged())

        #expect(fixture.names() == ["notes.txt"])
        try await fixture.expectUntouched()
    }

    @Test func refusesAnEditThatRacesTheCopy() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let file = fixture.url("notes.txt")
        let racing = fixture.resolver { step in if step == .staged { try Data("typing".utf8).write(to: file) } }

        #expect(try await fixture.keepBoth(racing) == .localChanged())

        #expect(fixture.contents("notes.txt") == "typing")
        #expect(fixture.names() == ["notes.txt"])
        #expect(try fixture.stages().isEmpty)
        try await fixture.expectUntouched()
    }

    /// Every conflict of the file closes together or none does, so a repeat with the same id
    /// always has the job left to finish.
    @Test(arguments: KeepBothStep.allCases)
    func twoConflictsCloseTogetherWhereverItStops(_ step: KeepBothStep) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let newer = try await fixture.addConflict(remote: "newer", revision: "3")
        let interrupted = fixture.resolver { reached in if reached == step { throw Crash() } }

        await #expect(throws: Crash.self) { _ = try await fixture.keepBoth(interrupted) }

        let open = try await fixture.database.conflicts(rootID: fixture.rootID)
        #expect(open.count == (step == .resolved ? 0 : 2))
        #expect(fixture.contents("notes.txt") == "local")

        let repeated = try await fixture.keepBoth()
        let both = [try RelativePath("Course/notes (1).txt"), try RelativePath("Course/notes (2).txt")]
        #expect(repeated == (step == .resolved ? .notOpen : .kept(copies: both)))
        #expect(fixture.names() == ["notes (1).txt", "notes (2).txt", "notes.txt"])
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")?.remoteRevision == newer.remoteRevision)
    }

    @Test func anEditMidwayClosesNothing() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let newer = try await fixture.addConflict(remote: "newer", revision: "3")
        let file = fixture.url("notes.txt")
        let racing = fixture.resolver { step in if step == .copied { try Data("typing".utf8).write(to: file) } }

        #expect(try await fixture.keepBoth(racing) == .localChanged(copies: [try RelativePath("Course/notes (1).txt")]))

        #expect(fixture.contents("notes.txt") == "typing")
        #expect(Set(try await fixture.database.conflicts(rootID: fixture.rootID).map(\.id)) == [fixture.conflict.id, newer.id])
        #expect(try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file") == nil)
    }

    @Test func anEditAfterTheCopyIsRefusedAndTheCopyIsReused() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let file = fixture.url("notes.txt")
        let racing = fixture.resolver { step in if step == .copied { try Data("typing".utf8).write(to: file) } }

        #expect(try await fixture.keepBoth(racing) == .localChanged(copies: [try RelativePath("Course/notes (1).txt")]))
        try await fixture.expectUntouched()

        let typed = try #require(try await fixture.hash("notes.txt"))
        #expect(try await fixture.keepBoth(expected: typed) == .kept(copies: [try RelativePath("Course/notes (1).txt")]))
        #expect(fixture.names() == ["notes (1).txt", "notes.txt"])
        #expect(fixture.contents("notes.txt") == "typing")
    }

    /// The earlier copy is found by its contents at whatever number it has.
    @Test func aRepeatMakesNoSecondCopyWhenALowerNumberWasFreed() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try fixture.write("mine", to: "notes (1).txt")
        let interrupted = fixture.resolver { step in if step == .copied { throw Crash() } }
        await #expect(throws: Crash.self) { _ = try await fixture.keepBoth(interrupted) }
        try FileManager.default.removeItem(at: fixture.url("notes (1).txt"))

        #expect(try await fixture.keepBoth() == .kept(copies: [try RelativePath("Course/notes (2).txt")]))

        #expect(fixture.names() == ["notes (2).txt", "notes.txt"])
    }

    @Test func aCopyEditedBeforeTheSaveKeepsTheConflictOpen() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let copy = fixture.url("notes (1).txt")
        let racing = fixture.resolver { step in if step == .copied { try Data("edited".utf8).write(to: copy) } }

        #expect(try await fixture.keepBoth(racing) == .copyChanged())
        try await fixture.expectUntouched()

        #expect(try await fixture.keepBoth() == .kept(copies: [try RelativePath("Course/notes (2).txt")]))
        #expect(fixture.contents("notes (1).txt") == "edited")
        #expect(fixture.contents("notes (2).txt") == "remote")
    }

    @Test func keepsEveryVersionWhenMoodleChangedAgain() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let newer = try await fixture.addConflict(remote: "newer", revision: "3")

        // Asked for the older entry: both are settled and the newest revision is the accepted one.
        #expect(try await fixture.keepBoth() == .kept(copies: [try RelativePath("Course/notes (1).txt"), try RelativePath("Course/notes (2).txt")]))

        #expect(fixture.contents("notes.txt") == "local")
        #expect(fixture.contents("notes (1).txt") == "remote")
        #expect(fixture.contents("notes (2).txt") == "newer")
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
        let baseline = try await fixture.database.baseline(rootID: fixture.rootID, remoteID: "file")
        #expect(baseline?.remoteRevision == newer.remoteRevision)
        #expect(baseline?.sha256 == newer.remoteSHA256)
    }

    @Test func makesNoCopyWhenTheFileAlreadyHasMoodlesContents() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try fixture.write("remote", to: "notes.txt")

        #expect(try await fixture.keepBoth(expected: fixture.conflict.remoteSHA256) == .kept(copies: []))

        #expect(fixture.names() == ["notes.txt"])
        #expect(try await fixture.database.conflicts(rootID: fixture.rootID).isEmpty)
    }

    /// What `existingCopy` looks through: the files beside the user's, not the course's whole subtree.
    @Test func theSiblingListingStaysInItsFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.url("sub"), withIntermediateDirectories: true)
        try fixture.write("deep", to: "sub/deep.txt")

        let folder = try RelativePath("Course")
        let flat = try await fixture.store.regularFiles(under: folder, recursive: false).map(\.path.value)
        #expect(flat == ["Course/notes.txt"])
        #expect(try await fixture.store.regularFiles(under: folder).count == 2)
    }

    @Test func refusesAnotherAccountOrFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let other = try #require(SyncRootOwner(siteID: fixture.owner.siteID, userID: fixture.owner.userID + 1))
        let resolver = fixture.resolver()
        let hash = try #require(fixture.conflict.localSHA256)

        #expect(try await resolver.keepBoth(id: fixture.conflict.id, rootID: fixture.rootID, owner: other, expectedLocalSHA256: hash) == .notOwned)
        #expect(try await resolver.keepBoth(id: fixture.conflict.id, rootID: UUID(), owner: fixture.owner, expectedLocalSHA256: hash) == .notOwned)

        #expect(fixture.names() == ["notes.txt"])
        try await fixture.expectUntouched()
    }

    @Test func refusesWhileADownloadOfTheFileIsUnfinished() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try await fixture.database.beginOperation(PendingOperation(rootID: fixture.rootID, remoteID: "file", destination: fixture.path, stagePath: RelativePath(internal: ".beepbar/staging/gone.partial"), expectedLocal: .missing, remoteSHA256: "x", remoteRevision: "3"))

        #expect(try await fixture.keepBoth() == .unfinished)

        #expect(fixture.names() == ["notes.txt"])
        try await fixture.expectUntouched()
    }

    @Test(arguments: [nil, "changed"] as [String?])
    func aPreviewFailsAsTheRealRunWouldWithoutMoodlesStoredVersion(_ rewritten: String?) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let artifact = fixture.root.appending(path: fixture.conflict.incomingPath.value)
        if let rewritten { try Data(rewritten.utf8).write(to: artifact) } else { try FileManager.default.removeItem(at: artifact) }
        let resolver = fixture.resolver()
        let hash = try #require(fixture.conflict.localSHA256)

        await #expect(throws: FileStoreError.invalidStage) {
            _ = try await resolver.previewKeepBoth(id: fixture.conflict.id, rootID: fixture.rootID, owner: fixture.owner, expectedLocalSHA256: hash)
        }
        await #expect(throws: FileStoreError.invalidStage) { _ = try await fixture.keepBoth(resolver) }
        #expect(fixture.names() == ["notes.txt"])
    }

    @Test func aPreviewNeedsNoTurnAtTheFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let gate = RootOperationGate()
        let resolver = ConflictResolver(database: fixture.database, fileStore: fixture.store, gate: gate)
        let other = try await gate.acquire(.resolving(UUID()))
        let hash = try #require(fixture.conflict.localSHA256)

        let outcome = try await resolver.previewKeepBoth(id: fixture.conflict.id, rootID: fixture.rootID, owner: fixture.owner, expectedLocalSHA256: hash)

        #expect(outcome == .kept(copies: [try RelativePath("Course/notes (1).txt")]))
        await other.release()
    }

    private struct Fixture {
        let root: URL
        let rootID = UUID()
        let owner: SyncRootOwner
        let database: SyncDatabase
        let store: FileStore
        let path: RelativePath
        private(set) var conflict: ConflictRecord!

        init() async throws {
            root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root.appending(path: "Course"), withIntermediateDirectories: true)
            owner = try #require(SyncRootOwner(siteID: MoodleSite.all[0].id, userID: 1))
            database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            _ = try await database.bindRoot(id: rootID, owner: owner)
            store = try FileStore(root: root)
            path = try RelativePath("Course/notes.txt")
            try write("local", to: "notes.txt")
            conflict = try await addConflict(remote: "remote", revision: "2")
        }

        func addConflict(remote: String, revision: String) async throws -> ConflictRecord {
            let stage = try await store.createStage()
            try await store.write(Data(remote.utf8), to: stage)
            let artifact = try await store.finalize(stage)
            let coordinator = SyncTransactionCoordinator(database: database, fileStore: store)
            let outcome = try await coordinator.install(rootID: rootID, remoteID: "file", destination: path, expectedLocal: .missing, remote: RemoteState(sha256: artifact.sha256, revision: revision), artifact: artifact)
            guard case .conflict(let conflict) = outcome else { throw Crash() }
            return conflict
        }

        func resolver(_ interruption: (@Sendable (KeepBothStep) throws -> Void)? = nil) -> ConflictResolver {
            ConflictResolver(database: database, fileStore: store, gate: RootOperationGate(), interruption: interruption)
        }

        func keepBoth(_ resolver: ConflictResolver? = nil, expected: String? = nil) async throws -> KeepBothOutcome {
            try await (resolver ?? self.resolver()).keepBoth(id: conflict.id, rootID: rootID, owner: owner, expectedLocalSHA256: expected ?? conflict.localSHA256!)
        }

        /// The conflict is still open and its Moodle version still there.
        func expectUntouched() async throws {
            #expect(try await database.conflicts(rootID: rootID).map(\.id) == [conflict.id])
            #expect(try await store.conflictArtifact(at: conflict.incomingPath)?.sha256 == conflict.remoteSHA256)
        }

        func hash(_ name: String) async throws -> String? {
            guard case .present(let sha256) = try await store.inspect(RelativePath("Course/\(name)")) else { return nil }
            return sha256
        }

        func url(_ name: String) -> URL { root.appending(path: "Course/\(name)") }
        func write(_ text: String, to name: String) throws { try Data(text.utf8).write(to: url(name)) }
        func contents(_ name: String) -> String? { try? String(contentsOf: url(name), encoding: .utf8) }
        func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Course").path)) ?? []).sorted() }
        func stages() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.appending(path: ".beepbar/staging").path) }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
