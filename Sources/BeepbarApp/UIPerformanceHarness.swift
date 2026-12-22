#if UI_PERFORMANCE_HARNESS && !DEBUG
#error("The isolated UI harness requires DEBUG injection seams while retaining Release optimization")
#endif
#if DEBUG
import AppKit
import SwiftUI
import QuartzCore
import BeepbarCore
import IOKit.ps
import os

/// Strict, finite workloads: a typo must not silently turn a large-corpus measurement into a
/// smaller one. This constructor is available to tests; the alternate entry point is opt-in.
struct UIFixtureScenario: Equatable {
    static let names = ["launch-cold", "launch-warm", "launch-offline", "courses-100", "courses-500", "reopen-sync", "activity-1000", "activity-15000", "recordings-1000", "recordings-5000", "progress-burst", "memory-cycles", "idle", "profile-session", "motion-session"]
    let name: String
    let report: URL
    var courseCount: Int { name == "courses-500" ? 500 : 100 }
    var activityCount: Int { name == "activity-15000" ? 15_000 : name == "activity-1000" ? 1_000 : 0 }
    var recordingsCount: Int { name == "recordings-5000" ? 5_000 : name == "recordings-1000" ? 1_000 : ["profile-session", "motion-session"].contains(name) ? 300 : 0 }
    /// `profile-session` (scripts/profile-app.py) enables several courses so Home, the sidebar
    /// and course pages have real synced content to build; every other scenario enables one.
    var enabledScopeCount: Int { ["profile-session", "motion-session"].contains(name) ? 8 : 1 }
    var cycles: Int { name == "memory-cycles" ? 10 : ["launch-warm", "reopen-sync"].contains(name) ? 2 : 1 }
    var idleSeconds: Int { name == "idle" ? 1_800 : 0 }
    var page: ShellPage { activityCount > 0 ? .news : recordingsCount > 0 ? .watchlist : .home }
    var requiredContent: UIContentKind { activityCount > 0 ? .expandedActivity : recordingsCount > 0 ? .recordings : .courses }

    init(arguments: [String]) throws {
        guard arguments.count == 4, arguments[0] == "--scenario", Self.names.contains(arguments[1]), arguments[2] == "--report", arguments[3].hasPrefix("/") else {
            throw UIFixtureError.invalidArguments
        }
        name = arguments[1]
        report = URL(fileURLWithPath: arguments[3])
        guard !FileManager.default.fileExists(atPath: report.path) else { throw UIFixtureError.existingReport }
    }
}

enum UIFixtureError: Error { case invalidArguments, existingReport, missingContent, noKeyWindow, unexpectedResponse, missingAccount, screenTooSmall }

/// The window `motion-session` measures on a given screen: the app's default size growing by up to
/// 260 x 140 pt. A screen too small for that keeps at least half the growth, shrinking the window
/// if needed, never below the app's minimum. scripts/check-motion-runs.py holds the same limits.
struct UIFixtureResizePlan: Equatable {
    static let fullGrowth = CGSize(width: 260, height: 140)
    static let minimumGrowth = CGSize(width: 130, height: 70)
    let base: CGSize
    let growth: CGSize

    init(visible: CGSize, window: CGSize, minimum: CGSize) throws {
        func side(_ visible: CGFloat, _ window: CGFloat, _ minimum: CGFloat, _ full: CGFloat, _ least: CGFloat) throws -> (CGFloat, CGFloat) {
            let base = min(window, (visible - least).rounded(.down))
            guard base >= minimum else { throw UIFixtureError.screenTooSmall }
            return (base, min(full, (visible - base).rounded(.down)))
        }
        let width = try side(visible.width, window.width, minimum.width, Self.fullGrowth.width, Self.minimumGrowth.width)
        let height = try side(visible.height, window.height, minimum.height, Self.fullGrowth.height, Self.minimumGrowth.height)
        base = CGSize(width: width.0, height: height.0)
        growth = CGSize(width: width.1, height: height.1)
    }
}

/// A later activation is not the first key event. Keep the first timestamp for this open;
/// a new value is created for each window generation rather than reusing a focus transition.
struct UIFixtureWindowTiming {
    private(set) var keyMilliseconds: Double?
    mutating func becameKey(milliseconds: Double) -> Bool {
        guard keyMilliseconds == nil else { return false }
        keyMilliseconds = milliseconds
        return true
    }
}

/// A fail-closed Moodle: *all* URLSession requests are intercepted, including an unknown URL.
/// Accounts are keyed by synthetic token so parallel isolation tests cannot cross workloads.
final class UIFixtureProtocol: URLProtocol, @unchecked Sendable {
    struct Account: Sendable {
        let courses: [RemoteCourseSummary]
        var offline = false
        var requests = 0
        var holdContents = false
        var heldRequests: [UIFixtureProtocol] = []
        var contentsHeld: AsyncStream<Void>.Continuation?
    }
    static let accounts = OSAllocatedUnfairLock(initialState: [String: Account]())

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UIFixtureProtocol.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private struct Pending: Sendable { var stopped = false; var response: HTTPURLResponse?; var data: Data? }
    private let pending = OSAllocatedUnfairLock(initialState: Pending())

    override func stopLoading() { pending.withLock { $0.stopped = true; $0.data = nil; $0.response = nil } }

    /// Releases exactly the requests owned by this token, after the measured reopen has finished.
    static func releaseContents(token: String) {
        let held = accounts.withLock { values -> [UIFixtureProtocol] in
            let held = values[token]?.heldRequests ?? []
            values[token]?.holdContents = false
            values[token]?.heldRequests = []
            return held
        }
        held.forEach { $0.deliver() }
    }

