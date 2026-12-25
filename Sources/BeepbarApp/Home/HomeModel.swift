import BeepbarCore
import Foundation

// The Home page's data (issue #338, slice 3a), as plain values, so every number, word and
// ordering the page shows can be tested without a controller. `HomeScreen` maps the existing
// controllers onto these inputs (cached data only: reading them starts no network or disk work)
// and draws the result with the wave 1b components.

/// One lesson of a synced course, as Home needs it.
nonisolated struct HomeLesson: Equatable, Identifiable {
    /// The study-state identity (`RecordingsStudyState.identity`), unique across courses.
    let id: String
    let courseID: Int64
    /// The lesson's place in its course, oldest first, as students count them («L16»).
    let number: Int
    let title: String
    let date: Date
    let minutes: Int?
    /// 0...1, the last position.
    let fraction: Double
    let isDone: Bool
    /// Not seen since the list was last opened (the blue outline on the histogram bar).
    let isNew: Bool
    /// The stored state of this lesson is known and a tick can be saved now. A lesson whose
    /// state is not known yet is never offered «In aula»: an empty box would claim «not done».
    let canEdit: Bool
    let inWatchlist: Bool
    /// The archive row behind it, for Play, the tick and the Watchlist; `nil` in the harness.
    let recording: RecmanRecording?
    /// The stored state of this lesson has been read (`RecordingsWatchProgressModel.known`). False:
    /// its checkbox is hidden, like the Recordings table's, because an empty box would say «not
    /// done» for a lesson the store may say is done. `canEdit` is the stricter «a click can be saved now».
    var known = true

    /// «Lezione 24 · Graph neural networks» (`.lrow` title): the number first, as students say it.
    var rowTitle: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? tr("Lezione \(number)", "Lesson \(number)") : tr("Lezione \(number) · \(name)", "Lesson \(number) · \(name)")
    }

    var progress: LessonProgress { LessonProgress(watched: isDone ? 1 : fraction, isNew: isNew && !isDone) }
}

/// A file the last sync brought, as Home lists it.
nonisolated struct HomeFile: Equatable, Identifiable {
    let id: String
    let name: String
    let courseID: Int64
    let when: Date
    let isNew: Bool
    /// The folder inside the course («Slide»), when the source knows it: a sync summary names the
    /// file and the course only.
    var folder: String? = nil
    /// The cached listing identity; actions re-resolve it through the current account owner.
    var material: CourseMaterialsFile? = nil
    var materialScope: UUID? = nil

    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
}

/// Whether a course's lesson list has arrived. Distinct from «the course has no lessons»: before
/// the list arrives `lessons` is empty too, and the card must not claim «Nessuna novità» then.
nonisolated enum HomeLessonsState: Equatable {
    /// The list is here (or Recordings is off, or the course has none in the archive).
    case loaded
    /// Recordings is on for the course and its list has not arrived yet.
    case loading
    /// The list could not be read and no earlier list exists.
    case failed
}

/// A synced course with what Home can say about it.
nonisolated struct HomeCourseInput: Equatable {
    let link: ShellCourseLink
    /// The course's lessons, in any order. Empty while Recordings is off or not loaded yet.
    var lessons: [HomeLesson] = []
    /// The files the last sync added to the course.
    var newFiles: [HomeFile] = []
    var recentFiles: [HomeFile] = []
    /// Polimi sign-in is needed to play (the card offers «Accedi» in place of Play).
    var needsPlaySignIn = false
    /// Whether `lessons` is the real list. While it is not `.loaded`, the card shows `summary`.
    var lessonsState: HomeLessonsState = .loaded
    /// The last saved counts of the course (`CourseWatchSummary`), used only while the list is not
    /// loaded; the real list wins as soon as it arrives.
    var summary: CourseWatchSummary? = nil
}

/// Where a Home link goes. Pure, so the three links the brief names are tested.
nonisolated enum HomeTarget: Equatable {
    case watchlist
    case news
    case toResolve
    /// Novità on its «File» tab.
    case newsFiles
    case allCourses
    case course(Int64)

    var route: ShellRoute {
        switch self {
        case .watchlist: .page(.watchlist)
        case .news: .page(.news)
        case .toResolve: .resolve
        case .newsFiles: .newsFiles
        case .allCourses: .page(.unsynced)
        case .course(let id): .page(.course(id))
        }
    }
}

