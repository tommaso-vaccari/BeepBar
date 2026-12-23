import Combine
import Foundation
import Testing
@testable import BeepbarEngine
@testable import BeepbarApp
@testable import BeepbarCore

/// Slice 3g (issue #344): «Organizza le cartelle», the course menu's colour and the sidebar.
///
/// The decisions are pure and tested directly; the flow is driven through a fake service whose
/// answers the test releases one by one, so ordering (a late answer, a cancel in between) is
/// deterministic; the last tests use a real controller, database and folder with the local
/// Moodle (`MoodleRecordingProtocol`) to prove what reaches the disk and the shared gate.
@MainActor struct CourseOrganizeTests {
    // MARK: Pure decisions

    /// Both sync menu actions require every manual admission condition. In particular neither
    /// can offer a second sync while one runs, nor start over recovery or a course refresh.
    @Test func manualSyncAdmissionCoversEveryDisabledCondition() {
        for blocked in -1..<7 {
            #expect(WeBeepAuthenticationController.canStartManualSync(
                connected: blocked != 0, hasCredential: blocked != 1, hasRoot: blocked != 2,
                hasCourses: blocked != 3, syncing: blocked == 4, loadingCourses: blocked == 5,
                recoveryBlocked: blocked == 6) == (blocked == -1))
        }
    }

    /// The preselected choice follows the prototype: away from WeBeep to «Per modulo» (or «Per
    /// settimana» without modules), back to WeBeep from anything else.
    @Test func defaultTargetFollowsThePrototype() {
        #expect(CourseOrganizeDecisions.defaultTarget(current: .webeep, hasModules: true) == .module)
        #expect(CourseOrganizeDecisions.defaultTarget(current: .webeep, hasModules: false) == .week)
        #expect(CourseOrganizeDecisions.defaultTarget(current: .week, hasModules: true) == .webeep)
        #expect(CourseOrganizeDecisions.defaultTarget(current: .module, hasModules: true) == .webeep)
        #expect(!CourseOrganizeDecisions.canContinue(target: .week, current: .week))
        #expect(CourseOrganizeDecisions.canContinue(target: .week, current: .webeep))
    }

    /// «Organizza» needs a shown, finished preview of exactly the chosen options: guards
    /// against moving files from a stale or missing plan.
    @Test func applyNeedsTheShownPreviewOfTheChosenOptions() {
        let plan = Self.plan(.week, moveEdited: true)
        #expect(CourseOrganizeDecisions.canApply(step: .preview, plan: plan, target: .week, moveEditedFiles: true, loading: false))
        #expect(!CourseOrganizeDecisions.canApply(step: .choose, plan: plan, target: .week, moveEditedFiles: true, loading: false))
        #expect(!CourseOrganizeDecisions.canApply(step: .preview, plan: nil, target: .week, moveEditedFiles: true, loading: false))
        #expect(!CourseOrganizeDecisions.canApply(step: .preview, plan: plan, target: .week, moveEditedFiles: true, loading: true))
        #expect(!CourseOrganizeDecisions.canApply(step: .preview, plan: plan, target: .module, moveEditedFiles: true, loading: false))
        #expect(!CourseOrganizeDecisions.canApply(step: .preview, plan: plan, target: .week, moveEditedFiles: false, loading: false))
    }

