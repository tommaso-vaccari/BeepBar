import Foundation
import Testing
import BeepbarCore
import BeepbarEngine
@testable import BeepbarApp

/// Home's models and its «In aula» coordinator (slice 3a, issue #338). Every test says what it
/// proves and which change turns it red. Italian is the default language, never switched here.
@MainActor
@Suite struct HomeModelTests {
    /// #403: without recordings (switch off, or a university that has none) Home has no «Da guardare»
    /// pane and the course page has no lessons pane; with them both stay as in the mockup. Red if
    /// either screen draws a recordings block again while `isEnabled` is false.
    @Test func recordingsBlocksFollowTheSingleSwitch() {
        #expect(HomeScreen.showsLessonsPane(recordingsEnabled: true))
        #expect(!HomeScreen.showsLessonsPane(recordingsEnabled: false))
        #expect(CourseScreen.showsLessons(recordingsEnabled: true))
        #expect(!CourseScreen.showsLessons(recordingsEnabled: false))
    }

    private func link(_ id: Int64, _ name: String = "Course", hue: Int = 0) -> ShellCourseLink {
        ShellCourseLink(id: id, abbreviation: CourseAbbreviation.make(name), name: name, hueIndex: hue)
    }

    private func lesson(_ course: Int64, _ n: Int, daysAgo: Int, minutes: Int = 60, fraction: Double = 0, done: Bool = false,
                        isNew: Bool = false, canEdit: Bool = true) -> HomeLesson {
        HomeLesson(id: "\(course):\(n)", courseID: course, number: n, title: "T\(n)",
                   date: Date(timeIntervalSince1970: 1_800_000_000 - Double(daysAgo) * 86_400), minutes: minutes,
                   fraction: done ? 1 : fraction, isDone: done, isNew: isNew, canEdit: canEdit, inWatchlist: false, recording: nil)
    }

    // MARK: Cards

