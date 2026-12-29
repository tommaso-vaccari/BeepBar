@testable import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

import BeepbarHeadlessSwift

/// Answers with a scripted plan and records what it is asked to move. The real organizer is in `EngineOrganizeTests`.
final class FakeCourseFolders: CourseFolderStore, @unchecked Sendable {
    private let lock = NSLock()
    private var _applied: [CourseLayout] = []
    private var gate: PlainGate?
    private var offline = false
    private var _rules = [
        ModulePathRuleRow(moduleID: 110, name: "Slides", moduleType: "folder", exposedFileCount: 2, trackedFileCount: 2, localFolder: nil, isAvailable: true),
        ModulePathRuleRow(moduleID: 90, name: "Vecchio", moduleType: "", exposedFileCount: 0, trackedFileCount: 1, localFolder: "lab", isAvailable: false),
    ]
    private let hasModules: Bool
    /// One element per move that waits at the gate.
    let held: AsyncStream<Void>
    private let holding: AsyncStream<Void>.Continuation

    var rules: [ModulePathRuleRow] { lock.withLock { _rules } }
    init(hasModules: Bool = true) {
        self.hasModules = hasModules
        (held, holding) = AsyncStream.makeStream()
    }
    var applied: [CourseLayout] { lock.withLock { _applied } }
    func goOffline() { lock.withLock { offline = true } }
    func holdMoves(_ gate: PlainGate) { lock.withLock { self.gate = gate } }

