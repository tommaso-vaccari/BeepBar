import AppKit
import SwiftUI
import Testing
@testable import BeepbarApp

/// `whileOnScreen` (#410): what a hidden or covered window shows was not seen. The window says what it is,
/// so nothing depends on the test machine's screen.
@MainActor struct WhileOnScreenTests {
    private final class Window: NSWindow {
        var seen = false
        override var isVisible: Bool { seen }
        override var occlusionState: NSWindow.OcclusionState { seen ? .visible : [] }

        func show(_ visible: Bool) {
            seen = visible
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
        }
    }

    @MainActor private final class Log {
        var seenAtEachCall: [Bool] = []
        private var waiting: CheckedContinuation<Void, Never>?
        func record(_ seen: Bool) {
            seenAtEachCall.append(seen)
            waiting?.resume()
            waiting = nil
        }
        func next(after count: Int) async {
            if seenAtEachCall.count > count { return }
            await withCheckedContinuation { waiting = $0 }
        }
    }

    /// Lets the reader's hop, SwiftUI's update and the task it starts run.
    private func drain(_ view: NSView) async {
        for _ in 0..<5 {
            view.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }

    @Test(.timeLimit(.minutes(1))) func actsOnlyWhileTheWindowCanBeSeen() async {
        _ = NSApplication.shared
        let window = Window(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let log = Log()
        let host = NSHostingView(rootView: Color.clear.whileOnScreen(key: [0]) { log.record(window.seen) })
        window.contentView = host
        defer { window.close() }

        await drain(host)
        #expect(log.seenAtEachCall.isEmpty, "acted on a hidden window")

        window.show(true)
        await log.next(after: 0)
        window.show(false)
        await drain(host)
        window.show(true)
        await log.next(after: 1)

        #expect(log.seenAtEachCall == [true, true])
    }
}