    /// Counts, hours and the status word of one card: 10 lessons, 4 done, one half watched, so 6 left.
    /// Red if toWatch counts started lessons as done, or hours ignore the part already watched.
    @Test func cardCountsHoursAndStatus() {
        var lessons = (1...4).map { lesson(1, $0, daysAgo: 20 - $0, done: true) }
        lessons += [lesson(1, 5, daysAgo: 10, minutes: 120, fraction: 0.5)]
        lessons += (6...10).map { lesson(1, $0, daysAgo: 10 - $0, minutes: 90) }
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons)], toResolve: 0)
        let card = model.cards[0]
        #expect(card.total == 10)
        #expect(card.toWatch == 6)
        // 60 min left of lesson 5 + 5 × 90 = 510 min = 8.5 h, rounded to 9.
        #expect(card.hoursLeft == 9)
        #expect(card.status == .behind)  // 6 of 10 left is above 50 %
        #expect(card.doneCount == 4)
        #expect(card.meta == "6 da guardare · ~9 h")
        #expect(model.summary == "6 da guardare · ~9 h")
        #expect(card.histogram.count == 10)
        #expect(card.histogram[4] == LessonProgress(watched: 0.5, isNew: false))
    }

    /// «N nuova»: only new lessons still to watch count, and the bar of a new lesson is outlined.
    /// Red if a done lesson that is still flagged new is counted.
    @Test func newLessonsCountOnlyThoseLeft() {
        let lessons = [lesson(1, 1, daysAgo: 3, done: true, isNew: true), lesson(1, 2, daysAgo: 2, isNew: true), lesson(1, 3, daysAgo: 1)]
        let card = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons)], toResolve: 0).cards[0]
        #expect(card.newLessons == 1)
        #expect(card.histogram.map(\.isNew) == [false, true, false])
    }

    /// The play button resumes the oldest lesson in progress, else starts the oldest left; «In aula»
    /// marks the most recent one left (the prototype's `target` and `latest`).
    /// Red if next is the newest lesson or ignores progress.
    @Test func nextLessonAndMarkTarget() {
        let fresh = [lesson(1, 1, daysAgo: 9, done: true), lesson(1, 2, daysAgo: 8), lesson(1, 3, daysAgo: 7), lesson(1, 4, daysAgo: 6)]
        var card = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: fresh)], toResolve: 0).cards[0]
        #expect(card.next?.number == 2)
        #expect(card.markTarget?.number == 4)
        #expect(card.nextTitle == "L2 · T2")
        let started = fresh.map { $0.number == 3 ? lesson(1, 3, daysAgo: 7, fraction: 0.4) : $0 }
        card = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: started)], toResolve: 0).cards[0]
        #expect(card.next?.number == 3)
    }

    /// The status word follows the thresholds at their exact edges (20 % and 50 % left), through the
    /// card. Red if a boundary moves.
    @Test func statusWordAtTheThresholds() {
        func status(left: Int, of total: Int) -> ProgressStatus {
            let lessons = (1...total).map { lesson(1, $0, daysAgo: total - $0, done: $0 > left) }
            return HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons)], toResolve: 0).cards[0].status
        }
        #expect(status(left: 0, of: 10) == .caughtUp)
        #expect(status(left: 2, of: 10) == .almostCaughtUp)
        #expect(status(left: 3, of: 10) == .aBitBehind)
        #expect(status(left: 5, of: 10) == .aBitBehind)
        #expect(status(left: 6, of: 10) == .behind)
    }

    /// A course with every lesson done says so and offers no play; a course without lessons
    /// (Recordings off) says what its files are instead. Red if either falls back to «0 da guardare».
    @Test func doneAndNoLessonsCards() {
        let done = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: [lesson(1, 1, daysAgo: 1, done: true), lesson(1, 2, daysAgo: 0, done: true)])], toResolve: 0).cards[0]
        #expect(done.meta == "2 lezioni, tutte fatte")
        #expect(done.doneText == "Tutte le 2 lezioni fatte")
        #expect(done.next == nil && done.markTarget == nil)
        let file = HomeFile(id: "f", name: "Slide.pdf", courseID: 2, when: Date(), isNew: true)
        let none = HomeModel.make(courses: [HomeCourseInput(link: link(2), lessons: [], newFiles: [file]), HomeCourseInput(link: link(3))], toResolve: 0).cards
        #expect(none[0].hasLessons == false)
        #expect(none[0].meta == "1 file nuovo")
        #expect(none[0].lastFileName == "Slide.pdf")
        #expect(none[1].meta == "Nessuna novità")
    }

    // MARK: Lesson list not arrived yet

    private func summary(done: Int, total: Int, minutes: Int) -> CourseWatchSummary {
        CourseWatchSummary(done: done, total: total, remainingMinutes: minutes, unknownDurationCount: 0)
    }

    private func card(state: HomeLessonsState, lessons: [HomeLesson] = [], summary: CourseWatchSummary? = nil) -> HomeCard {
        HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons, lessonsState: state, summary: summary)], toResolve: 0).cards[0]
    }

    /// Before the list (and any saved counts) arrive the card says it is loading, never «Nessuna novità».
    /// Red if an empty `lessons` is read as «the course has nothing».
    @Test func cardWithoutListIsLoadingNotEmpty() {
        let loading = card(state: .loading)
        #expect(loading.isPending && loading.meta == "Caricamento…" && loading.meta != "Nessuna novità")
        #expect(loading.playAction == nil)
    }

    /// A saved summary fills the counts while loading, without a play button. Red if the counts are
    /// not taken from it, or `next` is offered from the summary alone.
    @Test func storedSummarySeedsCountsWhileLoading() {
        let seeded = card(state: .loading, summary: summary(done: 4, total: 10, minutes: 360))
        #expect(seeded.total == 10 && seeded.toWatch == 6 && seeded.hoursLeft == 6 && seeded.doneCount == 4)
        #expect(seeded.meta == "6 da guardare · ~6 h")
        #expect(seeded.pendingNote == "Caricamento…")
        #expect(seeded.next == nil && seeded.markTarget == nil && seeded.playAction == nil)
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessonsState: .loading, summary: summary(done: 4, total: 10, minutes: 360))], toResolve: 0)
        #expect(model.toWatchTotal == 6 && model.hoursTotal == 6)
    }

    /// When the real list arrives its counts replace the saved ones. Red if the summary still wins.
    @Test func loadedListReplacesSummary() {
        let lessons = (1...3).map { lesson(1, $0, daysAgo: 5 - $0, minutes: 60) }
        let real = card(state: .loaded, lessons: lessons, summary: summary(done: 4, total: 10, minutes: 360))
        #expect(real.total == 3 && real.toWatch == 3 && real.hoursLeft == 3 && !real.isPending)
        #expect(real.meta == "3 da guardare · ~3 h" && real.next != nil)
    }

    /// A failed list keeps the saved counts and flags them; without any it says so. Never «Nessuna novità».
    /// Red if failure falls back to the empty card.
    @Test func failedListKeepsCachedCountsAndFlagsThem() {
        let stale = card(state: .failed, summary: summary(done: 4, total: 10, minutes: 360))
        #expect(stale.toWatch == 6 && stale.meta == "6 da guardare · ~6 h" && stale.pendingNote == "Non aggiornato")
        let bare = card(state: .failed)
        #expect(bare.meta == "Non aggiornato" && bare.meta != "Nessuna novità")
    }

    /// A loaded course with no lessons still says «Nessuna novità». Red if the loaded empty card is changed.
    @Test func loadedEmptyCourseStillSaysNothingNew() {
        let empty = card(state: .loaded, summary: summary(done: 4, total: 10, minutes: 360))
        #expect(empty.meta == "Nessuna novità" && !empty.isPending && !empty.hasLessons)
    }

    /// Which pending state a missing list is in. Red if a queued or running load reads as failed, or a
    /// problem, or a session that needs sign-in (nothing will arrive), reads as loading.
    @Test func playbackPolicyFollowsAccess() {
        #expect(HomePlayPolicy.make(.ready) == .play)
        #expect(HomePlayPolicy.make(.needsSignIn(nil)) == .signIn)
        #expect(HomePlayPolicy.make(.signingIn) == .disabled)
        #expect(HomePlayPolicy.make(.off) == .disabled)
        #expect(HomePlayPolicy.signIn.label == "Accedi con Polimi per riprodurre")
    }

    @Test func emptyLessonMessagesRespectUnavailableLists() {
        let failed = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessonsState: .failed, summary: summary(done: 4, total: 10, minutes: 360))], toResolve: 0, query: "missing")
        #expect(failed.toWatchTotal == 6)
        #expect(failed.lessonsEmptyNote(isWeek: true) == "Le lezioni non sono aggiornate.")
        let loading = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessonsState: .loading)], toResolve: 0)
        #expect(loading.lessonsEmptyNote(isWeek: false) == "Caricamento lezioni…")
        let empty = HomeModel.make(courses: [HomeCourseInput(link: link(1))], toResolve: 0)
        #expect(empty.lessonsEmptyNote(isWeek: false) == "Nessuna lezione da guardare.")
        #expect(empty.lessonsEmptyNote(isWeek: true) == "Il resto è già nella settimana a sinistra.")
        let search = HomeModel.make(courses: [HomeCourseInput(link: link(1))], toResolve: 0, query: "missing")
        #expect(search.lessonsEmptyNote(isWeek: true) == "Nessun risultato.")
    }

    @Test func pendingStateFromListing() {
        #expect(HomeLive.pendingState(listing: nil, access: .ready) == .loading)
        #expect(HomeLive.pendingState(listing: RecordingsListing(isLoading: true), access: .ready) == .loading)
        #expect(HomeLive.pendingState(listing: RecordingsListing(problem: .unavailable), access: .ready) == .failed)
        #expect(HomeLive.pendingState(listing: nil, access: .needsSignIn(nil)) == .failed)
    }

    // MARK: Lists

    /// «Da guardare»: newest first across courses, done lessons left out, capped at 8, and the
    /// overflow counted for «Altre N nei corsi». Red if the order is per course, the cap moves, or
    /// done lessons are listed.
    @Test func lessonListOrderingAndOverflow() {
        let a = (1...6).map { lesson(1, $0, daysAgo: 30 - $0 * 2) }
        let b = (1...6).map { lesson(2, $0, daysAgo: 29 - $0 * 2) } + [lesson(2, 7, daysAgo: 0, done: true)]
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: a), HomeCourseInput(link: link(2), lessons: b)], toResolve: 0)
        #expect(model.lessonRows.count == HomeModel.lessonLimit)
        #expect(model.moreLessons == 4)
        #expect(model.moreLessonsNote == "Altre 4 nei corsi")
        let dates = model.lessonRows.map(\.lesson.date)
        #expect(dates == dates.sorted(by: >))
        #expect(!model.lessonRows.contains { $0.lesson.isDone })
        #expect(model.toWatchTotal == 12)
    }

    /// With 8 or fewer lessons left there is no overflow and no «Watchlist ›» note.
    @Test func noOverflowWhenTheyFit() {
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: (1...3).map { lesson(1, $0, daysAgo: $0) })], toResolve: 0)
        #expect(model.moreLessons == 0)
        #expect(model.moreLessonsNote == "")
    }

    /// «Nuovi materiali»: newest first across courses, capped, counted in the note.
    @Test func fileListOrdering() {
        func file(_ i: Int, _ course: Int64) -> HomeFile { HomeFile(id: "f\(i)", name: "f\(i).pdf", courseID: course, when: Date(timeIntervalSince1970: Double(i) * 1000), isNew: true) }
        let model = HomeModel.make(courses: [HomeCourseInput(link: link(1), newFiles: (1...5).map { file($0, 1) }),
                                             HomeCourseInput(link: link(2), newFiles: (6...9).map { file($0, 2) })], toResolve: 3)
        #expect(model.fileRows.map(\.file.id) == ["f9", "f8", "f7", "f6", "f5", "f4"])
        #expect(model.newFilesTotal == 9)
        #expect(model.toResolve == 3)
        #expect(model.filesNote == "9 da ieri")
    }

    /// The empty state: no courses give an empty model with zeroed totals, never a crash, and the
    /// notes still read as sentences. Red if a total divides by zero or the note is blank.
    @Test func emptyState() {
        let model = HomeModel.make(courses: [], toResolve: 0)
        #expect(model.cards.isEmpty && model.lessonRows.isEmpty && model.fileRows.isEmpty)
        #expect(model.summary == "0 da guardare · ~0 h")
        #expect(model.filesNote == "nessun file nuovo")
    }

    @Test func recentSelectionMatchesFullSort() {
        func file(_ id: String, _ name: String, _ course: Int64, _ time: Int) -> HomeFile {
            HomeFile(id: id, name: name, courseID: course, when: Date(timeIntervalSince1970: Double(time)), isNew: false)
        }
        let recent = (0..<30).map { i in file("id\(i % 9)", i % 2 == 0 ? "match\(i)" : "other\(i)", 1, i % 4) }
        let new = (0..<8).map { i in file("id\(i)", "new\(i)", 2, i) }
        // The types are written out because the type checker took 7 s to infer them, in every gate build (#954).
        typealias Row = (file: HomeFile, link: ShellCourseLink)
        func matches(_ row: Row, _ needle: String) -> Bool {
            if needle.isEmpty { return true }
            let text: String = [row.file.name, row.link.abbreviation, row.link.name].joined(separator: " ")
            return text.localizedStandardContains(needle)
        }
        func rows(_ courses: [HomeCourseInput], _ files: KeyPath<HomeCourseInput, [HomeFile]>) -> [Row] {
            var rows: [Row] = []
            for course in courses {
                for file in course[keyPath: files] { rows.append((file: file, link: course.link)) }
            }
            return rows
        }
        func newerFirst(_ a: Row, _ b: Row) -> Bool {
            a.file.when == b.file.when ? a.file.id > b.file.id : a.file.when > b.file.when
        }
        func keys(_ rows: [Row]) -> [String] {
            rows.map { (row: Row) -> String in "\(row.file.name)-\(row.link.id)" }
        }
        let reversed: [HomeFile] = Array(recent.reversed())
        for count in [0, 1, 4, 5, 6, 8] {
            for query in ["", "match", "Course", "missing"] {
                for resolve in [0, 1] {
                    let first = HomeCourseInput(link: link(1, "Course One"), recentFiles: recent)
                    let second = HomeCourseInput(link: link(2, "Course Two"), newFiles: Array(new.prefix(count)), recentFiles: reversed)
                    let courses: [HomeCourseInput] = [first, second]
                    let needle: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    let allNew: [Row] = rows(courses, \.newFiles)
                    let filteredNew: [Row] = allNew.filter { matches($0, needle) }.sorted { (a: Row, b: Row) -> Bool in a.file.when > b.file.when }
                    let allRecent: [Row] = rows(courses, \.recentFiles).filter { matches($0, needle) }.sorted(by: newerFirst)
                    let limit: Int = resolve > 0 ? 5 : 6
                    let shown: [Row] = allNew.isEmpty ? Array(allRecent.prefix(limit)) : Array(filteredNew.prefix(6))
                    let ids = Set<String>(filteredNew.map { $0.file.id })
                    var other: [Row] = []
                    if !allNew.isEmpty && needle.isEmpty {
                        let room: Int = max(0, 5 - shown.count)
                        other = Array(allRecent.filter { !ids.contains($0.file.id) }.prefix(room))
                    }
                    let model = HomeModel.make(courses: courses, toResolve: resolve, query: query)
                    let fileKeys: [String] = model.fileRows.map { "\($0.file.name)-\($0.link.id)" }
                    let otherKeys: [String] = model.otherFileRows.map { "\($0.file.name)-\($0.link.id)" }
                    #expect(fileKeys == keys(shown))
                    #expect(otherKeys == keys(other))
                    #expect(model.newFilesTotal == allNew.count && model.matchingNewFilesTotal == filteredNew.count)
                }
            }
        }
    }

    // MARK: Navigation

    /// The three links of the brief, and the other two Home has, go where the mockup sends them.
    /// Red if «Watchlist ›» or «Tutte le novità ›» opens another page, or the to-resolve row
    /// loses its scroll to «Da risolvere».
    @Test func linkTargets() {
        #expect(HomeTarget.watchlist.route == .page(.watchlist))
        #expect(HomeTarget.news.route == .page(.news))
        #expect(HomeTarget.newsFiles.route == .newsFiles)
        #expect(HomeTarget.toResolve.route == .resolve)
        #expect(HomeTarget.allCourses.route == .page(.unsynced))
        #expect(HomeTarget.course(7).route == .page(.course(7)))
    }

    @Test func filesLinkOnlyAppearsForNewFiles() {
        func file(_ i: Int) -> HomeFile { HomeFile(id: "f\(i)", name: "f\(i).pdf", courseID: 1, when: Date(timeIntervalSince1970: Double(i) * 1000), isNew: true) }
        // New files present: «Tutte le novità ›».
        let withNew = HomeModel.make(courses: [HomeCourseInput(link: link(1), newFiles: (1...3).map { file($0) })], toResolve: 0)
        #expect(withNew.filesLinkTarget == .newsFiles)
        #expect(withNew.filesLinkTarget?.route == .newsFiles)
        let withoutNew = HomeModel.make(courses: [HomeCourseInput(link: link(1), recentFiles: (1...3).map { file($0) })], toResolve: 0)
        #expect(withoutNew.newFilesTotal == 0)
        #expect(withoutNew.filesLinkTarget == nil)
    }

    // MARK: «In aula»

    /// A stand-in for the study-state store that behaves like the real one where it matters:
    /// saves are asynchronous and serial (`progressChain`), a tick on a lesson whose save is in
    /// flight is refused (`setDone`'s pending guard), an un-tick blocks automatic completion
    /// (`setManual`), and a restore queues behind earlier saves and can be rejected.
    @MainActor private final class Store {
        var entries: [String: RecordingWatchEntry] = [:]
        var scope: HomeMarkCoordinator.Scope? = .init(account: 1, site: "a")
        /// Saves wait until `release()`: the window in which «Annulla» is pressed before the tick is saved.
        var holdSaves = false
        var rejectRestore = false
        var rejectSave = false
        var rejectClick = false
        private var pending: Set<String> = []
        private var chain: Task<Void, Never>?
        private var held: CheckedContinuation<Void, Never>?
        private var restoreStarted = false
        private var restoreWaiter: CheckedContinuation<Void, Never>?

        func release() { holdSaves = false; held?.resume(); held = nil }
        func isDone(_ id: String) -> Bool { entries[id]?.isCompleted == true }
        func settle() async { await chain?.value }
        func waitForRestore() async {
            if !restoreStarted { await withCheckedContinuation { restoreWaiter = $0 } }
        }

        func setDone(_ lesson: HomeLesson, _ done: Bool, onSave: @escaping @MainActor (Bool) -> Void) -> Bool {
            guard !rejectClick, !pending.contains(lesson.id) else { return false }
            pending.insert(lesson.id)
            let previous = chain
            let identity = scope
            chain = Task { @MainActor in
                await previous?.value
                if self.holdSaves { await withCheckedContinuation { self.held = $0 } }
                let saved = !self.rejectSave && self.scope == identity
                if saved, let new = RecordingWatchProgress.setManual(self.entries[lesson.id], done: done) { self.entries[lesson.id] = new }
                self.pending.remove(lesson.id)
                onSave(saved)
            }
            return true
        }

        func restore(_ lesson: HomeLesson, _ prior: RecordingWatchEntry?) async -> Bool {
            let previous = chain
            let identity = scope
            let task = Task { @MainActor () -> Bool in
                await previous?.value
                if self.rejectRestore || self.scope != identity { return false }
                if let new = RecordingWatchProgress.restoreManual(self.entries[lesson.id], prior: prior) { self.entries[lesson.id] = new }
                return !self.isDone(lesson.id)
            }
            chain = Task { _ = await task.value }
            restoreStarted = true
            restoreWaiter?.resume()
            restoreWaiter = nil
            return await task.value
        }
    }

    private func coordinator(_ store: Store) -> HomeMarkCoordinator {
        HomeMarkCoordinator(setDone: { store.setDone($0, $1, onSave: $2) }, entry: { store.entries[$0.id] },
                            restore: { await store.restore($0, $1) }, scope: { store.scope })
    }

    /// «In aula» marks the lesson done through the store and offers the undo; «Annulla» restores it.
    /// Red if the tick is not written, the banner state is missing, or undo leaves the lesson done.
    @Test func markThenUndo() async {
        let store = Store()
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        #expect(marks.mark(target))
        await store.settle()
        #expect(marks.last?.lesson.number == 4)
        #expect(HomeMarkCoordinator.bannerText(marks.last!) == "Lezione 4 segnata come fatta")
        #expect(marks.canUndo)
        #expect(await marks.undo())
        #expect(!store.isDone(target.id))
        #expect(marks.last == nil && !marks.canUndo)
        #expect(await !marks.undo(), "a second undo has nothing to take back")
    }

    /// «Annulla» pressed before the tick has finished saving must wait for that save and then
    /// take the mark back. The old undo sent a plain un-tick, which the store refuses while the
    /// tick is pending, and cleared the banner as if it had worked.
    /// Red if undo does not queue behind the pending save (the lesson ends up done).
    @Test func undoBeforeTheTickIsSavedWaitsForIt() async {
        let store = Store()
        store.holdSaves = true
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        marks.mark(target)
        let undo = Task { await marks.undo() }
        await store.waitForRestore()
        #expect(marks.last != nil, "the accepted mark is retained until the restore is confirmed")
        #expect(marks.bannerMark == nil, "a pending mark is not reported as saved")
        store.release()
        #expect(await undo.value)
        #expect(!store.isDone(target.id))
        #expect(marks.last == nil)
    }

    /// Undo restores the exact entry from before «In aula»: progress kept, not blocked. A plain
    /// un-tick would leave `autoCompletionBlocked` set and playback could never complete it.
    /// Red if undo is an un-tick (the entry then differs by the block).
    @Test func undoRestoresTheEntryExactly() async {
        let store = Store()
        let target = lesson(1, 4, daysAgo: 1, fraction: 0.4)
        let before = RecordingWatchEntry(furthest: 0.4, completed: nil, autoCompletionBlocked: false)
        store.entries[target.id] = before
        let marks = coordinator(store)
        marks.mark(target)
        await store.settle()
        #expect(await marks.undo())
        #expect(store.entries[target.id] == before)
        // A lesson the student had un-ticked earlier comes back blocked, as it was.
        let other = lesson(1, 5, daysAgo: 1)
        let blocked = RecordingWatchEntry(furthest: 0.7, completed: nil, autoCompletionBlocked: true)
        store.entries[other.id] = blocked
        marks.mark(other)
        await store.settle()
        #expect(await marks.undo())
        #expect(store.entries[other.id] == blocked)
    }

    /// When the restore cannot be saved the banner stays and says so, and a retry works; the page
    /// never reports a success that did not happen. Red if the banner clears or no failure shows.
    @Test func failedUndoKeepsTheBannerAndSaysSo() async {
        let store = Store()
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        marks.mark(target)
        await store.settle()
        store.rejectRestore = true
        #expect(await !marks.undo())
        #expect(marks.last != nil && marks.undoFailed)
        #expect(HomeMarkCoordinator.failureText(marks.last!) == "Non è stato possibile annullare: la lezione 4 resta segnata come fatta")
        #expect(store.isDone(target.id))
        store.rejectRestore = false
        #expect(await marks.undo())
        #expect(marks.last == nil && !marks.undoFailed)
        #expect(!store.isDone(target.id))
    }

    /// The undo is refused under another account or site, and marking needs a writable scope.
    /// Red if a stale banner can change another account's progress (principle 8).
    @Test func scopeIsRespected() async {
        let store = Store()
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        marks.mark(target)
        await store.settle()
        store.scope = .init(account: 2, site: "a")
        #expect(!marks.canUndo)
        #expect(await !marks.undo())
        #expect(store.isDone(target.id), "the other account's undo must not un-tick")
        store.scope = nil
        #expect(!marks.mark(lesson(1, 6, daysAgo: 0)), "nothing is written while signed out or Recordings is off")
        #expect(store.entries["1:6"] == nil)
    }

    /// Marking is refused for a lesson already done and for one whose stored state is unknown,
    /// so an empty box is never turned into a write. Red if either is ticked.
    @Test func markRefusals() {
        let store = Store()
        let marks = coordinator(store)
        #expect(!marks.mark(lesson(1, 1, daysAgo: 1, done: true)))
        #expect(!marks.mark(lesson(1, 2, daysAgo: 1, canEdit: false)))
        #expect(store.entries.isEmpty && marks.last == nil)
    }

    @Test func aPreviouslyWatchedLessonCanBeUntickedAndReticked() async {
        let store = Store()
        let done = lesson(1, 4, daysAgo: 1, done: true)
        let before = RecordingWatchEntry(furthest: 0.96, completed: .playback)
        store.entries[done.id] = before
        let marks = coordinator(store)
        store.holdSaves = true
        #expect(marks.toggle(done))
        #expect(!marks.toggle(done), "a pending save refuses another click")
        #expect(store.entries[done.id] == before && marks.last == nil)
        store.release()
        await store.settle()
        let blocked = RecordingWatchEntry(furthest: 0.96, autoCompletionBlocked: true)
        #expect(store.entries[done.id] == blocked)
        #expect(!marks.toggle(done), "the previous published row is stale after the save")
        let todo = lesson(1, 4, daysAgo: 1, fraction: 0.96)
        store.holdSaves = true
        #expect(marks.toggle(todo))
        #expect(marks.bannerMark == nil)
        store.release()
        await store.settle()
        #expect(marks.bannerMark?.lesson.id == done.id && store.entries[done.id]?.completed == .manual)
        #expect(await marks.undo())
        #expect(store.entries[done.id] == blocked)
    }

    @Test func failedUntickPreservesTheMarkUntilTheRetrySucceeds() async {
        let store = Store()
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        #expect(marks.mark(target))
        await store.settle()
        let previous = marks.last
        let done = lesson(1, 4, daysAgo: 1, done: true)
        store.rejectSave = true
        #expect(marks.toggle(done))
        await store.settle()
        #expect(store.isDone(done.id) && marks.last == previous && marks.saveFailure != nil)
        store.rejectSave = false
        #expect(marks.toggle(done))
        await store.settle()
        #expect(!store.isDone(done.id) && marks.last == nil && marks.saveFailure == nil && !marks.canUndo)
        #expect(await !marks.undo())
    }

    @Test func sameAccountHistoryResetInvalidatesPendingFeedbackAndUndo() async {
        let store = Store()
        let marks = coordinator(store)
        let target = lesson(1, 4, daysAgo: 1)
        #expect(marks.mark(target))
        await store.settle()
        let done = lesson(1, 4, daysAgo: 1, done: true)
        store.holdSaves = true
        #expect(marks.toggle(done))
        store.scope?.progressIdentity = UUID()
        marks.scopeChanged()
        #expect(marks.last == nil && !marks.canUndo)
        let next = lesson(1, 5, daysAgo: 0)
        #expect(marks.mark(next))
        store.release()
        await store.settle()
        #expect(marks.bannerMark?.lesson.id == next.id && marks.saveFailure == nil)
        #expect(store.isDone(done.id) && store.isDone(next.id))
    }

    @Test func rejectedMarkDoesNotReplaceTheExistingUndo() async {
        let store = Store()
        let marks = coordinator(store)
        #expect(marks.mark(lesson(1, 4, daysAgo: 1)))
        await store.settle()
        let previous = marks.last
        store.rejectClick = true
        #expect(!marks.mark(lesson(1, 5, daysAgo: 1)))
        #expect(marks.last == previous && marks.canUndo && marks.saveFailure == nil)
    }