/// One course card (`.pcard`).
nonisolated struct HomeCard: Equatable, Identifiable {
    var id: Int64 { link.id }
    let link: ShellCourseLink
    let total: Int
    let toWatch: Int
    /// Hours left, rounded, at least 1 while anything is left; 0 when nothing is.
    let hoursLeft: Int
    let newLessons: Int
    let newFiles: Int
    let histogram: [LessonProgress]
    let status: ProgressStatus
    /// The lesson the play button resumes or starts: the one in progress, else the oldest left.
    let next: HomeLesson?
    /// What «In aula» marks: the most recent lesson not done.
    let markTarget: HomeLesson?
    let hasLessons: Bool
    let needsPlaySignIn: Bool
    /// The newest new file's name, for the line under a course with no lessons.
    let lastFileName: String?
    /// `.loaded` for a real list. Otherwise the counts, if any, come from the saved summary and
    /// the card offers no play button (the summary alone is not trusted to play).
    var lessonsState: HomeLessonsState = .loaded

    var isPending: Bool { lessonsState != .loaded }

    /// The quiet note for a card whose list is not here: «Caricamento…» or «Non aggiornato».
    var pendingNote: String? {
        switch lessonsState {
        case .loaded: nil
        case .loading: tr("Caricamento…", "Loading…")
        case .failed: tr("Non aggiornato", "Not up to date")
        }
    }

    /// The line under the course name (`.pca .nm small`).
    var meta: String {
        // «Nessuna novità» only for a loaded course: a pending one without saved counts says why it is empty.
        if isPending, !hasLessons, let pendingNote { return pendingNote }
        guard hasLessons else {
            return newFiles == 0 ? tr("Nessuna novità", "Nothing new") : newFiles == 1 ? tr("1 file nuovo", "1 new file") : tr("\(newFiles) file nuovi", "\(newFiles) new files")
        }
        if toWatch == 0 { return tr("\(total) lezioni, tutte fatte", "\(total) lessons, all done") }
        return tr("\(toWatch) da guardare · ~\(hoursLeft) h", "\(toWatch) to watch · ~\(hoursLeft) h")
    }

    /// What the play button does: start the Polimi sign-in when playing needs it (the button then
    /// reads «Accedi con Polimi per riprodurre»), else play `next`. Nil when there is nothing to play.
    enum PlayAction: Equatable {
        case signIn
        case play(HomeLesson)
    }

    var playAction: PlayAction? {
        guard let next else { return nil }
        return needsPlaySignIn ? .signIn : .play(next)
    }

    var doneText: String { tr("Tutte le \(total) lezioni fatte", "All \(total) lessons done") }
    var doneCount: Int { total - toWatch }

    /// The play button's label (`ctaTitle`): «L16 · title».
    var nextTitle: String? { next.map { "L\($0.number) · \($0.title)" } }
}

/// One line of «Da guardare».
nonisolated struct HomeLessonRow: Equatable, Identifiable {
    var id: String { lesson.id }
    let lesson: HomeLesson
    let link: ShellCourseLink

    /// The `LessonRow` for it. The checkbox follows today's Recordings table: hidden (it keeps its
    /// place) while the stored state is unknown, disabled while a save of it is in flight or
    /// ticks are not allowed (`HomeLesson.canEdit`).
    var rowModel: LessonRowModel {
        LessonRowModel(
            id: lesson.id, title: lesson.rowTitle,
            subtitle: (lesson.isNew ? tr("Nuova · ", "New · ") : "") + HomeFormat.day(lesson.date), courseAbbreviation: link.abbreviation,
            hueIndex: link.hueIndex, isDone: lesson.isDone, isNew: lesson.isNew,
            progress: lesson.fraction > 0 && !lesson.isDone ? lesson.fraction : nil,
            meta: HomeFormat.lessonMeta(lesson), checkboxVisible: lesson.known, checkboxEnabled: lesson.known && lesson.canEdit)
    }
}

