@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// The pending-choices slice (#459) over `FakeSyncRunner`: ids, refusals, the run and account rules,
/// the read models and a fault-injected recovery. Core conflict and recovery have their own
/// integration tests against the database. These engine tests wait only on events and gates.
@Suite(.timeLimit(.minutes(1)))
struct EngineChoicesTests {
    static let conflictA = UUID(), conflictB = UUID(), moved = UUID()
    static let at = Date(timeIntervalSince1970: 1_700_000_000)

    static func conflict(_ id: UUID, _ path: String = "NAML/Slide/lezione-2.pdf") -> PendingChoice {
        PendingChoice(id: PendingChoice.conflictID(id), kind: .conflict, courseID: 1, path: path, detectedAt: at, options: ["keepLocal", "useRemote"])
    }

    static func change(_ id: UUID) -> PendingChoice {
        PendingChoice(id: PendingChoice.changeID(id), kind: .remoteMoved, courseID: 2, path: "AMSC/notes.pdf", detectedAt: at, options: ["moveMine", "leaveHere"])
    }

    private func callback(_ token: String) -> URL {
        URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
    }

    /// Makes the runner report `choices` and ends one run, so the engine reads them as it does after a run.
    private func seed(_ h: RunHarness, _ choices: [PendingChoice]) async {
        h.runner.setChoices(choices)
        await h.runToEnd(ends: h.snapshot.sync.recentRuns.count + 1)
    }

    // MARK: Ids