    private func deliver() {
        let payload = pending.withLock { state -> (HTTPURLResponse, Data)? in
            guard !state.stopped, let response = state.response, let data = state.data else { return nil }
            state.stopped = true; state.response = nil; state.data = nil
            return (response, data)
        }
        // URLProtocol callbacks can synchronously reenter stopLoading; never call them under
        // our non-recursive state lock. A cancelled request is not allowed to resume twice.
        guard let (response, data) = payload else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func startLoading() {
        do {
            let fields = Self.fields(request)
            let account = Self.accounts.withLock { values -> Account? in
                guard let token = fields["wstoken"], values[token] != nil else { return nil }
                values[token]!.requests += 1
                return values[token]
            }
            guard let account else { throw UIFixtureError.missingAccount }
            if account.offline { throw URLError(.notConnectedToInternet) }
            guard request.url?.host == "webeep.polimi.it" else { throw URLError(.unsupportedURL) }
            let body: Any
            switch fields["wsfunction"] {
            case "core_webservice_get_site_info":
                body = ["userid": 7, "siteurl": "https://webeep.polimi.it", "functions": [["name": "core_enrol_get_users_courses"], ["name": "core_course_get_contents"]]]
            case "core_enrol_get_users_courses":
                body = account.courses.map { ["id": $0.id, "shortname": $0.shortName, "fullname": $0.displayName, "visible": 1] as [String: Any] }
            case "core_course_get_contents": body = [] as [Int]
            default: throw URLError(.unsupportedURL)
            }
            let data = try JSONSerialization.data(withJSONObject: body)
            guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { throw UIFixtureError.unexpectedResponse }
            pending.withLock { $0.response = response; $0.data = data }
            let (held, signal) = Self.accounts.withLock { values -> (Bool, AsyncStream<Void>.Continuation?) in
                guard let token = fields["wstoken"], fields["wsfunction"] == "core_course_get_contents", values[token]?.holdContents == true else { return (false, nil) }
                values[token]?.heldRequests.append(self)
                return (true, values[token]?.contentsHeld)
            }
            signal?.yield(())
            if !held { deliver() }
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    private static func fields(_ request: URLRequest) -> [String: String] {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let items = URLComponents(string: "https://fixture.invalid/?" + (String(data: data, encoding: .utf8) ?? ""))?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }
}

/// No WebKit, default browser, pasteboard or SSO. The controller still exercises its real
/// session codec/store and listing state transitions using a synthetic reusable cookie.
@MainActor final class UIFixtureBrowser: RecmanBrowsing {
    var isOpen = false
    var playerLink: URL?
    let count: Int
    /// Serve the design's five lessons (`WatchlistPreviewBrowser`) instead of `count` synthetic
    /// ones: used by the offscreen snapshots only.
    let showcase: Bool
    init(count: Int, showcase: Bool = false) { self.count = count; self.showcase = showcase }
    static var cookie: HTTPCookie { HTTPCookie(properties: [.name: "fixture", .value: "synthetic", .domain: "aunicalogin.polimi.it", .path: "/", .secure: "TRUE"])! }
    func open(cookies: [HTTPCookie]) async { isOpen = true }
    func cookies() async -> [HTTPCookie] { [Self.cookie] }
    func signIn() async throws { throw UIFixtureError.unexpectedResponse }
    func playbackURL(for recording: RecmanRecording) async throws -> URL {
        guard let playerLink else { throw UIFixtureError.unexpectedResponse }
        return playerLink
    }
    /// Refuse stream lookup without Webex; manual lessons may then fall back to the saved link.
    func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream { throw UIFixtureError.unexpectedResponse }
    func close() { isOpen = false }
    func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording] {
        if showcase { return WatchlistPreviewBrowser.showcaseLessons(for: key) }
        return (0..<count).map { index in
            RecmanRecording(id: "fixture-\(index)", courseCode: key.courseCode, academicYear: key.academicYear, title: "Synthetic lecture \(index)", recordedAt: Date(timeIntervalSince1970: 1_791_504_000 - Double(index) * 3_600), kind: "Lecture", duration: "60 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link&transfer_id=fixture-\(index)")!)
        }
    }
}

/// Captures external actions without opening a browser or changing the system pasteboard (#284).
@MainActor final class UIFixtureActions {
    var opened: [URL] = []
    var copied: [URL] = []
}

/// Owns *every* persistent dependency. Destruction removes only this fresh UUID directory and
/// unregisters its token. No production constructor/default store may enter this factory.
@MainActor final class UIFixture {
    let root: URL
    let rootID: UUID
    /// Immutable identity crosses the protocol's Sendable lock closures, never controller state.
    nonisolated let token: String
    let session: URLSession
    let controller: WeBeepAuthenticationController
    let database: SyncDatabase
    let defaults: UserDefaults
    let browser: UIFixtureBrowser
    let actions: UIFixtureActions
    let scenario: UIFixtureScenario

