#if DEBUG
import BeepbarCore
import Foundation

/// The prototype's Home data (`data()` in `docs/new-ui/design/Prototipo.dc.html`) for the
/// screenshot harness and the Xcode previews, debug builds only. The harness controller has no
/// Polimi session and no lesson lists, so Home takes this instead of the controllers
/// (`HomeScreen.resolvedSource`); `HomeSample.active` is set only by `--shell-preview`, so the real
/// app never has one. Marks are kept in memory: nothing is written anywhere.
@MainActor final class HomeSample {
    static var active: HomeSample?

    private struct Spec {
        let id: Int64
        let days: [Int]  // JS getDay: 0 = Sunday
        let count: Int
        let start: (month: Int, day: Int)
        let base: Int
        let done: Int
        let skipped: [Int]
        let partial: [Int: Double]
        let fresh: [Int]
        let titles: [String]
    }

    private static let specs: [Spec] = [
        Spec(id: 101, days: [2, 4], count: 24, start: (12, 1), base: 94, done: 14, skipped: [], partial: [15: 0.62], fresh: [24],
             titles: ["Introduction and linear algebra review", "Matrix factorizations", "Singular value decomposition", "Low-rank approximation", "Principal component analysis", "Randomized SVD", "Linear systems and conditioning", "Regularization and ridge regression", "Kernel methods", "Support vector machines", "Optimization basics", "Convexity", "Least squares and normal equations", "Line search", "Gradient descent and momentum", "Adam and adaptive methods", "Stochastic gradient descent", "Neural networks", "Backpropagation", "Automatic differentiation", "Physics-informed neural networks", "Convolutional networks", "Training in practice", "Graph neural networks"]),
        Spec(id: 102, days: [1, 3], count: 20, start: (11, 30), base: 106, done: 16, skipped: [5], partial: [17: 0.38], fresh: [20],
             titles: ["Modern C++ recap", "Classes and RAII", "Templates", "STL containers and algorithms", "Templates and traits", "Move semantics", "Smart pointers", "Lambdas", "Build systems with CMake", "Debugging and profiling", "Linear algebra with Eigen", "Sparse matrices", "Iterative solvers", "Preconditioning", "Shared memory with OpenMP", "MPI point-to-point", "MPI collective operations", "Hybrid MPI + OpenMP", "Python bindings", "Testing and CI"]),
        Spec(id: 103, days: [2, 5], count: 22, start: (11, 27), base: 92, done: 20, skipped: [], partial: [:], fresh: [],
             titles: ["Why parallel computing", "Performance models", "Memory hierarchy", "Vectorization", "Threads", "OpenMP basics", "OpenMP scheduling", "Data races", "OpenMP tasks", "Message passing", "MPI basics", "MPI collectives", "Domain decomposition", "Load balancing", "Parallel I/O", "Scalability", "Roofline model", "GPU architecture", "CUDA programming model", "CUDA memory model", "CUDA streams", "Multi-GPU"]),
        Spec(id: 104, days: [1, 4], count: 16, start: (11, 30), base: 101, done: 7, skipped: [5], partial: [:], fresh: [16],
             titles: ["Elliptic problems", "Weak formulation", "Lax–Milgram", "Galerkin method", "Finite elements in 1D", "Finite elements in 2D", "Error estimates", "Mesh generation", "Parabolic problems", "Time discretization", "Stability", "Advection–diffusion", "Stabilization", "The Stokes problem", "The inf-sup condition", "Navier–Stokes"]),
        // The seven-course state (`courses: 7`): QP is caught up, ACA has one lesson in progress, ML one new lesson.
        Spec(id: 105, days: [3], count: 12, start: (11, 25), base: 88, done: 12, skipped: [], partial: [:], fresh: [], titles: []),
        Spec(id: 108, days: [1, 3], count: 18, start: (12, 1), base: 96, done: 13, skipped: [], partial: [14: 0.45], fresh: [],
             titles: ["Introduction", "Performance and benchmarks", "Pipelining", "Hazards", "Branch prediction", "Dynamic scheduling", "Tomasulo", "Speculation", "Superscalar", "VLIW", "Memory hierarchy", "Caches", "Cache coherence", "Multithreading", "Vector processors", "GPU architectures", "Interconnects", "Domain-specific accelerators"]),
        Spec(id: 109, days: [2], count: 11, start: (11, 25), base: 110, done: 9, skipped: [], partial: [:], fresh: [11], titles: []),
    ]