/// The whole page.
nonisolated struct HomeModel: Equatable {
    /// How many lessons «Da guardare» lists before «Altre N nei corsi».
    static let lessonLimit = 8
    /// How many files «Nuovi materiali» lists.
    static let fileLimit = 6

    let cards: [HomeCard]
    let toWatchTotal: Int
    let hoursTotal: Int
    let lessonRows: [HomeLessonRow]
    /// Lessons left beyond `lessonLimit`.
    let moreLessons: Int
    let fileRows: [(file: HomeFile, link: ShellCourseLink)]
    let newFilesTotal: Int
    let toResolve: Int
    var completedLessonIDs: Set<String> = []
    var otherFileRows: [(file: HomeFile, link: ShellCourseLink)] = []
    var isSearching = false
    var matchingNewFilesTotal = 0

    static func == (lhs: HomeModel, rhs: HomeModel) -> Bool {
        lhs.cards == rhs.cards && lhs.toWatchTotal == rhs.toWatchTotal && lhs.hoursTotal == rhs.hoursTotal
            && lhs.lessonRows == rhs.lessonRows && lhs.moreLessons == rhs.moreLessons
            && lhs.fileRows.map(\.file) == rhs.fileRows.map(\.file) && lhs.newFilesTotal == rhs.newFilesTotal && lhs.toResolve == rhs.toResolve && lhs.completedLessonIDs == rhs.completedLessonIDs && lhs.otherFileRows.map(\.file) == rhs.otherFileRows.map(\.file) && lhs.isSearching == rhs.isSearching && lhs.matchingNewFilesTotal == rhs.matchingNewFilesTotal
    }

    /// The remaining watch time of `lessons`, in minutes: a lesson in progress counts what is left.
    nonisolated static func minutesLeft(_ lessons: [HomeLesson]) -> Int {
        lessons.filter { !$0.isDone }.reduce(0) { $0 + Int((Double($1.minutes ?? 0) * (1 - min(max($1.fraction, 0), 1))).rounded()) }
    }

    /// Minutes as the page writes hours: rounded, never 0 while something is left.
    nonisolated static func hours(fromMinutes minutes: Int) -> Int {
        minutes <= 0 ? 0 : max(1, Int((Double(minutes) / 60).rounded()))
    }

    /// `excluding` leaves the given lessons out of «Da guardare»/«Da recuperare» (Settimana shows
    /// some of them in its grid and the right column must not repeat them).
    static func make(courses: [HomeCourseInput], toResolve: Int, query: String = "", excluding: Set<String> = []) -> HomeModel {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ text: String) -> Bool { text.localizedStandardContains(needle) }
        var cards: [HomeCard] = []
        var allLeft: [HomeLessonRow] = []
        var minutes = 0
        var completed: Set<String> = []
        var newFiles: [(file: HomeFile, link: ShellCourseLink)] = []
        for course in courses {
            let ordered = course.lessons.sorted { ($0.date, $0.number) < ($1.date, $1.number) }
            completed.formUnion(ordered.filter(\.isDone).map(\.id))
            let left = ordered.filter { !$0.isDone }
            let started = left.first { $0.fraction > 0 }
            // Until the list arrives the saved counts stand in for it; the list wins once loaded.
            let saved = course.lessonsState == .loaded ? nil : course.summary.flatMap { $0.total > 0 ? $0 : nil }
            let leftMinutes = saved?.remainingMinutes ?? minutesLeft(ordered)
            minutes += leftMinutes
            allLeft += left.map { HomeLessonRow(lesson: $0, link: course.link) }
            newFiles += course.newFiles.map { ($0, course.link) }
            let latestFile = course.newFiles.max { $0.when < $1.when }
            let total = saved?.total ?? ordered.count
            let toWatch = saved.map { max(0, $0.total - $0.done) } ?? left.count
            cards.append(HomeCard(
                link: course.link, total: total, toWatch: toWatch, hoursLeft: hours(fromMinutes: leftMinutes),
                newLessons: left.filter(\.isNew).count, newFiles: course.newFiles.count,
                histogram: ordered.map(\.progress), status: ProgressStatus.status(toWatch: toWatch, total: total),
                next: saved == nil ? started ?? left.first : nil, markTarget: saved == nil ? left.last : nil,
                hasLessons: total > 0, needsPlaySignIn: course.needsPlaySignIn, lastFileName: latestFile?.name,
                lessonsState: course.lessonsState))
        }
        allLeft = allLeft.filter { !excluding.contains($0.lesson.id) && (needle.isEmpty || matches($0.lesson.rowTitle + " " + $0.link.abbreviation + " " + $0.link.name)) }
        let newFilesTotal = newFiles.count
        if !needle.isEmpty {
            newFiles = newFiles.filter { matches($0.file.name + " " + $0.link.abbreviation + " " + $0.link.name) }
        }
        allLeft.sort { ($0.lesson.date, $0.lesson.number) > ($1.lesson.date, $1.lesson.number) }
        newFiles.sort { $0.file.when > $1.file.when }
        let recentLimit = newFilesTotal == 0 ? (toResolve > 0 ? 5 : 6) : (needle.isEmpty ? max(0, 5 - min(fileLimit, newFiles.count)) : 0)
        var recentFiles: [(file: HomeFile, link: ShellCourseLink)] = []
        if recentLimit > 0 {
            let newIDs = Set(newFiles.map { $0.file.id })
            for course in courses {
                for file in course.recentFiles {
                    if recentFiles.count == recentLimit, let last = recentFiles.last, (file.when, file.id) <= (last.file.when, last.file.id) { continue }
                    if newFilesTotal > 0 && newIDs.contains(file.id) { continue }
                    if !needle.isEmpty && !matches(file.name + " " + course.link.abbreviation + " " + course.link.name) { continue }
                    let index = recentFiles.firstIndex { (file.when, file.id) > ($0.file.when, $0.file.id) } ?? recentFiles.count
                    if index < recentLimit {
                        recentFiles.insert((file, course.link), at: index)
                        if recentFiles.count > recentLimit { recentFiles.removeLast() }
                    }
                }
            }
        }
        let shownFiles = newFilesTotal == 0 ? recentFiles : Array(newFiles.prefix(fileLimit))
        let otherFiles = newFilesTotal > 0 ? recentFiles : []
        return HomeModel(
            cards: cards, toWatchTotal: cards.reduce(0) { $0 + $1.toWatch }, hoursTotal: hours(fromMinutes: minutes),
            lessonRows: Array(allLeft.prefix(lessonLimit)), moreLessons: max(0, allLeft.count - lessonLimit),
            fileRows: shownFiles, newFilesTotal: newFilesTotal, toResolve: toResolve, completedLessonIDs: completed, otherFileRows: otherFiles, isSearching: !needle.isEmpty, matchingNewFilesTotal: newFiles.count)
    }