#if false // The identity check is the engine's now: EngineOrganizeTests.anotherFolderRetiresTheSheet. Pending the lead's decision.
    /// A result belongs to one sync folder, site, account, course and course folder.
    @Test func resultsAreAcceptedOnlyForTheSameIdentity() {
        let base = OrganizeIdentity(rootID: UUID(), siteID: "polimi", accountID: 7, courseID: 1, courseFolder: "Course")
        #expect(CourseOrganizeDecisions.accepts(captured: base, current: base))
        #expect(!CourseOrganizeDecisions.accepts(captured: nil, current: base))
        #expect(!CourseOrganizeDecisions.accepts(captured: base, current: nil))
        for changed in [
            OrganizeIdentity(rootID: UUID(), siteID: "polimi", accountID: 7, courseID: 1, courseFolder: "Course"),
            OrganizeIdentity(rootID: base.rootID, siteID: "other", accountID: 7, courseID: 1, courseFolder: "Course"),
            OrganizeIdentity(rootID: base.rootID, siteID: "polimi", accountID: 8, courseID: 1, courseFolder: "Course"),
            OrganizeIdentity(rootID: base.rootID, siteID: "polimi", accountID: 7, courseID: 2, courseFolder: "Course"),
            OrganizeIdentity(rootID: base.rootID, siteID: "polimi", accountID: 7, courseID: 1, courseFolder: "Renamed"),
        ] { #expect(!CourseOrganizeDecisions.accepts(captured: base, current: changed)) }
    }
#endif

    /// «Adesso» counts every tracked file by today's folder; «Dopo» lists moved files first,
    /// three per folder and «+ altri N»; files at the course's top level group under its name.
    @Test func treesGroupEveryTrackedFile() {
        let plan = OrganizePlan(layout: .week, moveEditedFiles: true, moves: [
            .init(from: "Slide/a.pdf", to: "W1/a.pdf"), .init(from: "Slide/b.pdf", to: "W1/b.pdf"),
            .init(from: "Slide/c.pdf", to: "W1/c.pdf"), .init(from: "top.pdf", to: "W1/top.pdf"),
        ], unmoved: ["W1/kept.pdf", "Mie/x.md", "loose.txt"], trackedCount: 7, waitingCount: 0, keptEditedCount: 0, datesDoNotSeparateWeeks: false)
        let before = CourseOrganizeDecisions.before(plan, rootName: "Course")
        #expect(before.map(\.name) == ["Course", "Mie", "Slide", "W1"])
        #expect(before.map(\.count) == [2, 1, 3, 1])
        #expect(before.map(\.count).reduce(0, +) == plan.trackedCount)
        let after = CourseOrganizeDecisions.after(plan, rootName: "Course")
        let week = try! #require(after.first { $0.name == "W1" })
        #expect(week.count == 5)
        #expect(week.lines.map(\.title) == ["a.pdf", "b.pdf", "c.pdf"])
        #expect(week.lines.allSatisfy { $0.moved })
        #expect(week.more == 2)
        #expect(after.first { $0.name == "Course" }?.lines == [.init(title: "loose.txt", moved: false)])
        #expect(after.map(\.count).reduce(0, +) == plan.trackedCount)
    }

    /// Plans from the Core lose the course folder and keep every tracked file.
    @Test func insideCourseStripsOnlyTheCourseFolder() {
        #expect(CourseOrganizeDecisions.insideCourse("Course/Slide/a.pdf", courseFolder: "Course") == "Slide/a.pdf")
        #expect(CourseOrganizeDecisions.insideCourse("Course 2/a.pdf", courseFolder: "Course") == "Course 2/a.pdf")
    }

    /// Errors are stored in both languages, so the shown text follows a language switch while
    /// it is on screen; a cancellation is not an error.
    @Test func errorsAreBilingualAndCancellationIsSilent() {
        let errors: [Error] = [ModulePathMigrationError.planChanged, ModulePathMigrationError.destinationOccupied("Course/W1"),
                               ModulePathMigrationError.pendingRecovery, ModulePathMigrationError.unresolvedMove,
                               PendingCourseFolderRenameError(), RootOperationGateError.busy(.recovering), URLError(.notConnectedToInternet),
                               CocoaError(.fileWriteNoPermission)]
        for error in errors {
            for applying in [false, true] {
                let message = try! #require(engineOrganizeMessage(error, applying: applying))
                #expect(!message.italian.isEmpty && !message.english.isEmpty && message.italian != message.english)
            }
        }
        #expect(engineOrganizeMessage(ModulePathMigrationError.destinationOccupied("Course/W1"), applying: true)?.english.contains("Course/W1") == true)
        #expect(engineOrganizeMessage(CancellationError(), applying: true) == nil)
        #expect(CourseOrganizeDecisions.staleMessage.italian != CourseOrganizeDecisions.staleMessage.english)
    }

    /// The board's texts, in Italian (the tests' default language).
    @Test func summaryAndDoneTextsMatchTheBoards() {
        let plan = OrganizePlan(layout: .module, moveEditedFiles: true, moves: Array(repeating: .init(from: "a", to: "b"), count: 10),
                                unmoved: [], trackedCount: 14, waitingCount: 0, keptEditedCount: 0, datesDoNotSeparateWeeks: false)
        #expect(CourseOrganizeDecisions.summary(plan).text == "10 di 14 file cambiano cartella. Nessun file viene riscaricato e restano tutti sincronizzati.")
        #expect(CourseOrganizeDecisions.doneTitle(layout: .module, moved: 10, abbreviation: "NAML").text == "10 file organizzati per modulo")
        #expect(CourseOrganizeDecisions.doneTitle(layout: .webeep, moved: 3, abbreviation: "NAML").text == "NAML segue di nuovo WeBeep")
        #expect(CourseOrganizeDecisions.applyLabel(.webeep).text == "Ripristina")
        #expect(CourseOrganizeDecisions.choiceSubtitle(.module, moduleNames: ["A", "B", "C", "D"]).text == "1 · A, 2 · B, 3 · C, come nel programma del corso")
        #expect(CourseOrganizeDecisions.notes(plan).isEmpty)
    }

    // MARK: Flow with a fake service

    @Test func reopeningWhileThePreviousSheetClosesKeepsTheNewFlow() async throws {
        let router = ShellRouter()
        let firstService = FakeOrganizeService()
        router.organizingCourseID = 1
        router.openOrganize(service: firstService, abbreviation: { _ in "C" }, folderName: { _ in "Course" })
        let firstFlow = try #require(router.organizeFlow)
        await firstService.answerOpen(current: .webeep, modules: [])
        firstFlow.close()

        let secondService = FakeOrganizeService()
        router.organizingCourseID = 1
        router.openOrganize(service: secondService, abbreviation: { _ in "C" }, folderName: { _ in "Course" })
        let secondFlow = try #require(router.organizeFlow)
        try #require(secondFlow !== firstFlow)
        await secondService.answerOpen(current: .webeep, modules: [])

        router.closeOrganize(firstFlow)
        #expect(router.organizeFlow === secondFlow)
        secondFlow.close()
        router.closeOrganize(secondFlow)
        #expect(router.organizeFlow == nil)
    }

    /// Nothing is applied before the preview is on screen and the user confirms; the plan applied
    /// is the one shown. Guards against an Organize that moves on «Continua» or without a preview.
    @Test func previewIsShownBeforeApplyAndOnlyConfirmationApplies() async throws {
        let service = FakeOrganizeService()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: service)
        await service.answerOpen(current: .webeep, modules: ["A"])
        #expect(flow.target == .module)
        flow.choose(.week)
        flow.apply()
        #expect(service.applied.isEmpty)
        flow.continueToPreview()
        #expect(flow.step == .preview)
        flow.apply() // still loading: refused
        #expect(service.applied.isEmpty)
        await service.answerPreview(Self.plan(.week, moveEdited: true))
        #expect(flow.plan?.layout == .week)
        #expect(service.applied.isEmpty)
        flow.apply()
        #expect(flow.step == .moving)
        await service.finishApply()
        #expect(service.applied == [Self.plan(.week, moveEdited: true)])
        #expect(flow.step == .done)
        #expect(flow.current == .week)
        #expect(flow.moved == 1)
    }

    /// «Annulla» while the preview is computed cancels it: no apply, and its late answer is
    /// dropped. Guards against a cancel that leaves work running or still moves files.
    @Test func cancelDuringPreviewAppliesNothingAndDropsTheLateAnswer() async throws {
        let service = FakeOrganizeService()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: service)
        await service.answerOpen(current: .webeep, modules: [])
        flow.continueToPreview()
        flow.close()
        #expect(flow.closed)
        await service.answerPreview(Self.plan(.week, moveEdited: true))
        #expect(flow.plan == nil)
        flow.apply()
        #expect(service.applied.isEmpty)
        #expect(service.previewWasCancelled)
    }

    /// A preview computed for another account is not shown; one computed for an apply that
    /// finished under another account does not claim success.
    @Test func staleResultsAreRejected() async throws {
        let service = FakeOrganizeService()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: service)
        await service.answerOpen(current: .webeep, modules: [])
        flow.continueToPreview()
        await drainMainQueue()
        try #require(service.previewRequests.count == 1)
        service.accountID = 99
        await service.answerPreview(Self.plan(.week, moveEdited: true))
        #expect(flow.plan == nil)
        #expect(flow.error == CourseOrganizeDecisions.staleMessage)
        #expect(!flow.canApply)

        let second = FakeOrganizeService()
        let other = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: second)
        await second.answerOpen(current: .webeep, modules: [])
        other.continueToPreview()
        await second.answerPreview(Self.plan(.week, moveEdited: true))
        other.apply()
        await drainMainQueue()
        try #require(second.applyCalls == 1)
        second.rootID = UUID()
        await second.finishApply()
        #expect(other.step != .done)
        #expect(other.error == CourseOrganizeDecisions.staleMessage)
    }

    /// The toggle recomputes the preview for the new option, and a changed plan reported by the
    /// Core sends the user back to a fresh preview with the reason, not to «Fatto».
    @Test func toggleAndChangedPlanRecomputeThePreview() async throws {
        let service = FakeOrganizeService()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: service)
        await service.answerOpen(current: .webeep, modules: [])
        flow.continueToPreview()
        await service.answerPreview(Self.plan(.week, moveEdited: true))
        flow.setMoveEditedFiles(false)
        #expect(flow.plan == nil)
        try await Self.waitUntil { service.previewRequests.count == 2 }
        #expect(service.previewRequests.last?.moveEdited == false)
        await service.answerPreview(Self.plan(.week, moveEdited: false))
        flow.apply()
        await service.failApply(ModulePathMigrationError.planChanged)
        #expect(flow.step == .preview)
        #expect(flow.error?.italian.contains("Il corso è cambiato") == true)
        await service.answerOpen(current: .webeep, modules: ["Updated"])
        #expect(service.previewRequests.count == 3)
        await service.answerPreview(Self.plan(.week, moveEdited: false))
        #expect(flow.moduleNames == ["Updated"])
        #expect(service.applied.isEmpty)
        flow.apply()
        await service.finishApply()
        #expect(flow.step == .done)
    }

    /// A ready preview must be refused before calling apply, including signing out and back
    /// into the same account. Merely discarding the eventual success is too late.
    @Test func stalePreviewMakesZeroApplyCalls() async throws {
        for changeAccount in [true, false] {
            let root = FileManager.default.temporaryDirectory.appending(path: "StaleOrganize-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let source = root.appending(path: "notes.txt"), destination = root.appending(path: "moved.txt")
            let bytes = Data("student notes".utf8)
            try bytes.write(to: source)
            let service = FakeOrganizeService()
            // If apply is admitted, the fake immediately moves a real file before returning.
            // Rejecting only its eventual success cannot satisfy the disk assertions.
            service.onApply = { try FileManager.default.moveItem(at: source, to: destination) }
            let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: service)
            await service.answerOpen(current: .webeep, modules: [])
            flow.continueToPreview()
            await service.answerPreview(Self.plan(.week, moveEdited: true))
            if changeAccount { service.accountID = 99 } else { service.identityGeneration += 1 }
            flow.apply()
            try await Self.waitUntil { flow.error != nil || service.applyCalls > 0 }
            #expect(service.applyCalls == 0)
            #expect((try? Data(contentsOf: source)) == bytes)
            #expect(!FileManager.default.fileExists(atPath: destination.path))
            #expect(flow.plan == nil)
            #expect(flow.error == CourseOrganizeDecisions.staleMessage)
            // Also lets this test finish if a regression admitted the fake's suspended apply.
            if service.applyCalls > 0 { await service.finishApply() }
        }
    }

    /// «Ripristina il layout di WeBeep…» opens on the preview of going back.
    @Test func restoreOpensOnThePreviewOfWeBeep() async throws {
        let service = FakeOrganizeService()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: true, service: service)
        await service.answerOpen(current: .week, modules: [])
        #expect(flow.step == .preview)
        #expect(flow.target == .webeep)
        #expect(service.previewRequests.last?.layout == .webeep)
    }

    /// «Continua in background» hides the sheet; success then closes it for good, a failure
    /// brings it back with the reason.
    @Test func backgroundMoveReopensOnlyOnFailure() async throws {
        let service = FakeOrganizeService()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: service)
        await service.answerOpen(current: .webeep, modules: [])
        flow.continueToPreview()
        await service.answerPreview(Self.plan(.week, moveEdited: true))
        flow.apply()
        flow.continueInBackground()
        #expect(flow.inBackground)
        await service.failApply(ModulePathMigrationError.unresolvedMove)
        #expect(!flow.inBackground)
        #expect(flow.error != nil)
        flow.apply()
        flow.continueInBackground()
        await service.finishApply()
        #expect(flow.closed)
    }

    // MARK: Real controller, database and folder