    /// Progress overrides for marks and un-ticks in this sample session.
    private var progressOverrides: [String: RecordingWatchEntry] = [:]
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome") ?? .current
        return calendar
    }()

    /// Mark the first course's lesson in progress once the page shows, for the AppMarked board.
    let noNewFiles: Bool
    let marksOnAppear: Bool
    var autoMarkCourse: Int64 { 101 }

    /// `--home-pari` (the prototype's `sync: caughtup`): every lesson done and nothing new.
    let allDone: Bool
    /// `--home-norec`: Recordings off, so Home has files and days but no lessons.
    let recordingsOff: Bool
    /// `--home-courses=7` (the prototype's `courses: 7`): how many courses are synced.
    let courseCount: Int

    init(marksOnAppear: Bool, noNewFiles: Bool = false, allDone: Bool = false, recordingsOff: Bool = false, courseCount: Int = 4) {
        self.marksOnAppear = marksOnAppear; self.noNewFiles = noNewFiles || allDone; self.allDone = allDone
        self.recordingsOff = recordingsOff; self.courseCount = courseCount
    }

    static func start(marked: Bool, noNewFiles: Bool = false, allDone: Bool = false, recordingsOff: Bool = false, courseCount: Int = 4) {
        active = HomeSample(marksOnAppear: marked, noNewFiles: noNewFiles, allDone: allDone, recordingsOff: recordingsOff, courseCount: courseCount)
    }

    var source: HomeSource {
        HomeSource(
            courses: { [self] in courses() },
            toResolve: { ShellPreview.pendingChanges.count },
            setDone: { [self] lesson, done, onSave in
                let before = progressEntry(lesson)
                if let entry = RecordingWatchProgress.setManual(before, done: done) {
                    progressOverrides[lesson.id] = entry
                }
                onSave(true)
                return true
            },
            entry: { [self] lesson in progressEntry(lesson) },
            restore: { [self] lesson, prior in
                if let entry = RecordingWatchProgress.restoreManual(progressEntry(lesson), prior: prior) {
                    progressOverrides[lesson.id] = entry
                }
                return true
            },
            signInPolimi: {},
            // The harness controller has no account, so its real answer would hide «Da link Webex»:
            // the sample states the enabled capability itself instead of reading the live one.
            canAddLesson: { true },
            scope: { HomeMarkCoordinator.Scope(account: 1, site: "preview") },
            play: { _ in },
            toggleWatchlist: { _ in })
    }

    private func progressEntry(_ lesson: HomeLesson) -> RecordingWatchEntry? {
        if let entry = progressOverrides[lesson.id] { return entry }
        if lesson.isDone { return RecordingWatchEntry(furthest: lesson.fraction, completed: .playback, autoCompletionBlocked: false) }
        return lesson.fraction > 0 ? RecordingWatchEntry(furthest: lesson.fraction, completed: nil, autoCompletionBlocked: false) : nil
    }

    /// The lessons of one course, oldest first, with the prototype's dates, lengths and progress.
    private func lessons(_ spec: Spec) -> [HomeLesson] {
        var dates: [Date] = []
        var day = calendar.date(from: DateComponents(year: 2026, month: spec.start.month, day: spec.start.day, hour: 18))!
        while dates.count < spec.count {
            if spec.days.contains(calendar.component(.weekday, from: day) - 1) { dates.append(day) }
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return dates.reversed().enumerated().map { index, date in
            let n = index + 1
            var fraction = n <= spec.done && !spec.skipped.contains(n) ? 1.0 : 0.0
            if let partial = spec.partial[n] { fraction = partial }
            let id = "\(spec.id):\(n)"
            let entry = progressOverrides[id]
            let done = entry?.isCompleted ?? (fraction >= 1 || allDone)
            if let entry { fraction = entry.furthest }
            return HomeLesson(id: id, courseID: spec.id, number: n, title: index < spec.titles.count ? spec.titles[index] : "", date: date,
                              minutes: spec.base + ((n * 37) % 9) - 4, fraction: done ? 1 : fraction, isDone: done,
                              isNew: spec.fresh.contains(n), canEdit: true, inWatchlist: false, recording: nil)
        }
    }

    /// The new files the prototype's Home lists, newest first, on the dates the sample sets.
    private func files(for course: Int64) -> [HomeFile] {
        let now = PreviewClock.now
        func at(_ hour: Int, _ minute: Int, daysAgo: Int = 0) -> Date {
            let base = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base)!
        }
        switch course {
        case 101: return [HomeFile(id: "101-ps9", name: "Problem set 9.pdf", courseID: 101, when: at(10, 41), isNew: true, folder: "Problem set"),
                          HomeFile(id: "101-l24", name: "Lecture 24 - Graph neural networks.pdf", courseID: 101, when: at(9, 58), isNew: true, folder: "Slide"),
                          HomeFile(id: "101-lab7", name: "Lab 07 - Autodiff.ipynb", courseID: 101, when: at(18, 20, daysAgo: 1), isNew: true, folder: "Esercitazioni")]
        case 102: return [HomeFile(id: "102-lab8", name: "Lab 08 - MPI collectives.pdf", courseID: 102, when: at(9, 30), isNew: true, folder: "Laboratori")]
        case 104: return [HomeFile(id: "104-l16", name: "Lecture 16 - Navier-Stokes.pdf", courseID: 104, when: at(8, 12), isNew: true, folder: "Slide")]
        default: return []
        }
    }

    /// Palette indices (`CoursePalette.hues`): violet 1, blue 0, lagoon 8, magenta 2.
    private static let boardHues: [Int64: Int] = [101: 1, 102: 0, 103: 8, 104: 2, 105: 4, 108: 9, 109: 7]

    func courses() -> [HomeCourseInput] {
        let links = ShellSidebarModel.groups(courses: ShellPreview.sampleCourses(count: courseCount).map { (id: $0.id, name: $0.displayName) },
                                             enabledIDs: Set(ShellPreview.sampleCourses(count: courseCount).map(\.id))).synced
        return links.map { link in
            var shown = link
            // The prototype's course colours (NAML violet, AMSC blue, PC teal, NMPDE magenta). The
            // live palette assigns by ID order, so the sample states them to match the boards; the
            // colour store is untouched.
            if let hue = Self.boardHues[link.id] { shown = ShellCourseLink(id: link.id, abbreviation: link.abbreviation, name: link.name, hueIndex: hue, newCount: link.newCount) }
            var input = HomeCourseInput(link: shown)
            if let spec = Self.specs.first(where: { $0.id == link.id }), !recordingsOff { input.lessons = lessons(spec) }
            let files = files(for: link.id)
            input.newFiles = noNewFiles ? [] : files
            input.recentFiles = files.map {
                HomeFile(id: $0.id, name: $0.name, courseID: $0.courseID, when: $0.when, isNew: false, folder: $0.folder)
            }
            return input
        }
    }
}
#endif
