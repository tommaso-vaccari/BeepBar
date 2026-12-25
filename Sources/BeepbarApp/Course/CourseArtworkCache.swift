import AppKit
import SwiftUI
import BeepbarCore

/// Memory-only artwork shared by window and panel. Identity changes synchronously blank every
/// observed slot before cancelling work, so even an already-hosted view cannot show old artwork.
@MainActor final class CourseArtworkCache {
    struct Scope: Equatable { let site: String; let account: Int? }
    final class Slot: ObservableObject {
        @Published var revision = 0
        fileprivate var url: URL?
        fileprivate var attempted = false
        fileprivate let key = UUID().uuidString
    }
    private var scope: Scope?
    private var generation = UUID()
    private var slots: [Int64: Slot] = [:]
    private var queue: [Slot] = []
    private var workers: [UUID: Task<Void, Never>] = [:]
    private let images = NSCache<NSString, NSImage>()
    private var loader: RecordingArtwork.Loader?
    private struct Inputs: Equatable {
        let scope: Scope
        let courses: [RemoteCourseSummary]
        let enabled: Set<Int64>
    }
    private var inputs: Inputs?

    init() { images.totalCostLimit = 48 * 1024 * 1024 }

    /// Called only when enrollment/identity inputs change, never by opening the menu panel.
    func configure(scope: Scope, courses: [RemoteCourseSummary], enabled: Set<Int64>, loader: @escaping RecordingArtwork.Loader) {
        let next = Inputs(scope: scope, courses: courses, enabled: enabled)
        guard inputs != next else { return }
        if self.scope != scope {
            reset()
            self.scope = scope
        }
        inputs = next
        self.loader = loader
        guard scope.account != nil else { return }
        for course in courses where enabled.contains(course.id) {
            let slot = slot(for: course.id)
            if slot.url != course.imageURL {
                images.removeObject(forKey: slot.key as NSString)
                queue.removeAll { $0 === slot }
                slot.url = course.imageURL
                slot.attempted = false
                slot.revision &+= 1
            }
            if slot.url != nil, !slot.attempted {
                slot.attempted = true
                queue.append(slot)
            }
        }
        drain()
    }

    /// Keeps cancelled workers counted until they finish: switching accounts cannot exceed the
    /// three-request bound while the old URLSession tasks are winding down.
    func reset() {
        generation = UUID()
        queue.removeAll()
        images.removeAllObjects()
        // Keep slot identities: equatable sidebar rows may still host their observers when the
        // next account has an identical course id/name. Clear all account data in those slots.
        for slot in slots.values { slot.url = nil; slot.attempted = false; slot.revision &+= 1 }
        for worker in workers.values { worker.cancel() }
        inputs = nil
        scope = nil
        loader = nil
    }

    func slot(for courseID: Int64) -> Slot {
        if let slot = slots[courseID] { return slot }
        let slot = Slot()
        slots[courseID] = slot
        return slot
    }

    func image(in slot: Slot) -> Image? {
        _ = slot.revision
        return images.object(forKey: slot.key as NSString).map { Image(nsImage: $0) }
    }

#if DEBUG
    /// Harness only (`--artwork`): shows `image` for a course without any network or account.
    func installPreviewImage(_ image: NSImage, for courseID: Int64) {
        let slot = slot(for: courseID)
        images.setObject(image, forKey: slot.key as NSString)
        slot.revision &+= 1
    }
#endif

    private func drain() {
        guard let loader else { return }
        while workers.count < 3, !queue.isEmpty {
            let slot = queue.removeFirst()
            guard let url = slot.url else { continue }
            let epoch = generation
            let id = UUID()
            workers[id] = Task { [weak self] in
                // RecordingArtwork already bounds bytes/time/source pixels and decodes a 512 px
                // thumbnail off the main actor. Reuse its policy rather than decoding in body.
                let result = try? await RecordingArtwork.load(url, loader: loader)
                guard let self else { return }
                if !Task.isCancelled, self.generation == epoch, slot.url == url, let result {
                    let cg = result.image
                    let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    self.images.setObject(image, forKey: slot.key as NSString, cost: cg.bytesPerRow * cg.height)
                    slot.revision &+= 1
                }
                self.workers[id] = nil
                self.drain()
            }
        }
    }
}

private struct CourseArtworkCacheKey: EnvironmentKey {
    static let defaultValue: CourseArtworkCache? = nil
}
extension EnvironmentValues {
    var courseArtworkCache: CourseArtworkCache? {
        get { self[CourseArtworkCacheKey.self] }
        set { self[CourseArtworkCacheKey.self] = newValue }
    }
}

/// Only this tiny child observes image completion; a photo never invalidates the course list.
struct CourseArtwork: View {
    let cache: CourseArtworkCache
    @ObservedObject var slot: CourseArtworkCache.Slot
    var body: some View {
        GeometryReader { proxy in
            if let image = cache.image(in: slot) {
                image.resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
            }
        }
        .accessibilityHidden(true)
        // Decorative, and it must never take a click. `.clipped()` and the cover's `clipShape` clip
        // only what is drawn: a picture whose shape differs from the cover's (a tall one scaled to
        // fill) keeps hit-testing outside it, up over the title bar's Organize, sync and search
        // controls, and being later in the page's stack it won every click there.
        .allowsHitTesting(false)
    }
}
