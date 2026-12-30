// TEMPORARY (#951): renders the timer's screens on the CI runner. Removed before the branch is handed over.
import AppKit
import SwiftUI
import BeepbarCore
@testable import BeepbarEngine
import Testing
@testable import BeepbarApp

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func snapshot(_ commands: [(StudyTimerCommand, TimeInterval)]) -> StudyTimerSnapshot {
    var machine = StudyTimerMachine()
    for (command, offset) in commands { _ = machine.apply(command, at: start.addingTimeInterval(offset)) }
    return machine.timer
}

@MainActor struct StudyTimerShotsTemp {
    nonisolated static let directory = ProcessInfo.processInfo.environment["STUDY_SHOTS"]

    private func model(_ timer: StudyTimerSnapshot, offset: TimeInterval) -> StudyTimerModel {
        let model = StudyTimerModel(send: { _ in .ok }, requestPermission: {}, notify: { _ in true }, beep: {},
                                    clock: { start.addingTimeInterval(offset) }, sleep: { _ in throw CancellationError() })
        model.receive(timer)
        return model
    }

    private func write(_ view: NSView, _ name: String) throws {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: Self.directory!).appendingPathComponent(name + ".png"))
    }

    private func shot(_ content: some View, _ name: String, dark: Bool, size: NSSize? = nil) async throws {
        let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size ?? host.fittingSize)
        window.orderFrontRegardless()
        for _ in 0..<20 { await drainMainQueue(); host.layoutSubtreeIfNeeded() }
        if size == nil { window.setContentSize(host.fittingSize) }
        for _ in 0..<20 { await drainMainQueue(); host.layoutSubtreeIfNeeded() }
        try write(host, name + (dark ? "-dark" : "-light"))
        window.close()
    }

    @Test(.enabled(if: directory != nil)) func render() async throws {
        let waiting: [(StudyTimerCommand, TimeInterval)] = [(.start(.pomodoro), 0), (.refresh, 25 * 60), (.refresh, 30 * 60)]
        let states: [(String, StudyTimerSnapshot, TimeInterval, Bool, StudyTimerMode?, Bool)] = [
            ("idle-closed", StudyTimerSnapshot(), 0, false, nil, false),
            ("idle-countdown", StudyTimerSnapshot(), 0, true, .countdown, false),
            ("idle-stopwatch", StudyTimerSnapshot(), 0, true, .stopwatch, false),
            ("idle-pomodoro", StudyTimerSnapshot(), 0, true, .pomodoro, true),
            ("countdown-running", snapshot([(.start(.countdown(minutes: 50)), 0)]), 754, false, nil, false),
            ("stopwatch-paused", snapshot([(.start(.stopwatch), 0), (.pause, 3725)]), 3725, false, nil, false),
            ("pomodoro-study", snapshot([(.start(.pomodoro), 0), (.skip, 1), (.skip, 2), (.resume, 3)]), 400, false, nil, false),
            ("pomodoro-break", snapshot([(.start(.pomodoro), 0), (.refresh, 1500)]), 1560, false, nil, false),
            ("pomodoro-waiting", snapshot(waiting), 1800, false, nil, false),
            ("countdown-finished", snapshot([(.start(.countdown(minutes: 1)), 0), (.refresh, 60)]), 60, false, nil, false),
        ]
        let suite = "study-shots-\(UUID().uuidString)"
        let controller = WeBeepAuthenticationController(testRootURL: FileManager.default.temporaryDirectory, defaults: UserDefaults(suiteName: suite)!)
        var panel = MenuPanelPreview.snapshot(controller, state: .ok)
        panel.hero = nil
        for dark in [false, true] {
            for (name, timer, offset, expanded, mode, edits) in states {
                let model = model(timer, offset: offset)
                let section = StudyTimerView(model: model, dispatch: { _ in }, collapsible: true, initiallyExpanded: expanded, initialMode: mode, initiallyEditsLengths: edits)
                try await shot(MenuPanelView(snapshot: panel, dispatch: { _ in }, maxCardsHeight: 400, studyTimer: section), "panel-" + name, dark: dark)
                if ["idle-pomodoro", "pomodoro-study"].contains(name) {
                    try await shot(StudyTimerView(model: model, dispatch: { _ in }, collapsible: false, initialMode: mode).frame(width: 340).padding(8), "popover-" + name, dark: dark)
                }
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let button = try #require(item.button)
                button.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
                button.imageHugsTitle = true
                let animator = MenuBarIconAnimator(button: button)
                StatusItemController.setTimer(model.statusItem, button: button, animator: animator)
                for _ in 0..<10 { await drainMainQueue() }
                button.sizeToFit()
                try write(button, "status-" + name + (dark ? "-dark" : "-light"))
                NSStatusBar.system.removeStatusItem(item)
            }
            let replace = model(snapshot([(.start(.stopwatch), 0)]), offset: 90)
            replace.perform(.start(.pomodoro))
            try await shot(StudyTimerView(model: replace, dispatch: { _ in }, collapsible: false).frame(width: 340).padding(8), "popover-replace", dark: dark)

            for (name, timer) in [("home-idle", StudyTimerSnapshot()), ("home-running", snapshot([(.start(.countdown(minutes: 50)), 0)]))] {
                controller.studyTimer.receive(timer)
                let home = HomeScreen(authentication: controller, open: { _ in })
                try await shot(home.frame(width: 1040, height: 700), name, dark: dark, size: NSSize(width: 1040, height: 700))
            }
        }
    }
}
