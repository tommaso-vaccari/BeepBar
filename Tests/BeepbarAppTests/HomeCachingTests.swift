import AppKit
import Combine
import SwiftUI
import Testing
import BeepbarCore
@testable import BeepbarApp

/// Home's redraw cost (cold-launch hangs traced to `ContextDropdown.body` calling the menu builder
/// for every row on every body evaluation, and to Home observing whole controllers).
extension ProbeHostedUI {
/// The row menu's builder must run when the menu opens, never while the view is evaluated or
/// redrawn, even with an assistive client attached (the old `accessibilityActions` called it then).
/// Red if `ContextDropdown` reads `items()` anywhere in `body`.
@Suite(.serialized) @MainActor struct ContextDropdownBuilderTests {
    @Test(.disabled("Hosted-UI test that can wedge the main thread of the parallel pass under CI load (#428, umbrella #429); re-enable in 4.0.2")) func menuBuilderIsNotCalledByBodyOrRedraw() {
        var builds = 0
        let counter = BuildCounter { builds += 1 }
        let host = NSHostingView(rootView: Text("row").dropdownContextMenu { counter.hit(); return [] }.frame(width: 300, height: 40))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.orderFront(nil)
        AssistiveClient.acquire()
        defer { window.close(); AssistiveClient.release() }
        for _ in 0..<3 {
            host.rootView = Text("row").dropdownContextMenu { counter.hit(); return [] }.frame(width: 300, height: 40)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        #expect(builds == 0)
    }
}
}

@MainActor private final class BuildCounter {
    let onHit: () -> Void
    init(_ onHit: @escaping () -> Void) { self.onHit = onHit }
    func hit() { onHit() }
}

@MainActor @Suite struct HomeCachingTests {
    private func file(_ id: String, _ path: String, excluded: Bool = false) -> CourseMaterialsFile {
        CourseMaterialsFile(id: id, path: path, modified: .distantPast, bytes: 1, state: excluded ? .excluded : .synced,
                            rootPath: nil, identity: nil)
    }

    /// The derivation runs once per (identity, course, revision) and is reused; a new listing revision
    /// recomputes only that course. Red if the destinations are derived on every call.
    @Test func destinationsAreDerivedOncePerRevision() {
        let cache = HomeMoveDestinationCache()
        let identity = UUID()
        var files = [file("a", "Slides/a.pdf"), file("b", "b.pdf"), file("c", "Gone/c.pdf", excluded: true)]
        let first = cache.folders(identity: identity, courseID: 1, revision: 4) { files }
        #expect(first == ["", "Slides"])
        #expect(cache.folders(identity: identity, courseID: 1, revision: 4) { Issue.record("must not re-read"); return [] } == first)
        #expect(cache.derivations == 1)
        files.append(file("d", "New/d.pdf"))
        #expect(cache.folders(identity: identity, courseID: 1, revision: 5) { files } == ["", "New", "Slides"])
        _ = cache.folders(identity: identity, courseID: 2, revision: 5) { [] }
        #expect(cache.derivations == 3)
    }

    /// A different identity (account or root change) never sees another identity's destinations,
    /// even with the same course and revision, and the old identity's entries are gone.
    @Test func destinationsNeverCrossIdentities() {
        let cache = HomeMoveDestinationCache()
        let one = UUID(), two = UUID()
        _ = cache.folders(identity: one, courseID: 1, revision: 1) { [file("a", "Private/a.pdf")] }
        #expect(cache.folders(identity: two, courseID: 1, revision: 1) { [file("b", "Other/b.pdf")] } == ["Other"])
        #expect(cache.folders(identity: one, courseID: 1, revision: 1) { [] } == [])
        #expect(cache.derivations == 3)
    }

    private func state(_ revision: Int = 0, pending: Int = 0) -> HomeObservedState {
        HomeObservedState(groups: .init(courses: [], enabled: [], summary: nil, colors: 0, seen: [], site: "s", account: nil),
                          revision: revision, pending: pending, pendingIDs: [], summaries: [:], recordingsEnabled: true,
                          canEditProgress: true, access: .ready, scope: nil, accountState: .connected, isLoadingCourses: false,
                          isSyncActive: false, courseLoadError: nil, authenticationFeedback: nil, freshness: .unknown,
                          hasStoredCredential: true, dataSaverPause: nil, interruptedMove: false, materialsIdentity: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
                          undoDepth: 0, latestUndo: nil, materialsBusy: false, syncedAt: nil, enabledCourses: [])
    }

    /// Many publications that leave Home's inputs as they were produce no state change (no redraw),
    /// and a burst is compared once. A real change publishes once. Red if the observer publishes per
    /// notification or without comparing.
    @Test func observerPublishesOnlyOnChangeAndCoalesces() {
        let noise = PassthroughSubject<Void, Never>()
        let bump = PassthroughSubject<Void, Never>()
        var pending = 0
        var queued: [@MainActor () -> Void] = []
        let observer = HomeObserver(changes: [noise.eraseToAnyPublisher()], bumps: [bump.eraseToAnyPublisher()],
                                    read: { [self] revision in state(revision, pending: pending) },
                                    schedule: { queued.append($0) })
        var published = 0
        let subscription = observer.$state.dropFirst().sink { _ in published += 1 }
        defer { subscription.cancel() }
        for _ in 0..<50 { noise.send() }
        #expect(queued.count == 1)
        queued.removeFirst()()
        #expect(published == 0 && observer.comparisons == 1)
        pending = 2
        noise.send(); noise.send()
        queued.removeFirst()()
        #expect(published == 1 && observer.state.pending == 2)
        bump.send()
        queued.removeFirst()()
        #expect(published == 2 && observer.state.revision == 1)
    }
}
