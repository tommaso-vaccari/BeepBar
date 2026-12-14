#if DEBUG
import AppKit
import SwiftUI
import BeepbarCore

// The menu bar panel's screenshot harness (wave 4, issue #347), debug builds only. Literal sample
// data on the isolated preview defaults and database (`--ui-preview`): no account, network,
// Recordings session or notifications.
//
//   .build/debug/Beepbar --ui-preview --panel=<state> [--gallery-scheme=dark]
//       [--language=it|en] [--panel-layout=list|grid] [--panel-progress=histogram|pie|hidden] [--panel-courses=N] [--panel-lessons=N] [--panel-long-names]
//       [--panel-open=N]  (the Nth course, from 1, opened in place: the Expanded / GridOpen boards)
//   .build/debug/Beepbar --ui-preview --panel=icons [--gallery-scheme=dark]
//
// `<state>` is a `ShellSyncState` (ok, syncing, pending, polimi, webeep, offline, saver,
// incomplete, nofolder, norec, caughtup). `icons` shows the «Tocco» icon in every state at menu
// bar size and enlarged. The panel is drawn in a plain borderless window rather than the real
// pop-up, so a screenshot never closes it; clicks do nothing. Each window prints
// `shell-preview-window <number>` on stderr for `screencapture -l`.

@MainActor enum MenuPanelPreview {
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    private static func value(_ name: String) -> String? {
        arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }

    /// The shell sample's courses with a Recordings key each (code and academic year in the
    /// short name, as Polimi's WeBeep writes it), so the cards can show lessons.
    static let courses: [RemoteCourseSummary] = ShellPreview.courses.prefix(5).enumerated().map { index, course in
        RemoteCourseSummary(id: course.id, shortName: String(format: "0543%02d - %@ [2026-27]", index + 1, course.displayName),
                            displayName: course.displayName, isVisible: true, startDate: nil, endDate: nil)
    }

    /// The boards' cards (`Prototipo.dc.html`, `courses` and `fl`): lessons done of the total,
    /// time left, the new lesson count, the next lecture's title and length, and the files the
    /// last sync added. NAML 14/24 with one new, AMSC 15/20 (the skipped lesson counts as not
    /// done) with one new, PC 20/22, NMPDE 6/16 with one new, QP all 12 done.
    private static let board: [(done: Int, total: Int, minutes: Int, new: Int, next: String?, length: Int, files: Int)] = [
        (14, 24, 900, 1, "L15 · Gradient descent and momentum", 98, 3),
        (15, 20, 480, 1, "L17 · MPI collective operations", 112, 1),
        (20, 22, 180, 0, "L21 · CUDA streams", 91, 0),
        (6, 16, 1020, 1, "L5 · Finite elements in 1D", 102, 1),
        (12, 12, 0, 0, nil, 0, 1),
    ]

    /// The colours the boards give the five courses (the prototype's `pal`: violet, blue, lagoon,
    /// magenta, orange). Production assigns colours in ascending course ID order
    /// (`CoursePalette.resolve`: blue, violet, magenta, raspberry, orange) and keeps them stable
    /// for the student, and the boards' choice is a colour picked per course, which the app does not
    /// store yet (slice 3g). So the harness recolours its own cards to compare with the boards,
    /// and the production assignment stays untouched.
    /// The newest new file of each course, as the NoRec board's «Ultimo: …» lines name them.
    private static let newestFiles: [Int: String] = [
        0: "Lecture 24 - Graph neural networks.pdf", 1: "Lab 08 - MPI collectives.pdf", 3: "Lecture 16 - Navier-Stokes.pdf", 4: "Problem set 6.pdf",
    ]

    static let boardHues: [Int64: Int] = [101: 1, 102: 0, 103: 8, 104: 2, 105: 4]