    func contents(courseID: Int64, token: String) async throws -> RemoteCourseContents {
        if lock.withLock({ offline }) { throw URLError(.notConnectedToInternet) }
        guard hasModules else { return RemoteCourseContents(sections: [], issueCount: 0) }
        let file = RemoteFileCandidate(
            id: "a", courseID: courseID, sectionID: 3, moduleID: 7, sectionName: "Slides", moduleName: "Slides", filename: "a.pdf",
            remoteFilePath: "/", canonicalPluginPath: "/a.pdf", downloadURL: nil, size: 1, modifiedAt: nil, observedRevision: "1", isSupported: true)
        return RemoteCourseContents(sections: [RemoteContentSection(id: 3, name: "Slides", modules: [RemoteContentModule(id: 7, name: "Slides", files: [file])])], issueCount: 0)
    }
    func layout(courseID: Int64, rootID: UUID) async throws -> CourseLayout { applied.last ?? .webeep }
    func preview(
        _ layout: CourseLayout, courseID: Int64, folder: String, contents: RemoteCourseContents, moveEditedFiles: Bool,
        rootID: UUID, rootPath: String, check: @escaping Check
    ) async throws -> CourseLayoutPreview { Fx.organizePlan(layout) }
    func apply(
        _ plan: CourseLayoutPreview, folder: String, token: String, rootPath: String,
        check: @escaping Check, admit: @escaping Check, progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws {
        try await admit()
        await waitAtTheGate()
        lock.withLock { _applied.append(plan.layout) }
    }
    private func waitAtTheGate() async {
        guard let gate = lock.withLock({ gate }) else { return }
        holding.yield()
        await gate.wait()
    }
    func moduleRules(courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws -> [ModulePathRuleRow] { rules }
    func previewModule(
        _ moduleID: Int64, rule: String?, courseID: Int64, folder: String, token: String, rootID: UUID, rootPath: String
    ) async throws -> ModuleMovePreview {
        let plan = Fx.modulePlan(rule)
        // A new id each time, as Core gives.
        return ModuleMovePreview(
            rootID: plan.rootID, courseID: courseID, moduleID: moduleID, action: plan.action, oldFolder: nil, newFolder: rule,
            lastKnownName: "Slides", files: plan.files, excludedRemoteIDs: [], ownerlessBaselineCount: 0, fingerprint: "")
    }
    func applyModule(_ plan: ModuleMovePreview, folder: String, token: String, rootPath: String) async throws {
        await waitAtTheGate()
        lock.withLock {
            _rules = _rules.map {
                $0.moduleID != plan.moduleID ? $0 : ModulePathRuleRow(
                    moduleID: $0.moduleID, name: $0.name, moduleType: $0.moduleType, exposedFileCount: 2, trackedFileCount: 2,
                    localFolder: plan.newFolder, isAvailable: true)
            }
        }
    }
    func deleteModuleRule(_ moduleID: Int64, courseID: Int64, token: String, rootID: UUID, rootPath: String) async throws {
        lock.withLock { _rules.removeAll { $0.moduleID == moduleID } }
    }
    func hasPendingModuleMoves(rootID: UUID) async -> Bool { false }
}

/// «Organizza le cartelle» through the C functions (#658).
@Suite(.timeLimit(.minutes(1)))
struct EngineShimOrganizeTests {
    private let ok = EngineStatus.ok.rawValue
    private let invalid = EngineStatus.invalidArgument.rawValue
    private let state = EngineStatus.state.rawValue
    private let busy = EngineStatus.busy.rawValue
    private let notFound = EngineStatus.notFound.rawValue

    private func signedIn(_ folders: FakeCourseFolders?) async throws -> (ShimHarness, UnsafeMutableRawPointer, EventRecorder) {
        let harness = ShimHarness(token: "fake")
        if let folders { harness.folders = { _ in folders } }
        harness.api.answer("fake", .success([remoteCourse(1, "Analisi")]))
        let engine = try harness.create()
        try await harness.settle(engine)
        let events = try harness.record(engine)
        try #require(beepbarRootSet(engine, shimRoot) == ok)
        try await harness.until(engine, events, .settings) { $0["rootPath"] as? String == shimRoot }
        try #require(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { $0["freshness"] as? String == "current" }
        return (harness, engine, events)
    }

    private func sheet(_ document: [String: Any]?) -> [String: Any]? { document?["sheet"] as? [String: Any] }

    /// Waits for a sheet at `step` that is not loading, and returns it.
    private func settled(_ harness: ShimHarness, _ engine: UnsafeMutableRawPointer, _ events: EventRecorder, _ step: String, planID: Int64? = nil) async throws -> [String: Any] {
        try await harness.until(engine, events, .organize) {
            guard let sheet = sheet($0), sheet["step"] as? String == step, sheet["isLoading"] as? Bool == false else { return false }
            return planID == nil || (sheet["plan"] as? [String: Any])?["id"] as? Int64 == planID
        }
        return try #require(sheet(harness.read(engine, .organize)))
    }

    @Test func onlyThePlanOnScreenIsAppliedAndItCanBeTakenBack() async throws {
        let store = FakeCourseFolders()
        let (harness, engine, events) = try await signedIn(store)
        #expect(sheet(harness.read(engine, .organize)) == nil)
        #expect(beepbarOrganizeApply(engine, 1) == state)
        #expect(beepbarOrganizeOpen(engine, 1, 0) == ok)
        #expect(try await settled(harness, engine, events, "choose")["current"] as? String == "webeep")

        #expect(beepbarOrganizePreview(engine, 0, 1) == state, "the current layout was accepted")
        #expect(beepbarOrganizeBack(engine) == state)
        #expect(beepbarOrganizePreview(engine, 2, 1) == ok)
        #expect(try await settled(harness, engine, events, "preview", planID: 1)["canApply"] as? Bool == true)
        #expect(beepbarOrganizePreview(engine, 1, 0) == ok)
        let second = try await settled(harness, engine, events, "preview", planID: 2)
        #expect(second["target"] as? String == "module" && second["moveEditedFiles"] as? Bool == false)
        #expect(beepbarOrganizeApply(engine, 1) == state, "a plan no longer on screen was accepted")
        #expect(store.applied.isEmpty)

        let gate = PlainGate()
        store.holdMoves(gate)
        #expect(beepbarOrganizeApply(engine, 2) == ok)
        for await _ in store.held { break }
        #expect(beepbarOrganizeClose(engine) == busy)
        #expect(beepbarOrganizeApply(engine, 2) == busy)
        #expect(beepbarOrganizeOpen(engine, 1, 0) == busy)
        gate.open()
        let done = try await settled(harness, engine, events, "done")
        #expect(done["current"] as? String == "module" && done["previous"] as? String == "webeep" && done["movedFiles"] as? Int == 5)
        #expect(store.applied == [.module])

        #expect(beepbarOrganizePreview(engine, 0, 1) == ok)
        _ = try await settled(harness, engine, events, "preview", planID: 3)
        #expect(beepbarOrganizeBack(engine) == ok)
        _ = try await settled(harness, engine, events, "choose")
        #expect(beepbarOrganizeClose(engine) == ok)
        try await harness.until(engine, events, .organize) { $0["sheet"] is NSNull }
        #expect(beepbarOrganizeClose(engine) == state)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func aCourseWithoutModulesIsNotOrganizedByModule() async throws {
        let (harness, engine, events) = try await signedIn(FakeCourseFolders(hasModules: false))
        #expect(beepbarOrganizeOpen(engine, 1, 0) == ok)
        let sheet = try await settled(harness, engine, events, "choose")
        #expect((sheet["choices"] as? [[String: Any]])?.map { $0["isEnabled"] as? Bool } == [false, true, true])
        #expect(beepbarOrganizePreview(engine, 1, 1) == state)
        #expect(beepbarOrganizePreview(engine, 2, 1) == ok)
        _ = try await settled(harness, engine, events, "preview", planID: 1)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// Nothing would ever be published for these, so the call itself has to say no.
    @Test func aCourseThatCannotBeReadOffersNoChoice() async throws {
        let store = FakeCourseFolders()
        store.goOffline()
        let (harness, engine, events) = try await signedIn(store)
        #expect(beepbarOrganizeOpen(engine, 1, 0) == ok)
        let failed = try await settled(harness, engine, events, "choose")
        #expect(failed["problem"] is String)
        #expect((failed["choices"] as? [[String: Any]])?.map { $0["isEnabled"] as? Bool } == [false, false, false])
        #expect(beepbarOrganizePreview(engine, 2, 1) == state)
        #expect(beepbarOrganizeClose(engine) == ok)
        try await harness.until(engine, events, .organize) { $0["sheet"] is NSNull }
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func badArgumentsAreRefusedBeforeAnything() async throws {
        let (harness, engine, _) = try await signedIn(FakeCourseFolders())
        #expect(beepbarOrganizeOpen(engine, 0, 0) == invalid)
        #expect(beepbarOrganizeOpen(engine, 1, 2) == invalid)
        #expect(beepbarOrganizeOpen(engine, 2, 0) == notFound)
        #expect(beepbarOrganizePreview(engine, 3, 1) == invalid)
        #expect(beepbarOrganizePreview(engine, -1, 1) == invalid)
        #expect(beepbarOrganizePreview(engine, 1, 2) == invalid)
        #expect(beepbarOrganizePreview(engine, 1, 1) == state)
        #expect(beepbarOrganizeApply(engine, 0) == invalid)
        #expect(beepbarOrganizeApply(engine, -1) == invalid)
        #expect(beepbarOrganizeBack(engine) == state)
        #expect(beepbarOrganizeOpen(nil, 1, 0) == invalid)
        #expect(beepbarOrganizeClose(nil) == invalid)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func anEngineWithoutTheFoldersSaysSo() async throws {
        let (harness, engine, _) = try await signedIn(nil)
        #expect(beepbarOrganizeOpen(engine, 1, 0) == EngineStatus.unsupported.rawValue)
        await harness.destroyAndWaitForRelease(engine)
    }
}

/// «Cartelle dei moduli» through the C functions.
extension EngineShimOrganizeTests {
    private func rulesSettled(_ harness: ShimHarness, _ engine: UnsafeMutableRawPointer, _ events: EventRecorder, _ matches: @escaping ([String: Any]) -> Bool = { _ in true }) async throws -> [String: Any] {
        try await harness.until(engine, events, .moduleFolders) { sheet($0).map { $0["canChange"] as? Bool == true && matches($0) } ?? false }
        return try #require(sheet(harness.read(engine, .moduleFolders)))
    }

    private func planID(_ sheet: [String: Any]) -> String? { (sheet["plan"] as? [String: Any])?["id"] as? String }

    @Test func aModuleMovesOnlyForThePlanOnScreen() async throws {
        let store = FakeCourseFolders()
        let (harness, engine, events) = try await signedIn(store)
        #expect(beepbarModuleFoldersPreview(engine, 110, "slide") == state)
        #expect(beepbarModuleFoldersOpen(engine, 1) == ok)
        let opened = try await rulesSettled(harness, engine, events)
        #expect((opened["modules"] as? [[String: Any]])?.map { $0["moduleId"] as? Int } == [110, 90])

        #expect(beepbarModuleFoldersPreview(engine, 110, "slide") == ok)
        let first = try #require(planID(try await rulesSettled(harness, engine, events) { planID($0) != nil }))
        #expect(beepbarModuleFoldersPreview(engine, 110, "materiali") == ok)
        let second = try #require(planID(try await rulesSettled(harness, engine, events) { planID($0).map { $0 != first } ?? false }))
        #expect(beepbarModuleFoldersApply(engine, first) == state, "a plan no longer on screen was accepted")
        #expect(store.rules.first?.localFolder == nil)

        let gate = PlainGate()
        store.holdMoves(gate)
        #expect(beepbarModuleFoldersApply(engine, second) == ok)
        for await _ in store.held { break }
        #expect(beepbarModuleFoldersApply(engine, second) == busy)
        #expect(beepbarModuleFoldersPreview(engine, 110, nil) == busy)
        #expect(beepbarModuleFoldersDeleteRule(engine, 90) == busy)
        gate.open()
        let moved = try await rulesSettled(harness, engine, events) { $0["plan"] is NSNull }
        #expect((moved["modules"] as? [[String: Any]])?.first?["folder"] as? String == "materiali")

        #expect(beepbarModuleFoldersDeleteRule(engine, 90) == ok)
        _ = try await rulesSettled(harness, engine, events) { ($0["modules"] as? [Any])?.count == 1 }
        #expect(beepbarModuleFoldersPreview(engine, 110, nil) == ok)
        let back = try await rulesSettled(harness, engine, events) { planID($0) != nil }
        #expect((back["plan"] as? [String: Any])?["folder"] is NSNull)
        #expect(beepbarModuleFoldersClose(engine) == ok)
        try await harness.until(engine, events, .moduleFolders) { $0["sheet"] is NSNull }
        #expect(beepbarModuleFoldersClose(engine) == state)
        await harness.destroyAndWaitForRelease(engine)
    }

    /// The engine has nothing to publish for a course that is gone, so the call itself has to say no.
    @Test func aCourseThatLeftTheListTakesNoChange() async throws {
        let store = FakeCourseFolders()
        let (harness, engine, events) = try await signedIn(store)
        #expect(beepbarModuleFoldersOpen(engine, 1) == ok)
        _ = try await rulesSettled(harness, engine, events)
        harness.api.answer("fake", .success([remoteCourse(2, "Fisica")]))
        #expect(beepbarCourseRefresh(engine) == ok)
        try await harness.until(engine, events, .courses) { ($0["courses"] as? [[String: Any]])?.map { $0["id"] as? Int } == [2] }
        #expect(sheet(harness.read(engine, .moduleFolders))?["canChange"] as? Bool == false)
        #expect(beepbarModuleFoldersPreview(engine, 110, "slide") == notFound)
        #expect(beepbarModuleFoldersDeleteRule(engine, 90) == notFound)
        #expect(beepbarModuleFoldersClose(engine) == ok)
        try await harness.until(engine, events, .moduleFolders) { $0["sheet"] is NSNull }
        #expect(store.rules.count == 2)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func badModuleArgumentsAreRefusedBeforeAnything() async throws {
        let (harness, engine, events) = try await signedIn(FakeCourseFolders())
        #expect(beepbarModuleFoldersOpen(engine, 0) == invalid)
        #expect(beepbarModuleFoldersOpen(engine, 2) == notFound)
        #expect(beepbarModuleFoldersOpen(nil, 1) == invalid)
        #expect(beepbarModuleFoldersOpen(engine, 1) == ok)
        _ = try await rulesSettled(harness, engine, events)
        #expect(beepbarModuleFoldersPreview(engine, 110, "  ") == invalid)
        let notUTF8: [CChar] = [-1, 0]
        #expect(beepbarModuleFoldersPreview(engine, 110, notUTF8) == invalid, "bytes that are not UTF-8 became Moodle's layout")
        #expect(beepbarModuleFoldersPreview(engine, 90, "slide") == notFound, "a module that is gone got a plan")
        #expect(beepbarModuleFoldersDeleteRule(engine, 110) == notFound, "the rule of a module still on Moodle was removed")
        #expect(beepbarModuleFoldersApply(engine, nil) == invalid)
        #expect(beepbarModuleFoldersApply(engine, "1") == invalid)
        #expect(beepbarModuleFoldersApply(engine, "00000000-0000-0000-0000-0000000000A1") == state)
        await harness.destroyAndWaitForRelease(engine)
    }

    @Test func anEngineWithoutTheFoldersHasNoModuleSheet() async throws {
        let (harness, engine, _) = try await signedIn(nil)
        #expect(beepbarModuleFoldersOpen(engine, 1) == EngineStatus.unsupported.rawValue)
        await harness.destroyAndWaitForRelease(engine)
    }
}
