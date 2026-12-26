import AppKit
import Testing
@testable import BeepbarApp

/// The Tour's marker views and the materials scroll time, both reached from AppKit without an
/// executor check (#767). Own registry and notification centre, so nothing is shared with other
/// suites; no window is shown and nothing waits on time.
@MainActor
struct TourMarkerTests {
    @Test func aMarkerIsRegisteredWhileItIsInAWindow() {
        let registry = TourTargetRegistry()
        let first = window(), second = window()
        let marker = TourMarkerView(registry: registry)
        marker.target = .syncButton
        #expect(registry.taggedViews(.syncButton).isEmpty)

        first.contentView?.addSubview(marker)
        #expect(registry.taggedViews(.syncButton) == [marker])
        second.contentView?.addSubview(marker)
        #expect(registry.taggedViews(.syncButton) == [marker], "once, after moving between windows")
        marker.removeFromSuperview()
        #expect(registry.taggedViews(.syncButton).isEmpty)
    }

    @Test func aNewTargetMovesTheRegistrationAtOnce() {
        let registry = TourTargetRegistry()
        let host = window(), other = window()
        let marker = TourMarkerView(registry: registry), elsewhere = TourMarkerView(registry: registry)
        marker.target = .lessonsPane
        elsewhere.target = .lessonsPane
        host.contentView?.addSubview(marker)
        other.contentView?.addSubview(elsewhere)
        #expect(registry.taggedViews(.lessonsPane) == [marker, elsewhere])

        marker.target = .materialsPane
        #expect(registry.taggedViews(.lessonsPane) == [elsewhere])
        #expect(registry.taggedViews(.materialsPane) == [marker])
        marker.target = nil
        #expect(registry.taggedViews(.materialsPane).isEmpty)
    }

    @Test func aBatchOfMarkersIsAnnouncedOnce() async {
        let registry = TourTargetRegistry()
        let host = window()
        var announcements = 0
        await withCheckedContinuation { continuation in
            registry.onGeometryChange = {
                announcements += 1
                continuation.resume()
            }
            for target in [TourTarget.sidebar, .page] {
                let marker = TourMarkerView(registry: registry)
                marker.target = target
                host.contentView?.addSubview(marker)
            }
            #expect(announcements == 0, "registration is synchronous, the announcement is not")
        }
        #expect(announcements == 1)
        registry.onGeometryChange = nil
    }

    @Test func aMarkerTakesNoClicksAndIsNotAnAccessibilityElement() {
        let marker = TourMarkerView(registry: TourTargetRegistry())
        marker.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        #expect(marker.hitTest(NSPoint(x: 5, y: 5)) == nil)
        #expect(!marker.isAccessibilityElement())
    }

    @Test func thePaneCountsAsScrollingForTheQuietIntervalAfterTheLastFrame() {
        let center = NotificationCenter()
        let clock = Clock()
        let monitor = MaterialsScrollMonitor(quietInterval: 0.5, center: center, now: { clock.time })
        #expect(!monitor.isScrolling)

        center.post(name: NSScrollView.didLiveScrollNotification, object: nil)
        #expect(monitor.isScrolling)
        clock.time += 0.25
        center.post(name: NSScrollView.didLiveScrollNotification, object: nil)
        clock.time += 0.25
        #expect(monitor.isScrolling, "counted from the last frame")
        clock.time += 0.25
        #expect(!monitor.isScrolling)
    }

    private final class Clock: @unchecked Sendable { var time: TimeInterval = 100 }

    private func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
}
