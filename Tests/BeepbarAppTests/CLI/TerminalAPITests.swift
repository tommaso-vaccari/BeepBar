import Foundation
import Testing
@testable import BeepbarCore
import os
@testable import BeepbarEngine
@testable import BeepbarApp

struct TerminalAPITests {
    /// A second caller gets the active run ID. The first caller gets that run's actual result and
    /// file changes, and a later query with a different root cannot read them.
    @Test @MainActor func waitReportsItsRunAndASecondRequestDoesNotStartAnother() async throws {
        let finishing = AsyncStream<Void>.makeStream()
        let release = RunGate()
        let fixture = try await Fixture(holding: (finishing.continuation, release))
        defer { fixture.remove() }
        let controller = fixture.controller
        await controller.loadEngineCoursesForTesting()
        let waiter = Task {
            let response = await controller.terminalResponse(["sync", "--wait", "--json"])
            finishing.continuation.finish()
            return response
        }
        defer { release.open() }
        var events = finishing.stream.makeAsyncIterator()
        guard await events.next() != nil else {
            Issue.record("The sync command returned before delivering a reconciliation.")
            return
        }

        let duplicate = await controller.terminalResponse(["sync"])
        let duplicateJSON = try payload(duplicate)
        #expect(duplicate.exitCode == 1)
        #expect(duplicateJSON["outcome"] as? String == "already_running")
        let runID = try #require(duplicateJSON["runId"] as? String)
        let status = try await payload(controller.terminalResponse(["status"]))
        #expect(status["activeRunId"] as? String == runID)
        release.open()

        let completed = await waiter.value
        let completedJSON = try payload(completed)
        #expect(completed.exitCode == 0)
        #expect(completedJSON["runId"] as? String == runID)
        #expect(completedJSON["outcome"] as? String == "completed")
        #expect((completedJSON["counts"] as? [String: Int])?["added"] == 2)
        #expect(MoodleRecordingProtocol.requests(token: fixture.token).filter { $0.function == "core_course_get_contents" }.count == 1)

        let runs = try await payload(controller.terminalResponse(["runs", runID]))
        #expect((runs["items"] as? [[String: Any]])?.first?["runId"] as? String == runID)
        let changes = try await payload(controller.terminalResponse(["changes", "--run", runID, "--limit", "1"]))
        #expect(changes["total"] as? Int == 2)
        #expect(changes["nextOffset"] as? Int == 1)
        let change = try #require((changes["items"] as? [[String: Any]])?.first)
        #expect(change["kind"] as? String == "added")
        #expect(change["runId"] as? String == runID)
        let since = try await payload(controller.terminalResponse(["changes", "--since", runID]))
        #expect(since["total"] as? Int == 0)

        controller.setRootIDForTesting(UUID())
        let otherRoot = try await payload(controller.terminalResponse(["runs", runID]))
        #expect((otherRoot["error"] as? [String: String])?["code"] == "run_not_found")
    }

    /// A waiter only receives its own outcome when the run is cancelled or its folder changes.
    @Test(arguments: [true, false]) @MainActor
    func waitingRunReportsCancellationOrFolderChange(_ changeFolder: Bool) async throws {
        let finishing = AsyncStream<Void>.makeStream()
        let release = RunGate()
        let fixture = try await Fixture(holding: (finishing.continuation, release))
        defer { fixture.remove() }
        let controller = fixture.controller
        await controller.loadEngineCoursesForTesting()
        let waiter = Task {
            let response = await controller.terminalResponse(["sync", "--wait"])
            finishing.continuation.finish()
            return response
        }
        defer { release.open() }
        var events = finishing.stream.makeAsyncIterator()
        guard await events.next() != nil else {
            Issue.record("The run finished before the test could replace or cancel it.")
            return
        }
        let before = try await payload(controller.terminalResponse(["status"]))
        let id = try #require(before["activeRunId"] as? String)
        if changeFolder {
            // The engine refuses a new folder while a run is going, so what can replace the run's
            // identity under a waiting command is the account going away.
            #expect(controller.engineHostForTesting.submit(.setRoot(fixture.root.path)) == .busy)
            await controller.handleCredentialStorageErrorForTesting(.corrupt)
        } else {
            controller.cancelSynchronization()
            // The cancel is a command: the engine takes it before the run is let finish.
            await controller.settleEngineForTesting()
        }
        release.open()
        let result = await waiter.value
        let json = try payload(result)
        #expect(result.exitCode == 4)
        #expect(json["runId"] as? String == id)
        #expect(json["outcome"] as? String == (changeFolder ? "superseded" : "cancelled"))
        #expect(json["counts"] == nil)
    }

    /// #823. An unreachable folder that comes back while the run goes changes what the app holds, but
    /// the run is still this command's: it reports what it did.
    @Test @MainActor func waitingRunReportsItsResultWhenTheFolderComesBack() async throws {
        let finishing = AsyncStream<Void>.makeStream()
        let release = RunGate()
        let fixture = try await Fixture(holding: (finishing.continuation, release))
        defer { fixture.remove() }
        let controller = fixture.controller
        await controller.loadEngineCoursesForTesting()
        let waiter = Task {
            let response = await controller.terminalResponse(["sync", "--wait"])
            finishing.continuation.finish()
            return response
        }
        defer { release.open() }
        var events = finishing.stream.makeAsyncIterator()
        guard await events.next() != nil else {
            Issue.record("The run finished before the folder could change.")
            return
        }
        // The command is past its own wait for the engine once a later one has returned.
        await controller.settleEngineForTesting()
        let host = controller.engineHostForTesting
        var unreachable = host.engine.snapshot()
        unreachable.root.state = .unavailable(.folderNotReachable)
        host.apply(unreachable)
        #expect(controller.rootURL == nil)
        host.applyCurrent()
        #expect(controller.rootURL != nil)
        release.open()
        let result = await waiter.value
        let json = try payload(result)
        #expect(result.exitCode == 0)
        #expect(json["outcome"] as? String == "completed")
        #expect((json["counts"] as? [String: Int])?["added"] == 2)
    }

