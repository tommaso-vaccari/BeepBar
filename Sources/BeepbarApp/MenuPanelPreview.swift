#if DEBUG
import AppKit
import SwiftUI
import BeepbarCore

// The menu bar panel's screenshot harness (wave 4, issue #347), debug builds only. Literal sample
// data on the isolated preview defaults and database (`--ui-preview`): no account, network,
// Recordings session or notifications.
//
//   .build/debug/Beepbar --ui-preview --panel=<state> [--gallery-scheme=dark]
//       [--panel-layout=list|grid] [--panel-progress=histogram|pie|hidden] [--panel-courses=N]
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
    static let courses: [RemoteCourseSummary] = ShellPreview.courses.enumerated().map { index, course in
        RemoteCourseSummary(id: course.id, shortName: String(format: "0543%02d - %@ [2026-27]", index + 1, course.displayName),
                            displayName: course.displayName, isVisible: true, startDate: nil, endDate: nil)
    }

    /// The board's lesson counts: NAML part watched with two new, AMSC all done, PC started, NMPDE
    /// without Recordings (a files card), QP untouched with every lesson new.
    static var summaries: [RecmanCourseKey: CourseWatchSummary] {
        func next(_ course: RemoteCourseSummary, _ title: String, _ minutes: Int) -> RecmanRecording? {
            guard let key = RecmanCourseKey(course: course), let url = URL(string: "https://recman.webex.com/preview/\(course.id)") else { return nil }
            return RecmanRecording(id: "next-\(course.id)", courseCode: key.courseCode, academicYear: key.academicYear, title: title,
                                   recordedAt: Date(), kind: "Lezione", duration: "\(minutes) min", size: nil, previewURL: url)
        }
        let values: [(Int, CourseWatchSummary)] = [
            (0, CourseWatchSummary(done: 9, total: 14, remainingMinutes: 412, unknownDurationCount: 0, next: next(courses[0], "Lezione 10 – Gradient descent", 88), newCount: 2)),
            (1, CourseWatchSummary(done: 12, total: 12, remainingMinutes: 0, unknownDurationCount: 0)),
            (2, CourseWatchSummary(done: 3, total: 9, remainingMinutes: 365, unknownDurationCount: 0, next: next(courses[2], "Lab 04 – OpenMP tasks", 65), newCount: 1)),
            (4, CourseWatchSummary(done: 0, total: 5, remainingMinutes: 230, unknownDurationCount: 0, next: next(courses[4], "Lecture 1 – Postulates", 45), newCount: 5)),
        ]
        return Dictionary(values.compactMap { index, summary in RecmanCourseKey(course: courses[index]).map { ($0, summary) } }, uniquingKeysWith: { first, _ in first })
    }

    private static var window: NSWindow?

    /// Shows the requested preview; `false` without `--panel=`.
    static func start(_ authentication: WeBeepAuthenticationController) -> Bool {
        guard let state = value("panel") else { return false }
        NSApp.appearance = NSAppearance(named: value("gallery-scheme") == "dark" ? .darkAqua : .aqua)
        let content: AnyView
        if state == "icons" {
            content = AnyView(IconsPreview())
        } else {
            content = AnyView(MenuPanelView(snapshot: snapshot(authentication, state: ShellSyncState(rawValue: state) ?? .ok), dispatch: { _ in })
                .padding(24))
        }
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = value("gallery-scheme") == "dark" ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.setContentSize(host.fittingSize)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        fputs("shell-preview-window \(window.windowNumber)\n", stderr)
        return true
    }

    /// The sample panel in `state`, built by the app's own path (`refreshMenuPanel`).
    static func snapshot(_ authentication: WeBeepAuthenticationController, state: ShellSyncState) -> MenuPanelSnapshot {
        authentication.loadShellPreviewSample()
        var sample = courses
        if let count = value("panel-courses").flatMap(Int.init), count > 0 {
            // More courses than the sample: repeat it under new ids, to check the scroll limit.
            sample = (0..<count).map { index in
                let base = courses[index % 5]
                return RemoteCourseSummary(id: 1000 + Int64(index), shortName: base.shortName, displayName: "\(base.displayName) \(index / 5 + 1)",
                                           isVisible: true, startDate: nil, endDate: nil)
            }
        }
        authentication.setCoursesForTesting(sample)
        // The sample's first five are synced, as in the shell harness; a longer list is all synced.
        authentication.setEnabledCourseIDsForTesting(Set((sample.count == courses.count ? Array(sample.prefix(5)) : sample).map(\.id)))
        authentication.setWatchSummariesForTesting(summaries)
        authentication.setMenuPanelRecordingsForTesting(enabled: state != .norec, needsSignIn: state == .polimi)
        authentication.menuPanelStateOverride = state
        authentication.refreshMenuPanel()
        return authentication.menuBarSnapshot.panel
    }
}

/// Every «Tocco» state at menu bar size (18 pt) and at 4×, with its accessibility label.
private struct IconsPreview: View {
    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            ForEach(MenuBarIconState.allCases, id: \.self) { state in
                VStack(spacing: 10) {
                    Image(nsImage: MenuBarIcon.image(for: state)).renderingMode(.template)
                    Image(nsImage: MenuBarIcon.image(for: state)).renderingMode(.template).resizable().interpolation(.high).frame(width: 72, height: 72)
                    Text(state.rawValue).font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
            }
        }
        .padding(28)
    }
}
#endif
