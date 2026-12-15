import AppKit
import SwiftUI
import Testing
@testable import BeepbarApp

/// The window's aura (`.aura`, #337) drifts only while someone can see it: «quiet at rest»
/// (AGENTS.md) forbids a timeline ticking behind a hidden, closed or miniaturised window, and
/// Reduce Motion keeps it still. Each hosted test counts the renders of its own aura's timeline.
@MainActor @Suite(.serialized) struct ShellAuraTests {
    /// The decision itself: only a visible window of the active app, without Reduce Motion,
    /// animates. Fails if any of the three stops being a condition.
    @Test func onlyAVisibleWindowOfTheActiveAppWithoutReduceMotionAnimates() {
        #expect(ShellAura.animates(windowVisible: true, reduceMotion: false, appActive: true))
        #expect(!ShellAura.animates(windowVisible: false, reduceMotion: false, appActive: true))
        #expect(!ShellAura.animates(windowVisible: true, reduceMotion: true, appActive: true))
        #expect(!ShellAura.animates(windowVisible: false, reduceMotion: true, appActive: true))
        #expect(!ShellAura.animates(windowVisible: true, reduceMotion: false, appActive: false), "BeepBar is not the active app")
    }

    /// The control: a visible aura does tick, so the counts below mean something. Then Reduce
    /// Motion, a hidden window and an inactive app (owner decision, #337: BeepBar not frontmost)
    /// each leave it still, with zero renders. Fails if the timeline ignores any input.
    @Test func reduceMotionAndAHiddenWindowStopTheTimeline() async throws {
        for (visible, reduceMotion, active, ticks) in [(true, false, true, true), (true, true, true, false), (false, false, true, false), (true, false, false, false)] {
            let counter = ShellAuraRenderCounter()
            let host = Host(ShellAuraView(windowVisible: visible, reduceMotion: reduceMotion, appActive: active, counter: counter))
            defer { host.close() }
            try await Task.sleep(for: .milliseconds(300))
            let before = counter.renders
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(ticks ? 100 : 600))
                if ticks && counter.renders - before >= 5 { break }
                if !ticks { break }
            }
            let delta = counter.renders - before
            if ticks {
                #expect(delta >= 5, "a visible aura must drift: \(delta) renders while visible")
            } else {
                #expect(delta == 0, "visible \(visible), Reduce Motion \(reduceMotion), app active \(active): \(delta) renders in 0.6 s")
            }
        }
    }

    /// What counts as a visible window: only one ordered in, not occluded, not miniaturised and
    /// not closing. Fails if any of these stops pausing the aura.
    @Test func whatCountsAsAVisibleWindow() {
        #expect(ShellAura.windowVisible(occlusion: .visible, isVisible: true, isMiniaturized: false, closing: false))
        #expect(!ShellAura.windowVisible(occlusion: [], isVisible: true, isMiniaturized: false, closing: false), "occluded")
        #expect(!ShellAura.windowVisible(occlusion: .visible, isVisible: false, isMiniaturized: false, closing: false), "ordered out")
        #expect(!ShellAura.windowVisible(occlusion: .visible, isVisible: true, isMiniaturized: true, closing: false), "miniaturised")
        #expect(!ShellAura.windowVisible(occlusion: .visible, isVisible: true, isMiniaturized: false, closing: true), "closing")
    }

    /// The real layer follows its window through the reader: it drifts only while macOS reports
    /// the window visible, and renders nothing more once the window is ordered out or closed.
    /// (A test process's window is often reported occluded; then the first check expects no
    /// renders at all, which is the «not visible» case end to end.) Fails if the layer animates
    /// without asking the window, which would leave a display link running nobody sees.
    @Test func theLayerAnimatesOnlyWhileItsWindowIsVisible() async throws {
        let counter = ShellAuraRenderCounter()
        let host = Host(ShellAuraLayer(counter: counter))
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(500))
        let before = counter.renders
        try await Task.sleep(for: .milliseconds(600))
        // A test process is often not the active app either; then the aura must stand still.
        if host.window.occlusionState.contains(.visible) && NSApplication.shared.isActive {
            #expect(counter.renders - before >= 5, "a visible window's aura drifts")
        } else {
            #expect(counter.renders == 0, "an occluded window or inactive app's aura never ticks: \(counter.renders) renders")
        }

        for (step, act) in [("ordered out", { host.window.orderOut(nil) }), ("closed", { host.close() })] as [(String, () -> Void)] {
            act()
            try await Task.sleep(for: .milliseconds(400))
            let start = counter.renders
            try await Task.sleep(for: .milliseconds(600))
            #expect(counter.renders == start, "\(step): \(counter.renders - start) renders")
        }
    }

    /// The reader listens to its window only while the window is open (Codex review of wave 2,
    /// P2): the four notifications are observed once the view is in a window, and none survives
    /// the window closing, the view leaving it, or the view being deallocated. Fails if the
    /// observers are only replaced on the next `viewDidMoveToWindow`, as they were before.
    @Test func noObserverSurvivesTheWindowOrTheView() async throws {
        func eventually(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<750 { if condition() { return true }; try await Task.sleep(for: .milliseconds(20)) }
            return condition()
        }
        let changes = VisibilityLog()
        // Closing the window.
        let reader = WindowVisibilityReader.ReaderView { changes.values.append($0) }
        let host = Host(Color.clear)
        host.window.contentView = reader
        #expect(try await eventually { reader.observerCount == 6 }, "observing while in a window: \(reader.observerCount)")
        host.close()
        #expect(try await eventually { reader.observerCount == 0 }, "the window closed: \(reader.observerCount) observers left")
        #expect(changes.values.last == false, "closing reports not visible")

        // Leaving the window without closing it, and dismantling.
        let second = WindowVisibilityReader.ReaderView { _ in }
        let other = Host(Color.clear)
        other.window.contentView = second
        #expect(try await eventually { second.observerCount == 6 })
        other.window.contentView = NSView()
        #expect(try await eventually { second.observerCount == 0 }, "the view left its window: \(second.observerCount)")
        other.window.contentView = second
        #expect(try await eventually { second.observerCount == 6 })
        WindowVisibilityReader.dismantleNSView(second, coordinator: ())
        #expect(second.observerCount == 0, "dismantling stops observing")
        other.close()

        // Deallocation: the tokens go with the bag, not left in the notification centre.
        let name = Notification.Name("ShellAuraTests.observerBag")
        let hits = VisibilityLog()
        var bag: WindowVisibilityReader.ObserverBag? = WindowVisibilityReader.ObserverBag()
        bag?.replace(with: [NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { hits.values.append(true) }
        }])
        NotificationCenter.default.post(name: name, object: nil)
        #expect(hits.values.count == 1, "the observer is live while the bag is")
        bag = nil
        NotificationCenter.default.post(name: name, object: nil)
        #expect(hits.values.count == 1, "the bag's deinit removed the observer")
    }

    /// The panel's backdrop copy brings no timeline of its own and obeys the same inputs: hosted
    /// as the sidebar panel's blurred copy, it renders nothing while the app is inactive.
    /// Fails if the copy ticked on its own (a second display link behind an idle window).
    @Test func theBlurredBackdropCopyIsFrozenWithTheAura() async throws {
        let counter = ShellAuraRenderCounter()
        let host = Host(ZStack {
            ShellAuraView(windowVisible: true, reduceMotion: false, appActive: false, counter: counter)
                .blur(radius: ShellMetrics.backdropBlur).saturation(ShellMetrics.backdropSaturation)
        })
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(300))
        let before = counter.renders
        try await Task.sleep(for: .milliseconds(600))
        #expect(counter.renders == before, "an inactive app's blurred copy rendered \(counter.renders - before) times")
    }

    /// `willClose` arrives before the window is really gone. If the window is ordered back in
    /// before the hop lands (a quick reopen), the reader keeps observing and does not report the
    /// window hidden; a real close afterwards still removes every observer. Fails if the reader
    /// tears down on the notification alone, which froze the aura of a reopened window.
    @Test func aQuickReopenKeepsTheObservers() async throws {
        func eventually(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<750 { if condition() { return true }; try await Task.sleep(for: .milliseconds(20)) }
            return condition()
        }
        let changes = VisibilityLog()
        let reader = WindowVisibilityReader.ReaderView { changes.values.append($0) }
        let host = Host(Color.clear)
        host.window.contentView = reader
        #expect(try await eventually { reader.observerCount == 6 })
        let reportsBefore = changes.values.count
        // The notification, with the window still ordered in at the hop.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: host.window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(reader.observerCount == 6, "a close that did not happen must not stop the observers: \(reader.observerCount)")
        #expect(changes.values.count == reportsBefore || changes.values.last == true, "the window is not reported closed")
        host.close()
        #expect(try await eventually { reader.observerCount == 0 }, "the real close removes them: \(reader.observerCount)")
    }

    /// The app becoming inactive and active again reaches the reader (as the notifications the
    /// real app posts), with the app's own state read at the hop. Fails if the reader ignores the
    /// app's active state.
    @Test func theReaderReportsTheAppBecomingInactiveAndActive() async throws {
        func eventually(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<750 { if condition() { return true }; try await Task.sleep(for: .milliseconds(20)) }
            return condition()
        }
        let states = VisibilityLog()
        let reader = WindowVisibilityReader.ReaderView(onChange: { _ in }, onActiveChange: { states.values.append($0) })
        let host = Host(Color.clear)
        defer { host.close() }
        host.window.contentView = reader
        #expect(try await eventually { states.values.count == 1 }, "the first report on entering a window")
        #expect(states.values.first == NSApplication.shared.isActive)
        // The state does not change in a test process, so the reader reports nothing new, and the
        // observers for it exist: two of the six.
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApplication.shared)
        try await Task.sleep(for: .milliseconds(200))
        #expect(states.values.count == 1, "a notification that changes nothing reports nothing twice")
        #expect(reader.observerCount == 6)
    }

    /// Positions are the CSS's, measured from the window's edges: `.b2` hangs 180 pt past the
    /// right edge, `.b3` starts at 28 % of the width, `.b4` 6 % from the right, 160 pt below.
    @Test func blobsArePlacedFromTheWindowEdgesAsInTheCSS() {
        let window = CGSize(width: 1280, height: 820)
        let frames = ShellAura.blobs.map { $0.frame(in: window) }
        #expect(frames[0] == CGRect(x: -160, y: -200, width: 640, height: 520))
        #expect(frames[1] == CGRect(x: 1280 + 180 - 580, y: -140, width: 580, height: 560))
        #expect(frames[2] == CGRect(x: 1280 * 0.28, y: 820 + 300 - 520, width: 760, height: 520))
        #expect(frames[3].minX == 1280 - 1280 * 0.06 - 440 && frames[3].minY == 820 + 160 - 440)
    }

    /// `@keyframes drift` with `alternate`: rest at 0, the 50 % key half-way, the 100 % key at
    /// the end of a cycle, and back to rest after two (the negative delay shifts the start).
    @Test func driftFollowsTheKeyframes() {
        let blob = ShellAura.blobs[0]
        let rest = ShellAura.drift(blob, at: 0)
        #expect(abs(rest.offset.width) < 0.01 && abs(rest.offset.height) < 0.01 && abs(rest.scale - 1) < 0.0001)
        let half = ShellAura.drift(blob, at: blob.duration / 2)
        #expect(abs(half.offset.width - 48) < 0.01 && abs(half.offset.height - 34) < 0.01 && abs(half.scale - 1.08) < 0.0001)
        let end = ShellAura.drift(blob, at: blob.duration)
        #expect(abs(end.offset.width + 36) < 0.01 && abs(end.scale - 0.95) < 0.0001)
        let back = ShellAura.drift(blob, at: blob.duration * 2)
        #expect(abs(back.offset.width) < 0.01 && abs(back.scale - 1) < 0.0001)
        let delayed = ShellAura.blobs[1]
        #expect(ShellAura.drift(delayed, at: 0).offset != .zero, "a negative delay starts mid-way")
    }

    private func settle(_ done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }
}

/// A small on-screen window hosting one view, as a window of the app would.
@MainActor private final class VisibilityLog { var values: [Bool] = [] }

@MainActor private final class Host {
    let window: NSWindow

    init(_ view: some View) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view.frame(width: 320, height: 200))
        window.orderFront(nil)
    }

    func close() { window.close() }
}
