import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// Deletions that may be said done only once they are on the disk (#918).
extension EngineRecordingsTests {
    /// Recordings switched off: a settings file that cannot be written leaves the progress in it, and it is said.
    /// «Riprova» only writes: run after the recordings are back on, it must not erase what was done since.
    @Test func turningRecordingsOffIsConfirmedAndRetryingOnlyWrites() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            settings.blockErasureWrites(true)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(await run(.retryStudyDeletion, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed, "still not on the disk")

            setup.archive.answer(Self.key, .success([Self.lecture("a"), Self.lecture("b", day: 2)]))
            #expect(await run(.setEnabled(true), engine, recorder) == nil)
            await until(engine, recorder) { $0.listings[Self.key]?.updatedAt != nil }
            await engine.settleRecordings()
            let id = Self.identity("b")
            #expect(await run(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            await engine.settleRecordings()

            settings.blockErasureWrites(false)
            #expect(await run(.retryStudyDeletion, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(!engine.snapshot().recordings.studyDeletionFailed)
            #expect(engine.snapshot().recordings.progress[id]?.isCompleted == true)
        }
    }

    /// The new history's name is on the disk before the old file is gone: a process that ends right after the command
    /// must not come back with the progress the student switched off.
    @Test func turningRecordingsOffIsOnTheDiskWhenTheCommandReturns() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            #expect(await run(.addLesson(link: Self.playerLink.absoluteString, title: "Ospite", courseID: 1), engine, recorder) == nil)
            let id = RecordingsStudyState.identity(try #require(engine.snapshot().recordings.added.lessons.first).recording)
            #expect(await run(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            guard case .data(let data)? = settings.committed(RecordingsKey.added(1)) else { Issue.record("not on the disk"); return }
            let kept = try PropertyListDecoder().decode(ManualWebexLessons.self, from: data)
            #expect(kept.lessons.count == 1 && kept.lessons.allSatisfy { $0.progress == nil })
            #expect(settings.committed(RecordingsKey.enabled) == .bool(false))
            #expect(settings.committed(RecordingsKey.historyNamespace) != nil)
        }
    }

    /// An entry that cannot be read holds the lessons too: it stays, and what could not be erased in it is said.
    @Test func anUnreadableListOfAddedLessonsIsKeptAndSaid() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            let junk = SettingValue.data(Data("junk".utf8))
            settings.set(junk, for: RecordingsKey.added(7))
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.added(7)) == junk)
            #expect(await run(.retryStudyDeletion, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            settings.set(nil, for: RecordingsKey.added(7))
            #expect(await run(.retryStudyDeletion, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(!engine.snapshot().recordings.studyDeletionFailed)
        }
    }

    /// That entry is not a write still owed: a later write that succeeds says nothing about it.
    @Test func aWriteThatSucceedsDoesNotHideTheUnreadableList() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            settings.set(.data(Data("junk".utf8)), for: RecordingsKey.added(7))
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            #expect(await run(.retryStudyDeletion, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
        }
    }

    /// Recordings back on withdraw the request: nothing is owed any more.
    @Test func turningRecordingsBackOnDropsTheUnreadableListNotice() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            setup.install.fakes.settings.set(.data(Data("junk".utf8)), for: RecordingsKey.added(7))
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(await run(.setEnabled(true), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(!engine.snapshot().recordings.studyDeletionFailed)
        }
    }

    /// One write takes the switch and everything it erases: cut off after it, or with every later one refused, what is
    /// on the disk still owes the history's deletion and the next launch does it.
    @Test func theWriteThatTurnsRecordingsOffHoldsTheWholeErasure() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            #expect(await run(.addLesson(link: Self.playerLink.absoluteString, title: "Ospite", courseID: 1), engine, recorder) == nil)
            let id = RecordingsStudyState.identity(try #require(engine.snapshot().recordings.added.lessons.first).recording)
            #expect(await run(.setDone(lessonID: id, true, leavesWatchlist: false), engine, recorder) == nil)
            await engine.settleRecordings()
            let namespace = settings.value(RecordingsKey.historyNamespace)
            settings.blockErasureWrites(true, after: 1)
            setup.disk.isLocked = true
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(settings.committed(RecordingsKey.enabled) == .bool(false))
            #expect(settings.committed(RecordingsKey.historyDeletionPending) == .bool(true))
            #expect(settings.committed(RecordingsKey.historyNamespace) != namespace)
            #expect(settings.committed(RecordingsKey.sessionDiscarded) == .bool(true))
            #expect(settings.committed(RecordingsKey.listingsDeletionPending) == .bool(true))
            guard case .data(let data)? = settings.committed(RecordingsKey.added(1)) else { Issue.record("not on the disk"); return }
            #expect(try PropertyListDecoder().decode(ManualWebexLessons.self, from: data).lessons.allSatisfy { $0.progress == nil })

            settings.blockErasureWrites(false)
            settings.restoreLastErasureWrite()
            setup.disk.isLocked = false
            let (second, _) = await setup.launch(refreshes: false)
            await second.settleLaunch()
            await second.settleRecordings()
            #expect(settings.value(RecordingsKey.historyDeletionPending) == nil && !second.snapshot().recordings.studyDeletionFailed)
        }
    }

    /// Signing out writes that the session is discarded before the file goes: cut off in between, it is not read again.
    @Test func theDiscardedSessionIsOnTheDiskBeforeItsFileGoes() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            let atDeletion = Seen()
            setup.session.onDelete = { atDeletion.record(settings.committed(RecordingsKey.sessionDiscarded)) }
            #expect(engine.submit(.signOut) == .ok)
            await until(engine, recorder) { $0.access == .off }
            await engine.settleRecordings()
            #expect(atDeletion.values == [.bool(true)])
        }
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [SettingValue?] = []
    var values: [SettingValue?] { lock.withLock { seen } }
    func record(_ value: SettingValue?) { lock.withLock { seen.append(value) } }
}