#if DEBUG
    @Test func sampleCanUncheckABuiltInCompletedLesson() throws {
        let sample = HomeSample(marksOnAppear: false, allDone: true)
        let source = sample.source
        let before = try #require(source.courses().first?.lessons.first)
        #expect(before.isDone)
        var saved = false
        let accepted = source.setDone(before, false) { saved = $0 }
        #expect(accepted && saved)
        let after = try #require(source.courses().first?.lessons.first)
        #expect(!after.isDone && after.fraction == before.fraction)
        #expect(source.entry(after)?.autoCompletionBlocked == true)
    }
#endif

    /// A second mark replaces the first as the one «Annulla» takes back (the prototype's single
    /// undo slot), so ⌘Z never un-ticks a lesson the banner no longer names.
    @Test func undoTakesBackOnlyTheLastMark() async {
        let store = Store()
        let marks = coordinator(store)
        marks.mark(lesson(1, 4, daysAgo: 2))
        marks.mark(lesson(1, 5, daysAgo: 1))
        await store.settle()
        #expect(await marks.undo())
        #expect(store.isDone("1:4") && !store.isDone("1:5"))
    }

    // MARK: Checkbox, Polimi sign-in, linked lessons

    /// The checkbox follows today's Recordings table: hidden while the stored state is unknown,
    /// disabled while a save of it is in flight. Red if either is drawn as an ordinary checkbox.
    @Test func checkboxVisibilityAndEnabling() {
        let row = { (l: HomeLesson) in HomeLessonRow(lesson: l, link: self.link(1)).rowModel }
        var unknown = lesson(1, 1, daysAgo: 1, canEdit: false)
        unknown.known = false
        #expect(!row(unknown).checkboxVisible && !row(unknown).checkboxEnabled)
        let pending = lesson(1, 2, daysAgo: 1, canEdit: false)
        #expect(row(pending).checkboxVisible && !row(pending).checkboxEnabled)
        #expect(row(lesson(1, 3, daysAgo: 1)).checkboxEnabled)
    }

    /// With Polimi sign-in needed the card's play button starts the sign-in, not a playback.
    /// Red if the button does nothing, or plays, while signed out of Polimi.
    @Test func playButtonStartsThePolimiSignIn() {
        let lessons = [lesson(1, 1, daysAgo: 1)]
        func card(_ needs: Bool) -> HomeCard {
            HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons, needsPlaySignIn: needs)], toResolve: 0).cards[0]
        }
        #expect(card(true).playAction == .signIn)
        #expect(card(false).playAction == .play(lessons[0]))
    }

    /// Lessons added from a Webex link are lessons of their course: they count in the card and
    /// reach «Da guardare», with the checkbox state from the store. Red if the mapping drops them.
    @Test func linkedLessonsJoinTheirCourse() {
        func recording(_ id: String, _ title: String, day: Double) -> RecmanRecording {
            RecmanRecording(id: id, courseCode: "058167", academicYear: 2026, title: title,
                            recordedAt: Date(timeIntervalSince1970: 1_800_000_000 + day * 86_400), kind: "Lezione",
                            duration: "60 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/")!)
        }
        let archive = recording("a1", "Archive", day: 0)
        var webex = ManualWebexLessons()
        let added = try? webex.add(link: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123", title: "Linked", courseName: "C", courseID: 1,
                                   now: Date(timeIntervalSince1970: 1_800_000_000 + 86_400))
        let linked = webex.recordings(courseID: 1)
        #expect(added != nil && linked.count == 1)
        let model = RecordingsWatchProgressModel()
        let lessons = HomeLive.lessons(courseID: 1, recordings: [archive] + linked,
                                       values: RecordingsPresentation.WatchValues(model, canEdit: true), isNew: { _ in false }, study: RecordingsStudyState(), manual: webex)
        #expect(lessons.count == 2)
        #expect(lessons.map(\.inWatchlist) == [false, true])
        #expect(lessons.allSatisfy { !$0.known }, "nothing is known until the store is read: checkboxes hidden")
        let home = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: lessons)], toResolve: 0)
        #expect(home.cards[0].total == 2 && home.cards[0].toWatch == 2)
        #expect(home.lessonRows.contains { $0.lesson.title == "Linked" })
    }

    /// The October example of #918: archive lessons on 1, 3 and 8 October and a link dated the 5th.
    /// Home numbers the archive only (the 8th is lesson 3, as on the course page) and calls the
    /// linked lesson by its title alone, never "Lesson 0", "L0" or "Optional".
    @Test func linkedLessonsHaveNoNumberOnHome() throws {
        let formatter = ISO8601DateFormatter()
        func recording(_ id: String, _ day: Int) -> RecmanRecording {
            RecmanRecording(id: id, courseCode: "058167", academicYear: 2026, title: "Archive \(id)",
                            recordedAt: formatter.date(from: "2026-10-0\(day)T10:00:00Z")!, kind: "Lezione",
                            duration: "60 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/")!)
        }
        var webex = ManualWebexLessons()
        _ = try webex.add(link: "https://politecnicomilano.webex.com/politecnicomilano/ldr.php?RCID=abc123", title: "Linked", courseName: "C", courseID: 1,
                          now: formatter.date(from: "2026-10-05T10:00:00Z")!)
        let lessons = HomeLive.lessons(courseID: 1, recordings: [recording("a", 1), recording("b", 3), recording("c", 8)] + webex.recordings(courseID: 1),
                                       values: RecordingsPresentation.WatchValues(RecordingsWatchProgressModel(), canEdit: true),
                                       isNew: { _ in false }, study: RecordingsStudyState(), manual: webex)
        #expect(lessons.map(\.number) == [1, 2, 3, nil])
        let linked = lessons[3]
        #expect(linked.rowTitle == "Linked")
        let mark = HomeMarkCoordinator.Mark(lesson: linked, scope: .init(account: 1, site: "s"), prior: nil)
        #expect(HomeMarkCoordinator.bannerText(mark) == "Linked segnata come fatta")
        #expect(HomeMarkCoordinator.failureText(mark) == "Non è stato possibile annullare: Linked resta segnata come fatta")
        let only = HomeModel.make(courses: [HomeCourseInput(link: link(1), lessons: [linked])], toResolve: 0).cards[0]
        #expect(only.nextTitle == "Linked")
    }

    /// The one example the Mac and the engine are both held to (#918; the engine's half is
    /// `homeFilesFollowTheMacsExample` in `EngineHomeMaterialsTests`): two courses, seven files, one
    /// waiting for a choice and one hidden file of the student's. Same files, order and limits.
    /// Meant difference: for a course not listed yet the engine shows the files the last sync
    /// updated, the Mac none until the listing arrives.
    @Test func homeFilesFollowTheEnginesExample() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func file(_ id: String, _ hoursAgo: Double, _ state: CourseMaterialsFile.State = .synced, hidden: Bool = false) -> CourseMaterialsFile {
            var file = CourseMaterialsFile(id: id, path: "Slide/\(id).pdf", modified: now.addingTimeInterval(-hoursAgo * 3_600), bytes: 1, state: state)
            file.isHiddenLocal = hidden
            return file
        }
        func course(_ id: Int64, _ listing: [CourseMaterialsFile], added: String) -> HomeCourseInput {
            var input = HomeCourseInput(link: link(id))
            input.recentFiles = HomeLive.recentFiles(courseID: id, listing: listing, pendingIDs: ["c"], scope: UUID())
            input.newFiles = HomeLive.newFiles(courseID: id, items: [SyncedItem(id: added, name: "\(added).pdf", kind: .added)],
                                               at: now.addingTimeInterval(-7_200), listing: listing, scope: UUID())
            return input
        }
        let model = HomeModel.make(courses: [
            course(1, [file("a", 40), file("b", 10), file("c", 1), file("d", 0.5, .personal, hidden: true)], added: "a"),
            course(2, [file("e", 50), file("f", 20), file("g", 30)], added: "e"),
        ], toResolve: 1)
        #expect(model.fileRows.map { $0.file.name } == ["a.pdf", "e.pdf"])
        #expect(model.otherFileRows.map { $0.file.name } == ["b.pdf", "f.pdf", "g.pdf"])
        #expect(model.newFilesTotal == 2)
        // News lists the same materials from the same result.
        let summary = SyncCompletionSummary(completedAt: now, added: 2, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 1, failures: 0,
                                            perCourse: [(Int64(1), "a"), (Int64(2), "e")].map { id, item in
            CourseSyncCount(courseID: id, courseFolder: "Course", added: 1, updated: 0, items: [SyncedItem(id: item, name: "\(item).pdf", kind: .added)])
        })
        #expect(NewsModel.materials(summary: summary, courseNames: [1: "A", 2: "B"], platform: "WeBeep").map(\.title) == ["a.pdf", "e.pdf"])
        #expect(HomeLive.recentFiles(courseID: 2, listing: nil, pendingIDs: [], scope: UUID()).isEmpty)
    }

    /// Cards share the pane (4 in 688 pt come to about 160 pt, as the board), never below their
    /// rows' need and never above the CSS cap of 176. Red if the cap, the floor or the gaps change.
    @Test func cardHeightSharesThePane() {
        #expect(HomeCardLayout.minHeight == 124)
        #expect(abs(HomeCardLayout.height(available: 688, reserved: 0, count: 4) - 161.5) < 0.01)
        #expect(HomeCardLayout.height(available: 2000, reserved: 0, count: 2) == 176)
        #expect(HomeCardLayout.height(available: 300, reserved: 0, count: 4) == 124)
        #expect(HomeCardLayout.height(available: 688, reserved: 92, count: 4) < HomeCardLayout.height(available: 688, reserved: 0, count: 4))
    }

    // MARK: Formats

    /// The mockup's `hm` and the right-hand text of a lesson in progress.
    @Test func timeFormats() {
        #expect(HomeFormat.hm(96) == "1 h 36")
        #expect(HomeFormat.hm(125) == "2 h 05")
        #expect(HomeFormat.hm(45) == "45 min")
        #expect(HomeFormat.lessonMeta(lesson(1, 1, daysAgo: 1, minutes: 100, fraction: 0.4)) == "1 h 00 rimasti")
        #expect(HomeFormat.lessonMeta(lesson(1, 1, daysAgo: 1, minutes: 100)) == "1 h 40")
        #expect(CourseTime.hours(fromMinutes: 20) == 1, "never 0 while something is left")
        #expect(CourseTime.hours(fromMinutes: 0) == 0)
    }

    /// The card title is the full name while short, else the abbreviation.
    @Test func cardTitle() {
        #expect(HomeFormat.courseTitle(link(1, "Parallel Computing")) == "Parallel Computing")
        #expect(HomeFormat.courseTitle(link(1, "Numerical Analysis for Machine Learning")) == "NAML")
    }
}