    /// #855. A folder chosen before any account was confirmed has no ID until a run checks it. When
    /// that run refuses or cannot reach the folder, the waiting command says so, and the run stays
    /// out of a history that belongs to a folder. An account that goes away still supersedes it.
    @Test(arguments: UnverifiedFolderEnd.allCases) @MainActor
    func waitingRunReportsWhyAFolderWithoutAnIDWasNotUsed(_ end: UnverifiedFolderEnd) async throws {
        let fixture = try await Fixture(setCurrentCourses: false, folderHasID: false)
        defer { fixture.remove() }
        let controller = fixture.controller
        #expect(controller.rootID == nil)
        MoodleRecordingProtocol.holdCourseLists(token: fixture.token)
        let waiter = Task { await controller.terminalResponse(["sync", "--wait"]) }
        await MoodleRecordingProtocol.waitUntilCourseListHeld(token: fixture.token)
        await controller.settleEngineForTesting()
        let status = try await payload(controller.terminalResponse(["status"]))
        let id = try #require(status["activeRunId"] as? String)
        #expect(status["folderState"] as? String == "unverified")
        switch end {
        case .refused: break  // The folder's records have no owner: the run asks for a confirmation.
        case .unreachable: try FileManager.default.removeItem(at: fixture.root)
        case .cancelled:
            controller.cancelSynchronization()
            await controller.settleEngineForTesting()
        case .accountGone: await controller.handleCredentialStorageErrorForTesting(.corrupt)
        }
        MoodleRecordingProtocol.releaseCourseLists(token: fixture.token)
        let result = await waiter.value
        let json = try payload(result)
        #expect(json["runId"] as? String == id)
        #expect(controller.rootID == nil)
        switch end {
        case .refused:
            let doctor = try await payload(controller.terminalResponse(["doctor"]))
            let error = try #require(json["error"] as? [String: String])
            #expect(result.exitCode == 1)
            #expect(json["outcome"] == nil)
            #expect(error["code"] == "folder_not_authorized")
            #expect(error["code"] == doctor["blocker"] as? String)
            #expect(error["message"] == doctor["nextAction"] as? String)
        case .unreachable:
            #expect(result.exitCode == 1)
            #expect(json["outcome"] as? String == "failed")
            #expect(json["reason"] as? String == "local_failure")
        case .cancelled:
            #expect(result.exitCode == 4)
            #expect(json["outcome"] as? String == "cancelled")
        case .accountGone:
            #expect(result.exitCode == 4)
            #expect(json["outcome"] as? String == "superseded")
            return
        }
        let runs = try await payload(controller.terminalResponse(["runs"]))
        #expect(runs["total"] as? Int == 0)
        #expect(try await payload(controller.terminalResponse(["status"]))["lastRun"] == nil)
    }

    enum UnverifiedFolderEnd: CaseIterable { case refused, unreachable, cancelled, accountGone }

