#if DEBUG
import BeepbarCore
import Foundation
import Observation

/// The prototype's lessons (`Prototipo.dc.html`, `data()`), for the `--shell-preview` harness and
/// the Xcode `#Preview`s of the boards (issue #339, DEBUG only). Literal data: no controller, no
/// account, no network. Ticking a lesson or adding it to the Watchlist changes this in-memory
/// state only, so the page can be exercised in the harness without touching anything real.
@MainActor @Observable final class CourseLessonsSample {
    /// One course of the prototype: lessons on `days` (weekday numbers, Sunday = 1), counted back
    /// from `start`, the first `done` of them watched except `skipped`.
    struct Spec {
        let courseID: Int64
        let days: [Int]
        let count: Int
        let start: (month: Int, day: Int)
        let base: Int
        let done: Int
        let skipped: [Int]
        let partial: [Int: Double]
        let fresh: [Int]
        let titles: [String]
    }

    static let specs: [Spec] = [
        Spec(courseID: 101, days: [3, 5], count: 24, start: (12, 1), base: 94, done: 14, skipped: [], partial: [15: 0.62], fresh: [24],
             titles: ["Introduction and linear algebra review", "Matrix factorizations", "Singular value decomposition", "Low-rank approximation",
                      "Principal component analysis", "Randomized SVD", "Linear systems and conditioning", "Regularization and ridge regression",
                      "Kernel methods", "Support vector machines", "Optimization basics", "Convexity", "Least squares and normal equations",
                      "Line search", "Gradient descent and momentum", "Adam and adaptive methods", "Stochastic gradient descent", "Neural networks",
                      "Backpropagation", "Automatic differentiation", "Physics-informed neural networks", "Convolutional networks",
                      "Training in practice", "Graph neural networks"]),
        Spec(courseID: 102, days: [2, 4], count: 20, start: (11, 30), base: 106, done: 16, skipped: [5], partial: [17: 0.38], fresh: [20],
             titles: ["Modern C++ recap", "Classes and RAII", "Templates", "STL containers and algorithms", "Templates and traits", "Move semantics",
                      "Smart pointers", "Lambdas", "Build systems with CMake", "Debugging and profiling", "Linear algebra with Eigen", "Sparse matrices",
                      "Iterative solvers", "Preconditioning", "Shared memory with OpenMP", "MPI point-to-point", "MPI collective operations",
                      "Hybrid MPI + OpenMP", "Python bindings", "Testing and CI"]),
        Spec(courseID: 103, days: [3, 6], count: 22, start: (11, 27), base: 92, done: 20, skipped: [], partial: [:], fresh: [],
             titles: ["Why parallel computing", "Performance models", "Memory hierarchy", "Vectorization", "Threads", "OpenMP basics", "OpenMP scheduling",
                      "Data races", "OpenMP tasks", "Message passing", "MPI basics", "MPI collectives", "Domain decomposition", "Load balancing",
                      "Parallel I/O", "Scalability", "Roofline model", "GPU architecture", "CUDA programming model", "CUDA memory model",
                      "CUDA streams", "Multi-GPU"]),
        Spec(courseID: 104, days: [2, 5], count: 16, start: (11, 30), base: 101, done: 7, skipped: [5], partial: [:], fresh: [16],
             titles: ["Elliptic problems", "Weak formulation", "Lax–Milgram", "Galerkin method", "Finite elements in 1D", "Finite elements in 2D",
                      "Error estimates", "Mesh generation", "Parabolic problems", "Time discretization", "Stability", "Advection–diffusion",
                      "Stabilization", "The Stokes problem", "The inf-sup condition", "Navier–Stokes"]),
        Spec(courseID: 105, days: [4], count: 12, start: (11, 25), base: 88, done: 12, skipped: [], partial: [:], fresh: [], titles: []),
    ]

    /// The lessons the board shows selected (16–18 of NAML), set by `--course-selection=16-18`.
    var preselected: ClosedRange<Int>? = {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--course-selection=") }
            .flatMap { value -> ClosedRange<Int>? in
                let parts = value.dropFirst("--course-selection=".count).split(separator: "-").compactMap { Int($0) }
                return parts.count == 2 ? parts[0]...parts[1] : nil
            }
    }()