    @Test func aChoiceKeepsItsIdAcrossReadsAndWhenOthersAreResolved() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA), Self.change(Self.moved), Self.conflict(Self.conflictB, "AMSC/b.pdf")])
        let first = h.snapshot.choices.items.map(\.id)
        #expect(first == [PendingChoice.conflictID(Self.conflictA), PendingChoice.changeID(Self.moved), PendingChoice.conflictID(Self.conflictB)])
        await h.runToEnd(ends: 2)
        #expect(h.snapshot.choices.items.map(\.id) == first)
        // Resolving the first shifts every position, never an id.
        #expect(await h.run(.resolveChoice(choiceID: first[0], option: 0)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.items.count == 2 }
        #expect(h.snapshot.choices.items.map(\.id) == Array(first.dropFirst()))
    }

    // MARK: Refusals

    @Test func anUnknownOrAlreadyResolvedIdIsNotFoundAndNothingReachesCore() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let id = PendingChoice.conflictID(Self.conflictA)
        #expect(h.engine.submit(.resolveChoice(choiceID: "conflict-nope", option: 0)) == .notFound)
        #expect(h.engine.submit(.resolveChoice(choiceID: "0", option: 0)) == .notFound, "a position is not an id")
        #expect(await h.run(.resolveChoice(choiceID: id, option: 0)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.items.isEmpty }
        #expect(h.engine.submit(.resolveChoice(choiceID: id, option: 0)) == .notFound)
        #expect(h.runner.resolutions == [.conflict(Self.conflictA, .keepLocal)])
    }

    @Test func anOptionOutOfRangeIsInvalidAndNothingReachesCore() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let id = PendingChoice.conflictID(Self.conflictA)
        #expect(h.engine.submit(.resolveChoice(choiceID: id, option: 2)) == .invalidArgument)
        #expect(h.engine.submit(.resolveChoice(choiceID: id, option: -1)) == .invalidArgument)
        #expect(h.runner.resolutions.isEmpty)
        #expect(h.snapshot.choices.items.count == 1)
    }

    @Test func overwritingTheLocalFileNeedsTheExplicitOption() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA), Self.conflict(Self.conflictB, "AMSC/b.pdf")])
        // A run, a reload and the choice with option 0 never overwrite.
        await h.runToEnd(ends: 2)
        #expect(h.runner.resolutions.isEmpty)
        #expect(await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 0)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.items.count == 1 }
        #expect(h.runner.resolutions == [.conflict(Self.conflictA, .keepLocal)])
        // Overwriting is the option "useRemote", reached only by its index.
        let second = PendingChoice.conflictID(Self.conflictB)
        #expect(h.snapshot.choices.items[0].options[1] == "useRemote")
        #expect(await h.run(.resolveChoice(choiceID: second, option: 1)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.items.isEmpty }
        #expect(h.runner.resolutions.last == .conflict(Self.conflictB, .useRemote))
    }

    @Test func aChoiceIsRefusedWithoutAnAccountAndWhileRecoveryIsBlocked() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let id = PendingChoice.conflictID(Self.conflictA)
        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: 2)
        #expect(h.snapshot.courses.recoveryBlocked)
        #expect(h.engine.submit(.resolveChoice(choiceID: id, option: 0)) == .state)
        #expect(h.runner.resolutions.isEmpty)
    }

    // MARK: Runs

    @Test func aChoiceIsRefusedWhileARunGoesAndChoicesReloadWhenItEnds() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let id = PendingChoice.conflictID(Self.conflictA)
        let gate = RunGate()
        h.runner.script { _, _ in try await gate.wait(); return FakeSyncRunner.progress(conflicts: 1) }
        // The run finds one more by the time it ends.
        h.runner.setChoices([Self.conflict(Self.conflictA), Self.conflict(Self.conflictB, "AMSC/b.pdf")])
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.until { $0.sync.isActive }
        #expect(h.engine.submit(.resolveChoice(choiceID: id, option: 0)) == .busy)
        #expect(h.snapshot.choices.items.count == 1, "the list changes when the run ends, not while it goes")
        gate.open()
        await h.until { $0.sync.recentRuns.count == 2 && !$0.sync.isActive }
        #expect(h.snapshot.choices.items.count == 2)
        #expect(h.snapshot.sync.phase == .conflicts(2, h.snapshot.sync.summary))
        #expect(h.runner.resolutions.isEmpty)
    }

    @Test func aRunIsRefusedWhileAChoiceIsResolvedAndEventsFollowRealChangesOnly() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        #expect(h.tap.count(.choices) == 1)
        await h.runToEnd(ends: 2)
        #expect(h.tap.count(.choices) == 1, "the same list announced again")
        let gate = PlainGate()
        h.runner.holdResolve(gate)
        let id = PendingChoice.conflictID(Self.conflictA)
        #expect(await h.run(.resolveChoice(choiceID: id, option: 0)) == .ok)
        for await _ in h.runner.resolveHeld { break }
        #expect(h.snapshot.choices.resolvingID == id)
        #expect(h.engine.submit(.startSync(.all)) == .busy)
        #expect(h.engine.submit(.resolveChoice(choiceID: id, option: 1)) == .busy)
        #expect(h.engine.submit(.signOut) == .ok, "a sign-out is not the choice's to refuse")
        gate.open()
        await h.until { $0.account.state == .notConnected && $0.choices == ChoicesSnapshot() }
    }

    @Test func resolvingTheLastConflictRestoresTheNewestResult() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        h.runner.script { _, _ in FakeSyncRunner.progress(added: 2, conflicts: 1) }
        await seed(h, [Self.conflict(Self.conflictA)])
        guard case .conflicts(1, let shown?) = h.phase else {
            Issue.record("not in conflicts: \(h.phase)")
            return
        }
        #expect(await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 0)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.items.isEmpty && $0.sync.phase != .conflicts(1, shown) }
        guard case .synced(let restored) = h.phase else {
            Issue.record("Resolution did not restore the result: \(h.phase)")
            return
        }
        #expect(restored.added == shown.added)
        #expect(abs(restored.completedAt.timeIntervalSince(shown.completedAt)) < 0.001)
    }

    @Test func resolvingAPersistedConflictWithoutASavedRunReturnsToReady() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let choice = Self.conflict(Self.conflictA)
        h.runner.setChoices([choice])
        await h.engine.restoreSyncResult()
        #expect(h.phase == .conflicts(1, nil))

        #expect(await h.run(.resolveChoice(choiceID: choice.id, option: 0)) == .ok)
        await h.engine.choiceRuntime.task?.value
        #expect(h.snapshot.choices.items.isEmpty)
        #expect(h.phase == .readyUnchecked)
    }

    @Test func anOldPendingReadCannotReplaceTheResultOfANewerRun() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        let gate = PlainGate()
        h.runner.setChoices([Self.conflict(Self.conflictA)])
        h.runner.holdPendingChoices(gate)
        let restore = Task { await h.engine.restoreSyncResult() }
        for await _ in h.runner.pendingHeld { break }

        h.runner.holdPendingChoices(nil)
        h.runner.setChoices([])
        await h.runToEnd(ends: 1)
        let completedPhase = h.phase
        gate.open()
        await restore.value

        #expect(h.snapshot.choices.items.isEmpty)
        #expect(h.phase == completedPhase)
    }

    @Test func resolvingOneOfTwoConflictsCountsTheOthersInTheStatus() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA), Self.conflict(Self.conflictB, "AMSC/b.pdf")])
        let summary = try #require(h.snapshot.sync.summary)
        #expect(await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 0)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.items.count == 1 }
        #expect(h.phase == .conflicts(1, summary))
    }

    @Test func aRefusedChoiceLeavesItsReasonAndTheChoiceOpen() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.change(Self.moved)])
        h.runner.setChangeResult(.success(.fileChanged))
        let id = PendingChoice.changeID(Self.moved)
        #expect(await h.run(.resolveChoice(choiceID: id, option: 0)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.feedback != nil }
        #expect(h.snapshot.choices.feedback == SyncCopy.remoteChangeFeedback(.fileChanged, action: .moveMine))
        #expect(h.snapshot.choices.items.map(\.id) == [id])
        h.runner.setChangeResult(.failure(FakeSyncRunner.Injected()))
        #expect(await h.run(.resolveChoice(choiceID: id, option: 1)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.feedback == SyncCopy.changeFailed }
        // The next choice that works clears the reason.
        h.runner.setChangeResult(.success(.done(nil)))
        #expect(await h.run(.resolveChoice(choiceID: id, option: 1)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.choices.items.isEmpty }
        #expect(h.snapshot.choices.feedback == nil)
    }

    @Test func aChoiceThatCannotBeReloadedShowsTheUnreadableState() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        h.runner.setConflictResult(.success(false))
        h.runner.setPending(.failure(FakeSyncRunner.Injected()))
        #expect(await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 0)) == .ok)
        await h.until { $0.choices.resolvingID == nil && $0.sync.phase == .failed(.local(SyncCopy.pendingChoicesUnreadable)) }
        #expect(h.snapshot.choices.items.count == 1, "an unreadable list does not hide the last one read")
    }

    // MARK: Account, root and shutdown

    @Test func choicesNeverOutliveTheAccountOrTheFolder() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let before = h.tap.count(.choices)
        #expect(h.engine.submit(.signOut) == .ok)
        await h.until { $0.account.state == .notConnected }
        #expect(h.snapshot.choices == ChoicesSnapshot())
        #expect(h.tap.count(.choices) == before + 1, "the purge was not announced")
        #expect(h.engine.submit(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 0)) == .notSignedIn)

        // A new account of the same folder starts with nothing; its own run reads its own.
        h.install.fakes.validator.answer("NEW", .success(FakeAccountValidator.info(userID: 9)))
        h.install.api.answer("NEW", userID: 9, .success([remoteCourse(1, "Analisi")]))
        #expect(h.engine.submit(.completeLogin(callbackURL: callback("NEW"), cookies: [])) == .ok)
        await h.until { $0.account.state == .connected && !$0.courses.isLoading }
        #expect(h.snapshot.choices.items.isEmpty)
    }

    @Test func aFolderChangeRetiresTheChoicesBeforeTheNewFoldersAreRead() async throws {
        let h = try await RunHarness.make(withAccess: true)
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("EngineChoices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        let gate = PlainGate()
        h.runner.holdPendingChoices(gate)
        #expect(h.engine.submit(.setRoot(other.path)) == .ok)
        for await _ in h.runner.pendingHeld { break }  // the new folder's read is waiting
        #expect(h.snapshot.settings.rootPath == other.path)
        #expect(h.snapshot.choices.items.isEmpty, "the old folder's choices outlived the folder change")
        #expect(h.engine.submit(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 0)) == .notFound)
        gate.open()
        await h.until { !$0.choices.items.isEmpty }
        #expect(h.runner.resolutions.isEmpty)
    }

    /// A login that completes while a choice is being resolved: the resolution belongs to the account
    /// it started under, so its reload, its reason and its flag are dropped, and the new account's
    /// state is whatever the new account has.
    @Test func aLoginDuringAResolutionDiscardsItsResult() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let gate = PlainGate()
        h.runner.holdResolve(gate)
        h.runner.setConflictResult(.success(false))
        #expect(await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 1)) == .ok)
        for await _ in h.runner.resolveHeld { break }
        let epoch = h.snapshot.account.accountEpoch
        h.install.fakes.validator.answer("NEW", .success(FakeAccountValidator.info(userID: 9)))
        h.install.api.answer("NEW", userID: 9, .success([remoteCourse(1, "Analisi")]))
        #expect(h.engine.submit(.completeLogin(callbackURL: callback("NEW"), cookies: [])) == .ok)
        await h.until { $0.account.accountEpoch > epoch }
        #expect(h.snapshot.choices == ChoicesSnapshot())
        gate.open()
        await h.engine.choiceRuntime.task?.value
        // The held resolution has finished and applied nothing: no reason, no flag, no old choice.
        await h.until { !$0.courses.isLoading }
        #expect(h.snapshot.choices == ChoicesSnapshot())
        #expect(h.runner.resolutions == [.conflict(Self.conflictA, .useRemote)])
    }

    @Test func shutdownWaitsForAResolutionInFlight() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA)])
        let gate = PlainGate()
        h.runner.holdResolve(gate)
        #expect(await h.run(.resolveChoice(choiceID: PendingChoice.conflictID(Self.conflictA), option: 0)) == .ok)
        for await _ in h.runner.resolveHeld { break }
        h.engine.requestShutdown()
        gate.open()
        await h.until { $0.isShutDown }
        #expect(h.runner.resolutions == [.conflict(Self.conflictA, .keepLocal)])
        #expect(h.snapshot.choices.resolvingID == nil)
    }

    // MARK: Recovery

    private func block(_ h: RunHarness, moves: Bool = false) async {
        h.runner.setPendingModuleMoves(moves)
        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: h.snapshot.sync.recentRuns.count + 1)
        #expect(h.snapshot.courses.recoveryBlocked)
        #expect(h.phase == .recoveryBlocked, "recoveryBlocked is the SYNC_STATUS phase")
        if moves { await h.until { $0.choices.hasPendingModuleMoves } }
    }

    @Test func aFaultInjectedRecoveryStaysBlockedUntilItSucceeds() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        #expect(h.engine.submit(.retryRecovery) == .state, "nothing is blocked")
        await block(h)
        h.runner.failRecover([FakeSyncRunner.Injected()])
        let gate = PlainGate()
        h.runner.holdRecover(gate)
        #expect(await h.run(.retryRecovery) == .ok)
        for await _ in h.runner.recoverHeld { break }
        #expect(h.phase == .starting && h.snapshot.choices.isRecovering)
        #expect(h.engine.submit(.retryRecovery) == .busy)
        #expect(h.engine.submit(.startSync(.all)) == .busy)
        gate.open()
        await h.until { !$0.choices.isRecovering }
        #expect(h.snapshot.courses.recoveryBlocked && h.phase == .recoveryBlocked)
        #expect(h.runner.recoverCount == 1)

        h.runner.setRecoveredScopes([SyncScope(rootID: h.install.rootID, courseID: 1, displayName: "Analisi", localFolder: "Renamed", enabled: true)])
        #expect(await h.run(.retryRecovery) == .ok)
        await h.until { !$0.choices.isRecovering && !$0.courses.recoveryBlocked }
        #expect(h.phase == .readyUnchecked)
        #expect(h.snapshot.courses.courses.first { $0.id == 1 }?.folder == "Renamed", "the recovered folder is published before the block lifts")
        #expect(h.runner.recoverCount == 2)
        #expect(h.engine.submit(.retryRecovery) == .state)
    }

    @Test func abandoningModuleMovesNeedsThemPendingAndRecoversAfterwards() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await block(h)
        #expect(h.engine.submit(.abandonPendingMoves) == .state, "no module move is pending")
        #expect(await h.run(.retryRecovery) == .ok)
        await h.until { !$0.choices.isRecovering && !$0.courses.recoveryBlocked }
        // Blocked again, this time with module moves recovery cannot finish.
        await block(h, moves: true)
        h.runner.failAbandon(with: FakeSyncRunner.Injected())
        #expect(await h.run(.abandonPendingMoves) == .ok)
        await h.until { !$0.choices.isRecovering }
        #expect(h.snapshot.courses.recoveryBlocked && h.phase == .recoveryBlocked && h.runner.abandonCount == 1)
        h.runner.failAbandon(with: nil)
        #expect(await h.run(.abandonPendingMoves) == .ok)
        await h.until { !$0.choices.isRecovering && !$0.courses.recoveryBlocked }
        #expect(h.runner.abandonCount == 2 && !h.snapshot.choices.hasPendingModuleMoves)
    }

    @Test func aRecoveryOfAnAccountThatWasReplacedChangesNothing() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await block(h)
        let gate = PlainGate()
        h.runner.holdRecover(gate)
        #expect(await h.run(.retryRecovery) == .ok)
        for await _ in h.runner.recoverHeld { break }
        #expect(h.engine.submit(.credentialStorageFailed(.absent, epoch: h.snapshot.account.accountEpoch)) == .ok)
        await h.until { $0.account.state == .notConnected }
        #expect(h.snapshot.choices == ChoicesSnapshot(), "the purge also ends the recovery's flag")
        gate.open()
        await h.engine.choiceRuntime.task?.value
        // The folder is not the account's: the block stays, and a retry (as 4.0.x after a new sign-in) lifts it.
        #expect(h.snapshot.choices == ChoicesSnapshot() && h.snapshot.courses.recoveryBlocked && h.phase == .recoveryBlocked)
        #expect(await h.run(.retryRecovery) == .ok)
        await h.until { !$0.choices.isRecovering && !$0.courses.recoveryBlocked }
        #expect(h.phase == .loginRequired && h.snapshot.account.state == .notConnected)
    }

    // MARK: Read models and description

    @Test func theReadModelsCountTheEngineChoices() async throws {
        let h = try await RunHarness.make()
        defer { h.remove() }
        await seed(h, [Self.conflict(Self.conflictA), Self.change(Self.moved)])
        let model = try #require(ReadModels.build(.pendingChoices, snapshot: h.snapshot)).compact()
        #expect(model.contains("\"count\":2"))
        #expect(model.contains("\"id\":\"\(PendingChoice.conflictID(Self.conflictA))\""))
        #expect(model.contains("\"options\":[\"keepLocal\",\"useRemote\"]"))
        #expect(try #require(ReadModels.build(.tray, snapshot: h.snapshot)).compact().contains("\"pendingChoices\":2"))
        #expect(try #require(ReadModels.build(.home, snapshot: h.snapshot)).compact().contains("\"toResolve\":2"))
    }

    @Test func theNewCommandsDescribeOnlyTheirNames() {
        #expect("\(EngineCommand.resolveChoice(choiceID: "conflict-secret-path", option: 1))" == "resolveChoice")
        #expect("\(EngineCommand.retryRecovery)" == "retryRecovery")
        #expect("\(EngineCommand.abandonPendingMoves)" == "abandonPendingMoves")
    }
}
