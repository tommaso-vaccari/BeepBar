import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Time moves only through `FakeClock`; a coalesced write is awaited through the file's `written`
/// stream. The suite limit turns a regression that would hang into a failure.
@Suite(.timeLimit(.minutes(1)))
struct JSONSettingsStoreTests {
    private let delay = 0.5

    private func makeStore(
        _ file: any SettingsFile, clock: FakeClock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0)),
        log: FakeEngineLog = FakeEngineLog()
    ) -> JSONSettingsStore {
        JSONSettingsStore(file: file, clock: clock, log: log, flushDelay: delay)
    }

    private func object(_ data: Data?) throws -> [String: Any] {
        let bytes = try #require(data)
        return try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    @Test(arguments: SettingsStoreContract.allCases)
    func contract(_ rule: SettingsStoreContract) {
        let file = CountingSettingsFile(Data(#"{"\#(SettingsStoreContract.foreignKey)":{"nested":[1,null]}}"#.utf8))
        rule.check { makeStore(file) }
    }

    /// Only `value` and `set`: the protocol answers the rest.
    private struct BareStore: SettingsStore {
        func value(_ key: String) -> SettingValue? { nil }
        func set(_ value: SettingValue?, for key: String) {}
    }

    /// #1049: the defaults say that nothing is buffered and no copy is kept, not that a value is stored.
    @Test func theProtocolsDefaultAnswersProveNothing() {
        let store = BareStore()
        store.set(.int(1), for: "k")
        #expect(store.commit() && store.eraseSetAside())
        #expect(store.value("k") == nil)
        #expect(store.keys(withPrefix: "") == nil, "cannot list, which is not «none»")
    }

    @Test func coalescesOneBatchIntoOneWrite() async throws {
        let file = CountingSettingsFile()
        let clock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0))
        let store = makeStore(file, clock: clock)
        for n in 0..<100 { store.set(.int(n), for: "k\(n % 7)") }
        await clock.waitForSleepers(1)
        #expect(clock.requestedDeadlines.count == 1, "one timer per batch")
        #expect(file.replaceCount == 0, "nothing is written before the delay")
        clock.advance(by: delay)
        var written = file.written.makeAsyncIterator()
        await written.next()
        #expect(file.replaceCount == 1)

        store.set(.int(1), for: "later")
        await clock.waitForSleepers(1)
        clock.advance(by: delay)
        await written.next()
        #expect(file.replaceCount == 2, "the next batch arms a new timer")
    }

    @Test func zeroIOAtRestAndReadsFromMemory() {
        let file = CountingSettingsFile(Data(#"{"k":"v"}"#.utf8))
        let clock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0))
        let store = makeStore(file, clock: clock)
        #expect(file.readCount == 1, "loaded once")
        for _ in 0..<10_000 { #expect(store.value("k") == .string("v")) }
        store.set(.string("v"), for: "k")  // unchanged: not a change
        store.flush()
        #expect(file.readCount == 1 && file.replaceCount == 0)
        #expect(clock.requestedDeadlines.isEmpty, "no timer at rest")
    }

    @Test func unknownKeysSurviveARewriteAndAreIgnoredOnRead() async throws {
        let original = #"{"known":"a","future":{"nested":[1,2,{"x":null}]},"nums":[1,2],"pi":3.5}"#
        let file = CountingSettingsFile(Data(original.utf8))
        let store = makeStore(file)
        #expect(store.value("future") == nil && store.value("nums") == nil, "no engine type, ignored")
        #expect(store.value("known") == .string("a"))
        store.set(.string("b"), for: "known")
        store.flush()
        let out = try object(file.contents)
        #expect(out["known"] as? String == "b")
        #expect(out["pi"] as? Double == 3.5)
        #expect((out["nums"] as? [Int]) == [1, 2])
        let future = try #require(out["future"] as? [String: Any])
        #expect((future["nested"] as? [Any])?.count == 3)
    }

    @Test func corruptFileIsMovedAsideDefaultsUsedAndLogged() throws {
        let log = FakeEngineLog()
        for bad in ["{not json", "[1,2]", ""] {
            let file = CountingSettingsFile(Data(bad.utf8))
            let store = makeStore(file, log: log)
            #expect(store.value("k") == nil)
            #expect(file.moveAsideCount == 1, "\(bad)")
        }
        #expect(log.entries.count == 3 && log.entries.allSatisfy { $0.0 == .error })
    }

    @Test func failedWriteKeepsMemoryLogsAndTheNextFlushRetries() throws {
        let inner = CountingSettingsFile(Data(#"{"old":1}"#.utf8))
        let failing = FailingSettingsFile(wrapping: inner, failures: 1)
        let log = FakeEngineLog()
        let store = makeStore(failing, log: log)
        store.set(.int(2), for: "new")
        store.flush()
        let before = try object(inner.contents)
        #expect(inner.replaceCount == 0 && before["new"] == nil, "the old file is untouched")
        #expect(store.value("new") == .int(2), "memory stays authoritative")
        #expect(log.entries.contains { $0.0 == .error })
        store.flush()
        let out = try object(inner.contents)
        #expect(out["new"] as? Int == 2 && out["old"] as? Int == 1)
        #expect(failing.attemptCount == 2)
    }

    /// #1049: what was changed since the refused write goes out with it, in the order it was asked.
    @Test func aRetryWritesTheLatestValuesAndKeepsTheOthers() async {
        let file = CountingSettingsFile(Data(#"{"other":1,"gone":1}"#.utf8))
        let clock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0))
        let store = makeStore(FailingSettingsFile(wrapping: file, failures: 1), clock: clock)
        store.set(.int(1), for: "k")
        #expect(!store.commit())
        store.set(.int(2), for: "k")
        store.set(nil, for: "gone")
        await clock.waitForSleepers(1)
        clock.advance(by: delay)
        var written = file.written.makeAsyncIterator()
        await written.next()
        let reopened = makeStore(file)
        #expect(reopened.value("k") == .int(2) && reopened.value("gone") == nil && reopened.value("other") == .int(1))
    }

    /// #1049: the timer armed before a commit neither writes again nor takes the place of the next one.
    @Test func aCommitRetiresTheScheduledWrite() async {
        let file = CountingSettingsFile()
        let clock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0))
        let store = makeStore(file, clock: clock)
        store.set(.int(1), for: "k")
        await clock.waitForSleepers(1)
        #expect(store.commit())
        #expect(clock.sleeperCount == 0 && file.replaceCount == 1)
        clock.advance(by: delay / 2)
        store.set(.int(2), for: "k")
        await clock.waitForSleepers(1)
        clock.advance(by: delay / 2)
        #expect(clock.sleeperCount == 1, "the first deadline is not the second's")
        #expect(makeStore(file).value("k") == .int(1))
        clock.advance(by: delay / 2)
        var written = file.written.makeAsyncIterator()
        await written.next()
        await written.next()
        #expect(makeStore(file).value("k") == .int(2))
        #expect(store.commit() && file.replaceCount == 2, "nothing left to write")
    }

    /// #1049: refused like a full disk. It holds back the whole file until the value is replaced.
    @Test func aNumberJSONCannotHoldFailsTheCommitAndKeepsTheFile() {
        let file = CountingSettingsFile(Data(#"{"old":1}"#.utf8))
        let store = makeStore(file)
        store.set(.double(.infinity), for: "k")
        store.set(.int(2), for: "old")
        #expect(!store.commit())
        #expect(makeStore(file).value("old") == .int(1))
        store.set(nil, for: "k")
        #expect(store.commit())
        #expect(makeStore(file).value("old") == .int(2))
    }

    @Test func aMissingFileIsCommittedWithoutCreatingIt() {
        let file = CountingSettingsFile()
        let store = makeStore(file)
        store.set(nil, for: "k")
        #expect(store.commit() && store.keys(withPrefix: "") == [])
        #expect(file.contents == nil && file.replaceCount == 0)
    }

    /// #1049: a copy that stays is reported, and says nothing of the settings themselves.
    @Test func aCopyThatCannotBeDeletedIsReportedAndRetried() {
        let file = CountingSettingsFile()
        let log = FakeEngineLog()
        let store = makeStore(FailingSettingsFile(wrapping: file, failures: 0, removalFailures: 1), log: log)
        store.set(.int(1), for: "k")
        #expect(!store.eraseSetAside())
        #expect(log.entries.count == 1 && file.removeSetAsideCount == 0)
        #expect(store.commit() && makeStore(file).value("k") == .int(1))
        #expect(store.eraseSetAside() && file.removeSetAsideCount == 1)
    }

#if os(macOS)
    /// The same refusals from a real folder. Not on Windows, where the mode denies nothing, nor as root on Linux.
    @Test func aReadOnlyFolderRefusesAndLosesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)")
        func allowWrites(_ allowed: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: allowed ? 0o700 : 0o500], ofItemAtPath: folder.path)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? allowWrites(true); try? FileManager.default.removeItem(at: folder) }
        try Data(#"{"old":1}"#.utf8).write(to: folder.appendingPathComponent("settings.json"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("settings.json.corrupt-1"))
        let file = PrivateSettingsFile(directory: folder)
        let store = makeStore(file)
        try allowWrites(false)
        store.set(.int(2), for: "new")
        #expect(!store.commit() && !store.eraseSetAside())
        let before = makeStore(file)
        #expect(before.value("old") == .int(1) && before.value("new") == nil)
        try allowWrites(true)
        #expect(store.commit() && store.eraseSetAside())
        let after = makeStore(file)
        #expect(after.value("old") == .int(1) && after.value("new") == .int(2))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["settings.json"])
    }
#endif

    /// #918: reopen the bytes after each attempt without a shutdown flush or advancing the timer.
    @Test func erasureAcknowledgesOnlyAReplacementThatSurvivesReopening() {
        let file = CountingSettingsFile(Data(#"{"A":1,"B":2}"#.utf8))
        let store: any SettingsStore = makeStore(FailingSettingsFile(wrapping: file, failures: 1))
        store.set(nil, for: "A")
        #expect(!store.commit())
        #expect(makeStore(file).value("A") == .int(1))
        #expect(store.commit())
        let reopened = makeStore(file)
        #expect(reopened.value("A") == nil)
        #expect(reopened.value("B") == .int(2))
    }

    /// #918, T7: every copy goes and nothing else; through the lease the Windows host adds.
    @Test func erasingTheCopiesRemovesThemAndNothingElse() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("beepbar-copies-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = LeasedSettingsFile(PrivateSettingsFile(directory: directory), EngineSlotLease(EngineSlot()))
        #expect(makeStore(file).eraseSetAside(), "no folder yet")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in ["settings.json.corrupt-1", "settings.json.corrupt-2", ".settings-left.tmp", "other.dat"] {
            try Data("x".utf8).write(to: directory.appendingPathComponent(name))
        }
        try Data("{}".utf8).write(to: directory.appendingPathComponent("settings.json"))
        #expect(makeStore(file).eraseSetAside())
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["other.dat", "settings.json"])
    }

    @Test func unreadableFileIsNeverOverwritten() {
        let inner = CountingSettingsFile(Data(#"{"old":1}"#.utf8))
        let log = FakeEngineLog()
        let store = makeStore(FailingSettingsFile(wrapping: inner, failures: 0, failReads: true), log: log)
        #expect(!store.commit(), "an unreadable key cannot be confirmed absent (#918)")
        store.set(.int(2), for: "new")
        store.flush()
        store.flush()
        #expect(inner.replaceCount == 0)
        #expect(store.value("new") == .int(2), "still served from memory")
        #expect(log.entries.filter { $0.0 == .error }.count == 1, "logged once")
    }

    @Test func corruptFileThatCannotBeMovedAsideIsNeverOverwritten() {
        let inner = CountingSettingsFile(Data("garbage".utf8))
        let store = makeStore(FailingSettingsFile(wrapping: inner, failures: 0, failMoveAside: true))
        store.set(.int(1), for: "k")
        #expect(!store.commit())
        #expect(inner.replaceCount == 0)
        #expect(store.value("k") == .int(1))
    }

    @Test func releasedStoreWritesPendingChanges() {
        let file = CountingSettingsFile()
        var store: JSONSettingsStore? = makeStore(file)
        store?.set(.int(1), for: "k")
        store = nil
        #expect(file.replaceCount == 1)
    }

    @Test func wholeNumberDoubleSurvivesTheFile() {
        let root = UUID()
        let file = CountingSettingsFile()
        let store = makeStore(file)
        EngineSettings.setLastSuccessfulReconciliation(Date(timeIntervalSince1970: 5), in: store, root: root)
        store.flush()
        let reopened = makeStore(CountingSettingsFile(file.contents))
        #expect(EngineSettings.lastSuccessfulReconciliation(in: reopened, root: root)?.timeIntervalSince1970 == 5.0)
    }

    @Test func listsTheKeysWithAPrefix() {
        let store = makeStore(CountingSettingsFile())
        for key in ["a.one", "a.two", "b.a."] { store.set(.bool(true), for: key) }
        store.set(nil, for: "a.two")
        #expect(store.keys(withPrefix: "a.") == ["a.one"])
    }

    @Test func shutdownFlushesWithoutWaitingForTheTimer() async throws {
        let fakes = FakePlatform()
        let file = CountingSettingsFile()
        let store = makeStore(file, clock: fakes.clock)
        let engine = BeepbarEngine(config: EngineConfig(), platform: fakes.platform(settings: store))
        let recorder = EventRecorder()
        engine.setObserver { recorder.record($0, $1) }
        #expect(engine.submit(.updateSettings([.dataSaver(true), .autoSync(true)])) == .ok)
        engine.requestShutdown()
        await recorder.waitForGeneration(2)
        #expect(recorder.recorded.map(\.event) == [.settings, .shutdownReady])
        #expect(file.replaceCount == 1, "written on shutdown, the delay never elapsed")
        let out = try object(file.contents)
        #expect(out[EngineSettings.Key.dataSaver] as? Bool == true)
        #expect(out[EngineSettings.Key.autoSync] as? Bool == true)
    }

    @Test func readLatencyAndWriteCountForAHundredChanges() async {
        let file = CountingSettingsFile()
        let clock = FakeClock(now: Date(timeIntervalSinceReferenceDate: 0))
        let store = makeStore(file, clock: clock)
        for n in 0..<100 { store.set(.int(n), for: "k\(n)") }
        store.flush()
        var samples: [Duration] = []
        let c = ContinuousClock()
        for _ in 0..<10_000 {
            let t = c.now
            _ = store.value("k50")
            samples.append(c.now - t)
        }
        samples.sort()
        print("PERF loadReads=\(file.readCount) writes=\(file.replaceCount) median=\(samples[5_000]) p99=\(samples[9_900])")
        #expect(file.readCount == 1 && file.replaceCount == 1, "one load, one write")
    }

    @Test func realFileIsUserOnlyAndAStrayTemporaryDoesNotHideTheOldContents() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = PrivateSettingsFile(directory: folder)
        let store = makeStore(file)
        store.set(.bool(true), for: "k")
        store.flush()
        let target = folder.appendingPathComponent("settings.json")
        try expectOnlyUserCanAccess(target)

        // A crash mid-write leaves a partial temporary next to the real file, never in its place.
        try Data("{\"k\":".utf8).write(to: folder.appendingPathComponent(".settings-crashed.tmp"))
        #expect(makeStore(PrivateSettingsFile(directory: folder)).value("k") == .bool(true))

        // Corrupt: moved to settings.json.corrupt-1, then -2.
        for n in 1...2 {
            try Data("garbage".utf8).write(to: target)
            #expect(makeStore(PrivateSettingsFile(directory: folder)).value("k") == nil)
            #expect(FileManager.default.fileExists(atPath: target.path + ".corrupt-\(n)"))
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
    }
}