    /// #855. The same refusal for a folder that has an ID, whose history keeps the run.
    @Test @MainActor func waitingRunReportsAFolderThatBelongsToAnotherAccount() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let controller = fixture.controller
        let other = try #require(SyncRootOwner(siteID: controller.selectedSite.id, userID: 8))
        _ = try await #require(controller.database).bindRoot(id: fixture.rootID, owner: other)
        let result = await controller.terminalResponse(["sync", "--wait"])
        let json = try payload(result)
        #expect(result.exitCode == 1)
        #expect((json["error"] as? [String: String])?["code"] == "folder_not_authorized")
        let id = try #require(json["runId"] as? String)
        let runs = try await payload(controller.terminalResponse(["runs", id]))
        #expect((runs["items"] as? [[String: Any]])?.first?["outcome"] as? String == "blocked")
    }

    /// #855. A run that ended is not answered once another folder or account is there: it is superseded.
    @Test @MainActor func aRunOfAnotherFolderOrAccountHasNoEnd() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let started = fixture.controller.engineHostForTesting.engine.snapshot()
        let id = UUID()
        var ended = started
        ended.sync.recentRuns = [RunEnd(operationID: id, trigger: .manual, outcome: .unconfigured, generation: 1,
                                        summary: nil, pendingChoiceCount: nil)]
        #expect(TerminalService.runEnd(id, in: ended, startedIn: started)?.outcome == .unconfigured)
        #expect(TerminalService.runEnd(UUID(), in: ended, startedIn: started) == nil)
        var otherFolder = ended
        otherFolder.settings.apply(.rootPath("/another/folder"))
        #expect(TerminalService.runEnd(id, in: otherFolder, startedIn: started) == nil)
        var otherAccount = ended
        otherAccount.account.accountEpoch += 1
        #expect(TerminalService.runEnd(id, in: otherAccount, startedIn: started) == nil)
    }

    /// A cold catalog query may use matching saved courses and folder names. A cache belonging
    /// to another credential is rejected and preserved on disk.
    @Test @MainActor func savedCatalogChecksCredentialsAndDoesNotWrite() async throws {
        let fixture = try await Fixture(setCurrentCourses: false)
        defer { fixture.remove() }
        let root = fixture.root
        let store = fixture.courses
        let controller = fixture.controller
        let file = root.appending(path: CourseListSnapshotStore.fileName)
        // A bidi override in the saved name is not answered back (#823).
        let summaries = [RemoteCourseSummary(id: 1, shortName: "LAB\u{200B}", displayName: "Saved\u{202E}course", isVisible: true, startDate: nil, endDate: nil)]
        let foreign = CourseListSnapshot.Identity(siteID: controller.selectedSite.id, rootID: fixture.rootID, token: "another-user")
        try await store.save(summaries, identity: foreign)
        let original = try Data(contentsOf: file)
        let refused = try await payload(controller.terminalResponse(["courses"]))
        #expect((refused["error"] as? [String: String])?["code"] == "unavailable")
        #expect(try Data(contentsOf: file) == original)

        let matching = CourseListSnapshot.Identity(siteID: controller.selectedSite.id, rootID: fixture.rootID, token: fixture.token)
        try await store.save(summaries, identity: matching)
        let currentBytes = try Data(contentsOf: file)
        let cached = try await payload(controller.terminalResponse(["courses", "1"]))
        let item = try #require((cached["items"] as? [[String: Any]])?.first)
        #expect(cached["freshness"] as? String == "cached")
        #expect(item["id"] as? String == "1")
        #expect(item["name"] as? String == "Saved course")
        #expect(item["shortName"] as? String == "LAB")
        #expect(item["selected"] as? Bool == true)
        #expect(controller.courseListFreshness == .unknown)
        #expect(try Data(contentsOf: file) == currentBytes)
        #expect(MoodleRecordingProtocol.requests(token: fixture.token).isEmpty)
    }

    /// A valid empty conflict snapshot differs from a missing recording listing and bad arguments.
    @Test @MainActor func readCommandsDistinguishEmptyUnavailableAndInvalid() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        // Listed only for a folder the engine has seen is this account's (#918).
        await fixture.controller.loadEngineCoursesForTesting()
        let requests = MoodleRecordingProtocol.requests(token: fixture.token).count
        let empty = try await payload(fixture.controller.terminalResponse(["conflicts"]))
        #expect(empty["total"] as? Int == 0)
        let unavailable = await fixture.controller.terminalResponse(["recordings", "--course", "1"])
        #expect(unavailable.exitCode == 1)
        #expect((try payload(unavailable)["error"] as? [String: String])?["code"] == "unavailable")
        let invalid = await fixture.controller.terminalResponse(["sync", "--offset", "1"])
        #expect(invalid.exitCode == 2)
        #expect((try payload(invalid)["error"] as? [String: String])?["code"] == "invalid_arguments")
        #expect(MoodleRecordingProtocol.requests(token: fixture.token).count == requests)
    }

    /// #918 R01 (A09-F01). The folder stays configured when its owner signs out, and the sync
    /// database keys pending choices by folder alone: neither the command nor the rows the views
    /// show may carry them to the next account. They are the owner's when it comes back, also
    /// offline after a relaunch.
    @Test @MainActor func pendingChoicesStayWithTheAccountThatOwnsTheFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BeepbarCLITest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: root.path)
        let owner = MoodleRecordingProtocol.register(courses: [(1, "CLI Course")], userID: 7)
        let other = MoodleRecordingProtocol.register(courses: [(1, "CLI Course")], userID: 8)
        let stored = OSAllocatedUnfairLock<String?>(initialState: owner)
        let vault = CredentialVault(read: { _ in
            guard let token = stored.withLock({ $0 }) else { throw CredentialStorageError.absent }
            return token
        }, write: { new in stored.withLock { $0 = new } })
        let defaults = MemoryCountingDefaults.isolated()
        let conflict = ConflictRecord(id: UUID(), rootID: rootID, remoteID: "private",
            relativePath: try RelativePath("CLI Course/private.pdf"), incomingPath: try RelativePath("CLI Course/private (WeBeep).pdf"),
            baseSHA256: "a", localSHA256: "b", remoteSHA256: "c", remoteRevision: "2", detectedAt: Date(), status: .open)
        try await database.insertConflict(conflict)
        @MainActor func launch() -> WeBeepAuthenticationController {
            WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID,
                apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(),
                credentialVault: vault, deleteCredential: { stored.withLock { $0 = nil } }, defaults: defaults)
        }
        /// What the command says to the current account: the listed paths, or `nil` when it refuses.
        @MainActor func listed(_ controller: WeBeepAuthenticationController) async throws -> [String]? {
            let response = await controller.terminalResponse(["conflicts", "--json"])
            let detail = await controller.terminalResponse(["conflicts", conflict.id.uuidString])
            let json = try payload(response)
            guard response.exitCode == 0 else {
                #expect((json["error"] as? [String: String])?["code"] == "unavailable")
                #expect(!String(decoding: detail.json, as: UTF8.self).contains("private"))
                return nil
            }
            return try #require(json["items"] as? [[String: Any]]).compactMap { $0["path"] as? String }
        }

        let controller = launch()
        await controller.loadEngineCoursesForTesting()
        await controller.reloadPendingChoicesForTesting()
        #expect(controller.conflicts.map(\.id) == [conflict.id])
        #expect(try await listed(controller) == ["CLI Course/private.pdf"])

        // The same account after a relaunch, offline and before any refresh.
        MoodleRecordingProtocol.setOffline(token: owner, true)
        let relaunched = launch()
        await relaunched.settleEngineForTesting()
        #expect(try await listed(relaunched) == ["CLI Course/private.pdf"])
        MoodleRecordingProtocol.setOffline(token: owner, false)

        await controller.signOut()
        await controller.settleCoursesForTesting()
        #expect(controller.conflicts.isEmpty)

        await controller.completeLoginForTesting(moodleLoginCallback(token: other))
        await controller.settleCoursesForTesting()
        await controller.reloadPendingChoicesForTesting()
        #expect(controller.accountState == .connected)
        #expect(controller.rootID == rootID)
        #expect(controller.conflicts.isEmpty)
        #expect(try await listed(controller) == nil)
        let status = try await payload(controller.terminalResponse(["status"]))
        #expect(status["pendingChoiceCount"] as? Int == 0)
        #expect(try await database.conflicts(rootID: rootID).map(\.id) == [conflict.id])

        await controller.signOut()
        await controller.completeLoginForTesting(moodleLoginCallback(token: owner))
        await controller.settleCoursesForTesting()
        await controller.reloadPendingChoicesForTesting()
        #expect(controller.conflicts.map(\.id) == [conflict.id])
        #expect(try await listed(controller) == ["CLI Course/private.pdf"])
    }

    @Test @MainActor func macArgumentErrorsUseTheOwningGrammar() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let cases: [([String], String, String, String?)] = [
            (["status --json"], "unknown_command", "status --json", nil),
            (["sync", "--bogus"], "unknown_option", "--bogus", "sync [--wait]"),
            (["courses", "--limit"], "missing_value", "--limit", "courses [COURSE_ID] [--offset N] [--limit N]"),
            (["runs", "NOPE"], "invalid_value", "NOPE", "runs [RUN_ID] [--offset N] [--limit N]"),
            (["sync", "--wait", "--wait"], "duplicate_option", "--wait", "sync [--wait]"),
            (["status", "extra"], "unexpected_argument", "extra", "status"),
            (["courses", "search"], "missing_value", "TEXT", "courses search TEXT [--offset N] [--limit N]"),
            (["courses", "serch", "x"], "invalid_value", "serch", "courses search TEXT [--offset N] [--limit N]"),
            (["conflicts", "resolv", "X"], "invalid_value", "resolv", "conflicts resolve CONFLICT_ID --keep-both [--dry-run]"),
            (["recordings", "pla", "x"], "unexpected_argument", "pla", "recordings play ID [--at SECONDS]"),
            (["courses", "nonsense"], "invalid_value", "nonsense", "courses [COURSE_ID] [--offset N] [--limit N]")
        ]
        for (command, reason, argument, usage) in cases {
            let response = await fixture.controller.terminalResponse(command)
            #expect(response.exitCode == 2, "\(command)")
            let json = try payload(response)
            let error = try #require(json["error"] as? [String: Any])
            #expect(error["code"] as? String == "invalid_arguments", "\(command)")
            #expect(error["reason"] as? String == reason, "\(command)")
            #expect(error["argument"] as? String == argument, "\(command)")
            #expect(error["usage"] as? String == usage, "\(command)")
            if reason == "unknown_command" {
                #expect(json["commands"] as? [String] == TerminalCommand.syntax + AgentCLI.agentCommandSyntax)
            } else {
                #expect(json["commands"] == nil, "\(command)")
            }
        }
        #expect(MoodleRecordingProtocol.requests(token: fixture.token).isEmpty)
    }

    /// #838. Doctor reports the remembered authorization without checking Moodle. Sync applies
    /// the same admission rule and can still try to open an unverified or unavailable folder.
    @Test @MainActor func folderAuthorizationControlsDoctorAndSyncAdmission() async throws {
        let cases: [(RootAuthorization, String, String?)] = [
            (.noRoot, "no_root", "folder_required"),
            (.unverified, "unverified", nil),
            (.authorized, "authorized", nil),
            (.needsConfirmation(.folderNotEmpty), "needs_confirmation", "folder_not_authorized"),
            (.differentOwner, "different_owner", "folder_not_authorized"),
            (.conflictingEvidence, "conflicting_evidence", "folder_not_authorized"),
            (.unusable, "unusable", "folder_not_authorized"),
            (.unavailable(.folderNotReachable), "unavailable", nil)
        ]
        for (authorization, state, blocker) in cases {
            let fixture = try await Fixture()
            defer { fixture.remove() }
            let controller = fixture.controller
            let host = controller.engineHostForTesting
            // Feed the controller its engine read model. The real engine still handles any
            // admitted sync, using the fixture's Moodle stub and its disposable directory.
            var snapshot = host.engine.snapshot()
            snapshot.root.state = authorization
            if authorization == .unverified {
                snapshot.settings.apply(.rootID(nil))
            }
            host.apply(snapshot)
            if authorization == .unverified { #expect(controller.rootID == nil) }
            if authorization == .unavailable(.folderNotReachable) { #expect(controller.rootURL == nil) }
            let status = try await payload(controller.terminalResponse(["status"]))
            let doctor = try await payload(controller.terminalResponse(["doctor"]))
            #expect(status["folderState"] as? String == state)
            #expect(doctor["folderState"] as? String == state)
            #expect(status["folderConfigured"] as? Bool == (authorization != .noRoot), "\(state)")
            #expect(doctor["folderConfigured"] as? Bool == (authorization != .noRoot), "\(state)")
            #expect(doctor["ready"] as? Bool == (blocker == nil))
            #expect(doctor["blocker"] as? String == blocker)
            #expect(MoodleRecordingProtocol.requests(token: fixture.token).isEmpty)
            let sync = await controller.terminalResponse(["sync", "--wait"])
            let result = try payload(sync)
            if let blocker {
                let error = try #require(result["error"] as? [String: String])
                #expect(sync.exitCode == 1, "\(state)")
                #expect(error["code"] == blocker, "\(state)")
                #expect(error["message"] == doctor["nextAction"] as? String, "\(state)")
                #expect(MoodleRecordingProtocol.requests(token: fixture.token).isEmpty)
            } else {
                #expect(result["runId"] is String, "\(state)")
            }
        }
    }

    /// An otherwise successful run still needs the user's attention when choices remain open.
    @Test func existingPendingChoicesProduceTheIssuesExitCode() throws {
        let summary = SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0,
            unchanged: 1, preservedLocal: 0, conflicts: 0, failures: 0)
        let end = MaterialsRunEnd.completed(conflicts: 0, failures: 0)
        let clean = TerminalRun(id: UUID(), end: end, summary: summary, pendingChoiceCount: 0)
        let pending = TerminalRun(id: UUID(), end: end, summary: summary, pendingChoiceCount: 2)
        let result = TerminalOutput.success(pending.fields, exitCode: pending.exitCode)
        let json = try payload(result)
        #expect(clean.exitCode == 0)
        #expect(result.exitCode == 3)
        #expect(json["outcome"] as? String == "completed_with_issues")
        #expect(json["pendingChoiceCount"] as? Int == 2)
        #expect((json["counts"] as? [String: Int])?["conflicts"] == 0)
    }

    /// A refused file leaves the run `completed` (#894), and `changes` still lists it as `failed` (docs/cli.md).
    @Test func aRefusedFileIsAFailedRowOfACompletedRun() throws {
        let course = CourseSyncCount(courseID: 1, courseFolder: "A", added: 0, updated: 0,
            failedItems: [FailedSyncItem(id: "r", name: "x.pdf", reason: "refused", refused: true)])
        let summary = SyncCompletionSummary(completedAt: Date(), added: 0, updated: 0,
            unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [course])
        let run = TerminalRun(id: UUID(), end: .completed(conflicts: 0, failures: 0), summary: summary)
        #expect(run.exitCode == 0)
        #expect(run.fields["outcome"] as? String == "completed")
        let command = try TerminalCommand(["changes", "--since", run.id.uuidString])
        let items = try #require(try payload(TerminalRun.changes([run], command: command))["items"] as? [[String: Any]])
        #expect(items.compactMap { $0["kind"] as? String } == ["failed"])
    }

    /// File names are cleaned like the agent commands'; the id and the folder a caller uses are not (#823).
    @Test func changesCleanFileNamesAndKeepIdsAndFolders() throws {
        let course = CourseSyncCount(
            courseID: 1, courseFolder: "Analisi\u{200B}", added: 1, updated: 0,
            items: [SyncedItem(id: "a\u{200B}1", name: "notes\u{202E}fdp.exe", kind: .added)],
            failedItems: [FailedSyncItem(id: "f", name: "slides\u{2028}2.pdf", reason: "refused")],
            movedItems: [MovedSyncItem(id: "m", name: "lab\u{200B}.pdf", folder: "Week\u{200B}1", outcome: .moved)])
        let summary = SyncCompletionSummary(completedAt: Date(), added: 1, updated: 0,
            unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 1, perCourse: [course])
        let run = TerminalRun(id: UUID(), end: .completed(conflicts: 0, failures: 1), summary: summary)
        let command = try TerminalCommand(["changes", "--since", run.id.uuidString])
        let items = try #require(try payload(TerminalRun.changes([run], command: command))["items"] as? [[String: Any]])
        #expect(items.compactMap { $0["name"] as? String } == ["notes fdp.exe", "lab .pdf", "slides 2.pdf"])
        #expect(items.first?["id"] as? String == "a\u{200B}1")
        #expect(items.first?["courseFolder"] as? String == "Analisi\u{200B}")
        #expect(items.compactMap { $0["destinationFolder"] as? String } == ["Week\u{200B}1"])
    }

    /// The CLI combines known archive and linked recordings, preserves partial coverage, and
    /// pages through the combined list without making another archive request.
    @Test @MainActor func recordingsPageIncludesArchiveAndLinkedLessons() async throws {
        let browser = FakeRecmanBrowser()
        let defaults = MemoryCountingDefaults.isolated()
        var lessons = ManualWebexLessons()
        let linked = try lessons.add(
            link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/0123456789abcdef0123456789abcdef",
            title: "Guest\u{202E}lecture", courseName: "Analysis", courseID: 1)
        defaults.set(try PropertyListEncoder().encode(lessons), forKey: RecordingsController.manualLessonsKey(owner: 7))
        let fixture = try await Fixture(setCurrentCourses: false,
            enrollments: [(1, "058167 - ANALISI 2 [2026-27]"), (2, "058168 - GEOMETRIA [2026-27]")],
            defaults: defaults, recordingsBrowser: { browser })
        defer { fixture.remove() }
        let controller = fixture.controller
        let key = try #require(RecmanCourseKey(courseCode: "058167", academicYear: 2026))
        let archive = RecmanRecording(id: "archive-1", courseCode: key.courseCode, academicYear: key.academicYear,
            title: "Archive\u{200B}lecture", recordedAt: Date(), kind: "Webex", duration: "45 min", size: nil,
            previewURL: URL(string: "https://example.invalid/recording/private")!)
        browser.listResults[key.courseCode] = .success([archive])
        await controller.completeLoginForTesting(moodleLoginCallback(token: fixture.token),
            polimiCookies: [FakeRecmanBrowser.cookie("SSO_LOGIN")])
        // The view model asks for lists only while a page is on screen.
        controller.recordings.pageAppeared()
        for _ in 0..<5_000 where controller.recordings.listing(for: key)?.recordings == nil {
            controller.recordings.refresh([key], selected: nil, showing: false)
            await controller.recordings.engine.settleRecordings()
        }
        let calls = browser.listCalls

        let first = try await payload(controller.terminalResponse(["recordings", "--limit", "1"]))
        let archiveRow = try #require((first["items"] as? [[String: Any]])?.first)
        #expect(first["total"] as? Int == 2)
        #expect(first["nextOffset"] as? Int == 1)
        #expect(first["unavailableCourseIds"] as? [String] == ["2"])
        #expect((first["listingCoverage"] as? [[String: Any]])?.first?["freshness"] as? String == "current")
        #expect(archiveRow["id"] as? String == archive.id)
        #expect(archiveRow["title"] as? String == "Archive lecture")
        #expect(archiveRow["source"] as? String == "archive")
        #expect(archiveRow["previewURL"] == nil)

        let second = try await payload(controller.terminalResponse(["recordings", "--offset", "1", "--limit", "1", "--course", "1"]))
        let linkedRow = try #require((second["items"] as? [[String: Any]])?.first)
        #expect(second["nextOffset"] is NSNull)
        #expect(linkedRow["id"] as? String == linked.id)
        #expect(linkedRow["title"] as? String == "Guest lecture")
        #expect(linkedRow["freshness"] as? String == "local")
        #expect(linkedRow["link"] == nil)
        #expect(browser.listCalls == calls)
        await controller.recordings.engine.settleRecordings()
    }

    /// What only the agent grammar has reaches the engine of the app (#601), which refuses all of it
    /// until agents are allowed: no other part of the app answers `agent_access_disabled`.
    @Test @MainActor func agentCommandsReachTheEngineAndAreRefusedWhileAgentsAreOff() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let run = UUID().uuidString
        let commands = [
            "courses search analisi", "courses info 1", "courses enrol 1", "courses enable 1", "courses disable 1",
            "materials --all-enrolled", "download m:1:1:abc", "operations", "sync --course 1", "sync cancel \(run)",
            "settings", "settings set auto-sync on", "conflicts list", "conflicts resolve conflict-\(run.lowercased()) --keep-both",
        ]
        for command in commands {
            let response = await fixture.controller.terminalResponse(command.split(separator: " ").map(String.init))
            let code = (try payload(response)["error"] as? [String: Any])?["code"] as? String
            #expect(code == "agent_access_disabled", "\(command)")
            #expect(response.exitCode == 1, "\(command)")
        }
    }

    /// #838. Capabilities report the switch in both states. Where both grammars have a name,
    /// the existing 4.0 commands keep their answers.
    @Test @MainActor func allowingAgentsChangesNoneOfTheExistingAnswers() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let controller = fixture.controller
        await controller.loadEngineCoursesForTesting()
        let existing = [["status"], ["doctor"], ["runs"], ["courses"], ["courses", "1"], ["conflicts"], ["bogus"]]
        let disabled = try await payload(controller.terminalResponse(["capabilities"]))
        #expect(disabled["agentAccess"] as? Bool == false)
        #expect(disabled["commands"] as? [String] == [
            "capabilities", "doctor", "status", "sync [--wait]", "runs [RUN_ID] [--offset N] [--limit N]",
            "changes (--since RUN_ID | --run RUN_ID) [--course COURSE_ID] [--offset N] [--limit N]",
            "courses [COURSE_ID] [--offset N] [--limit N]", "conflicts [CONFLICT_ID] [--offset N] [--limit N]",
            "recordings [--course COURSE_ID] [--offset N] [--limit N]"
        ])
        #expect(disabled["agentCommands"] as? [String] == AgentCLI.agentCommandSyntax)
        #expect(disabled["build"] is String)
        var before: [TerminalResponse] = []
        for command in existing { before.append(await controller.terminalResponse(command)) }

        #expect(controller.engineHost.submit(.updateSettings([.agentAccess(true)])) == .ok)
        await controller.engineHost.settle()

        for (command, old) in zip(existing, before) {
            let new = await controller.terminalResponse(command)
            #expect(new.exitCode == old.exitCode, "\(command)")
            // Key order is not promised by the refusal of an unknown command.
            #expect(try payload(new) as NSDictionary == payload(old) as NSDictionary, "\(command)")
        }
        let enabled = try await payload(controller.terminalResponse(["capabilities"]))
        #expect(enabled["agentAccess"] as? Bool == true)
        #expect(enabled["agentCommands"] as? [String] == disabled["agentCommands"] as? [String])
        let settings = try await payload(controller.terminalResponse(["settings", "--json"]))
        #expect((settings["items"] as? [[String: Any]])?.isEmpty == false)
        let materials = await controller.terminalResponse(["materials", "--course", "1"])
        #expect(materials.exitCode == 0)
        #expect(try payload(materials)["total"] as? Int == 2)
    }

    @Test func requestLimitsAndWaitsFollowTheCommand() {
        #expect(TerminalLimits.allows(Array(repeating: "a", count: 256), encodedBytes: 65_536))
        #expect(!TerminalLimits.allows(Array(repeating: "a", count: 257), encodedBytes: 100))
        #expect(!TerminalLimits.allows(["a"], encodedBytes: 65_537))
        #expect(TerminalLimits.responseTimeout(["status"]) == 60)
        #expect(TerminalLimits.responseTimeout(["courses", "1"]) == 60)
        #expect(TerminalLimits.responseTimeout(["materials", "--all-enrolled"]) == 600)
        for command in [["sync", "--wait"], ["download", "m:1:1:a", "--wait"], ["operations", "x", "--wait"]] {
            #expect(TerminalLimits.responseTimeout(command) == 3_600)
        }
    }

    /// The answers of `status`, `doctor`, `runs`, `changes` and `sync` in every state that changes
    /// them, byte for byte (#918, step 6.1): scripts read them, so a refactoring must not move one.
    /// Recorded on the code before the steps that change the app's state. Error replies are compared
    /// with their keys sorted: `TerminalResponse.failure` does not promise an order.
    @Test @MainActor func terminalAnswersByState() async throws {
        let runID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let activeID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        var recorded: [String] = []
        for state in TerminalState.allCases {
            let fixture = try await Fixture()
            defer { fixture.remove() }
            let controller = fixture.controller
            await controller.waitForBootstrap()
            let engine = controller.engineHostForTesting
            var snapshot = engine.engine.snapshot()
            switch state {
            case .ready: break
            case .signedOut:
                controller.setDisconnectedForTesting()
                await controller.settleEngineForTesting()
            case .expired: snapshot.account.state = .expired; engine.apply(snapshot)
            case .recovery: controller.setRecoveryBlockedForTesting(true)
            case .noFolder: snapshot.root.state = .noRoot; engine.apply(snapshot)
            case .foreignFolder: snapshot.root.state = .differentOwner; engine.apply(snapshot)
            case .noCourse: controller.setEnabledCourseIDsForTesting([])
            case .running: controller.setOperationForTesting(activeID)
            case .renaming: controller.setRenamingCourseIDForTesting(1)
            case .choosing: controller.resolvingConflictID = activeID
            }
            controller.terminal.record(TerminalRun(id: runID, finishedAt: Date(timeIntervalSince1970: 0), end: .superseded, summary: nil))
            var commands = [["status"], ["doctor"], ["runs"], ["changes", "--run", runID.uuidString]]
            // Every other state refuses `sync` without starting a run.
            if state != .ready { commands.append(["sync"]) }
            for command in commands {
                let response = await controller.terminalResponse(command)
                var json = response.json
                let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
                if object["error"] != nil {
                    json = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
                }
                recorded.append("\(state) \(command[0]) \(response.exitCode) \(String(decoding: json, as: UTF8.self))")
            }
        }
        let expected = Self.recordedAnswers.split(separator: "\n").map(String.init)
        #expect(recorded.count == expected.count)
        for (now, before) in zip(recorded, expected) { #expect(now == before) }
        if recorded != expected { print(recorded.map { "ANSWER|" + $0 }.joined(separator: "\n")) }
    }

    /// `doctor` is ready again as soon as the rename or the choice ends.
    @Test @MainActor func doctorFollowsABusyFolder() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let controller = fixture.controller
        await controller.waitForBootstrap()
        for isRename in [true, false] {
            if isRename { controller.setRenamingCourseIDForTesting(1) } else { controller.resolvingConflictID = UUID() }
            let busy = try await payload(controller.terminalResponse(["doctor"]))
            #expect(busy["ready"] as? Bool == false && busy["blocker"] as? String == "unavailable")
            controller.setRenamingCourseIDForTesting(nil)
            controller.resolvingConflictID = nil
            let after = try await payload(controller.terminalResponse(["doctor"]))
            #expect(after["ready"] as? Bool == true)
        }
    }

    /// The Mac's `doctor` and the engine's admission of a sync answer separately, on purpose: their
    /// order and codes are public. Each state they disagree on is written here with its reason.
    @Test @MainActor func macBlockerAgreesWithEngineAdmission() async throws {
        let exceptions: [TerminalState: String] = [
            .expired: "the engine tries the run and reports the sign-in from it",
            .noCourse: "the engine admits a run with nothing selected",
        ]
        for state in TerminalState.allCases {
            let fixture = try await Fixture()
            defer { fixture.remove() }
            let controller = fixture.controller
            await controller.waitForBootstrap()
            let host = controller.engineHostForTesting
            var snapshot = host.engine.snapshot()
            let activeID = UUID()
            switch state {
            case .ready: break
            case .signedOut:
                controller.setDisconnectedForTesting()
                await controller.settleEngineForTesting()
            case .expired: snapshot.account.state = .expired; host.apply(snapshot)
            case .recovery: controller.setRecoveryBlockedForTesting(true)
            case .noFolder: snapshot.root.state = .noRoot; host.apply(snapshot)
            case .foreignFolder: snapshot.root.state = .differentOwner; host.apply(snapshot)
            case .noCourse: controller.setEnabledCourseIDsForTesting([])
            case .running: controller.setOperationForTesting(activeID)
            case .renaming: controller.setRenamingCourseIDForTesting(1)
            case .choosing: controller.resolvingConflictID = activeID
            }
            let doctor = try await payload(controller.terminalResponse(["doctor"]))
            let admitted = await host.engine.admitsSyncForTesting(state, activeID: activeID)
            let agrees = (doctor["ready"] as? Bool) == admitted
            #expect(agrees == (exceptions[state] == nil), "\(state): \(exceptions[state] ?? "doctor and the engine differ")")
        }
    }

    fileprivate enum TerminalState: CaseIterable {
        case ready, signedOut, expired, recovery, noFolder, foreignFolder, noCourse, running, renaming, choosing
    }

    private static let recordedAnswers = #"""
    ready status 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"idle"}
    ready doctor 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"ready":true,"schemaVersion":1,"state":"idle"}
    ready runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    ready changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    signedOut status 0 {"account":"signed_out","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","message":"Collega il tuo account per iniziare.","schemaVersion":1,"state":"signed_out"}
    signedOut doctor 0 {"account":"signed_out","automaticSyncEnabled":false,"blocker":"sign_in_required","folderConfigured":true,"folderState":"unverified","message":"Collega il tuo account per iniziare.","nextAction":"Collega il tuo account in BeepBar.","ready":false,"schemaVersion":1,"state":"signed_out"}
    signedOut runs 1 {"error":{"code":"sign_in_required","message":"Collega il tuo account in BeepBar per leggere i dati."},"schemaVersion":1}
    signedOut changes 1 {"error":{"code":"sign_in_required","message":"Collega il tuo account in BeepBar per leggere i dati."},"schemaVersion":1}
    signedOut sync 1 {"error":{"code":"sign_in_required","message":"Collega il tuo account in BeepBar."},"schemaVersion":1}
    expired status 0 {"account":"expired","automaticSyncEnabled":false,"failureReason":"sign_in_expired","folderConfigured":true,"folderState":"unverified","message":"Accedi di nuovo per riprendere la sincronizzazione.","schemaVersion":1,"state":"failed"}
    expired doctor 0 {"account":"expired","automaticSyncEnabled":false,"blocker":"sign_in_expired","failureReason":"sign_in_expired","folderConfigured":true,"folderState":"unverified","message":"Accedi di nuovo per riprendere la sincronizzazione.","nextAction":"Accedi di nuovo in BeepBar.","ready":false,"schemaVersion":1,"state":"failed"}
    expired runs 1 {"error":{"code":"sign_in_required","message":"Collega il tuo account in BeepBar per leggere i dati."},"schemaVersion":1}
    expired changes 1 {"error":{"code":"sign_in_required","message":"Collega il tuo account in BeepBar per leggere i dati."},"schemaVersion":1}
    expired sync 1 {"error":{"code":"sign_in_expired","message":"Accedi di nuovo in BeepBar."},"schemaVersion":1}
    recovery status 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"idle"}
    recovery doctor 0 {"account":"connected","automaticSyncEnabled":false,"blocker":"recovery_required","folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","nextAction":"Apri BeepBar per riprovare il recupero locale.","pendingChoiceCount":0,"ready":false,"schemaVersion":1,"state":"idle"}
    recovery runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    recovery changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    recovery sync 1 {"error":{"code":"recovery_required","message":"Apri BeepBar per riprovare il recupero locale."},"schemaVersion":1}
    noFolder status 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":false,"folderState":"no_root","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"idle"}
    noFolder doctor 0 {"account":"connected","automaticSyncEnabled":false,"blocker":"folder_required","folderConfigured":false,"folderState":"no_root","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","nextAction":"Scegli una cartella dei materiali in BeepBar.","pendingChoiceCount":0,"ready":false,"schemaVersion":1,"state":"idle"}
    noFolder runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    noFolder changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    noFolder sync 1 {"error":{"code":"folder_required","message":"Scegli una cartella dei materiali in BeepBar."},"schemaVersion":1}
    foreignFolder status 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"different_owner","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"idle"}
    foreignFolder doctor 0 {"account":"connected","automaticSyncEnabled":false,"blocker":"folder_not_authorized","folderConfigured":true,"folderState":"different_owner","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","nextAction":"Questa cartella è collegata a un altro account. Accedi con quello originale o scegli un'altra cartella.","pendingChoiceCount":0,"ready":false,"schemaVersion":1,"state":"idle"}
    foreignFolder runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    foreignFolder changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    foreignFolder sync 1 {"error":{"code":"folder_not_authorized","message":"Questa cartella è collegata a un altro account. Accedi con quello originale o scegli un'altra cartella."},"schemaVersion":1}
    noCourse status 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"idle"}
    noCourse doctor 0 {"account":"connected","automaticSyncEnabled":false,"blocker":"no_selected_courses","folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","nextAction":"Attiva un corso in BeepBar.","pendingChoiceCount":0,"ready":false,"schemaVersion":1,"state":"idle"}
    noCourse runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    noCourse changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    noCourse sync 1 {"error":{"code":"no_selected_courses","message":"Attiva un corso in BeepBar."},"schemaVersion":1}
    running status 0 {"account":"connected","activeRunId":"00000000-0000-0000-0000-000000000002","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"checking"}
    running doctor 0 {"account":"connected","activeRunId":"00000000-0000-0000-0000-000000000002","automaticSyncEnabled":false,"blocker":"already_running","folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","nextAction":"Attendi il termine della sincronizzazione in corso.","pendingChoiceCount":0,"ready":false,"schemaVersion":1,"state":"checking"}
    running runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    running changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    running sync 1 {"outcome":"already_running","runId":"00000000-0000-0000-0000-000000000002","schemaVersion":1}
    renaming status 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"idle"}
    renaming doctor 0 {"account":"connected","automaticSyncEnabled":false,"blocker":"unavailable","folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","nextAction":"BeepBar non ha potuto avviare la sincronizzazione.","pendingChoiceCount":0,"ready":false,"schemaVersion":1,"state":"idle"}
    renaming runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    renaming changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    renaming sync 1 {"error":{"code":"unavailable","message":"BeepBar non ha potuto avviare la sincronizzazione."},"schemaVersion":1}
    choosing status 0 {"account":"connected","automaticSyncEnabled":false,"folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","pendingChoiceCount":0,"schemaVersion":1,"state":"idle"}
    choosing doctor 0 {"account":"connected","automaticSyncEnabled":false,"blocker":"unavailable","folderConfigured":true,"folderState":"unverified","lastRun":{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"},"message":"Controlla gli aggiornamenti quando vuoi.","nextAction":"BeepBar non ha potuto avviare la sincronizzazione.","pendingChoiceCount":0,"ready":false,"schemaVersion":1,"state":"idle"}
    choosing runs 0 {"items":[{"finishedAt":"1970-01-01T00:00:00Z","outcome":"superseded","reason":"identity_changed","runId":"00000000-0000-0000-0000-000000000001"}],"nextOffset":null,"retention":"app_session","schemaVersion":1,"total":1}
    choosing changes 0 {"incompleteRunIds":["00000000-0000-0000-0000-000000000001"],"items":[],"nextOffset":null,"schemaVersion":1,"total":0}
    choosing sync 1 {"error":{"code":"unavailable","message":"BeepBar non ha potuto avviare la sincronizzazione."},"schemaVersion":1}
    """#

    private func payload(_ response: TerminalResponse) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: response.json)
        let fields = try #require(object as? [String: Any])
        #expect(fields["schemaVersion"] as? Int == 1)
        return fields
    }

    private struct Fixture {
        let root: URL
        let rootID: UUID
        let token: String
        let courses: CourseListSnapshotStore
        let controller: WeBeepAuthenticationController

        /// `folderHasID: false`: the folder is configured, and no account has been checked against it yet.
        @MainActor init(setCurrentCourses: Bool = true, folderHasID: Bool = true,
                        enrollments: [(Int64, String)] = [(1, "CLI Course")],
                        defaults: UserDefaults? = nil,
                        recordingsBrowser: (@MainActor () -> RecordingsBrowser)? = nil,
                        holding: (AsyncStream<Void>.Continuation, RunGate)? = nil) async throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "BeepbarCLITest-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let rootID = UUID()
            let defaults = defaults ?? MemoryCountingDefaults.isolated()
            if !folderHasID { defaults.set(root.path, forKey: EngineSettings.Key.rootPath) }
            let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            let token = MoodleRecordingProtocol.register(courses: enrollments, files: [1: ["first.pdf", "second.pdf"]])
            let vault = CredentialVault(read: { _ in token }, write: { _ in })
            let courses = CourseListSnapshotStore { root }
            self.root = root
            self.rootID = rootID
            self.token = token
            self.courses = courses
            let runner = holding.map { finished, release in
                HeldRunner(real: EngineRootServices(database: database).runner(apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader()),
                           finished: finished, release: release)
            }
            self.controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: folderHasID ? rootID : nil,
                apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(), credentialVault: vault,
                defaults: defaults,
                recordingsStore: RecordingsSessionStore { root.appending(path: "recordings") },
                recordingsBrowser: recordingsBrowser, courseListStore: courses, syncRunner: runner)
            if setCurrentCourses {
                controller.setCoursesForTesting([RemoteCourseSummary(id: 1, shortName: "LAB", displayName: "CLI Course", isVisible: true, startDate: nil, endDate: nil)])
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}

private extension BeepbarEngine {
    /// Puts the engine in the same state as the app, asks for a run, and ends the one it admits.
    func admitsSyncForTesting(_ terminal: TerminalAPITests.TerminalState, activeID: UUID) async -> Bool {
        switch terminal {
        case .ready: break
        case .signedOut: state.account.state = .notConnected
        case .expired: state.account.state = .expired
        case .recovery: state.courses.recoveryBlocked = true
        case .noFolder: state.settings.apply(.rootPath(nil))
        case .foreignFolder:
            // The engine derives the folder's state from its ownership check, not from the snapshot.
            let identity = ValidatedIdentity(owner: SyncRootOwner(siteID: courseSite.id, userID: 7)!, fingerprint: "other",
                                             accountEpoch: state.account.accountEpoch)
            ownership.identity = identity
            ownership.verdict = (.differentOwner, state.settings.rootPath ?? "", identity)
        case .noCourse: state.settings.apply(.enabledCourses([]))
        case .running: state.sync.activeOperationID = activeID
        case .renaming: state.courses.renamingCourseID = 1
        case .choosing: choiceRuntime.task = Task {}
        }
        guard beginRun(.all, trigger: .manual).rejection == nil else { return false }
        if let started = state.sync.activeOperationID {
            _ = cancelRun()
            _ = await agentAwaitRun(started)
        }
        return true
    }
}

/// The real runner, held after a run's work is done and before its result reaches the engine.
private struct HeldRunner: SyncRunner {
    let real: CoreSyncRunner
    let finished: AsyncStream<Void>.Continuation
    let release: RunGate

    func synchronize(_ request: SyncRunRequest, links: @escaping LinkSink, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws -> SyncProgress {
        let result = try await real.synchronize(request, links: links, progress: progress)
        finished.yield()
        try await release.wait()  // Throws when the run is cancelled.
        return result
    }

    func prepare() async throws { try await real.prepare() }
    func pendingChoices(rootID: UUID) async throws -> PendingChoiceCounts { try await real.pendingChoices(rootID: rootID) }
    func acknowledgeExcludedUpdates(_ updates: [ExcludedUpdate], rootID: UUID) async throws { try await real.acknowledgeExcludedUpdates(updates, rootID: rootID) }
    func resolveConflict(id: UUID, resolution: ConflictResolution, rootPath: String) async throws -> Bool {
        try await real.resolveConflict(id: id, resolution: resolution, rootPath: rootPath)
    }
    func resolveChange(id: UUID, action: RemoteChangeAction, rootID: UUID, rootPath: String) async throws -> RemoteChangeOutcome {
        try await real.resolveChange(id: id, action: action, rootID: rootID, rootPath: rootPath)
    }
    func recover(rootID: UUID, rootPath: String) async throws -> [SyncScope] { try await real.recover(rootID: rootID, rootPath: rootPath) }
    func hasPendingModuleMoves(rootID: UUID) async -> Bool { await real.hasPendingModuleMoves(rootID: rootID) }
    func abandonPendingModuleMoves(rootID: UUID, rootPath: String) async throws { try await real.abandonPendingModuleMoves(rootID: rootID, rootPath: rootPath) }
}