    static func make(_ scenario: UIFixtureScenario, showcase: Bool = false) async throws -> UIFixture {
        let parent = ProcessInfo.processInfo.environment["BEEPBAR_UI_FIXTURE_TEMP_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw UIFixtureError.invalidArguments }
        let root = parent.appending(path: "BeepbarUIFixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let token = "fixture-\(UUID().uuidString)"
        do {
            let courses = (1...scenario.courseCount).map { index in
                RemoteCourseSummary(id: Int64(index), shortName: String(format: "%06d", 58_000 + index), displayName: String(format: "%06d", 58_000 + index) + " - SYNTHETIC COURSE \(index) [2026-27]", isVisible: true, startDate: nil, endDate: nil)
            }
            UIFixtureProtocol.accounts.withLock { $0[token] = .init(courses: courses) }
            let database = try SyncDatabase(url: root.appending(path: "state.sqlite"))
            let rootID = UUID()
            try await database.registerRoot(id: rootID, canonicalPath: root.path)
            for course in courses.prefix(scenario.enabledScopeCount) {
                try await database.upsertScope(SyncScope(rootID: rootID, courseID: course.id, displayName: course.displayName, localFolder: course.id == 1 ? "Synthetic course" : "Synthetic course \(course.id)", enabled: true))
            }
            guard let defaults = UserDefaults(suiteName: root.appending(path: "defaults").path) else { throw UIFixtureError.unexpectedResponse }
            if scenario.name == "motion-session" {
                // The Watchlist is measured with content: synthetic bookmarks, saved before the
                // controller first reads them. Their ids are the fixture browser's.
                defaults.set(try PropertyListEncoder().encode(Self.motionBookmarks(courses: Array(courses.prefix(scenario.enabledScopeCount)))),
                             forKey: RecordingsController.studyKey(owner: 7))
            }
            let session = UIFixtureProtocol.session()
            let browser = UIFixtureBrowser(count: scenario.recordingsCount, showcase: showcase)
            let actions = UIFixtureActions()
            let store = RecordingsSessionStore { root.appending(path: "recordings") }
            let vault = CredentialVault(read: { _ in token }, write: { _ in })
            let controller = WeBeepAuthenticationController(testRootURL: root, database: database, rootID: rootID, apiClient: WeBeepAPIClient(session: session), downloader: RemoteDownloader(session: session), credentialVault: vault, deleteCredential: {}, defaults: defaults, recordingsStore: store, recordingsBrowser: { browser }, recordingsOpenURL: { actions.opened.append($0) }, recordingsCopy: { actions.copied.append($0) })
            // Validate the synthetic account through the injected refresh path; never enter
            // login/sign-out UI, which owns installed-account lifecycle side effects.
            await controller.refreshOnWindowOpen().value
            guard controller.courses.count == scenario.courseCount, controller.recordingsOwnerUserID == 7 else { throw UIFixtureError.missingContent }
            try store.save(RecmanSessionCodec.encode([UIFixtureBrowser.cookie], ownerUserID: 7))
            if scenario.activityCount > 0 {
                let items = (0..<scenario.activityCount).map { SyncedItem(id: "fixture-\($0)", name: "Synthetic slides \($0).pdf", kind: .added) }
                controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 1_791_504_000), added: items.count, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [CourseSyncCount(courseID: 1, courseFolder: "Synthetic course", added: items.count, updated: 0, items: items)])))
            }
            if scenario.name == "motion-session" {
                // News is measured with rows: a synthetic last sync (no file exists).
                let perCourse = courses.prefix(3).map { course in
                    CourseSyncCount(courseID: course.id, courseFolder: "Synthetic course \(course.id)", added: 4, updated: 0,
                                    items: (0..<4).map { SyncedItem(id: "motion-\(course.id)-\($0)", name: "Synthetic slides \(course.id)-\($0).pdf", kind: .added) })
                }
                controller.setSyncStateForTesting(.synced(SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 1_791_504_000), added: 12, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: Array(perCourse))))
            }
            if scenario.name == "launch-offline" {
                UIFixtureProtocol.accounts.withLock { $0[token]?.offline = true }
                // The seeding above confirmed the list, which spares the fetch for five minutes
                // (#277). This scenario measures the offline refresh at a reopen after that
                // freshness ended, so the controller's clock is moved past it.
                let offlineAt = ContinuousClock.now.advanced(by: WeBeepAuthenticationController.courseListOpenFreshness + .seconds(1))
                controller.setCourseListClockForTesting { offlineAt }
            }
            return UIFixture(root: root, rootID: rootID, token: token, session: session, controller: controller, database: database, defaults: defaults, browser: browser, actions: actions, scenario: scenario)
        } catch {
            UIFixtureProtocol.accounts.withLock { $0[token] = nil }
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    static let motionBookmarksPerCourse = 3

    private static func motionBookmarks(courses: [RemoteCourseSummary]) -> RecordingsStudyState {
        var state = RecordingsStudyState()
        for course in courses {
            for index in 0..<motionBookmarksPerCourse {
                let id = "fixture-\(index)"
                let recording = RecmanRecording(id: id, courseCode: course.shortName, academicYear: 2026, title: "Synthetic lecture \(index)", recordedAt: Date(timeIntervalSince1970: 1_791_504_000 - Double(index) * 3_600), kind: "Lecture", duration: "60 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link&transfer_id=\(id)")!)
                state.bookmarks.append(.init(recording: recording, courseName: course.displayName))
            }
        }
        return state
    }

    private init(root: URL, rootID: UUID, token: String, session: URLSession, controller: WeBeepAuthenticationController, database: SyncDatabase, defaults: UserDefaults, browser: UIFixtureBrowser, actions: UIFixtureActions, scenario: UIFixtureScenario) {
        self.root = root; self.rootID = rootID; self.token = token; self.session = session; self.controller = controller; self.database = database; self.defaults = defaults; self.browser = browser; self.actions = actions; self.scenario = scenario
    }

    /// Call after sync is drained and the hosting tree is released, before deleting owned files.
    func dispose() {
        session.invalidateAndCancel()
        browser.close()
        UIFixtureProtocol.accounts.withLock { $0[token] = nil }
        defaults.removePersistentDomain(forName: root.appending(path: "defaults").path)
        try? FileManager.default.removeItem(at: root)
    }
}

/// The `progress-burst` workload: 10,000 events from an off-main producer, fed to the same sink a
/// real sync hands to `SyncCoordinator`, so D08's throttle decides off the main actor exactly as
/// in production (#95, #96). Kept outside the opt-in entry point so the normal test build
/// compiles and runs it: a burst that bypasses the sink, or a seam removed from the controller,
/// fails `UIFixtureTests` instead of only the fixture build.
@MainActor enum UIFixtureProgressBurst {
    nonisolated static let events = 10_000

