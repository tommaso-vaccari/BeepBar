import BeepbarCore
import Foundation

// The Moodle pictures of the courses (#810), for a host that must not hold the token: it asks for one, hears
// `.courseImages` and takes the bytes. The Mac keeps its own cache (`CourseArtworkCache`), whose rules these
// are: in memory only, three requests at a time, nothing of an earlier account. A picture is a decoration, so
// one that cannot be loaded is only logged; the host asks again if it wants to.

/// Pictures nobody has taken yet, for `takeCourseImage` to read without the actor.
final class CourseImageBox: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [Int64: Data] = [:]

    func put(_ image: Data, for id: Int64) { lock.withLock { images[id] = image } }
    func take(_ id: Int64) -> Data? { lock.withLock { images.removeValue(forKey: id) } }
    func clear() { lock.withLock { images = [:] } }
}

struct CourseImageRuntime {
    static let maximumLoading = 3
    var waiting: [Int64] = []
    var loading: [Int64: (serial: UInt64, task: Task<Void, Never>)] = [:]
    var serial: UInt64 = 0
}

extension BeepbarEngine {
    /// The picture `.loadCourseImage` brought, once; nil when there is none (yet).
    public nonisolated func takeCourseImage(_ id: Int64) -> Data? { courseImageBox.take(id) }

    func loadCourseImage(_ id: Int64) -> CourseOutcome {
        guard state.account.state == .connected else { return .rejected(.notSignedIn) }
        guard imageURL(of: id) != nil else { return .rejected(.notFound) }
        guard courseImages.loading[id] == nil, !courseImages.waiting.contains(id) else { return CourseOutcome() }
        courseImages.waiting.append(id)
        startCourseImages()
        return CourseOutcome()
    }

    /// The account, the site or the engine goes: what is on its way, and what nobody took, goes with it.
    func forgetCourseImages() {
        courseImages.waiting = []
        for (_, load) in courseImages.loading { load.task.cancel() }
        courseImages.loading = [:]
        courseImageBox.clear()
    }

    private func imageURL(of id: Int64) -> URL? { courseRuntime.list.first { $0.id == id }?.imageURL }

    private func startCourseImages() {
        while courseImages.loading.count < CourseImageRuntime.maximumLoading, !courseImages.waiting.isEmpty {
            let id = courseImages.waiting.removeFirst()
            guard let url = imageURL(of: id) else { continue }
            guard let api = platform.courseAPI?(courseSite), let token = try? platform.credentials.load() else {
                courseImages.waiting = []
                return
            }
            courseImages.serial += 1
            let serial = courseImages.serial
            let clock = platform.clock
            let task = Task { [weak self] in
                let result: Result<Data, any Error>
                do { result = .success(try await Self.fetchCourseImage(url, token: token, from: api, clock: clock)) } catch { result = .failure(error) }
                await self?.finishCourseImage(id, serial: serial, url: url, result)
            }
            courseImages.loading[id] = (serial, task)
        }
    }

    /// The request's own limit is between two chunks; this one is for all of it, as on the Mac.
    private static func fetchCourseImage(_ url: URL, token: String, from api: any CourseListAPI, clock: any EngineClock) async throws -> Data {
        let deadline = clock.now().addingTimeInterval(WeBeepAPIClient.courseImageTimeout)
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await api.fetchCourseImage(url, token: token) }
            group.addTask {
                try await clock.sleep(until: deadline)
                throw WeBeepAPIError.network(.timedOut)
            }
            defer { group.cancelAll() }
            guard let image = try await group.next() else { throw CancellationError() }
            return image
        }
    }

    private func finishCourseImage(_ id: Int64, serial: UInt64, url: URL, _ result: Result<Data, any Error>) {
        // Forgotten meanwhile: it belongs to an earlier account.
        guard !state.isShutDown, courseImages.loading[id]?.serial == serial else { return }
        courseImages.loading[id] = nil
        if let current = imageURL(of: id), current != url {
            // The teacher changed it while the old one was on its way, and the host has already asked for this one.
            courseImages.waiting.append(id)
        } else {
            switch result {
            case .success(let image):
                courseImageBox.put(image, for: id)
                publish([.courseImages], rejection: nil)
            case .failure(let error):
                // Never the error's own text: it can carry the address.
                platform.log.log(.info, "course image not loaded errorType=\(String(reflecting: type(of: error)))")
            }
        }
        startCourseImages()
    }
}