    /// `--course-filter=all|todo` (default «Da fare», as the prototype opens a course).
    var initialFilter: CourseLessonFilter = {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--course-filter=") }
            .flatMap { CourseLessonFilter(rawValue: String($0.dropFirst("--course-filter=".count))) } ?? .todo
    }()

    /// Set by the harness and the board previews; nothing else sets it, so the app never shows it.
    static var active: CourseLessonsSample?

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = PreviewClock.calendar.timeZone
        return calendar
    }()
    private var doneState: [String: Bool] = [:]
    private var watchlist: Set<String> = []
    /// The lesson ids this sample made, per course, with their recording behind them.
    private var recordings: [Int64: [RecmanRecording]] = [:]
    private var base: [String: (fraction: Double, isNew: Bool)] = [:]

    init() {
        for spec in Self.specs {
            var date = calendar.date(from: DateComponents(year: 2026, month: spec.start.month, day: spec.start.day)) ?? PreviewClock.now
            var dates: [Date] = []
            while dates.count < spec.count {
                if spec.days.contains(calendar.component(.weekday, from: date)) { dates.append(date) }
                date = calendar.date(byAdding: .day, value: -1, to: date) ?? date
            }
            recordings[spec.courseID] = dates.reversed().enumerated().map { index, date in
                let number = index + 1
                let id = "sample-\(spec.courseID)-\(number)"
                let finished = number <= spec.done && !spec.skipped.contains(number)
                base[id] = (spec.partial[number] ?? (finished ? 1 : 0), spec.fresh.contains(number))
                doneState[id] = finished
                let minutes = spec.base + (number * 37) % 9 - 4
                return RecmanRecording(id: id, courseCode: String(spec.courseID), academicYear: 2026,
                                       title: index < spec.titles.count ? spec.titles[index] : "", recordedAt: date.addingTimeInterval(9 * 3600),
                                       kind: "Lezione", duration: "\(minutes)", size: nil, previewURL: URL(string: "https://example.invalid/\(id)")!)
            }
        }
    }

    /// The page's source for `courseID`: the controllers' place, with in-memory state.
    func source(courseID: Int64) -> CourseLessonsSource {
        let list = recordings[courseID] ?? []
        func recording(_ id: String) -> RecmanRecording? { list.first { $0.id == id } }
        return CourseLessonsSource(
            snapshot: { [self] _, _ in
                let numbers = RecmanPresentation.numbers(list)
                let lessons = list.map { recording -> CourseLesson in
                    let done = doneState[recording.id] == true
                    let fraction = done ? 1 : (base[recording.id]?.fraction ?? 0)
                    return CourseLesson(
                        id: recording.id, number: numbers[recording.id], title: RecmanPresentation.title(recording), kind: recording.kind,
                        date: recording.recordedAt, minutes: RecmanPresentation.minutes(recording.duration), rawDuration: recording.duration,
                        fraction: fraction, isDone: done, isNew: base[recording.id]?.isNew == true, known: true, canEdit: true,
                        inWatchlist: watchlist.contains(recording.id), isOpening: false, canPlay: true)
                }
                return CourseLessonsSnapshot(
                    lessons: lessons, plan: .init(showsRows: true, inlineNote: nil, fullState: nil), listingProblem: nil, openingProblem: nil,
                    access: .ready, isLoading: false, updatedAt: nil, hasKey: true, canAddLesson: true,
                    bulk: .init(allDone: lessons.allSatisfy(\.isDone), enabled: true), folderText: "~/Documents/Polimi/NAML")
            },
            play: { _ in },
            setDone: { [self] id, done in doneState[id] = done },
            toggleWatchlist: { [self] id in
                if watchlist.contains(id) { watchlist.remove(id) } else { watchlist.insert(id) }
            },
            menu: { [self] id in
                guard let recording = recording(id) else { return [] }
                return RecordingsPresentation.menuEntries(for: recording, isWatchlisted: watchlist.contains(id), canEdit: true, canUseLinks: true,
                                                          canToggleLinkedBookmark: true)
            },
            perform: { _, _ in },
            recording: { recording($0) })
    }

    /// The ids the board preselects, for `--course-selection`.
    func preselectedIDs(courseID: Int64) -> Set<String> {
        guard let range = preselected else { return [] }
        return Set((recordings[courseID] ?? []).enumerated().filter { range.contains($0.offset + 1) }.map(\.element.id))
    }
}
#endif