#if DEBUG
    /// The model with the parts `HomeProbe` leaves out emptied, for the `home-return` measurement.
    @MainActor func omittingProbedParts() -> HomeModel {
        guard !HomeProbe.omitted.isEmpty else { return self }
        let noLessons = HomeProbe.omits(.lessons), noFiles = HomeProbe.omits(.files)
        return HomeModel(
            cards: HomeProbe.omits(.cards) ? [] : cards, toWatchTotal: toWatchTotal, hoursTotal: hoursTotal,
            lessonRows: noLessons ? [] : lessonRows, moreLessons: noLessons ? 0 : moreLessons,
            fileRows: noFiles ? [] : fileRows, newFilesTotal: newFilesTotal, toResolve: toResolve, completedLessonIDs: completedLessonIDs,
            otherFileRows: noFiles ? [] : otherFileRows, isSearching: isSearching, matchingNewFilesTotal: matchingNewFilesTotal)
    }
#endif

    func lessonsEmptyNote(isWeek: Bool) -> String {
        if cards.contains(where: { $0.lessonsState == .failed }) {
            return tr("Le lezioni non sono aggiornate.", "Lessons are not up to date.")
        }
        if cards.contains(where: { $0.lessonsState == .loading }) {
            return tr("Caricamento lezioni…", "Loading lessons…")
        }
        if isSearching { return tr("Nessun risultato.", "No results.") }
        if isWeek { return tr("Il resto è già nella settimana a sinistra.", "The rest is already in the week on the left.") }
        return tr("Nessuna lezione da guardare.", "Nothing left to watch.")
    }

    var summary: String { tr("\(toWatchTotal) da guardare · ~\(hoursTotal) h", "\(toWatchTotal) to watch · ~\(hoursTotal) h") }
    var moreLessonsNote: String { moreLessons > 0 ? tr("Altre \(moreLessons) nei corsi", "\(moreLessons) more in your courses") : "" }
    var filesNote: String { matchingNewFilesTotal > 0 ? tr("\(matchingNewFilesTotal) da ieri", "\(matchingNewFilesTotal) since yesterday") : tr("nessun file nuovo", "no new files") }

    var filesLinkTarget: HomeTarget? { newFilesTotal > 0 ? .newsFiles : nil }
}