    /// `total` is the number of events (a multiple of ten); zero runs the same begin and end of a
    /// run with no event in between, which #280's test uses as the baseline of publications.
    /// Returns the burst's sink so a test can prove the run is closed: a late event must die in
    /// the relay, off the main actor.
    @discardableResult
    static func run(_ controller: WeBeepAuthenticationController, events total: Int = events) async -> @Sendable (SyncProgress) async -> Void {
        let operationID = UUID()
        controller.setOperationForTesting(operationID)
        let sink = controller.beginTransferForTesting(operationID, automatic: false)
        let trace = PerformanceTrace.shared.begin("ui.fixtureProgressBurst", category: .ui)
        await Task.detached {
            // Ten bursts of 1,000 separated by a frame, so the throttle sees both back-to-back
            // events and pauses rather than one uninterrupted stream.
            for batch in 0..<10 {
                for index in 0..<(total / 10) {
                    let completed = batch * (total / 10) + index + 1
                    await sink(SyncProgress(completed: completed, total: total, installed: completed, preservedLocal: 0, unchanged: 0, conflicts: 0, failures: 0))
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }.value
        PerformanceTrace.shared.end("ui.fixtureProgressBurst", category: .ui, state: trace)
        // Retire the run as `endOperation` would, so a later cycle starts from a closed stream.
        controller.progressStore.closeCurrentRun()
        controller.setOperationForTesting(nil)
        controller.setSyncStateForTesting(.readyUnchecked)
        return sink
    }
}
#endif

#if UI_PERFORMANCE_HARNESS
import Darwin

/// This entry point never constructs AppDelegate, the real credential store, Sparkle or
/// LaunchAtLoginController. Release optimization stays on; DEBUG enables only existing DI seams.
@main enum UIPerformanceMain {
    @MainActor static func main() {
        do {
            if Array(CommandLine.arguments.dropFirst()) == ["--harness-identity"] {
                print("beepbar-isolated-ui-fixture-v1")
                return
            }
            let scenario = try UIFixtureScenario(arguments: Array(CommandLine.arguments.dropFirst()))
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            let delegate = UIFixtureDelegate(scenario: scenario)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        } catch {
            fputs("UI fixture refused: \(error)\n", stderr)
            exit(64)
        }
    }
}

/// The passive process counters need no polling timer, and distinguish fixture requests from
/// OS work. CPU uses the Mach timebase, not nanoseconds guessed from raw ticks.
struct UIFixtureResources: Codable {
    let footprintBytes: UInt64
    let cpuNanoseconds: Double
    let diskBytesWritten: UInt64
    let logicalBytesWritten: UInt64
    let interruptWakeups: UInt64
    let idleWakeups: UInt64
    static func read() throws -> Self {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard result == 0 else { throw POSIXError(.EIO) }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Self(footprintBytes: info.ri_phys_footprint, cpuNanoseconds: Double(info.ri_user_time + info.ri_system_time) * Double(timebase.numer) / Double(timebase.denom), diskBytesWritten: info.ri_diskio_byteswritten, logicalBytesWritten: info.ri_logical_writes, interruptWakeups: info.ri_interrupt_wkups, idleWakeups: info.ri_pkg_idle_wkups)
    }
}

/// Measures synchronous scroll/layout work and display-link delivery separately. Neither
/// quantity is a compositor presentation timestamp; retain Instruments hitches alongside it.
@MainActor final class UIFixtureScroll: NSObject {
    var scroll: NSScrollView?
    var link: CADisplayLink?
    var continuation: CheckedContinuation<Void, Error>?
    var workMilliseconds: [Double] = []
    var deliveryMilliseconds: [Double] = []
    var previous: CFTimeInterval?
    var tickCount = 0
    var distance: CGFloat = 0
    var constructed = Set<String>()

    func run(in view: NSView, count: Int) async throws {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        guard let scroll = find(view), scroll.documentView != nil else { throw UIFixtureError.missingContent }
        self.scroll = scroll
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        ActivityPageProbes.row = { [weak self] in self?.constructed.insert($0) }
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.finish(error: UIFixtureError.missingContent)
        }
        defer { timeout.cancel(); link.invalidate(); self.link = nil; self.scroll = nil; ActivityPageProbes.row = nil }
        let trace = PerformanceTrace.shared.begin("ui.fixtureActivityScroll", category: .ui)
        defer { PerformanceTrace.shared.end("ui.fixtureActivityScroll", category: .ui, state: trace) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
            link.add(to: .main, forMode: .common)
        }
        guard workMilliseconds.count == 240, deliveryMilliseconds.count == 239, distance > 0,
              constructed.contains("1/file/fixture-\(count - 1)") else { throw UIFixtureError.missingContent }
    }

    /// Deliberate exception to the "AppKit callbacks hop to the main actor" rule: the work to be
    /// measured must run inside the display-link callback, and a hop would move it to a later
    /// turn and change what is timed. Acceptable only because this type exists in the DEBUG
    /// harness build alone and is never on a menu or quit path. Do not copy this into app code.
    @objc private func tick(_ link: CADisplayLink) {
        let start = CACurrentMediaTime()
        if let previous { deliveryMilliseconds.append((start - previous) * 1000) }
        previous = start
        guard let scroll, let document = scroll.documentView else { finish(error: UIFixtureError.missingContent); return }
        let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
        let y: CGFloat
        switch tickCount {
        case 120: y = maximum
        case 121: y = 0
        default: y = min(maximum, scroll.contentView.bounds.origin.y + 48)
        }
        distance += abs(y - scroll.contentView.bounds.origin.y)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        document.layoutSubtreeIfNeeded()
        document.displayIfNeeded()
        workMilliseconds.append((CACurrentMediaTime() - start) * 1000)
        tickCount += 1
        if tickCount == 240 { finish() }
    }

    private func finish(error: Error? = nil) {
        link?.invalidate()
        if let error { continuation?.resume(throwing: error) }
        else { continuation?.resume() }
        continuation = nil
    }
}

struct UIFixtureCycle: Codable {
    let index: Int
    let keyMilliseconds: Double
    let contentMilliseconds: [String: Double]
    let resourcesAfterClose: UIFixtureResources
}

/// What #529 requires to be equal between `motion-session` runs before their numbers are compared.
struct UIFixtureRunConditions: Codable, Equatable {
    let powerSource: String
    let thermalState: Int
    let lowPowerMode: Bool
    let reduceMotion: Bool
    let displayMaximumFramesPerSecond: Int
    /// The display mode's refresh rate; macOS reports 0 for some built-in panels.
    let displayModeRefreshRate: Double
    let displayPixelWidth: Int
    let displayPixelHeight: Int

    @MainActor static func read(for window: NSWindow) throws -> Self {
        guard let screen = window.screen,
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let mode = CGDisplayCopyDisplayMode(display.uint32Value),
              let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let power = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { throw UIFixtureError.missingContent }
        let process = ProcessInfo.processInfo
        return Self(powerSource: power as String, thermalState: process.thermalState.rawValue, lowPowerMode: process.isLowPowerModeEnabled,
                    reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                    displayMaximumFramesPerSecond: screen.maximumFramesPerSecond, displayModeRefreshRate: mode.refreshRate,
                    displayPixelWidth: mode.pixelWidth, displayPixelHeight: mode.pixelHeight)
    }
}

/// Conditions at both ends of one `motion-session` run, and the commit the bundle was built from
/// (`BeepbarSourceSHA`, written into its Info.plist by scripts/profile-app.py; absent otherwise).
struct UIFixtureMotionRun: Codable {
    /// New for every launch: the checker refuses the same run counted twice.
    let runID: UUID
    /// Seconds since 1970 at the start of the measurement.
    let startedAt: Double
    /// Bookmarks the Watchlist had to show.
    let watchlistBookmarks: Int
    /// Rows News had to show.
    let newsRows: Int
    /// How much the resize grew the window: up to 260 x 140 pt, less on a small screen.
    let resizeGrowth: UIFixtureResizeRepetition.Size
    let sourceSHA: String?
    let start: UIFixtureRunConditions
    let end: UIFixtureRunConditions
}

/// One measured resize repetition. It ends when the last scripted step has run (plus a fixed
/// tail), so the distance is fixed and the duration is what is measured. Only a display link that
/// stalls until the safety deadline leaves it incomplete, which the checker rejects.
struct UIFixtureResizeRepetition: Codable {
    struct Size: Codable { let width: Double; let height: Double }
    let completedSteps: Int
    /// First step to the last completed one; the tail is not included.
    let durationMilliseconds: Double
    let baseSize: Size
    let startSize: Size
    let peakSize: Size
    let endSize: Size
    /// The window stayed inside the screen's visible frame at every step.
    let onScreen: Bool
}

struct UIFixtureReport: Encodable {
    let schemaVersion = 1
    let scenario: String
    let valid: Bool
    let error: String?
    let courseCount: Int
    let activityCount: Int
    let recordingsCount: Int
    let fixtureSetupMilliseconds: Double
    let iconConstructionMilliseconds: Double
    let cycles: [UIFixtureCycle]
    let scrollWorkMilliseconds: [Double]?
    let scrollDeliveryMilliseconds: [Double]?
    let motion: [UIMotionMeter.PhaseReport]?
    let motionRun: UIFixtureMotionRun?
    let motionResize: [UIFixtureResizeRepetition]?
    let idleSeconds: Int
    let idleBefore: UIFixtureResources?
    let idleAfter: UIFixtureResources?
    let fixtureRequestsDuringIdle: Int?
    let scheduledChecksDuringIdle = 0
    let lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    let thermalState = ProcessInfo.processInfo.thermalState.rawValue
    let operatingSystem = ProcessInfo.processInfo.operatingSystemVersionString
    let limitations: [String]
}

/// Hosts the actual application shell in the normal makeWindow window. Window callbacks only
/// send immutable timestamp/signal values to the main actor, preserving the AppKit boundary.
@MainActor final class UIFixtureDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let scenario: UIFixtureScenario
    var fixture: UIFixture?
    var window: NSWindow?
    var icon: StatusItemController?
    var router: ShellRouter?
    var openedAt: UInt64 = 0
    var timing = UIFixtureWindowTiming()
    var keyMilliseconds: Double? { timing.keyMilliseconds }
    var contentMilliseconds: [String: Double] = [:]
    var ready: CheckedContinuation<Void, Error>?
    var timedOut = false
    var generation = 0
    var cycles: [UIFixtureCycle] = []
    var scrollMeasurement: UIFixtureScroll?
    var motionMeter: UIMotionMeter?
    var motionRun: UIFixtureMotionRun?
    var motionResize: [UIFixtureResizeRepetition]?
    var setupMilliseconds = 0.0
    var iconMilliseconds = 0.0
    var idleBefore: UIFixtureResources?
    var idleAfter: UIFixtureResources?
    var idleRequests: Int?
    init(scenario: UIFixtureScenario) { self.scenario = scenario }