    /// `done`: the CaughtUp board, where every lesson of every course is watched and nothing is new.
    static func summaries(allDone done: Bool = false) -> [RecmanCourseKey: CourseWatchSummary] {
        func next(_ course: RemoteCourseSummary, _ title: String, _ minutes: Int) -> RecmanRecording? {
            guard let key = RecmanCourseKey(course: course), let url = URL(string: "https://recman.webex.com/preview/\(course.id)") else { return nil }
            return RecmanRecording(id: "next-\(course.id)", courseCode: key.courseCode, academicYear: key.academicYear, title: title,
                                   recordedAt: PreviewClock.now, kind: "Lezione", duration: "\(minutes) min", size: nil, previewURL: url)
        }
        // `--panel-lessons=N`: every course has N lessons, 60 % watched (the owner's real data has 45-80),
        // to check how the histogram and the cards cope with many lessons.
        let many = value("panel-lessons").flatMap(Int.init)
        let values: [(Int, CourseWatchSummary)] = board.enumerated().map { index, original in
            let row = many.map { (done: $0 * 6 / 10, total: $0, minutes: original.minutes, new: index == 0 ? 78 : max(original.new, 2), next: original.next, length: original.length, files: original.files) } ?? original
            return done ? (index, CourseWatchSummary(done: row.total, total: row.total, remainingMinutes: 0, unknownDurationCount: 0, next: nil, newCount: nil))
                 : (index, CourseWatchSummary(done: row.done, total: row.total, remainingMinutes: row.minutes, unknownDurationCount: 0,
                                              next: row.next.flatMap { next(courses[index], $0, row.length) }, newCount: row.new == 0 ? nil : row.new))
        }
        return Dictionary(values.compactMap { index, summary in RecmanCourseKey(course: courses[index]).map { ($0, summary) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The last sync at 10:42 with the boards' new files, counted over the synced courses only (the
    /// header's «5 file nuovi» with four courses, «6» with five).
    /// `failing` marks that course as unread (the Incomplete board's «WeBeep non risponde per NMPDE»).
    static func lastSync(enabled: Set<Int64>, failing: Int64? = nil) -> SyncCompletionSummary {
        let calendar = PreviewClock.calendar
        let at = calendar.date(bySettingHour: 10, minute: 42, second: 0, of: PreviewClock.now) ?? PreviewClock.now
        let perCourse: [CourseSyncCount] = courses.enumerated().compactMap { index, course in
            let added = board[index].files
            guard added > 0, enabled.contains(course.id) else { return nil }
            return CourseSyncCount(courseID: course.id, courseFolder: course.displayName, added: added, updated: 0,
                                   items: (0..<added).map { SyncedItem(id: "p\(course.id)-\($0)", name: newestFiles[index] ?? "Lecture \(20 + $0).pdf", kind: .added) },
                                   courseFailure: failing == course.id ? "WeBeep" : nil)
        }
        let added = perCourse.reduce(0) { $0 + $1.added }
        return SyncCompletionSummary(completedAt: at, added: added, updated: 0, unchanged: 140, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: perCourse)
    }

    private static var window: NSWindow?

    /// Shows the requested preview; `false` without `--panel=`.
    static func start(_ authentication: WeBeepAuthenticationController) -> Bool {
        guard let state = arguments.contains("--menubar-icon-states") ? "icons" : value("panel") else { return false }
        NSApp.appearance = NSAppearance(named: PreviewFlags.isDark ? .darkAqua : .aqua)
        let content: AnyView
        if state == "icons" {
            content = AnyView(IconsPreview())
        } else {
            let shown = snapshot(authentication, state: ShellSyncState(rawValue: state) ?? .ok)
            let open = value("panel-open").flatMap(Int.init).flatMap { shown.cards.indices.contains($0 - 1) ? shown.cards[$0 - 1].id : nil }
            content = AnyView(MenuPanelView(snapshot: shown, dispatch: { _ in },
                           // A 1440×900 canvas, the boards' screen: its menu bar (34 pt) leaves 866 pt.
                           maxCardsHeight: MenuPanelController.cardsLimit(visibleHeight: 866, banner: state == "pending" || state == "polimi" || state == "webeep" || state == "nofolder"),
                           initiallyOpen: open)
                .padding(24).background(PreviewWall()))
        }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = PreviewFlags.isDark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.setContentSize(host.fittingSize)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        fputs("shell-preview-window \(window.windowNumber)\n", stderr)
        Task { @MainActor in await PreviewFlags.announceReady() }
        return true
    }

    /// The sample panel in `state`, built by the app's own path (`refreshMenuPanel`).
    static func snapshot(_ authentication: WeBeepAuthenticationController, state: ShellSyncState) -> MenuPanelSnapshot {
        authentication.loadShellPreviewSample()
        // `--language=it|en`: the isolated preview language otherwise follows the system, so the
        // captures compared with the Italian boards set it explicitly (isolated defaults only).
        if let language = value("language").flatMap(AppLanguage.init(rawValue:)) { authentication.setLanguage(language) }
        // The boards show four courses by default (`synced` in the prototype), three or five on
        // MenuPanel3 / MenuPanel5.
        let count = value("panel-courses").flatMap(Int.init) ?? 4
        var sample = Array(courses.prefix(max(1, min(count, courses.count))))
        if count > courses.count {
            // More courses than the sample: repeat it under new ids, to check the scroll limit.
            sample = (0..<count).map { index in
                let base = courses[index % 5]
                return RemoteCourseSummary(id: 1000 + Int64(index), shortName: base.shortName, displayName: "\(base.displayName) \(index / 5 + 1)" + (arguments.contains("--panel-long-names") ? " · Fondamenti di calcolo parallelo e sistemi distribuiti" : ""),
                                           isVisible: true, startDate: nil, endDate: nil)
            }
        }
        authentication.setCoursesForTesting(sample)
        // Every course shown is synced.
        let enabled = Set(sample.map(\.id))
        authentication.setEnabledCourseIDsForTesting(enabled)
        if count <= courses.count { authentication.setSyncStateForTesting(.synced(lastSync(enabled: state == .caughtup ? [] : enabled, failing: state == .incomplete ? 104 : nil))) }
        authentication.setWatchSummariesForTesting(summaries(allDone: state == .caughtup))
        authentication.watchedPercentForTesting = [101: 62, 102: 38]
        authentication.setMenuPanelRecordingsForTesting(enabled: state != .norec, needsSignIn: state == .polimi)
        if state == .syncing {
            // The board's running sync, «7 di 11 file», through the progress store's own path.
            let store = authentication.progressStore
            let run = store.reset(automatic: false)
            let progress = SyncProgress(completed: 7, total: 11, added: 0, updated: 0, preservedLocal: 0, unchanged: 7, conflicts: 0, failures: 0, perCourse: [])
            if let accepted = store.accept(progress, run: run) { _ = store.receive(accepted, run: run) }
        }
        authentication.menuPanelStateOverride = state
        authentication.refreshMenuPanel()
        var panel = authentication.menuBarSnapshot.panel
        for index in panel.cards.indices {
            if let hue = boardHues[panel.cards[index].id] { panel.cards[index].hueIndex = hue }
        }
        return panel
    }
}

/// The boards' desktop (`--wall`, `ShellWall`) behind the panel, so its glass and the cards'
/// tints have the same colour to show as on the boards rather than the window's flat grey.
private struct PreviewWall: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [ShellWall.base.top.value(for: scheme).color, ShellWall.base.bottom.value(for: scheme).color]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            for layer in ShellWall.layers.reversed() {
                let solid = layer.colour.value(for: scheme)
                var layered = context
                layered.translateBy(x: size.width * layer.centre.x, y: size.height * layer.centre.y)
                layered.scaleBy(x: size.width * layer.radius.width, y: size.height * layer.radius.height)
                layered.fill(Path(CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
                    Gradient(stops: [.init(color: solid.color, location: 0), .init(color: solid.with(alpha: 0).color, location: layer.fade)]),
                    center: .zero, startRadius: 0, endRadius: 1))
            }
        }
    }
}

/// Static vector comparisons at native size, 2× and 3×; never creates a real status item.
private struct IconsPreview: View {
    private let states: [MenuBarIconState] = [.idle, .syncing(progress: 0), .syncing(progress: nil),
        .syncing(progress: 0.25), .syncing(progress: 0.5), .syncing(progress: 0.75),
        .syncing(progress: 1), .cancelling, .needsYou, .retrying, .dimmed, .idle]

    var body: some View {
        VStack(spacing: 16) {
            strip(dark: false)
            strip(dark: true)
        }.padding(16)
    }

    private func strip(dark: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(states.indices, id: \.self) { index in
                let state = states[index]
                VStack(spacing: 12) {
                    ForEach([1, 2, 3], id: \.self) { scale in
                        Image(nsImage: MenuBarIcon.image(for: state, fill: fill(state), pop: index == states.count - 1 ? 1.18 : 1))
                            .renderingMode(.template).resizable()
                            .frame(width: MenuBarIcon.size.width * CGFloat(scale), height: MenuBarIcon.size.height * CGFloat(scale))
                    }
                    Text(index == states.count - 1 ? tr("Completata · picco", "Done · pop peak") : state.accessibilityText).font(.system(size: 10)).frame(width: 100)
                }.frame(width: 100)
            }
        }.foregroundStyle(dark ? Color.white : Color.black)
            .padding(16).background(dark ? Color(white: 0.12) : Color(white: 0.95))
    }

    private func fill(_ state: MenuBarIconState) -> CGFloat {
        if case .syncing(let p) = state { return CGFloat(p ?? 0.04) }
        if state == .cancelling { return 0.5 }
        return 0
    }
}
#endif