/// «In aula»: marks a lesson done and keeps what is needed to take it back exactly (the banner's
/// «Annulla» and ⌘Z).
///
/// The tick goes through the existing study-state store (`RecordingsController.setDone`), which
/// writes per account and site, so no new persisted format exists. What this class adds:
/// - the entry the lesson had before the tick (`Mark.prior`), so «Annulla» restores that state,
///   `autoCompletionBlocked` included, and not merely «un-ticked» (which blocks automatic
///   completion);
/// - an undo that waits for the tick's own save and is truthful: it reports success only when the
///   store confirms the restore, and otherwise keeps the banner and says it could not (a plain
///   un-tick sent while the tick was still saving was refused, and Home cleared the banner as if
///   it had worked);
/// - the guard around the undo: it remembers the scope (`account` and `site`) the mark was made
///   under and refuses to restore under another, so after a sign-out and a sign-in as someone else
///   a stale banner can never change that account's progress (principle 8).
@MainActor final class HomeMarkCoordinator: ObservableObject {
    /// Who a mark belongs to, including a history reset within the same account.
    struct Scope: Equatable {
        let account: Int?
        let site: String
        var progressIdentity: UUID? = nil
    }

    struct Mark: Equatable {
        let id = UUID()
        let lesson: HomeLesson
        let scope: Scope
        /// The stored entry before the tick; nil when the lesson had none.
        let prior: RecordingWatchEntry?
    }

    private struct Pending {
        let id = UUID()
        let done: Bool
    }

    @Published private(set) var last: Mark?
    /// The last «Annulla» could not be saved: the banner stays and says so.
    @Published private(set) var undoFailed = false
    @Published private(set) var saveFailure: BilingualText?
    @Published private var pending: [String: Pending] = [:]
    private var restoring: Mark?
    private var activeScope: Scope?
    private let setDone: (HomeLesson, Bool, @escaping @MainActor (Bool) -> Void) -> Bool
    private let entry: (HomeLesson) -> RecordingWatchEntry?
    private let restore: (HomeLesson, RecordingWatchEntry?) async -> Bool
    private let scope: () -> Scope?

    /// `setDone` accepts the click and reports its durable result separately; `restore` puts
    /// the captured entry back after any save in flight.
    init(setDone: @escaping (HomeLesson, Bool, @escaping @MainActor (Bool) -> Void) -> Bool,
         entry: @escaping (HomeLesson) -> RecordingWatchEntry?, restore: @escaping (HomeLesson, RecordingWatchEntry?) async -> Bool,
         scope: @escaping () -> Scope?) {
        self.setDone = setDone
        self.entry = entry
        self.restore = restore
        self.scope = scope
        self.activeScope = scope()
    }

    /// Invalidate old UI state immediately when the account, site or history changes. A delayed
    /// callback must never invalidate a newer operation or display its error in a new account.
    func scopeChanged() {
        let current = scope()
        guard current != activeScope else { return }
        activeScope = current
        last = nil
        pending.removeAll()
        undoFailed = false
        saveFailure = nil
        restoring = nil
    }

    var canUndo: Bool {
        guard let last, last.scope == scope(), restoring == nil else { return false }
        return pending[last.lesson.id]?.done != false
    }

    /// A mark is never presented as successful before the progress store confirms it.
    var bannerMark: Mark? {
        guard let last, last.scope == scope(), pending[last.lesson.id] == nil else { return nil }
        return last
    }

    /// «In aula» remains a one-way mark, unlike the week grid's checkbox.
    @discardableResult func mark(_ lesson: HomeLesson) -> Bool {
        guard !lesson.isDone else { return false }
        return change(lesson, done: true)
    }

    /// An ordinary checkbox uses the same explicit tick/un-tick as Course and Lecture. Unlike
    /// Undo, an un-tick blocks automatic completion until playback crosses its threshold again.
    @discardableResult func toggle(_ lesson: HomeLesson) -> Bool {
        change(lesson, done: !lesson.isDone)
    }