    nonisolated func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor [weak self] in await self?.run() }
    }

    nonisolated func windowDidBecomeKey(_ notification: Notification) {
        let timestamp = DispatchTime.now().uptimeNanoseconds
        // The notification is not sent across executors; the sender's identity is immutable.
        let identifier = (notification.object as? NSWindow).map(ObjectIdentifier.init)
        Task { @MainActor [weak self] in
            guard let self, let window = self.window, identifier == ObjectIdentifier(window) else { return }
            guard self.timing.becameKey(milliseconds: self.elapsed(since: self.openedAt, until: timestamp)) else { return }
            PerformanceTrace.shared.event("ui.windowKey", category: .ui)
            self.signalReady()
        }
    }

    private func elapsed(since: UInt64, until: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Double { Double(until - since) / 1_000_000 }

    private func signalReady() {
        // profile-session waits for the key window only: the v4 shell no longer reports the
        // `.courses` content marker, and a missing marker must not abort a profile.
        guard keyMilliseconds != nil, ["profile-session", "motion-session"].contains(scenario.name) || contentMilliseconds[scenario.requiredContent.rawValue] != nil else { return }
        ready?.resume(); ready = nil
    }

    private func open(_ fixture: UIFixture) async throws {
        generation += 1
        let generation = generation
        timing = UIFixtureWindowTiming(); contentMilliseconds = [:]; timedOut = false
        let router = ShellRouter(); self.router = router
        if scenario.name == "motion-session" {
            // As BeepbarApp.configureShell does, so a page change also selects the Recordings
            // destination. Kept equal by hand: the app's closure is not reachable from here.
            _ = fixture.controller.recordings
            router.didNavigate = { [weak authentication = fixture.controller] page in
                guard let recordings = authentication?.recordingsIfCreated else { return }
                switch page {
                case .watchlist: recordings.selectDestination(.watchlist)
                case .course(let id): recordings.selectDestination(.course(id))
                default: break
                }
            }
        }
        router.go(scenario.page)
        openedAt = DispatchTime.now().uptimeNanoseconds
        PerformanceTrace.shared.event("ui.fixtureOpen", category: .ui)
        // The immutable fixture is automated: disabling controls prevents a user click/shortcut
        // from launching settings, a real browser, login, folder panels or updater preferences.
        let root = BeepbarShellView(authentication: fixture.controller, recordings: fixture.controller.recordings, router: router)
            .environment(\.uiContentObserver, { [weak self] kind in
                guard let self, self.generation == generation, self.contentMilliseconds[kind.rawValue] == nil else { return }
                self.contentMilliseconds[kind.rawValue] = self.elapsed(since: self.openedAt)
                self.signalReady()
            })
            .disabled(true)
        let window = ConfigurationWindowController.makeWindow(content: root)
        window.delegate = self
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, self.generation == generation else { return }
            self.timedOut = true
            self.ready?.resume(throwing: UIFixtureError.missingContent); self.ready = nil
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if timedOut { continuation.resume(throwing: UIFixtureError.missingContent) }
            else { ready = continuation; signalReady() }
        }
        // The real refresh path still runs against mock Moodle, including the offline failure.
        await fixture.controller.refreshOnWindowOpen().value
        if scenario.name == "launch-offline", fixture.controller.courseLoadError == nil {
            throw UIFixtureError.unexpectedResponse
        }
        try await Task.sleep(for: .milliseconds(300))
    }

    /// The scripted `profile-session` phases. Every phase is a `ui.profile.*` signpost interval
    /// so scripts/profile-trace.py can attribute CPU samples, hangs and hitches to it. Real
    /// sleeps are fine here: this is the DEBUG harness, not a test.
    private func runProfileSession() async throws {
        guard let router else { throw UIFixtureError.missingContent }
        let env = ProcessInfo.processInfo.environment
        let navCycles = env["BEEPBAR_UI_PROFILE_NAV_CYCLES"].flatMap(Int.init) ?? 10
        let idleSeconds = env["BEEPBAR_UI_PROFILE_IDLE_SECONDS"].flatMap(Int.init) ?? 10
        let trace = PerformanceTrace.shared
        func pause(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

        var state = trace.begin("ui.profile.homeSettle", category: .ui)
        try await pause(2_000)
        trace.end("ui.profile.homeSettle", category: .ui, state: state)

        for _ in 0..<navCycles {
            state = trace.begin("ui.profile.navigateCourse", category: .ui)
            router.go(.course(1)); try await pause(500)
            trace.end("ui.profile.navigateCourse", category: .ui, state: state)
            state = trace.begin("ui.profile.navigateHome", category: .ui)
            router.go(.home); try await pause(500)
            trace.end("ui.profile.navigateHome", category: .ui, state: state)
        }

        state = trace.begin("ui.profile.openWatchlist", category: .ui)
        router.go(.watchlist); try await pause(3_000)  // recordings listings arrive here
        trace.end("ui.profile.openWatchlist", category: .ui, state: state)
        state = trace.begin("ui.profile.scrollWatchlist", category: .ui)
        try await scrollLargestList()
        trace.end("ui.profile.scrollWatchlist", category: .ui, state: state)

        state = trace.begin("ui.profile.openNews", category: .ui)
        router.go(.news); try await pause(1_000)
        trace.end("ui.profile.openNews", category: .ui, state: state)
        state = trace.begin("ui.profile.scrollNews", category: .ui)
        try await scrollLargestList()
        trace.end("ui.profile.scrollNews", category: .ui, state: state)

        router.go(.home); try await pause(500)
        state = trace.begin("ui.profile.scrollHome", category: .ui)
        try await scrollLargestList()
        trace.end("ui.profile.scrollHome", category: .ui, state: state)

        if env["BEEPBAR_UI_PROFILE_INTERACTIONS"] == "1" { try await runInteractionPhases(pause: pause) }

        state = trace.begin("ui.profile.idle", category: .ui)
        try await Task.sleep(for: .seconds(idleSeconds))
        trace.end("ui.profile.idle", category: .ui, state: state)
    }

    /// Appearance, Settings, menu-bar panel, search, resize and course-file scrolling phases.
    /// Everything restores the fixture's defaults at the end so the idle phase stays comparable.
    private func runInteractionPhases(pause: (Int) async throws -> Void) async throws {
        guard let router, let fixture, let window else { throw UIFixtureError.missingContent }
        let trace = PerformanceTrace.shared
        func phase(_ name: StaticString, _ body: () async throws -> Void) async throws {
            let state = trace.begin(name, category: .ui)
            try await body()
            trace.end(name, category: .ui, state: state)
        }
        func type(_ text: String) async throws {
            var typed = ""
            for character in text { typed.append(character); router.searchQuery = typed; try await pause(60) }
            try await pause(300)
            router.searchQuery = ""
            try await pause(300)
        }

        router.go(.home); try await pause(500)
        try await phase("ui.profile.searchHome") { try await type("synthetic course 3") }
        router.go(.course(1)); try await pause(500)
        try await phase("ui.profile.searchCourse") { try await type("synthetic course 3") }
        router.go(.home); try await pause(500)

        try await phase("ui.profile.homeLayouts") {
            for layout in [HomeLayout.settimana, .mosaico, .semestre, .colonna] {
                UserDefaults.standard.set(layout.rawValue, forKey: HomeLayout.storageKey); try await pause(700)
            }
        }
        // Optional visual check of the colour transition (never part of a profile): with
        // BEEPBAR_UI_PROFILE_SHOT_DIR set, the window is captured just after, 120 ms after and 800 ms after the change.
        let shotDirectory = ProcessInfo.processInfo.environment["BEEPBAR_UI_PROFILE_SHOT_DIR"]
        func shoot(_ name: String) {
            guard let shotDirectory else { return }
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), "\(shotDirectory)/\(name).png"]
            try? capture.run(); capture.waitUntilExit()
        }
        try await phase("ui.profile.changePalette") {
            for (index, id) in [AppPaletteID.classica, .carta, .nebbia, .nitido, .aurora, .polimi].enumerated() {
                PaletteController.shared.select(id)
                if index == 0 { shoot("palette-0-immediately"); try await pause(120); shoot("palette-1-mid"); try await pause(700); shoot("palette-2-end") }
                else { try await pause(700) }
            }
        }
        try await phase("ui.profile.toggleTheme") {
            for value in ["dark", "light", "dark", "auto"] { SettingsAppearance.select(value); try await pause(700) }
        }

        try await phase("ui.profile.openSettings") {
            SettingsWindowController.shared.show(fixture.controller); try await pause(800)
        }
        try await phase("ui.profile.settingsLookTab") {
            SettingsWindowController.shared.selectTabForPreview(.look); try await pause(800)
        }
        try await phase("ui.profile.settingsPaletteChange") {
            for id in [AppPaletteID.nebbia, .polimi] { PaletteController.shared.select(id); try await pause(700) }
        }
        try await phase("ui.profile.settingsThemeChange") {
            for value in ["dark", "auto"] { SettingsAppearance.select(value); try await pause(700) }
        }
        try await phase("ui.profile.closeSettings") {
            SettingsWindowController.shared.close(); try await pause(500)
        }

        try await phase("ui.profile.menuPanel") {
            let panel = MenuPanelController(authentication: fixture.controller)
            panel.show(); try await pause(1_300)
            panel.close(); try await pause(500)
        }

        try await phase("ui.profile.resizeWindow") {
            let original = window.frame
            for step in 0...40 {
                let delta = CGFloat(step <= 20 ? step : 40 - step) * 12
                window.setFrame(NSRect(x: original.minX, y: original.minY, width: original.width + delta, height: original.height), display: true)
                try await pause(16)
            }
            window.setFrame(original, display: true); try await pause(300)
        }

        try await phase("ui.profile.switchCourse") {
            for _ in 0..<8 {
                router.go(.course(1)); try await pause(400)
                router.go(.course(2)); try await pause(400)
            }
        }
        try await phase("ui.profile.revisitPages") {
            for _ in 0..<4 {
                router.go(.watchlist); try await pause(400)
                router.go(.news); try await pause(400)
                router.go(.home); try await pause(400)
            }
        }

        // A course with 400 real files in nested folders (sparse, so they cost no disk): the listing
        // is read from disk exactly as in the app.
        try seedCourseFiles(fixture)
        router.go(.course(1)); try await pause(2_500)
        try await phase("ui.profile.scrollCourseFiles") { try await scrollLargestList(rightmost: true) }
        router.go(.home); try await pause(500)
    }

    private func seedCourseFiles(_ fixture: UIFixture) throws {
        let manager = FileManager.default
        let base = fixture.root.appending(path: "Synthetic course", directoryHint: .isDirectory)
        let folders = ["Slide/Lezione 1", "Slide/Lezione 2", "Esercitazioni/Settimana 1", "Esercitazioni/Settimana 2", "Problem set", "Laboratorio/Dataset", "Esami/2024", ""]
        let extensions = ["pdf", "pptx", "docx", "zip", "png", "mp4", "txt", "xlsx"]
        for index in 0..<400 {
            let folder = folders[index % folders.count]
            let directory = folder.isEmpty ? base : base.appending(path: folder, directoryHint: .isDirectory)
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = "L\(index) - Synthetic material with a rather long descriptive file name number \(index).\(extensions[index % extensions.count])"
            let url = directory.appending(path: name)
            manager.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(1_000 + (index * 7_919) % 90_000_000))
            try handle.close()
            try manager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -Double(index) * 53_000)], ofItemAtPath: url.path)
        }
    }

    /// The scripted `motion-session` phases: each animation the app plays, measured per frame by
    /// `UIMotionMeter` and wrapped in a `ui.motion.*` signpost so Instruments' Hitches line up with it.
    /// Cycles: BEEPBAR_UI_MOTION_CYCLES (default 8). Real sleeps are fine: this is the DEBUG harness.
    private func runMotionSession() async throws {
        guard let router, let window, let view = window.contentView, let screen = window.screen,
              let recordings = fixture?.controller.recordings else { throw UIFixtureError.missingContent }
        let cycles = ProcessInfo.processInfo.environment["BEEPBAR_UI_MOTION_CYCLES"].flatMap(Int.init) ?? 8
        let trace = PerformanceTrace.shared
        let meter = UIMotionMeter(); motionMeter = meter
        // Idle frames dilute the percentiles, so each repetition is metered for the animation's
        // declared length plus this tail.
        let tailMilliseconds = 100
        // Before anything is measured: the size every phase runs at, placed so that the largest
        // size the resize reaches (it grows right and down) stays on screen.
        let visible = screen.visibleFrame
        let plan = try UIFixtureResizePlan(visible: visible.size, window: window.frame.size, minimum: ConfigurationWindowController.contentMinSize)
        let grow = plan.growth
        window.setFrame(NSRect(x: visible.midX - (plan.base.width + grow.width) / 2,
                               y: visible.midY - (plan.base.height - grow.height) / 2,
                               width: plan.base.width, height: plan.base.height), display: true)
        func pause(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
        /// One measured repetition: signpost interval + frame meter.
        /// Signpost names must be literals; the report's phase name is the part after `ui.motion.`.
        func phase(_ signpost: StaticString, active: Int, action: () -> Void, step: (() -> Void)? = nil,
                   settle: (() async throws -> Void)? = nil) async throws {
            let name = String("\(signpost)".dropFirst("ui.motion.".count))
            let state = trace.begin(signpost, category: .ui)
            defer { trace.end(signpost, category: .ui, state: state) }
            try await meter.measure(name, activeMilliseconds: Double(active), in: view, action: action, step: step,
                                    settle: settle ?? { try await pause(active + tailMilliseconds) })
        }
        try await pause(2_000)  // Home settles, first sync/listing work drains
        let startedAt = Date().timeIntervalSince1970
        let startConditions = try UIFixtureRunConditions.read(for: window)
        // Declared lengths, delay included (scripts/check-motion-runs.py holds the same table):
        // Home: card histogram wipe, 0.405 + 0.6 s; course page: lesson rows, 0.18 + 5 x 0.035 +
        // 0.34 s; Watchlist and News: the sixth staggered row, 0.11 + 5 x 0.035 + 0.34 s.
        let transitions: [(StaticString, ShellPage, Int)] = [("ui.motion.navigate.course", .course(1), 700), ("ui.motion.navigate.home", .home, 1_010), ("ui.motion.navigate.watchlist", .watchlist, 630), ("ui.motion.navigate.home2", .home, 1_010), ("ui.motion.navigate.news", .news, 630), ("ui.motion.navigate.home3", .home, 1_010)]
        for _ in 0..<cycles {
            for (name, page, active) in transitions { try await phase(name, active: active) { router.go(page) } }
        }
        // The sidebar button and ⌃⌘S path: `ShellRouter.toggleSidebar`. NavigationSplitView
        // declares no length; 500 ms is the window it is given.
        for _ in 0..<cycles {
            try await phase("ui.motion.sidebar.hide", active: 500) { router.toggleSidebar() }
            try await phase("ui.motion.sidebar.show", active: 500) { router.toggleSidebar() }
        }
        // ⌘/ sheet over the scrim: `OverlayKind.keys`, 0.34 s in and 0.22 s out.
        for _ in 0..<cycles {
            try await phase("ui.motion.overlay.open", active: 340) { router.showsShortcuts = true }
            try await phase("ui.motion.overlay.close", active: 220) { router.showsShortcuts = false }
        }
        // Live resize: 90 frame-locked steps out and 90 back, driven from the display link itself.
        // A repetition is metered until step 180 plus the tail.
        let resizeDeadlineSeconds = 15  // only a stalled display link gets here
        let base = window.frame
        func size(_ value: CGSize) -> UIFixtureResizeRepetition.Size { .init(width: value.width, height: value.height) }
        var repetitions: [UIFixtureResizeRepetition] = []
        for _ in 0..<max(1, cycles / 2) {
            let start = window.frame.size
            var peak = start
            var completed = 0
            var began = 0.0, ended = 0.0
            var onScreen = visible.insetBy(dx: -0.5, dy: -0.5).contains(window.frame)
            let (stepsDone, signal) = AsyncStream<Void>.makeStream()
            let step = {
                guard completed < 180 else { return }
                if completed == 0 { began = CACurrentMediaTime() }
                let t = completed < 90 ? Double(completed + 1) / 90 : Double(180 - completed) / 90
                window.setFrame(NSRect(x: base.minX, y: base.maxY - base.height - grow.height * t, width: base.width + grow.width * t, height: base.height + grow.height * t), display: true)
                completed += 1
                ended = CACurrentMediaTime()
                peak = CGSize(width: max(peak.width, window.frame.width), height: max(peak.height, window.frame.height))
                onScreen = onScreen && visible.insetBy(dx: -0.5, dy: -0.5).contains(window.frame)
                if completed == 180 { signal.finish() }
            }
            try await phase("ui.motion.resize", active: 0, action: step, step: step) {
                let deadline = Task {
                    try? await Task.sleep(for: .seconds(resizeDeadlineSeconds))
                    signal.finish()
                }
                defer { deadline.cancel() }
                for await _ in stepsDone {}
                try await pause(tailMilliseconds)
            }
            repetitions.append(.init(completedSteps: completed, durationMilliseconds: (ended - began) * 1000, baseSize: size(base.size), startSize: size(start), peakSize: size(peak), endSize: size(window.frame.size), onScreen: onScreen))
        }
        motionResize = repetitions
        motionRun = UIFixtureMotionRun(runID: UUID(), startedAt: startedAt, watchlistBookmarks: recordings.study.bookmarks.count,
                                       newsRows: NewsModel.materials(summary: fixture?.controller.lastSyncSummary, courseNames: [:], platform: "WeBeep").count,
                                       resizeGrowth: size(grow),
                                       sourceSHA: Bundle.main.object(forInfoDictionaryKey: "BeepbarSourceSHA") as? String,
                                       start: startConditions, end: try UIFixtureRunConditions.read(for: window))
        window.setFrame(base, display: true)
        try await pause(500)
    }

    /// Scrolls the tallest scroll view of the window down and back, 240 steps one frame apart
    /// (the `UIFixtureScroll` pattern without its Activity-only probes). A page with nothing
    /// to scroll is a valid no-op: the phase interval then shows its idle cost.
    private func scrollLargestList(rightmost: Bool = false) async throws {
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            let own = (view as? NSScrollView).map { [$0] } ?? []
            return own + view.subviews.flatMap(scrollViews)
        }
        guard let content = window?.contentView else { throw UIFixtureError.missingContent }
        // `rightmost` picks the pane at the right edge (the materials pane of a course page) among
        // the views that actually scroll, instead of the tallest one (the lessons list).
        let candidates = scrollViews(content)
        let pick: NSScrollView? = rightmost
            ? candidates.filter { ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height }
                .max(by: { $0.convert($0.bounds, to: nil).midX < $1.convert($1.bounds, to: nil).midX })
            : candidates.max(by: { ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0) })
        guard let scroll = pick,
              let document = scroll.documentView else { return }
        let maximum = max(0, document.bounds.height - scroll.contentView.bounds.height)
        for step in 0..<240 {
            let y: CGFloat = step < 120 ? min(maximum, scroll.contentView.bounds.origin.y + 48) : max(0, scroll.contentView.bounds.origin.y - 48)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    private func close() async throws {
        window?.delegate = nil
        window?.close(); window = nil; router = nil
        fixture?.controller.recordingsIfCreated?.windowClosed()
        // A fixed, documented settling window gives AppKit/autorelease/SwiftUI release work time.
        try await Task.sleep(for: .seconds(3))
    }

    private func run() async {
        var failure: Error?
        do {
            let setupStart = DispatchTime.now().uptimeNanoseconds
            let fixture = try await UIFixture.make(scenario); self.fixture = fixture
            setupMilliseconds = elapsed(since: setupStart)
            let iconStart = DispatchTime.now().uptimeNanoseconds
            icon = StatusItemController(authentication: fixture.controller)
            iconMilliseconds = elapsed(since: iconStart)
            for index in 1...scenario.cycles {
                if scenario.name == "memory-cycles" || (scenario.name == "reopen-sync" && index == 1) {
                    UIFixtureProtocol.accounts.withLock { $0[fixture.token]?.holdContents = true }
                    fixture.controller.synchronizeNow()
                    guard fixture.controller.isSyncActive else { throw UIFixtureError.unexpectedResponse }
                }
                let launchTrace = PerformanceTrace.shared.begin("ui.profile.launchHome", category: .ui)
                try await open(fixture)
                PerformanceTrace.shared.end("ui.profile.launchHome", category: .ui, state: launchTrace)
                if scenario.name == "profile-session" { try await runProfileSession() }
                if scenario.name == "motion-session" { try await runMotionSession() }
                if scenario.activityCount > 0, ProcessInfo.processInfo.environment["BEEPBAR_UI_SCROLL_ALL"] == "1", let view = window?.contentView {
                    let measurement = UIFixtureScroll()
                    scrollMeasurement = measurement
                    try await measurement.run(in: view, count: scenario.activityCount)
                }
                if scenario.name == "reopen-sync" {
                    guard fixture.controller.isSyncActive else { throw UIFixtureError.unexpectedResponse }
                }
                if scenario.name == "progress-burst" {
                    await UIFixtureProgressBurst.run(fixture.controller)
                }
                if scenario.name != "reopen-sync" || index == scenario.cycles {
                    UIFixtureProtocol.releaseContents(token: fixture.token)
                    await fixture.controller.waitForSyncForTesting()
                }
                let key = keyMilliseconds!; let content = contentMilliseconds
                try await close()
                cycles.append(UIFixtureCycle(index: index, keyMilliseconds: key, contentMilliseconds: content, resourcesAfterClose: try UIFixtureResources.read()))
            }
            if scenario.idleSeconds > 0 {
                let requestsBefore = UIFixtureProtocol.accounts.withLock { $0[fixture.token]?.requests ?? 0 }
                idleBefore = try UIFixtureResources.read()
                // No sampling/polling timer: only the one end-of-window deadline is armed.
                try await Task.sleep(for: .seconds(scenario.idleSeconds))
                idleAfter = try UIFixtureResources.read()
                idleRequests = UIFixtureProtocol.accounts.withLock { ($0[fixture.token]?.requests ?? 0) - requestsBefore }
            }
        } catch { failure = error }
        let report = UIFixtureReport(scenario: scenario.name, valid: failure == nil && cycles.count == scenario.cycles, error: failure.map { String(describing: $0) }, courseCount: scenario.courseCount, activityCount: scenario.activityCount, recordingsCount: scenario.recordingsCount, fixtureSetupMilliseconds: setupMilliseconds, iconConstructionMilliseconds: iconMilliseconds, cycles: cycles, scrollWorkMilliseconds: scrollMeasurement?.workMilliseconds, scrollDeliveryMilliseconds: scrollMeasurement?.deliveryMilliseconds, motion: motionMeter?.reports(), motionRun: motionRun, motionResize: motionResize, idleSeconds: scenario.idleSeconds, idleBefore: idleBefore, idleAfter: idleAfter, fixtureRequestsDuringIdle: idleRequests, limitations: [
            "Synthetic controller DI startup; production credential/bootstrap/migration and process-loader latency are not measured.",
            "Content is SwiftUI onAppear of populated data; not compositor presentation. Key window latency is separate.",
            "Fixtures seed known courses online before offline refresh; this does not prove persisted course restoration at offline app launch (D10).",
            "Activity expands via a fixture-only state seam; manual scrolling and actions require a separate isolated interactive verification.",
            "Controls are disabled to forbid interactive external side effects; fixture status item has no menu.",
            "Progress stressor uses an off-main producer and the current sync publication path; deterministic producer ingress counts remain D08.",
            "Real scheduler, notifications, login-at-launch and Sparkle are absent. Idle measures the isolated closed-window baseline, not due production checks.",
            "Five samples produce a maximum labeled p95; no reliable tail claim. Main-thread occupancy requires a Time Profiler trace."
        ])
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: scenario.report, options: .withoutOverwriting)
        } catch { failure = error; fputs("Cannot write UI report: \(error)\n", stderr) }
        window?.delegate = nil; window?.close(); window = nil
        if let fixture {
            UIFixtureProtocol.releaseContents(token: fixture.token)
            _ = fixture.controller.prepareForTermination()
            await fixture.controller.waitForSyncForTesting()
            fixture.dispose()
        }
        fixture = nil
        if let failure { fputs("UI fixture failed: \(failure)\n", stderr); exit(1) }
        NSApp.terminate(nil)
    }
}
#endif
