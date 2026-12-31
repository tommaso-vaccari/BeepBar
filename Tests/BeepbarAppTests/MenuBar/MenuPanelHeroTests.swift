import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The menu panel's hero block (7 Dec «Riprendi» / «Prossima lezione» card and its one-line summary):
/// which lesson it picks across courses, what its «Fatta» ticks, and the pure mapping of Settings'
/// «Solo manuale». All pure model code, no window, account or language switch (Italian default).
struct MenuPanelHeroTests {
    private let key = RecmanCourseKey(courseCode: "054301", academicYear: 2026)!

    private func recording(_ id: String, day: Int) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: key.courseCode, academicYear: key.academicYear, title: "Lezione \(id)",
                        recordedAt: Date(timeIntervalSince1970: Double(day) * 86_400), kind: "Lezione", duration: "88 min", size: nil,
                        previewURL: URL(string: "https://example.invalid/\(id)")!)
    }

    private func course(_ id: Int64, day: Int, watched: Int? = nil, done: Int = 3, total: Int = 10, files: Int = 0,
                        canMark: Bool = true) -> MenuPanelCourseInput {
        let next = recording("r\(id)", day: day)
        return MenuPanelCourseInput(
            id: id, abbreviation: "C\(id)", name: "Course \(id)", hueIndex: Int(id) % 8, key: key,
            summary: CourseWatchSummary(done: done, total: total, remainingMinutes: 300, unknownDurationCount: 0, next: next),
            playTarget: RecordingMenuTarget(owner: 7, courseID: id, key: key), canMarkAttended: canMark,
            nextTitle: next.title, nextRecordingID: next.id, nextMinutes: 88, nextWatchedPercent: watched,
            newFiles: files, latestFileName: files > 0 ? "notes-\(id).pdf" : nil)
    }

    private func inputs(_ state: ShellSyncState = .ok, courses: [MenuPanelCourseInput], undo: Int64? = nil) -> MenuPanelInputs {
        let presentation = ShellSyncPresentation.make(state, .init(lastSync: "10:42", newFiles: 2, pendingChoices: 0, retryAt: "11:42"))
        return MenuPanelInputs(state: state, presentation: presentation, syncFraction: nil, menuAction: .synchronize, menuActionTitle: "",
                               canSynchronize: true, hasRoot: true, courses: courses, undoCourseID: undo)
    }

    private func resume(_ inputs: MenuPanelInputs) -> MenuPanelHero.Resume? {
        if case .resume(let hero)? = MenuPanelModel.hero(inputs) { return hero }
        return nil
    }

    /// A lesson already started outranks a newer one not started; the card says «Riprendi» with the
    /// percentage and the time left. Mutation: rank by date only, or label every hero «Riprendi».
    @Test func aStartedLessonIsResumedBeforeANewerOne() throws {
        let hero = try #require(resume(inputs(courses: [course(1, day: 9), course(2, day: 3, watched: 38)])))
        #expect(hero.courseID == 2 && hero.eyebrow == "Riprendi")
        #expect(hero.fraction == 0.38)
        #expect(hero.subtitle == "38% · \(MenuPanelModel.durationText(54)) rimasti" || hero.subtitle == "38% · \(MenuPanelModel.durationText(55)) rimasti")
        #expect(hero.playAction == .play(RecordingMenuTarget(owner: 7, courseID: 2, key: key)))
    }

    /// With nothing started the newest next lecture wins, and a tie keeps the list order; the card
    /// reads «Prossima lezione» and «Da iniziare · length». Mutation: oldest first, or ignore the tie order.
    @Test func withNothingStartedTheNewestLectureWinsAndTiesKeepTheOrder() throws {
        let newest = try #require(resume(inputs(courses: [course(1, day: 2), course(2, day: 8), course(3, day: 5)])))
        #expect(newest.courseID == 2 && newest.eyebrow == "Prossima lezione" && newest.fraction == 0)
        #expect(newest.subtitle == "Da iniziare · \(MenuPanelModel.durationText(88))")
        let tie = try #require(resume(inputs(courses: [course(4, day: 6), course(5, day: 6)])))
        #expect(tie.courseID == 4)
    }

    /// The one example the Mac and the engine's tray are both held to (#918; the engine's half is
    /// `theTraysNextLessonIsTheStartedOneElseTheNewest` in `EngineRecordingsTests`).
    @Test func theHeroFollowsTheTraysExample() throws {
        func next(watched: Int?) -> Int64? {
            resume(inputs(courses: [course(1, day: 9), course(2, day: 3, watched: watched), course(3, day: 12)]))?.courseID
        }
        #expect(next(watched: 38) == 2)
        #expect(next(watched: nil) == 3)
    }

    /// A course with every lesson done or no known next lecture is not a candidate. Mutation: drop the
    /// `done < total` filter (the hero would offer a lesson that does not exist).
    @Test func finishedCoursesAreNotCandidates() throws {
        let hero = try #require(resume(inputs(courses: [course(1, day: 9, done: 10, total: 10), course(2, day: 1)])))
        #expect(hero.courseID == 2)
    }

    /// Signed out of Polimi: the hero asks to sign in, offers no progress bar and no «Fatta» (it could
    /// not be undone from a lesson the student cannot play). Mutation: keep the play action or the mark.
    @Test func polimiSignInReplacesPlayAndMark() throws {
        let hero = try #require(resume(inputs(.polimi, courses: [course(1, day: 4, watched: 20)])))
        #expect(hero.needsSignIn && hero.fraction == nil && hero.mark == nil)
        #expect(hero.playAction == .signInPolimi)
        #expect(hero.subtitle == "Accedi con Polimi per riprodurre")
    }

    /// The hero's «Fatta» ticks the lesson the hero shows, never the course's latest lecture (that is the
    /// row's «In aula»). Mutation: use `.markAttended` for the hero, or the wrong recording id.
    @Test func heroDoneMarksTheHeroLessonNotTheLatest() throws {
        let input = course(1, day: 4)
        let hero = try #require(resume(inputs(courses: [input])))
        guard case .mark(_, let action)? = hero.mark else { Issue.record("mark expected"); return }
        #expect(action == .markRecordingDone(courseID: 1, key: key, recordingID: "r1"))
        let row = MenuPanelModel.card(input, inputs: inputs(courses: [input]))
        guard case .mark(_, let rowAction)? = row.mark else { Issue.record("row mark expected"); return }
        #expect(rowAction == .markAttended(courseID: 1, key: key), "the row keeps «In aula»")
        #expect(rowAction != action)
        // Without a key or an id nothing can be ticked; after a tick the same slot offers the undo.
        #expect(resume(inputs(courses: [course(1, day: 4, canMark: false)]))?.mark == nil)
        guard case .undo(_, let undo)? = resume(inputs(courses: [input], undo: 1))?.mark else { Issue.record("undo expected"); return }
        #expect(undo == .undoAttended(courseID: 1))
        #expect(!MenuPanelController.closesPanel(action), "the tick shows in place")
    }

    /// Every lesson watched: no block, so the panel keeps no empty space. Recordings off: the new files
    /// with «Mostra», or no block. Mutations: show a summary when lessons are known; drop the empty case.
    @Test func withoutLessonsTheHeroSummarises() throws {
        let allDone = course(1, day: 4, done: 10, total: 10)
        #expect(MenuPanelModel.hero(inputs(courses: [allDone])) == nil)
        #expect(MenuPanelModel.hero(inputs(.caughtup, courses: [allDone])) == nil)
        // New files do not bring the block back: each course's row already counts them.
        #expect(MenuPanelModel.hero(inputs(courses: [course(1, day: 4, done: 10, total: 10, files: 2)])) == nil)
        // Recordings off (norec): only the files, with the latest file name and the course count.
        guard case .summary(let files)? = MenuPanelModel.hero(inputs(.norec, courses: [course(1, day: 4, files: 2), course(2, day: 4, files: 1)])) else { Issue.record("files summary expected"); return }
        #expect(files.title == "3 file nuovi" && files.button == "Mostra")
        #expect(files.subtitle == "in 2 corsi · ultimo: notes-2.pdf")
        #expect(MenuPanelModel.hero(inputs(.norec, courses: [course(1, day: 4)])) == nil)
    }

    @Test func incompleteKnowledgeDoesNotClaimEverythingIsWatched() {
        var pending = course(1, day: 4)
        pending.nextTitle = nil
        #expect(MenuPanelModel.hero(inputs(courses: [pending])) == nil)

        let complete = course(1, day: 4, done: 10, total: 10)
        var unknown = course(2, day: 4, done: 10, total: 10)
        unknown.archiveUnknown = true
        #expect(MenuPanelModel.hero(inputs(courses: [complete, unknown])) == nil)
    }

    // MARK: «Solo manuale»

    /// The Sync tab's popup folds the old automatic-sync switch into its last choice: off shows
    /// «Solo manuale» whatever interval is stored, on shows the stored interval (the nearest offered
    /// one for an old build's value). Mutation: ignore `automaticEnabled`.
    @Test @MainActor func manualOnlyMapsToAutomaticSyncOff() {
        let choices = SyncSettingsModel.intervalChoices.map(\.seconds)
        #expect(SyncSettingsModel.selection(automaticEnabled: false, storedInterval: 3_600, choices: choices) == SyncSettingsModel.manualOnly)
        #expect(SyncSettingsModel.selection(automaticEnabled: true, storedInterval: 3_600, choices: choices) == 3_600)
        #expect(SyncSettingsModel.selection(automaticEnabled: true, storedInterval: 1_000, choices: choices) == choices.first)
        #expect(!choices.contains(SyncSettingsModel.manualOnly), "0 must never be a real interval")
    }

    /// Choosing «Solo manuale» turns automatic sync off and leaves the stored interval alone; choosing
    /// an interval sets it and turns automatic sync back on. Mutation: write 0 as the interval.
    @Test func choosingManualOnlyKeepsTheIntervalAndAnIntervalReenablesSync() {
        let manual = SyncSettingsModel.change(selection: SyncSettingsModel.manualOnly)
        #expect(manual.interval == nil && manual.automaticEnabled == false)
        let hourly = SyncSettingsModel.change(selection: 3_600)
        #expect(hourly.interval == 3_600 && hourly.automaticEnabled)
    }

    /// End to end through the controller's setters (what the popup calls): after «Solo manuale» the
    /// popup reads manual again and the interval survives; picking it back restores it.
    @Test @MainActor func manualOnlyRoundTripsThroughTheController() {
        let suite = WeBeepAuthenticationController.throwawayDefaultsSuite()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, defaults: UserDefaults(suiteName: suite)!)
        let choices = SyncSettingsModel.intervalChoices.map(\.seconds)
        func apply(_ selection: Int) {
            let change = SyncSettingsModel.change(selection: selection)
            if let interval = change.interval { controller.setAutomaticSyncInterval(interval) }
            if change.automaticEnabled != controller.automaticSyncEnabled { controller.setAutomaticSync(enabled: change.automaticEnabled) }
        }
        apply(7_200)
        #expect(controller.automaticSyncEnabled && controller.automaticSyncInterval == 7_200)
        apply(SyncSettingsModel.manualOnly)
        #expect(!controller.automaticSyncEnabled && controller.automaticSyncInterval == 7_200)
        #expect(SyncSettingsModel.selection(automaticEnabled: controller.automaticSyncEnabled, storedInterval: controller.automaticSyncInterval, choices: choices) == SyncSettingsModel.manualOnly)
        apply(7_200)
        #expect(controller.automaticSyncEnabled)
    }
}
