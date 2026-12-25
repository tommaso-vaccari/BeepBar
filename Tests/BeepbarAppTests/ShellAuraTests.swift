import AppKit
import SwiftUI
import Testing
@testable import BeepbarApp

/// The window's aura (`.aura`, #337) drifts only while someone can see it: «quiet at rest»
/// (AGENTS.md) forbids motion behind a hidden, closed or miniaturised window, and Reduce Motion
/// keeps it still. The drift is an animation its layers carry (`ShellAuraLayersView`), so these
/// tests look at the layers: the app itself does nothing per step.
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

    /// The layers carry one drift and one breathing animation each while moving, and none when
    /// held: there is nothing per step for the app to do. Fails if holding still leaves an
    /// animation behind, or if the held pose is not `ShellAura.drift`'s.
    @Test func movingLayersCarryAnimationsAndStillOnesNone() throws {
        let view = ShellAuraLayersView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
        view.apply(picture(motion: .drifting))
        #expect(view.isDrifting)
        for (layer, blob) in zip(view.blobLayers, ShellAura.blobs) {
            let drift = try #require(layer.animation(forKey: ShellAuraLayersView.driftKey) as? CAKeyframeAnimation)
            #expect(drift.duration == blob.duration * 2 && drift.repeatCount == .infinity, "alternate, for ever")
            #expect(drift.calculationMode == .discrete && drift.isAdditive)
            #expect(drift.values?.count == Int(blob.duration * 2 * ShellAura.framesPerSecond), "six steps a second")
            #expect(layer.animation(forKey: ShellAuraLayersView.scaleKey) != nil)
        }

        view.apply(picture(motion: .held(at: 30)))
        for (layer, blob) in zip(view.blobLayers, ShellAura.blobs) {
            #expect(layer.animationKeys()?.isEmpty ?? true, "held still: \(layer.animationKeys() ?? [])")
            let pose = ShellAura.drift(blob, at: 30), frame = blob.frame(in: CGSize(width: 1280, height: 820))
            #expect(abs(layer.position.x - frame.midX - pose.offset.width) < 0.001)
            #expect(abs(layer.position.y - frame.midY - pose.offset.height) < 0.001)
            #expect(abs(layer.affineTransform().a - pose.scale) < 0.0001)
        }
    }

    /// The step on screen is the one the design's clock gives: each animation starts at the phase
    /// of the drift's clock, so the window's aura and the panel's copy stay together. Fails if the
    /// delay or the two-way period is dropped from the phase or from the sampled values.
    @Test func theAnimationIsInPhaseWithTheDesignsClock() throws {
        let view = ShellAuraLayersView(frame: .zero)
        let elapsed = 100.0
        view.apply(picture(motion: .drifting), now: elapsed)
        for (layer, blob) in zip(view.blobLayers, ShellAura.blobs) {
            let drift = try #require(layer.animation(forKey: ShellAuraLayersView.driftKey) as? CAKeyframeAnimation)
            let values = try #require(drift.values as? [NSValue])
            let index = Int(drift.timeOffset * ShellAura.framesPerSecond) % values.count
            let shown = values[index].pointValue, expected = ShellAura.drift(blob, at: elapsed).offset
            #expect(abs(shown.x - expected.width) < 0.5 && abs(shown.y - expected.height) < 0.5,
                    "\(shown) instead of \(expected)")
        }
    }

    /// A resize moves the blobs without restarting their drift.
    @Test func aResizeKeepsTheRunningAnimation() throws {
        let view = ShellAuraLayersView(frame: .zero)
        view.apply(picture(motion: .drifting), now: 10)
        let first = try #require(view.blobLayers[1].animation(forKey: ShellAuraLayersView.driftKey)).timeOffset
        view.apply(picture(window: CGSize(width: 1000, height: 700), motion: .drifting), now: 20)
        #expect(view.blobLayers[1].animation(forKey: ShellAuraLayersView.driftKey)?.timeOffset == first)
        #expect(view.blobLayers[1].position.x == ShellAura.blobs[1].frame(in: CGSize(width: 1000, height: 700)).midX)
    }

    /// Only a change of course hue cross-fades; a change of appearance, and any change under
    /// Reduce Motion, is at once.
    @Test func onlyAChangeOfCourseHueCrossFades() throws {
        let hue = try #require(CoursePalette.hues.first)
        func fades(hue new: CourseHue?, fading: Bool) -> Bool {
            let view = ShellAuraLayersView(frame: .zero)
            view.apply(picture(motion: .drifting))
            view.apply(picture(motion: .drifting, colourHue: new ?? hue, hue: new, fades: fading))
            return view.blobLayers[0].animation(forKey: ShellAuraLayersView.fadeKey) != nil
        }
        #expect(fades(hue: hue, fading: true))
        #expect(!fades(hue: hue, fading: false), "Reduce Motion")
        #expect(!fades(hue: nil, fading: true), "same hue, other colours: an appearance change")
    }

    /// The SwiftUI view hands its inputs to the layers: it moves only when visible, without Reduce
    /// Motion and in the active app (owner decision, #337: BeepBar not frontmost). Under Reduce
    /// Motion it holds the first pose. The same holds for the copy behind the sidebar panel,
    /// which draws itself already blurred and saturated. Fails if any input is ignored.
    @Test func reduceMotionAHiddenWindowAndAnInactiveAppHoldTheLayers() throws {
        for (visible, reduceMotion, active) in [(true, false, true), (true, true, true), (false, false, true), (true, false, false)] {
            for filter in [nil, ShellBackdropFilter(blur: ShellMetrics.backdropBlur, saturation: ShellMetrics.backdropSaturation)] {
                let host = Host(ShellAuraView(windowVisible: visible, reduceMotion: reduceMotion, appActive: active, filter: filter))
                defer { host.close() }
                let layers = try #require(host.aura)
                let picture = try #require(layers.picture)
                #expect(layers.isDrifting == (visible && !reduceMotion && active), "visible \(visible), Reduce Motion \(reduceMotion), active \(active)")
                if reduceMotion { #expect(picture.motion == .held(at: 0) && !picture.fades) }
                #expect(picture.edgeBlur == filter?.blur ?? 0)
                #expect(picture.blur >= ShellAura.blurRadius)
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

    /// The real layer follows its window and the app through the reader: it drifts, stops with no
    /// animation left on any blob, and starts again, when the window is ordered out or occluded
    /// and when the app goes inactive. Occlusion and the active state are the test's, since a test
    /// process is never the active app. Fails if the layer animates without asking.
    @Test func theLayerStopsAndRestartsWithItsWindowAndTheApp() async throws {
        let state = SystemState()
        let host = Host(ShellAuraLayer(system: .init(occlusion: { _ in state.occlusion }, appIsActive: { state.active }, reduceMotion: false)))
        defer { host.close() }
        let layers = try #require(host.aura)
        func post(_ name: Notification.Name, _ object: Any) { NotificationCenter.default.post(name: name, object: object) }
        func occlusionChanged() { post(NSWindow.didChangeOcclusionStateNotification, host.window) }
        let steps: [(String, () -> Void, () -> Void)] = [
            ("ordered out", { host.window.orderOut(nil); occlusionChanged() }, { host.window.orderFront(nil); occlusionChanged() }),
            ("occluded", { state.occlusion = []; occlusionChanged() }, { state.occlusion = .visible; occlusionChanged() }),
            ("app inactive", { state.active = false; post(NSApplication.didResignActiveNotification, NSApplication.shared) },
             { state.active = true; post(NSApplication.didBecomeActiveNotification, NSApplication.shared) }),
        ]
        await settle { layers.isDrifting }
        for (step, stop, start) in steps {
            #expect(layers.isDrifting, "before: \(step)")
            stop()
            await settle { layers.isStill }
            #expect(layers.isStill, "\(step)")
            start()
            await settle { layers.isDrifting }
            #expect(layers.isDrifting, "again after: \(step)")
        }
        host.close()
        await settle { layers.isStill }
        #expect(layers.isStill, "closed")
    }

    /// Reduce Motion turned on while the aura drifts stops it, and turned off starts it again.
    @Test func reduceMotionStopsARunningDriftAndReleasesItAgain() async throws {
        let host = Host(ShellAuraView(windowVisible: true, reduceMotion: false))
        defer { host.close() }
        let layers = try #require(host.aura)
        #expect(layers.isDrifting)
        for reduce in [true, false] {
            host.show(ShellAuraView(windowVisible: true, reduceMotion: reduce))
            await settle { reduce ? layers.isStill : layers.isDrifting }
            #expect(reduce ? layers.isStill : layers.isDrifting, "Reduce Motion \(reduce)")
        }
    }

    /// A picture with a number Core Animation would raise on is refused, and the last good one
    /// stays on screen. A negative origin is a real layout and is accepted.
    @Test func aPictureWithImpossibleGeometryIsRefused() {
        let view = ShellAuraLayersView(frame: .zero)
        let good = picture(motion: .held(at: 5))
        view.apply(good)
        let positions = view.blobLayers.map(\.position)
        var bad = [good, good, good, good, good]
        bad[0].window.width = .nan
        bad[1].window.height = -1
        bad[2].origin.x = .infinity
        bad[3].blur = .nan
        bad[4].motion = .held(at: .nan)
        for picture in bad {
            view.apply(picture)
            #expect(view.picture == good)
            #expect(view.blobLayers.map(\.position) == positions)
        }
        var outside = good
        outside.origin = CGPoint(x: -40, y: -8)
        view.apply(outside)
        #expect(view.picture == outside)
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

    private func settle(_ done: () -> Bool) async {
        for _ in 0..<2000 where !done() { try? await Task.sleep(for: .milliseconds(2)) }
    }

    private func picture(window: CGSize = CGSize(width: 1280, height: 820), motion: ShellAuraLayersView.Motion,
                         colourHue: CourseHue? = nil, hue: CourseHue? = nil, fades: Bool = true) -> ShellAuraLayersView.Picture {
        .init(window: window, origin: .zero, colours: ShellAura.colours(courseHue: colourHue).map(\.light),
              opacity: ShellAura.opacity.light, blur: ShellAura.blurRadius, edgeBlur: 0, motion: motion, hue: hue, fades: fades)
    }
}

/// A small on-screen window hosting one view, as a window of the app would.
@MainActor private final class VisibilityLog { var values: [Bool] = [] }
@MainActor private final class SystemState {
    var occlusion: NSWindow.OcclusionState = .visible
    var active = true
}

private extension ShellAuraLayersView {
    /// No animation on any blob.
    var isStill: Bool { blobLayers.allSatisfy { $0.animationKeys()?.isEmpty ?? true } }
}

@MainActor private final class Host {
    let window: NSWindow

    init(_ view: some View) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: AnyView(view.frame(width: 320, height: 200)))
        window.orderFront(nil)
    }

    func close() { window.close() }

    /// Replaces the hosted view, as a change of its inputs would.
    func show(_ view: some View) {
        (window.contentView as? NSHostingView<AnyView>)?.rootView = AnyView(view.frame(width: 320, height: 200))
    }

    /// The hosted aura's layer view, built by a layout pass.
    var aura: ShellAuraLayersView? {
        window.contentView?.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> ShellAuraLayersView? {
            view as? ShellAuraLayersView ?? view.subviews.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }
}
