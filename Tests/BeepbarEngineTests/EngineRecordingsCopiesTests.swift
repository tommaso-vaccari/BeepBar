import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// The copies of a damaged settings file hold study data: the two erasures delete them (#918, T7).
extension EngineRecordingsTests {
    /// A copy that cannot go is said, without holding back the account: its history is erased.
    @Test func forgettingDeletesTheSettingsCopiesAndAStuckOneBlocksNothing() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            settings.setAsideIsStuck = true
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.accountErasurePending) == nil)
            #expect(settings.committed(RecordingsKey.historyDeletionPending) == .bool(true))

            let (second, events) = await setup.launch()
            await second.settleRecordings()
            #expect(second.snapshot().recordings.studyDeletionFailed, "the launch tries the copies again")
            #expect(await run(.refresh(courseIDs: [1], force: true), second, events) == nil)
            await second.settleRecordings()
            let id = Self.identity("a")
            #expect(await run(.setDone(lessonID: id, true, leavesWatchlist: false), second, events) == nil)
            await second.settleRecordings()
            #expect(second.snapshot().recordings.progress[id]?.isCompleted == true)

            settings.setAsideIsStuck = false
            #expect(await run(.retryStudyDeletion, second, events) == nil)
            await second.settleRecordings()
            #expect(!settings.hasSetAside && !second.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.historyDeletionPending) == nil)
        }
    }

    @Test func turningRecordingsOffDeletesTheSettingsCopies() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            settings.setAsideIsStuck = true
            #expect(await run(.setEnabled(false), engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.historyDeletionPending) == .bool(true))
            settings.setAsideIsStuck = false
            #expect(await run(.retryStudyDeletion, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(!settings.hasSetAside && !engine.snapshot().recordings.studyDeletionFailed)
        }
    }

    /// The copies going says nothing about the history: the account is still owed.
    @Test func copiesGoneDoNotSettleAHistoryThatCouldNotBeErased() async throws {
        try await with { setup in
            let (engine, recorder) = await signedIn(setup)
            let settings = setup.install.fakes.settings
            setup.disk.isLocked = true
            #expect(await run(.forgetStudyData, engine, recorder) == nil)
            await engine.settleRecordings()
            #expect(!settings.hasSetAside && engine.snapshot().recordings.studyDeletionFailed)
            #expect(settings.value(RecordingsKey.accountErasurePending) == .strings(["1"]))
        }
    }
}