    private func change(_ lesson: HomeLesson, done: Bool) -> Bool {
        scopeChanged()
        guard lesson.canEdit, lesson.known, let current = activeScope, pending[lesson.id] == nil,
              restoring?.lesson.id != lesson.id else { return false }
        let prior = entry(lesson)
        // A callback may have just finished before SwiftUI replaced the old row. Refuse that
        // stale checkbox value rather than treating a repeat click as a new accepted mark.
        guard (prior?.isCompleted == true) == lesson.isDone else { return false }
        let operation = Pending(done: done)
        let previous = last
        let previousFailure = saveFailure
        let previousUndoFailed = undoFailed
        let mark = done ? Mark(lesson: lesson, scope: current, prior: prior) : nil
        pending[lesson.id] = operation
        saveFailure = nil
        if let mark {
            last = mark
            undoFailed = false
        }
        let accepted = setDone(lesson, done) { [weak self] saved in
            guard let self else { return }
            self.scopeChanged()
            guard self.activeScope == current, self.pending[lesson.id]?.id == operation.id else { return }
            self.pending[lesson.id] = nil
            if !saved {
                self.saveFailure = BilingualText("Impossibile salvare lo stato della lezione. Riprova.", "Couldn't save the lesson status. Try again.")
                if let mark, self.last == mark { self.last = nil; self.undoFailed = false }
            } else if !done, self.last?.lesson.id == lesson.id {
                // A manual un-tick supersedes the older mark of this same lesson, even if its
                // toast has expired. It must not be possible to undo that mark a second time.
                self.last = nil
                self.undoFailed = false
            }
        }
        if !accepted {
            pending[lesson.id] = nil
            last = previous
            undoFailed = previousUndoFailed
            saveFailure = previousFailure
        }
        return accepted
    }

    /// Undo restores the prior entry exactly. The progress store queues it behind an accepted
    /// tick, even when Undo is requested before that mark's save has completed.
    @discardableResult func undo() async -> Bool {
        scopeChanged()
        guard canUndo, let mark = last else { return false }
        restoring = mark
        undoFailed = false
        let restored = await restore(mark.lesson, mark.prior)
        scopeChanged()
        guard restoring == mark else { return false }
        restoring = nil
        guard last == mark else { return restored }
        if restored { last = nil } else { undoFailed = true }
        return restored
    }

    func dismiss() { last = nil; undoFailed = false }

    /// The banner's sentence.
    static func bannerText(_ mark: Mark) -> String {
        tr("Lezione \(mark.lesson.number) segnata come fatta", "Lesson \(mark.lesson.number) marked as done")
    }

    /// What the banner says when «Annulla» could not be saved.
    static func failureText(_ mark: Mark) -> String {
        tr("Non è stato possibile annullare: la lezione \(mark.lesson.number) resta segnata come fatta",
           "Couldn't undo: lesson \(mark.lesson.number) stays marked as done")
    }
}

/// The height a Home course card takes (`.hcards .pcard{flex:1 1 0; max-height:176px}`): the cards
/// share what the pane has left, never below what their rows need and never above the CSS cap.
/// Inside, the rows are spread over it (`justify-content:space-between`), which is where the
/// board's roomier look comes from.
nonisolated enum HomeCardLayout {
    /// The least a card needs: padding, the 34 pt header, the 18 pt histogram and the 32 pt action
    /// row, with the 8 pt card gap between rows.
    static var minHeight: CGFloat {
        ComponentMetrics.card.padding * 2 + ComponentMetrics.cardTile.height + ComponentMetrics.histogram.height + ComponentMetrics.mark.height + ComponentMetrics.card.gap * 2
    }

    /// `available` is the height of the scrolling area, `reserved` what the quiet rows above the
    /// cards take; `count` the cards.
    static func height(available: CGFloat, reserved: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return minHeight }
        let gaps = ComponentMetrics.homeCardGap * CGFloat(count - 1) + 12  // `.scroll` 8 + `.hcards` 4 bottom padding
        let share = (available - reserved - gaps) / CGFloat(count)
        return min(ComponentMetrics.homeCardMaxHeight, max(minHeight, share))
    }
}
