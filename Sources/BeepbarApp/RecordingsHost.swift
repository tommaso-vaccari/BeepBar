import AppKit
import BeepbarCore
import BeepbarEngine
import Combine
import Foundation

/// What the Recordings feature reads of the app, and the two things it sends back.
@MainActor protocol RecordingsHostSource: AnyObject {
    var operationDefaults: UserDefaults { get }
    var selectedSite: MoodleSite { get }
    var courses: [RemoteCourseSummary] { get }
    var enabledCourseIDs: Set<Int64> { get }
    var siteInfo: WeBeepSiteInfo? { get }
    var engineHost: EngineHost { get }
    var apiClient: WeBeepAPIClient { get }
    var credentialVault: CredentialVault { get }
    var recordingsOwnerUserID: Int? { get }
#if DEBUG
    var recordingsPlayerForTesting: (@MainActor () -> RecordingPlaying)? { get }
#endif
    var menu: MenuBarPresenter { get }
    var watchSummaries: [RecmanCourseKey: CourseWatchSummary] { get set }
    func showRecordingsCourse(for key: RecmanCourseKey)
}

/// Creates the `RecordingsController` on first use and gives it what it needs of the app. The token
/// stays here and in the app: the player and the pages never see it.
@MainActor final class RecordingsHost {
    private unowned let host: any RecordingsHostSource
    private var storage: RecordingsController?
    private var panelSubscriptions: [AnyCancellable] = []

    init(host: any RecordingsHostSource) {
        self.host = host
    }

    /// The Recordings feature; startup creates it to enforce saved-session expiry.
    var controller: RecordingsController {
        if let storage { return storage }
        let controller = make()
        storage = controller
        return controller
    }

    /// The Recordings controller only if something already created it, for paths that must not
    /// create it just to tell it nothing is happening (the window closing).
    var created: RecordingsController? { storage }

    var forPrivacy: RecordingsController? {
        if let storage { return storage }
        return (host.operationDefaults.bool(forKey: RecordingsController.sessionDeletionPendingKey) || host.operationDefaults.bool(forKey: RecordingsController.studyDeletionPendingKey)) ? controller : nil
    }

#if DEBUG
    var openURLForTesting: (@MainActor (URL) -> Void)?
    var copyForTesting: (@MainActor (URL) -> Void)?
#endif

