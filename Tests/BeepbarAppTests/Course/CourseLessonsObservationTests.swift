import AppKit
import Foundation
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The course page reads the watch progress through `WatchProgressReader` (#339, Codex P1): a
/// playback tick or a pending save must redraw it. Hosted in a real window with an isolated
/// controller; the page's data comes from a recording source, so the test sees every snapshot the
/// page asks for and the watch values it was given.
@Suite(.serialized) @MainActor struct CourseLessonsObservationTests {
    private final class Calls { var values: [RecordingsPresentation.WatchValues?] = [] }

    private func host(_ controller: WeBeepAuthenticationController, calls: Calls, router: ShellRouter? = nil,
                      defaults: UserDefaults = .standard) -> (NSWindow, NSHostingView<some View>) {
        let source = CourseLessonsSource(
            snapshot: { _, values in
                calls.values.append(values)
                return CourseLessonsSnapshot(lessons: [], plan: .init(showsRows: true, inlineNote: nil, fullState: nil), listingProblem: nil, openingProblem: nil,
                                             access: .ready, isLoading: false, updatedAt: nil, hasKey: true, canAddLesson: false,
                                             bulk: .init(allDone: false, enabled: false), folderText: nil)
            },
            play: { _ in }, setDone: { _, _ in }, toggleWatchlist: { _ in }, menu: { _ in [] }, perform: { _, _ in }, recording: { _ in nil })
        let view = CourseLessonsScreen(authentication: controller, recordings: controller.recordings, router: router, link: nil, courseID: 101,
                                       materials: { Color.clear }, sampleSource: source)
            .defaultAppStorage(defaults)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.alphaValue = 0
        window.orderFront(nil)
        return (window, hosting)
    }

    private func settle() async {
        for _ in 0..<8 { try? await Task.sleep(for: .milliseconds(60)) }
    }

    @Test func lessonFilterSurvivesReopeningThePage() async throws {
        let suite = "BeepbarTests.courseLessons.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = ShellPreview.sampleController()
        let router = ShellRouter()
        let (first, _) = host(controller, calls: Calls(), router: router, defaults: defaults)
        defer { first.close() }
        await settle()
        try #require(router.lessonsShowAll)
        router.lessonCommands.send(.showToDo)
        for _ in 0..<300 where router.lessonsShowAll {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!router.lessonsShowAll)
        #expect(defaults.string(forKey: "courseLessonsFilter") == CourseLessonFilter.todo.rawValue)
        first.contentView = nil
        first.orderOut(nil)

        let freshRouter = ShellRouter()
        freshRouter.lessonsShowAll = true
        let (second, _) = host(controller, calls: Calls(), router: freshRouter, defaults: defaults)
        defer { second.close() }
        await settle()
        #expect(!freshRouter.lessonsShowAll)
    }

    /// A playback tick (`setLive`) and a pending-save change reach the page as new watch values.
    /// Mutation: build the snapshot outside `WatchProgressReader` (read the model at body time
    /// without observing it) and no snapshot follows the tick, so progress stays stale and a
    /// checkbox stays editable during a save.
    @Test func aTickAndAPendingSaveRedrawThePage() async throws {
        let controller = ShellPreview.sampleController()
        let calls = Calls()
        let (window, _) = host(controller, calls: calls)
        defer { window.close() }
        await settle()
        let before = calls.values.count
        try #require(before > 0)
        #expect(calls.values.allSatisfy { $0 != nil }, "the page hands the reader's values to the snapshot")

        controller.recordings.watchProgress.setLive(0.5, for: "2026:058167:tick")
        await settle()
        #expect(calls.values.count > before, "a playback tick redraws the page")
        let afterTick = calls.values.count
        #expect(calls.values.last??.live["2026:058167:tick"] == 0.5)

        controller.recordings.watchProgress.setLive(nil, for: "2026:058167:tick")
        await settle()
        #expect(calls.values.count > afterTick)
    }
}