#if false // Drives removed controller methods. EngineOrganizeTests.organizeWaitsForTheSyncsGate covers it. Pending the lead's decision.
    /// Organize takes the controller's own gate, the one the sync takes: while a sync holds it
    /// the preview waits. A fresh `RootOperationGate()` in the organize methods fails this.
    @Test(.timeLimit(.minutes(2))) func organizeWaitsForTheSyncsGate() async throws {
        let install = try await Install.make(files: ["a.pdf"])
        defer { install.remove() }
        let controller = install.controller
        let contents = try await controller.organizeContents(courseID: 1)
        let lease = try await controller.operationGateForTesting.acquire(.syncing(UUID()))
        let done = Flag()
        let preview = Task { @MainActor in
            defer { done.set() }
            return try await controller.previewCourseLayout(courseID: 1, to: .week, contents: contents, moveEditedFiles: true)
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(!done.value)
        await lease.release()
        _ = try await preview.value
        #expect(done.value)
    }
#endif

    /// End to end on disk: a cancelled flow leaves every file and the stored layout as they
    /// were; a confirmed one moves the files and records the layout for this course in this
    /// sync folder only.
    @Test(.timeLimit(.minutes(2))) func cancelLeavesTheDiskUntouchedAndApplyPersistsTheLayout() async throws {
        let install = try await Install.make(files: ["a.pdf", "b.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        await controller.loadEngineCoursesForTesting()
        let before = install.listing()
        try #require(before.contains { $0.hasSuffix("a.pdf") })

        let cancelled = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: controller)
        try await Self.waitUntil { !cancelled.loading }
        cancelled.choose(.week)
        cancelled.continueToPreview()
        try await Self.waitUntil { cancelled.plan != nil }
        #expect(cancelled.plan?.moves.count == 2)
        cancelled.close()
        #expect(install.listing() == before)
        #expect(try await install.layout() == .webeep)

        let confirmed = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: controller)
        try await Self.waitUntil { !confirmed.loading }
        confirmed.choose(.week)
        confirmed.continueToPreview()
        try await Self.waitUntil { confirmed.plan != nil }
        let moves = try #require(confirmed.plan?.moves)
        confirmed.apply()
        try await Self.waitUntil { confirmed.step == .done || confirmed.error != nil }
        #expect(confirmed.error == nil)
        let after = install.listing()
        for move in moves { #expect(after.contains { $0.hasSuffix(move.to) }) }
        #expect(after != before)
        #expect(try await install.layout() == .week)
        #expect(try await install.database.scope(rootID: UUID(), courseID: 1) == nil)
    }

#if false // These need the controller's removed identity and journal hooks. EngineOrganizeTests covers them: signingOutWhileTheMoveWaits…, signOutAfterTheLastCheckWritesNoJournal, accountAndFolderAreHeldWhileFilesMove, aLostCredentialWaitsForTheMove, anotherFolderRetiresTheSheet. Pending the lead's decision.
    /// A stale confirmed preview cannot mutate files or create a recovery journal even when
    /// identity changes while waiting for the same gate used by sync.
    @Test(.timeLimit(.minutes(2))) func identityChangeDuringGateWaitLeavesDiskUntouched() async throws {
        let install = try await Install.make(files: ["a.pdf", "b.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        let context = try await controller.organizeOpen(courseID: 1)
        let plan = try await controller.organizePreview(courseID: 1, context: context, layout: .week, moveEditedFiles: true)
        let before = try install.snapshot()
        let identity = try #require(plan.identity)
        let originalRoot = try #require(identity.rootID)
        let lease = try await controller.operationGateForTesting.acquire(.syncing(UUID()))
        let started = Flag()
        let apply = Task { @MainActor in
            started.set()
            try await controller.organizeApply(plan, progress: { _, _ in })
        }
        try await Self.waitUntil { started.value }
        // Let credential loading and detached store construction reach the held gate.
        try await Task.sleep(for: .milliseconds(200))
        controller.setRootIDForTesting(UUID())
        await lease.release()
        do { try await apply.value; Issue.record("Stale apply was admitted") } catch {}
        #expect(try install.snapshot() == before)
        #expect(try await install.database.pendingLayoutMoves(rootID: originalRoot).isEmpty)
        #expect((try await install.database.scope(rootID: originalRoot, courseID: 1))?.layout == .webeep)
    }

    /// Reproduces #344's exact gap: sign-out runs after Core's final validate returns, but
    /// before the journal callback is admitted. No file, baseline, layout or journal may change.
    @Test(.timeLimit(.minutes(2))) func signOutAfterLastValidationCreatesNoJournal() async throws {
        let install = try await Install.make(files: ["a.pdf", "b.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        let identity = try #require(controller.organizeIdentity(courseID: 1))
        let rootID = try #require(identity.rootID)
        let contents = try await controller.organizeContents(courseID: 1)
        let preview = try await controller.previewCourseLayout(courseID: 1, to: .week, contents: contents, moveEditedFiles: true)
        try #require(preview.files.count == 2)
        let before = try install.snapshot()
        let baselines = try await install.database.baselines(rootID: rootID)
        let reachedBoundary = Flag()
        controller.organizeBeforeJournalAdmissionForTesting = {
            reachedBoundary.set()
            await controller.signOut()
            #expect(!controller.hasStoredCredential)
        }
        do {
            try await controller.applyCourseLayout(preview, identity: identity)
            Issue.record("Signed-out identity was admitted to journaling")
        } catch ModulePathMigrationError.planChanged {} // The identity rejection, not an unrelated failure.
        #expect(reachedBoundary.value)
        #expect(try install.snapshot() == before)
        #expect(try await install.database.pendingLayoutMoves(rootID: rootID).isEmpty)
        let after = try await install.database.baselines(rootID: rootID)
        #expect(after.count == baselines.count)
        for (id, baseline) in baselines {
            #expect(after[id]?.relativePath == baseline.relativePath)
            #expect(after[id]?.sha256 == baseline.sha256)
        }
        #expect((try await install.database.scope(rootID: rootID, courseID: 1))?.layout == .webeep)
    }

    /// Sign-out after admission must refuse just as during sync. The journal and all file
    /// bytes survive, recovery commits every path, and sign-out works once the move finishes.
    @Test(.timeLimit(.minutes(2))) func signOutDuringJournaledMovePreservesAtomicRecovery() async throws {
        let install = try await Install.make(files: ["a.pdf", "b.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        let identity = try #require(controller.organizeIdentity(courseID: 1))
        let rootID = try #require(identity.rootID)
        let contents = try await controller.organizeContents(courseID: 1)
        let preview = try await controller.previewCourseLayout(courseID: 1, to: .week, contents: contents, moveEditedFiles: true)
        try #require(preview.files.count == 2)
        let before = try install.snapshot()
        let reachedBoundary = Flag()
        let reservedBeforeJournal = Flag()
        controller.organizeAfterJournalAdmissionForTesting = {
            reservedBeforeJournal.set()
            let pendingBeforeJournal = try await install.database.pendingLayoutMoves(rootID: rootID)
            #expect(pendingBeforeJournal.isEmpty)
            await controller.signOut()
            controller.startLogin()
            #expect(controller.hasStoredCredential)
            #expect(!controller.isAuthenticating)
            #expect(controller.organizeIdentity(courseID: 1) == identity)
        }
        controller.organizeAfterJournalForTesting = {
            reachedBoundary.set()
            let pendingAfterJournal = try await install.database.pendingLayoutMoves(rootID: rootID)
            #expect(pendingAfterJournal.count == 1)
            let duringMove = try install.snapshot()
            #expect(duringMove == before)
            await controller.signOut()
            #expect(controller.hasStoredCredential)
            #expect(controller.organizeIdentity(courseID: 1) == identity)
        }
        try await controller.applyCourseLayout(preview, identity: identity)
        #expect(reservedBeforeJournal.value)
        #expect(reachedBoundary.value)
        let after = try install.snapshot()
        let baselines = try await install.database.baselines(rootID: rootID)
        for file in preview.files {
            #expect(after[file.oldPath.value] == nil)
            #expect(after[file.newPath.value] == before[file.oldPath.value])
            #expect(baselines[file.remoteID]?.relativePath == file.newPath)
        }
        #expect(after.count == before.count)
        #expect(try await install.database.pendingLayoutMoves(rootID: rootID).isEmpty)
        #expect((try await install.database.scope(rootID: rootID, courseID: 1))?.layout == .week)
        await controller.signOut()
        #expect(!controller.hasStoredCredential)
        #expect(try install.snapshot() == after)
    }

    /// Background credential loss cannot clear identity while a journal is being recovered.
    /// It suspends without blocking the main actor, then resumes after the whole move commits.
    @Test(.timeLimit(.minutes(2))) func credentialCleanupWaitsForJournaledMove() async throws {
        let install = try await Install.make(files: ["a.pdf", "b.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        let identity = try #require(controller.organizeIdentity(courseID: 1))
        let rootID = try #require(identity.rootID)
        let contents = try await controller.organizeContents(courseID: 1)
        let preview = try await controller.previewCourseLayout(courseID: 1, to: .week, contents: contents, moveEditedFiles: true)
        try #require(preview.files.count == 2)
        let before = try install.snapshot()
        var cleanup: Task<Void, Never>?
        controller.organizeAfterJournalForTesting = {
            cleanup = Task { @MainActor in
                await controller.handleCredentialStorageErrorForTesting(.absent)
            }
            try await Self.waitUntil { controller.organizeMoveWaiterCountForTesting == 1 }
            #expect(controller.hasStoredCredential)
            #expect(controller.organizeIdentity(courseID: 1) == identity)
            #expect(try await install.database.pendingLayoutMoves(rootID: rootID).count == 1)
        }
        try await controller.applyCourseLayout(preview, identity: identity)
        await cleanup?.value
        #expect(!controller.hasStoredCredential)
        let after = try install.snapshot()
        for file in preview.files {
            #expect(after[file.oldPath.value] == nil)
            #expect(after[file.newPath.value] == before[file.oldPath.value])
        }
        #expect(after.count == before.count)
        #expect(try await install.database.pendingLayoutMoves(rootID: rootID).isEmpty)
        #expect((try await install.database.scope(rootID: rootID, courseID: 1))?.layout == .week)
    }

    /// Identity can change while Keychain loads a credential. The old operation must stop
    /// before fetching remote contents, creating a journal or changing any user file.
    @Test(.timeLimit(.minutes(2))) func identityChangeDuringCredentialLoadLeavesDiskUntouched() async throws {
        let hold = CredentialReadHold()
        let install = try await Install.make(files: ["a.pdf"], readCredential: { hold.read() })
        defer { hold.release.signal(); install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        let context = try await controller.organizeOpen(courseID: 1)
        let plan = try await controller.organizePreview(courseID: 1, context: context, layout: .week, moveEditedFiles: true)
        let identity = try #require(plan.identity)
        let originalRoot = try #require(identity.rootID)
        let before = try install.snapshot()
        let requests = MoodleRecordingProtocol.requests(token: install.token)
        await install.vault.invalidate()
        hold.armed.set()
        let apply = Task { @MainActor in try await controller.organizeApply(plan, progress: { _, _ in }) }
        try await Self.waitUntil { hold.entered.value }
        controller.setRootIDForTesting(UUID())
        hold.release.signal()
        do { try await apply.value; Issue.record("Stale credential admitted apply") } catch {}
        #expect(MoodleRecordingProtocol.requests(token: install.token) == requests)
        #expect(try install.snapshot() == before)
        #expect(try await install.database.pendingLayoutMoves(rootID: originalRoot).isEmpty)
    }

    /// An account/root change after preview is rejected before the service apply call, leaving
    /// the real fixture's bytes and paths untouched (the fake above also counts apply calls).
    @Test(.timeLimit(.minutes(2))) func staleReadyPreviewLeavesDiskUntouched() async throws {
        let install = try await Install.make(files: ["a.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: controller)
        try await Self.waitUntil { !flow.loading }
        flow.choose(.week)
        flow.continueToPreview()
        try await Self.waitUntil { flow.plan != nil }
        let before = try install.snapshot()
        controller.setRootIDForTesting(UUID())
        flow.apply()
        #expect(flow.error == CourseOrganizeDecisions.staleMessage)
        #expect(try install.snapshot() == before)
    }
#endif

    /// Moodle removes one tracked file between preview and confirmation. A new preview must
    /// actually refetch contents, show the remaining move, and wait for another confirmation.
    @Test(.timeLimit(.minutes(2))) func remoteChangeRefreshesPreviewAndRequiresConfirmation() async throws {
        let install = try await Install.make(files: ["a.pdf", "b.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        await controller.loadEngineCoursesForTesting()
        let flow = CourseOrganizeFlow(courseID: 1, abbreviation: "C", folderName: "Course", restore: false, service: controller)
        try await Self.waitUntil { !flow.loading }
        flow.choose(.week)
        flow.continueToPreview()
        try await Self.waitUntil { flow.plan != nil }
        #expect(flow.plan?.moves.count == 2)
        let before = install.listing()
        MoodleRecordingProtocol.setFiles(token: install.token, files: [1: ["b.pdf"]])
        flow.apply()
        try await Self.waitUntil { flow.step == .preview && flow.plan?.moves.count == 1 && !flow.loading }
        #expect(install.listing() == before)
        #expect(flow.error != nil)
        let move = try #require(flow.plan?.moves.first)
        #expect(move.from.hasSuffix("b.pdf"))
        flow.apply()
        try await Self.waitUntil { flow.step == .done || (flow.error != nil && !flow.loading) }
        #expect(flow.step == .done)
        #expect(install.listing().contains { $0.hasSuffix(move.to) })
    }

#if false // The engine builds its own store, on its own executor. Pending the lead's decision.
    /// Both real entry points open descriptors off the main thread. A detached helper alone
    /// would not prove this: reverting either caller to inline construction must fail here.
    @Test func organizerStoreConstructionIsOffMainThread() async throws {
        let install = try await Install.make(files: ["a.pdf"])
        defer { install.remove() }
        let controller = install.controller
        controller.synchronizeNow()
        await controller.waitForSyncForTesting()
        let probe = StoreConstructionProbe()
        controller.setOrganizeStoreFactoryForTesting { root in
            probe.record()
            return try FileStore(root: root)
        }
        let context = try await controller.organizeOpen(courseID: 1)
        let plan = try await controller.organizePreview(courseID: 1, context: context, layout: .week, moveEditedFiles: true)
        #expect(probe.count == 1)
        try await controller.organizeApply(plan, progress: { _, _ in })
        #expect(probe.count == 2)
        #expect(!probe.usedMainThread)
    }
#endif

    /// A colour chosen in the course menu is stored for this account only and drawn by the
    /// sidebar; with nobody signed in nothing is written.
    @Test func chosenColourReachesTheSidebarForThisAccountOnly() {
        let courses: [(id: Int64, name: String)] = [(1, "Alpha"), (2, "Beta")]
        let automatic = ShellSidebarModel.groups(courses: courses, enabledIDs: [1, 2])
        let chosen = ShellSidebarModel.groups(courses: courses, enabledIDs: [1, 2], chosen: [1: 7])
        #expect(automatic.synced.first?.hueIndex != 7)
        #expect(chosen.synced.first?.hueIndex == 7)
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        controller.chooseCourseColor(7, for: 1)
        #expect(controller.chosenCourseHues(for: [1]).isEmpty)
    }

    // MARK: Helpers

    private static func plan(_ layout: CourseLayout, moveEdited: Bool) -> OrganizePlan {
        OrganizePlan(layout: layout, moveEditedFiles: moveEdited, moves: [.init(from: "Slide/a.pdf", to: "W/a.pdf")], unmoved: [],
                     trackedCount: 1, waitingCount: 0, keptEditedCount: 0, datesDoNotSeparateWeeks: false)
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        try #require(condition())
    }

    /// A sync folder, database and signed-in controller over the local Moodle, with one course
    /// (id 1, folder «Course») listing `files`.
    @MainActor struct Install {
        let root: URL
        let database: SyncDatabase
        let rootID: UUID
        let token: String
        let controller: WeBeepAuthenticationController
        let vault: CredentialVault

        static func make(files: [String], readCredential: @escaping @Sendable () -> Void = {}) async throws -> Install {
            let root = FileManager.default.temporaryDirectory.appending(path: "BeepbarOrganize-" + UUID().uuidString)
            let sync = root.appending(path: "sync")
            try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
            let rootID = UUID()
            let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            try await database.registerRoot(id: rootID, canonicalPath: sync.path)
            // The scope the app writes when the course list loads (`restoreScopes`): the layout
            // is recorded on it, so without it there is nothing to persist.
            try await database.upsertScope(SyncScope(rootID: rootID, courseID: 1, displayName: "Course", localFolder: "Course", enabled: true))
            let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], files: [1: files])
            let vault = CredentialVault(read: { _ in readCredential(); return token }, write: { _ in })
            let controller = WeBeepAuthenticationController(testRootURL: sync, database: database, rootID: rootID,
                apiClient: MoodleRecordingProtocol.makeClient(), downloader: MoodleRecordingProtocol.makeDownloader(),
                credentialVault: vault, deleteCredential: {},
                defaults: MemoryCountingDefaults.isolated())
            controller.setCoursesForTesting([RemoteCourseSummary(id: 1, shortName: "C", displayName: "Course", isVisible: true, startDate: nil, endDate: nil)])
            controller.setCourseFoldersForTesting([1: "Course"])
            return Install(root: sync, database: database, rootID: rootID, token: token, controller: controller, vault: vault)
        }

        /// Every file under the sync folder, relative to it, sorted (BeepBar's own hidden
        /// folders excluded).
        func listing() -> [String] {
            let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            var paths: [String] = []
            while let url = enumerator?.nextObject() as? URL {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                paths.append(String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)))
            }
            return paths.sorted()
        }

        /// Paths and bytes together detect moves, deletions and overwrites.
        func snapshot() throws -> [String: Data] {
            try Dictionary(uniqueKeysWithValues: listing().map { path in
                (path, try Data(contentsOf: root.appending(path: path)))
            })
        }

        /// The layout recorded for the course.
        func layout() async throws -> CourseLayout? {
            try await database.scope(rootID: rootID, courseID: 1)?.layout
        }

        func remove() {
            MoodleRecordingProtocol.revoke(token: token)
            try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        }
    }
}

/// A one-way flag shared with a task.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    func set() { lock.withLock { raised = true } }
    var value: Bool { lock.withLock { raised } }
}

#if false // Used by the wrapped tests above.
/// Records actual store construction across the detached preview/apply tasks.
private final class StoreConstructionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var onMain = false
    func record() { lock.withLock { calls += 1; onMain = onMain || Thread.isMainThread } }
    var count: Int { lock.withLock { calls } }
    var usedMainThread: Bool { lock.withLock { onMain } }
}

/// Holds a synchronous vault read on its own executor, never the main actor.
private final class CredentialReadHold: @unchecked Sendable {
    let armed = Flag()
    let entered = Flag()
    let release = DispatchSemaphore(value: 0)

    func read() {
        guard armed.value else { return }
        entered.set()
        _ = release.wait(timeout: .now() + 10)
    }
}
#endif

/// The engine's sheet, played by the test: every answer is released by it, in the order it chooses.
@MainActor private final class FakeOrganizeService: CourseOrganizeService {
    var rootID: UUID? = UUID()
    var accountID: Int? = 7
    var applied: [OrganizePlan] = []
    var applyCalls = 0
    var onApply: (() throws -> Void)?
    var identityGeneration = 0
    var previewRequests: [(layout: CourseLayout, moveEdited: Bool)] = []
    var previewWasCancelled = false

    private let sheets = CurrentValueSubject<OrganizeSnapshot?, Never>(nil)
    private var openedIdentity = ""
    private var restore = false
    private var opening = false
    private var previewing = false
    private var applying: OrganizePlan?
    private var shownPlan: OrganizePlan?

    private var identity: String { "\(rootID?.uuidString ?? "") \(accountID ?? 0) \(identityGeneration)" }

    var organizeSheet: OrganizeSnapshot? { sheets.value }
    var organizeSheets: AnyPublisher<OrganizeSnapshot?, Never> { sheets.eraseToAnyPublisher() }
    func settleFolders() async {}

    func submitFolders(_ command: EngineCommand) -> EngineStatus {
        switch command {
        case .openOrganize(let courseID, let restore):
            openedIdentity = identity
            self.restore = restore
            opening = true
            sheets.value = OrganizeSnapshot(courseID: courseID)
        case .previewOrganize(let layout, let moveEditedFiles):
            previewRequests.append((layout, moveEditedFiles))
            previewing = true
            update { $0.step = .preview; $0.target = layout; $0.moveEditedFiles = moveEditedFiles; $0.plan = nil; $0.problem = nil; $0.isLoading = true }
        case .applyOrganize:
            guard identity == openedIdentity, let shownPlan else { return .state }
            applyCalls += 1
            do { try onApply?() } catch { Issue.record(error) }
            applying = shownPlan
            update { $0.step = .moving; $0.movedFiles = 0; $0.problem = nil; $0.isLoading = true }
        case .backOrganize:
            update { $0.step = .choose; $0.plan = nil; $0.isLoading = false }
        case .closeOrganize:
            if previewing { previewWasCancelled = true }
            sheets.value = nil
        default:
            return .state
        }
        return .ok
    }

    private func update(_ change: (inout OrganizeSnapshot) -> Void) {
        guard var sheet = sheets.value else { return }
        change(&sheet)
        sheets.value = sheet
    }

    /// An answer for another account or folder never reaches the sheet: the engine retires it.
    private func answer(_ change: (inout OrganizeSnapshot) -> Void) async {
        if identity == openedIdentity { update(change) } else { sheets.value = nil }
        await drainMainQueue()
    }

    func answerOpen(current: CourseLayout, modules: [String]) async {
        await waitFor { self.organizeSheet != nil }
        guard opening else { return await answer { $0.moduleNames = modules } }
        opening = false
        let restoring = restore && current != .webeep
        if restoring {
            previewRequests.append((.webeep, true))
            previewing = true
        }
        await answer {
            $0.current = current
            $0.moduleNames = modules
            $0.target = current != .webeep ? .webeep : modules.isEmpty ? .week : .module
            if restoring { $0.step = .preview } else { $0.isLoading = false }
        }
    }

    func answerPreview(_ plan: OrganizePlan) async {
        await waitFor { self.previewing }
        previewing = false
        shownPlan = plan
        await answer { $0.plan = Self.preview(plan); $0.planID += 1; $0.isLoading = false }
    }

    func finishApply() async {
        await waitFor { self.applying != nil }
        guard let plan = applying else { return }
        applying = nil
        applied.append(plan)
        await answer {
            $0.previous = $0.current
            $0.current = plan.layout
            $0.movedFiles = plan.moves.count
            $0.plan = nil
            $0.step = .done
            $0.isLoading = false
        }
    }

    /// Core's refusal to move: a changed plan is made again, any other keeps the plan to retry.
    func failApply(_ error: ModulePathMigrationError) async {
        await waitFor { self.applying != nil }
        applying = nil
        var replans = false
        if case .planChanged = error {
            replans = true
            previewing = true
            previewRequests.append(previewRequests[previewRequests.count - 1])
        }
        await answer {
            $0.step = .preview
            $0.problem = engineOrganizeMessage(error, applying: true)
            $0.isLoading = replans
            if replans { $0.plan = nil }
        }
    }

    private static func preview(_ plan: OrganizePlan) -> CourseLayoutPreview {
        let path = { (value: String) in try! RelativePath("Course/" + value) }
        return CourseLayoutPreview(
            rootID: UUID(), courseID: 1, layout: plan.layout, moveEditedFiles: plan.moveEditedFiles,
            files: plan.moves.map { .init(remoteID: $0.from, oldPath: path($0.from), newPath: path($0.to), isEdited: false) },
            trackedCount: plan.trackedCount, waitingForAChoice: [], keptEdited: [], datesDoNotSeparateWeeks: false,
            unmoved: plan.unmoved.map(path), move: PendingLayoutMove(rootID: UUID(), courseID: 1, layout: plan.layout, files: []),
            weekFolders: [:], fingerprint: "")
    }

    private func waitFor(_ condition: () -> Bool) async {
        if !condition() { await drainMainQueue() }
        #expect(condition())
    }
}
