import BeepbarCore
import Foundation
import os
import Testing
@testable import BeepbarApp

/// The login completion hands Recordings the candidate, in the right order and only for a login
/// that was validated and stored. The local Moodle answers `MoodleRecordingProtocol`.
@MainActor
struct WebBeepLoginSessionHandoverTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-handover-\(UUID().uuidString)", isDirectory: true)
    private let course = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private var store: RecordingsSessionStore {
        let folder = root.appendingPathComponent("support", isDirectory: true)
        return RecordingsSessionStore { folder }
    }

    private func makeController(token: String, browser: FakeRecmanBrowser, site: MoodleSite = .polimi, failSave: Bool = false, defaults sharedDefaults: UserDefaults? = nil) -> WeBeepAuthenticationController {
        let current = OSAllocatedUnfairLock(initialState: token)
        let vault = CredentialVault(read: { _ in current.withLock { $0 } }, write: { new in
            if failSave { throw CredentialStorageError.write }
            current.withLock { $0 = new }
        })
        // A second controller on the same defaults is a relaunch: the stored choice is not touched.
        let defaults = sharedDefaults ?? WeBeepAuthenticationController.throwawayDefaults()
        if sharedDefaults == nil { defaults.set(true, forKey: RecordingsController.enabledKey) }
        return WeBeepAuthenticationController(testRootURL: root.appendingPathComponent("sync"), apiClient: MoodleRecordingProtocol.makeClient(), credentialVault: vault, defaults: defaults, recordingsStore: store, recordingsBrowser: { browser }, site: site)
    }

    private func cookie(_ name: String) -> [HTTPCookie] { [FakeRecmanBrowser.cookie(name)] }

    /// A validated and stored login delivers its Polimi cookies: the engine enters the archive with them and no
    /// sign-in. Mutation: drop the delivery in `completeLogin`.
    @Test func aValidatedLoginHandsOverItsCookies() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let token = MoodleRecordingProtocol.register(courses: [(1, "058167 - ANALISI 2 [2026-27]")], userID: 7)
        let browser = FakeRecmanBrowser()
        browser.listResults[course.courseCode] = .success([])
        let controller = makeController(token: token, browser: browser)
        await controller.completeLoginForTesting(moodleLoginCallback(token: token), polimiCookies: cookie("SSO_LOGIN"))
        controller.recordings.pageAppeared()
        await controller.settleCoursesForTesting()
        for _ in 0..<10_000 where browser.openedWith.isEmpty {
            controller.recordings.refresh([course], selected: course)
            await controller.recordings.engine.settleRecordings()
        }
        #expect(browser.openedWith == [["SSO_LOGIN"]])
        #expect(!browser.calls.contains("signIn"))
    }

    /// A token that WeBeep rejects, or that cannot be stored, hands over nothing: not even the
    /// controller is created for it. Guards a session candidate for a login that did not
    /// succeed. Mutation: deliver before `validateToken`, or before `credentialVault.save`.
    @Test(arguments: ["invalid", "save"]) func aLoginThatFailsHandsOverNothing(mode: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let browser = FakeRecmanBrowser()
        let controller = makeController(token: token, browser: browser, failSave: mode == "save")
        let used = mode == "invalid" ? "not-a-token" : token
        await controller.completeLoginForTesting(moodleLoginCallback(token: used), polimiCookies: cookie("SSO_LOGIN"))
        #expect(controller.authenticationFeedback != nil)
        #expect(controller.recordingsIfCreated == nil)
        #expect(browser.openedWith.isEmpty)
    }

    /// A cancelled login (no callback) hands over nothing either.
    @Test func aCancelledLoginHandsOverNothing() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let controller = makeController(token: token, browser: FakeRecmanBrowser())
        await controller.completeLoginForTesting(URL(string: "moodlemobile://nothing")!, polimiCookies: cookie("SSO_LOGIN"))
        #expect(controller.recordingsIfCreated == nil)
    }

    /// Unipd has no Recordings: its login hands nothing to a controller that is not created.
    /// Mutation: drop the `university == .polimi` check in `completeLogin`.
    @Test func unipdHandsOverNothing() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let controller = makeController(token: token, browser: FakeRecmanBrowser(), site: MoodleSite.unipd[0])
        await controller.completeLoginForTesting(moodleLoginCallback(token: token), polimiCookies: cookie("SSO_LOGIN"))
        #expect(controller.recordingsIfCreated == nil)
    }

    /// The sign-in window closed while its cookies are read: the token has arrived, so the login
    /// completes (with no cookies) instead of ending as cancelled; and "Ricarica" in that moment
    /// is ignored. Mutation: `windowClosed` finishing with `.cancelled` in every phase; `retry()`
    /// without its `.collecting` guard.
    @Test func aWindowClosedWhileTheCookiesAreReadCompletesTheLogin() {
        let results = OSAllocatedUnfairLock<[String]>(initialState: [])
        let window = LoginWindowController(site: .polimi) { result, cookies in
            switch result {
            case .success: results.withLock { $0.append("success \(cookies.count)") }
            case .failure: results.withLock { $0.append("failure") }
            }
        }
        window.beginCollectingForTesting(URL(string: "moodlemobile://token=x")!)
        window.reloadForTesting()
        #expect(window.isCollectingForTesting, "a reload does not undo a finished login")
        window.closeWindowForTesting()
        #expect(results.withLock { $0 } == ["success 0"])
    }

    /// The WeBeep sign-in window edits like a Mac text field: ⌘V pastes a password. The app has
    /// no Edit menu, so the window's web view must be the one that handles the shortcuts itself
    /// (`RecmanSignInWebView.editingAction`, tested in `RecmanWebSessionTests`). What the keys
    /// really do in a live window can't be checked here. Mutation: back to a plain `WKWebView`.
    @Test func theLoginWindowUsesTheWebViewWithEditingShortcuts() {
        let window = LoginWindowController(site: .polimi) { _, _ in }
        #expect(window.webViewHandlesEditingShortcutsForTesting)
    }

    /// The course picture for Now Playing: one that arrives after the account changed is the previous account's.
    @Test(.timeLimit(.minutes(1))) func aCoursePictureArrivingAfterAnAccountChangeIsDropped() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let token = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 7)
        let controller = makeController(token: token, browser: FakeRecmanBrowser())
        await controller.completeLoginForTesting(moodleLoginCallback(token: token))
        let picture = try #require(URL(string: "https://webeep.polimi.it/webservice/pluginfile.php/1/course/overviewfiles/a.png"))
        #expect(try await controller.courseImageForTesting(picture) == Data([1, 2, 3]))

        MoodleRecordingProtocol.holdCourseImages(token: token)
        let fetch = Task { try await controller.courseImageForTesting(picture) }
        defer { fetch.cancel(); MoodleRecordingProtocol.releaseCourseImages(token: token) }
        #expect(await MoodleRecordingProtocol.waitUntilCourseImageHeld(token: token))
        let other = MoodleRecordingProtocol.register(courses: [(1, "Course")], userID: 8)
        await controller.completeLoginForTesting(moodleLoginCallback(token: other))
        MoodleRecordingProtocol.releaseCourseImages(token: token)
        // The identity guard's own refusal: any other failure would pass with the guard removed.
        await #expect(throws: CancellationError.self) { try await fetch.value }
    }
}
