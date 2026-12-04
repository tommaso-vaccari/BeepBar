import AppKit
import SwiftUI
import Testing
@testable import BeepbarApp

/// The window's aura (`.aura`, #337) drifts only while someone can see it: «quiet at rest»
/// (AGENTS.md) forbids a timeline ticking behind a hidden, closed or miniaturised window, and
/// Reduce Motion keeps it still. Each hosted test counts the renders of its own aura's timeline.
@MainActor @Suite(.serialized) struct ShellAuraTests {
    /// The decision itself: only a visible window without Reduce Motion animates.
    @Test func onlyAVisibleWindowWithoutReduceMotionAnimates() {
        #expect(ShellAura.animates(windowVisible: true, reduceMotion: false))
        #expect(!ShellAura.animates(windowVisible: false, reduceMotion: false))
        #expect(!ShellAura.animates(windowVisible: true, reduceMotion: true))
        #expect(!ShellAura.animates(windowVisible: false, reduceMotion: true))
    }

    /// The control: a visible aura does tick, so the counts below mean something. Then Reduce
    /// Motion and a hidden window both leave it still. Fails if the timeline ignores either input.
    @Test func reduceMotionAndAHiddenWindowStopTheTimeline() async throws {
        for (visible, reduceMotion, ticks) in [(true, false, true), (true, true, false), (false, false, false)] {
            let counter = ShellAuraRenderCounter()
            let host = Host(ShellAuraView(windowVisible: visible, reduceMotion: reduceMotion, counter: counter))
            defer { host.close() }
            try await Task.sleep(for: .milliseconds(300))
            let before = counter.renders
            try await Task.sleep(for: .milliseconds(600))
            let delta = counter.renders - before
            if ticks {
                #expect(delta >= 5, "a visible aura must drift: \(delta) renders in 0.6 s")
            } else {
                #expect(delta == 0, "visible \(visible), Reduce Motion \(reduceMotion): \(delta) renders in 0.6 s")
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
        if host.window.occlusionState.contains(.visible) {
            #expect(counter.renders - before >= 5, "a visible window's aura drifts")
        } else {
            #expect(counter.renders == 0, "an occluded window's aura never ticks: \(counter.renders) renders")
        }

        for (step, act) in [("ordered out", { host.window.orderOut(nil) }), ("closed", { host.close() })] as [(String, () -> Void)] {
            act()
            try await Task.sleep(for: .milliseconds(400))
            let start = counter.renders
            try await Task.sleep(for: .milliseconds(600))
            #expect(counter.renders == start, "\(step): \(counter.renders - start) renders")
        }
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
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
    }
}

/// A small on-screen window hosting one view, as a window of the app would.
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