    private func make() -> RecordingsController {
        var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
        var copy: @MainActor (URL) -> Void = { url in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
        // The player fetches the course picture for Now Playing through `courseImage`, which
        // holds the token; the player never sees it.
        var makePlayer: @MainActor () -> RecordingPlaying = { [weak self] in
            RecordingPlayerController(artworkLoader: { [weak self] url in
                guard let self else { throw CancellationError() }
                return try await self.courseImage(url)
            })
        }
#if DEBUG
        if let player = host.recordingsPlayerForTesting { makePlayer = player }
        if let openURLForTesting { openURL = openURLForTesting }
        if let copyForTesting { copy = copyForTesting }
#endif
        let controller = RecordingsController(
            engine: host.engineHost,
            defaults: host.operationDefaults,
            isAvailable: { [weak self] in self?.host.selectedSite.university == .polimi },
            openURL: openURL,
            copy: copy,
            makePlayer: makePlayer,
            courses: { [weak self] in self?.host.courses ?? [] },
            observesSystem: true
        )
        // Pushed from the main actor (never read from the menu's AppKit callback). Each push is
        // the controller's whole picture, `[:]` included: that one is a reset.
        controller.onWatchSummaryChange = { [weak self] summaries in self?.host.watchSummaries = summaries }
        // Made after the engine already had something (`onRecordingsNeeded`): that first picture was applied in
        // `init`, before the line above. Only when there is one, or it would erase the menu's seed.
        if !controller.watchSummaries.isEmpty { host.watchSummaries = controller.watchSummaries }
        // The panel's Recordings switch and Polimi session (wave 4, issue #347). `@Published`
        // emits before the property changes, so the emitted value is stored, never re-read.
        // Combine delivers on the setter's thread: the controller is `@MainActor`.
        panelSubscriptions = [
            // Not the empty value before the engine's first one: the menu was seeded from the saved lessons.
            controller.$storedManualLessons.drop(while: \.lessons.isEmpty).sink { [weak self] value in
                self?.host.menu.updateManualLessons(value)
            },
            controller.$isEnabled.sink { [weak self] value in self?.host.menu.recordingsEnabled = value },
            controller.$sessionExpiration.sink { [weak self] value in self?.host.menu.polimiExpiration = value },
            controller.$access.sink { [weak self] value in
                self?.host.menu.recordingsNeedsSignIn = if case .needsSignIn = value { true } else { false }
            },
        ]
        // A menu Play that failed with no Recordings page on screen (session lapsed, lecture
        // can't be opened): show that course's page, where the message or "Accedi con Polimi"
        // explains it. Called on the main actor, never for a window Play.
        controller.onMenuPlayNeedsPage = { [weak self] key in self?.host.showRecordingsCourse(for: key) }
#if DEBUG
        if AppPreferences.isUIPreview && ProcessInfo.processInfo.arguments.contains("--watchlist-preview") {
            seedWatchlistPreview(controller)
        }
#endif
        return controller
    }

    /// The bytes of a WeBeep course picture (`RemoteCourseSummary.imageURL`) for the artwork of
    /// the lecture playing in Now Playing (issue #148 follow-up). Runs on the main actor only to
    /// read the client, the account and the token; the request itself is `fetchCourseImage`'s
    /// (bounded, no redirects, image only, token never logged). A picture that arrives after the
    /// account or the site changed is refused: it belongs to the previous identity.
    func courseImage(_ url: URL) async throws -> Data {
        let owner = host
        defer { withExtendedLifetime(owner) {} }
        let client = host.apiClient
        let userID = host.siteInfo?.userID
        try Task.checkCancellation()
        let token = try await host.credentialVault.load(.nonInteractive)
        try Task.checkCancellation()
        guard host.apiClient === client, host.siteInfo?.userID == userID else { throw CancellationError() }
        let data = try await client.fetchCourseImage(url, token: token)
        // The account clause is what `aCoursePictureArrivingAfterAnAccountChangeIsDropped` pins.
        // `host.apiClient === client` is a defensive duplicate for a site change: `selectSite` swaps
        // the client but also clears `host.siteInfo`, so `userID` already differs; it is kept for the
        // case where a future site switch keeps `host.siteInfo` (same user id on two sites).
        guard host.apiClient === client, host.siteInfo?.userID == userID else { throw CancellationError() }
        return data
    }

#if DEBUG
    /// The demo's Watchlist: bookmarks need the lists, which the engine reads after the sign-in. Demo code only,
    /// so it simply waits for them.
    private func seedWatchlistPreview(_ controller: RecordingsController) {
        let engine = host.engineHost
        let hadNoWatchlist = host.operationDefaults.data(forKey: RecordingsController.studyKey(owner: 1)) == nil
        _ = controller.confirmEmail(WatchlistPreviewBrowser.studentEmail)
        controller.signIn()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            engine.submit(.recordings(.refresh(courseIDs: [], force: true)))
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            if hadNoWatchlist {
                for course in self.host.courses {
                    guard let key = RecmanCourseKey(course: course) else { continue }
                    let lessons = WatchlistPreviewBrowser.lessons(for: key)
                    let picked = key.courseCode == WatchlistPreviewBrowser.showcaseCourseCode ? WatchlistPreviewBrowser.showcaseBookmarkedIndices : (course.id == 1_000 || course.id == 1_001 ? [0] : [])
                    for index in picked where lessons.indices.contains(index) {
                        controller.toggleWatchlist(lessons[index], courseName: RecordingsPresentation.courseName(course))
                    }
                }
                controller.selectDestination(.watchlist)
            }
            WatchlistE2EScript.start(controller, courses: self.host.courses, visible: self.host.enabledCourseIDs.intersection(self.host.courses.map(\.id)))
        }
    }
#endif
}
