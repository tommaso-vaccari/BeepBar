import AppKit
import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// A wait that lasts until the test releases it, and records how long it was asked to be: the
/// browser's grace period without a clock (AGENTS.md: no real waits in tests).
final class GraceSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [TimeInterval] = []
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    var requests: [TimeInterval] { lock.withLock { asked } }

    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock { asked.append(seconds); waiters[id] = continuation }
                if Task.isCancelled { cancel(id) }
            }
        } onCancel: { cancel(id) }
    }

    private func cancel(_ id: UUID) {
        lock.withLock { waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
    }

    func release() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        all.forEach { $0.resume() }
    }
}

@MainActor final class SiteBox { var id: String? = "polimi" }

/// The persisted listing cache in the controller (stale-while-revalidate) and the browser's grace
/// period, against a scripted browser and a throwaway folder. Waits are cooperative yields on a
/// condition, never the clock.
@MainActor
struct RecordingsListingCacheControllerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-listing-cache-\(UUID().uuidString)", isDirectory: true)
    private let defaults = MemoryCountingDefaults.isolated()
    private let browser = FakeRecmanBrowser()
    private let world = RecordingsWorld()
    private let site = SiteBox()
    private let sleeper = GraceSleeper()
    private let course = RecmanCourseKey(courseCode: "058167", academicYear: 2026)!
    private let other = RecmanCourseKey(courseCode: "052499", academicYear: 2026)!
    private var cacheFile: URL { folder.appendingPathComponent(RecordingsListingCache.fileName) }

    private func makeController() -> RecordingsController {
        let world = world
        let browser = browser
        let folder = folder
        let site = site
        let sleeper = sleeper
        return RecordingsController(
            makeBrowser: { world.browsersMade += 1; return browser },
            store: RecordingsSessionStore { folder },
            defaults: defaults,
            makeSeenHistory: { namespace in
                let history = RecordingsSeenHistory(store: RecordingsSeenStore(directory: { folder }, namespace: namespace))
                world.historyActors.append(history)
                return history
            },
            ownerUserID: { world.owner },
            isAvailable: { world.polimi },
            openURL: { world.opened.append($0) },
            copy: { world.copied.append($0) },
            now: { MainActor.assumeIsolated { world.now } },
            makePlayer: { world.playersMade += 1; return world.player },
            courses: { world.courses },
            siteID: { site.id },
            browserGraceSleep: { try await sleeper.sleep($0) }
        )
    }

    /// Feature on and a saved Polimi session of account 42, as a normal relaunch finds it.
    private func launched() throws -> RecordingsController {
        defaults.set(true, forKey: RecordingsController.enabledKey)
        try RecordingsSessionStore { folder }.save(RecmanSessionCodec.encode([FakeRecmanBrowser.cookie("SSO_LOGIN", value: "saved")], ownerUserID: 42, now: world.now))
        defaults.resetWrites()
        return makeController()
    }

    private func recording(_ id: String, _ key: RecmanCourseKey) -> RecmanRecording {
        RecmanRecording(id: id, courseCode: key.courseCode, academicYear: key.academicYear, title: "Lezione \(id)", recordedAt: world.now.addingTimeInterval(-86_400), kind: "Lezione", duration: "90 min", size: nil, previewURL: URL(string: "https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=1&transfer_id=\(id)")!)
    }

    private func list(_ ids: [String], for key: RecmanCourseKey) {
        browser.listResults[key.courseCode] = .success(ids.map { recording($0, key) })
    }

    /// What an earlier launch left on disk, written through the real cache.
    private func seedCache(_ ids: [String], for key: RecmanCourseKey, owner: Int = 42, site: String = "polimi") async {
        let cache = RecordingsListingCache(storage: RecordingsListingCache.fileStorage(directory: { folder }))
        cache.store(ids.map { recording($0, key) }, for: key, updatedAt: world.now, owner: owner, site: site, epoch: cache.epoch)
        await cache.settle()
    }

    private func settle(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        // Yields alone are not enough: the controller's saved-session read runs on a background
        // executor, and on a loaded runner a pure yield loop is spent before the read returns
        // (CI run 49767883240). The 1 ms sleep gives that work wall-clock time, as the sibling
        // `RecordingsControllerTests.settle` does.
        for _ in 0..<15_000 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("never happened: \(comment)", sourceLocation: sourceLocation)
    }

    private func ids(_ controller: RecordingsController, _ key: RecmanCourseKey? = nil) -> [String]? {
        controller.listing(for: key ?? course)?.recordings?.map(\.id)
    }

    private func cleanUp() {
        let actors = world.historyActors
        actors.forEach { $0.invalidate() }
        let folder = folder
        Task {
            for history in actors { try? await history.invalidateAndDelete() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Cache

    /// A listing the archive gave is on disk for the next launch, where it shows at once, marked
    /// cached and not fresh, while the archive is asked again; the archive's answer replaces it.
    /// Mutations: drop the `store` call in `record` (second launch shows nothing); drop the
    /// `isCached` test in `needsLoad` (the second launch, within `freshness`, never asks).
    @Test func aListingIsCachedAndShownBeforeTheArchiveAnswers() async throws {
        defer { cleanUp() }
        let first = try launched()
        list(["a", "b"], for: course)
        first.pageAppeared()
        first.refresh([course], selected: course)
        await settle("first launch listed") { ids(first) == ["a", "b"] && first.listing(for: course)?.isLoading == false }
        #expect(first.listing(for: course)?.isCached == false)
        await first.settleListingCache()
        #expect(FileManager.default.fileExists(atPath: cacheFile.path))
        first.windowClosed()

        // Relaunch: the archive is held, so only the disk can answer.
        let gate = FakeRecmanBrowser.Gate()
        browser.listGates[course.courseCode] = gate
        list(["a", "b", "c"], for: course)
        let second = makeController()
        second.pageAppeared()
        second.refresh([course], selected: course)
        await settle("cached list shown") { ids(second) == ["a", "b"] }
        await settle("archive asked despite a list younger than freshness") { gate.isWaiting }
        let cached = try #require(second.listing(for: course))
        #expect(cached.isCached)
        #expect(cached.isLoading, "the archive is being asked again")
        #expect(cached.seenIDs == nil, "no seen state or progress comes from disk")
        #expect(second.newCount(for: course) == 0)

        gate.release()
        await settle("archive's list replaces the cached one") { ids(second) == ["a", "b", "c"] && second.listing(for: course)?.isCached == false }
        #expect(second.listing(for: course)?.isLoading == false)
        #expect(second.listing(for: course)?.seenIDs != nil)
        second.windowClosed()
    }

    /// Polimi not answering keeps the cached list on screen with the usual problem, as an
    /// in-memory list always did. Mutation: drop the list when the refresh fails.
    @Test func aFailedRefreshKeepsTheCachedList() async throws {
        defer { cleanUp() }
        await seedCache(["a"], for: course)
        browser.listResults[course.courseCode] = .failure(RecmanBrowserError.unavailable)
        let controller = try launched()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("failure shown") { controller.listing(for: course)?.problem == .unavailable }
        #expect(ids(controller) == ["a"])
        #expect(controller.listing(for: course)?.isCached == true)
        controller.windowClosed()
    }

    /// Never another account's or site's list, and its file does not survive being found.
    /// Mutations: drop the owner or the site comparison in `RecordingsListingCache.read`.
    @Test func anotherAccountOrSiteNeverSeesTheCache() async throws {
        defer { cleanUp() }
        await seedCache(["secret"], for: course, owner: 7)
        let differentAccount = try launched()   // account 42
        differentAccount.pageAppeared()
        differentAccount.refresh([course], selected: course)
        await settle("foreign file removed") { !FileManager.default.fileExists(atPath: cacheFile.path) }
        #expect(ids(differentAccount) == nil || ids(differentAccount) != ["secret"])
        differentAccount.windowClosed()

        await seedCache(["secret"], for: course, owner: 42, site: "another-site")
        let differentSite = makeController()
        differentSite.pageAppeared()
        differentSite.refresh([course], selected: course)
        await settle("other site's file removed") { !FileManager.default.fileExists(atPath: cacheFile.path) }
        #expect(ids(differentSite) != ["secret"])
        differentSite.windowClosed()
    }

    /// No known site or account: the disk isn't touched, and nothing is shown.
    @Test func withoutAnIdentityNothingIsReadOrShown() async throws {
        defer { cleanUp() }
        await seedCache(["a"], for: course)
        site.id = nil
        let noSite = try launched()
        noSite.pageAppeared()
        noSite.refresh([course], selected: course)
        await noSite.settleListingCache()
        #expect(ids(noSite) == nil || noSite.listing(for: course)?.isCached != true)
        #expect(FileManager.default.fileExists(atPath: cacheFile.path), "not read, not deleted")
        noSite.windowClosed()

        site.id = "polimi"
        world.owner = nil
        let noAccount = makeController()
        noAccount.pageAppeared()
        await noAccount.settleListingCache()
        #expect(noAccount.listing(for: course) == nil)
        // The account becomes known while the page is open: the cache is read then.
        world.owner = 42
        noAccount.webBeepAccountChanged(to: 42)
        await settle("cache shown once the account is known") { noAccount.listing(for: course)?.isCached == true }
        noAccount.windowClosed()
    }

    /// A read that was already on its way when the account changed is dropped.
    /// Mutation: drop the owner comparison after the `await` in `loadCachedListings`.
    @Test func aReadFinishingAfterAnAccountChangeIsDropped() async throws {
        defer { cleanUp() }
        await seedCache(["a"], for: course)
        world.owner = 42
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        controller.pageAppeared()          // starts the read for 42
        world.owner = 43
        controller.webBeepAccountChanged(to: 43)
        await controller.settleListingCache()
        for _ in 0..<2_000 { await Task.yield() }
        #expect(controller.listing(for: course)?.isCached != true)
        controller.windowClosed()
    }

    /// Turn-off, sign-out and a university change (all `turnOff`), an account change and
    /// "forget study data" delete the file. Mutation: drop `discardListingCache()` from any one.
    @Test func identityChangesDeleteTheCache() async throws {
        defer { cleanUp() }
        // Turn-off / sign-out / site change.
        await seedCache(["a"], for: course)
        let first = try launched()
        first.turnOff()
        await settle("turn-off deleted the cache") { !FileManager.default.fileExists(atPath: cacheFile.path) }
        #expect(first.listing(for: course) == nil)

        // The WeBeep account changes under a saved session of another account (known once the
        // page has opened the browser with it).
        await seedCache(["a"], for: course)
        world.owner = 42
        list(["a"], for: course)
        let second = try launched()
        second.pageAppeared()
        second.refresh([course], selected: course)
        await settle("session owner known") { browser.calls.contains("open") }
        await settle("cache shown or replaced") { second.listing(for: course)?.recordings != nil }
        world.owner = 43
        second.webBeepAccountChanged(to: 43)
        await settle("account change deleted the cache") { !FileManager.default.fileExists(atPath: cacheFile.path) }
        #expect(second.listing(for: course) == nil)
        second.windowClosed()

        // Forget study data.
        world.owner = 42
        await seedCache(["a"], for: course)
        let third = try launched()
        third.forgetStudyData()
        await settle("forgetting deleted the cache") { !FileManager.default.fileExists(atPath: cacheFile.path) }
    }

    /// A damaged or unknown file is ignored, removed, and the listing proceeds from the archive.
    @Test func aCorruptCacheIsIgnoredAndRemoved() async throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{ truncated".utf8).write(to: cacheFile)
        list(["a"], for: course)
        let controller = try launched()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("archive's list shown") { ids(controller) == ["a"] && controller.listing(for: course)?.isLoading == false }
        await controller.settleListingCache()
        // The damaged file was replaced by the real listing, not trusted.
        let data = try Data(contentsOf: cacheFile)
        #expect(String(decoding: data, as: UTF8.self).contains("\"version\""))
        controller.windowClosed()
    }

    /// A refresh that finds the archive unchanged rewrites nothing: neither the file nor, apart
    /// from the clock, the published listing. Mutation: drop the equality test in `store`.
    @Test func anUnchangedListingDoesNotRewriteTheFile() async throws {
        defer { cleanUp() }
        list(["a", "b"], for: course)
        let controller = try launched()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listed") { ids(controller) == ["a", "b"] && controller.listing(for: course)?.isLoading == false }
        await controller.settleListingCache()
        let number = try #require((try? FileManager.default.attributesOfItem(atPath: cacheFile.path))?[.systemFileNumber] as? Int)
        world.now = world.now.addingTimeInterval(1_000)
        controller.refresh([course], selected: course, force: true)
        await settle("listed again") { controller.listing(for: course)?.updatedAt == world.now }
        await controller.settleListingCache()
        #expect((try? FileManager.default.attributesOfItem(atPath: cacheFile.path))?[.systemFileNumber] as? Int == number)
        controller.windowClosed()
    }

    /// Courses with nothing to show list before the ones being refreshed, whatever the page's order.
    @Test func coursesWithNothingToShowListFirst() async throws {
        defer { cleanUp() }
        await seedCache(["a"], for: course)
        list(["a"], for: course)
        list(["z"], for: other)
        let controller = try launched()
        controller.pageAppeared()
        await settle("cached list shown") { controller.listing(for: course)?.isCached == true }
        controller.refresh([course, other], selected: nil)
        await settle("both listed") { browser.listCalls.count == 2 }
        #expect(browser.listCalls == [other.courseCode, course.courseCode])
        controller.windowClosed()
    }

    // MARK: Browser grace

    /// Leaving a page keeps the browser for the grace period, coming back reuses it (one browser,
    /// one open), and the timer closes it when nobody did. Mutations: close in `pageDisappeared`
    /// as before (the browser is closed at once, a second open happens); never schedule.
    @Test func theBrowserOutlivesAPageForTheGracePeriod() async throws {
        defer { cleanUp() }
        list(["a"], for: course)
        let controller = try launched()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listed") { ids(controller) == ["a"] && controller.listing(for: course)?.isLoading == false }

        controller.pageDisappeared()
        await settle("grace timer started") { sleeper.requests == [RecordingsController.browserGraceDefault] }
        #expect(browser.isOpen, "kept for a student who comes straight back")
        #expect(!browser.calls.contains("close"))

        // Back within the grace period: the same browser answers, nothing is opened again.
        controller.pageAppeared()
        controller.refresh([course], selected: course, force: true)
        await settle("listed again") { browser.listCalls.count == 2 && controller.listing(for: course)?.isLoading == false }
        #expect(world.browsersMade == 1)
        #expect(browser.calls.filter { $0 == "open" }.count == 1)

        // The first timer fires while the page is on screen: it must not close the browser.
        sleeper.release()
        for _ in 0..<2_000 { await Task.yield() }
        #expect(browser.isOpen)

        // Leaving for good: the timer closes it.
        controller.pageDisappeared()
        await settle("second timer") { sleeper.requests.count == 2 }
        #expect(browser.isOpen)
        sleeper.release()
        await settle("browser closed after the grace period") { !browser.isOpen }
    }

    /// Closing the window still closes the browser now, and cancels a running grace timer.
    /// Mutation: pass `keepingBrowserForGrace: true` from `windowClosed`.
    @Test func closingTheWindowClosesTheBrowserAtOnce() async throws {
        defer { cleanUp() }
        list(["a"], for: course)
        let controller = try launched()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listed") { ids(controller) == ["a"] && controller.listing(for: course)?.isLoading == false }
        controller.windowClosed()
        #expect(!browser.isOpen)
        #expect(sleeper.requests.isEmpty)

        // A page that left first (its disappear is deferred by a turn), then the window closes.
        let again = makeController()
        again.pageAppeared()
        again.refresh([course], selected: course, force: true)
        await settle("listed by the second controller") { again.listing(for: course)?.isCached == false && again.listing(for: course)?.isLoading == false }
        again.pageDisappeared()
        await settle("grace timer started") { sleeper.requests.count == 1 }
        again.windowClosed()
        #expect(!browser.isOpen)
    }

    /// Identity changes close the browser immediately, grace or not.
    @Test func turnOffDuringTheGraceClosesTheBrowser() async throws {
        defer { cleanUp() }
        list(["a"], for: course)
        let controller = try launched()
        controller.pageAppeared()
        controller.refresh([course], selected: course)
        await settle("listed") { ids(controller) == ["a"] && controller.listing(for: course)?.isLoading == false }
        controller.pageDisappeared()
        await settle("grace timer started") { sleeper.requests.count == 1 }
        controller.turnOff()
        #expect(!browser.isOpen)
    }

    // MARK: Review fixes

    private func savedSummary() -> CourseWatchSummary? {
        RecordingsController.storedWatchSummaries(in: defaults, owner: 42)?[course]
    }

    /// Playing (here: ticking) a lecture of a cached list saves that lecture's progress but must
    /// not derive a course summary from the list: it has no seen IDs and no progress, so the
    /// counts would be wrong and "N nuove" would go. The archive's list, when it arrives,
    /// computes the summary with the progress saved meanwhile.
    /// Mutation: drop the `isCached` guard in `refreshWatchSummary` (the saved summary changes
    /// to done 1 / total 2 with no new count before the archive answers).
    @Test func progressOnACachedListKeepsTheSavedSummaryUntilTheArchiveAnswers() async throws {
        defer { cleanUp() }
        await seedCache(["a", "b"], for: course)
        world.owner = 42
        let stored = RecordingsController.StoredWatchSummaries(owner: 42, courses: ["058167-2026": CourseWatchSummary(done: 0, total: 5, remainingMinutes: 450, unknownDurationCount: 0, newCount: 3)])
        defaults.set(try PropertyListEncoder().encode(stored), forKey: RecordingsController.watchSummaryKey)
        let controller = try launched()
        controller.pageAppeared()
        await settle("cached list shown") { controller.listing(for: course)?.isCached == true }
        let before = try #require(savedSummary())
        #expect(controller.setDone(recording("a", course), true))
        await controller.settleWatchProgress()
        let identity = RecordingsStudyState.identity(recording("a", course))
        #expect(controller.watchProgress.entries[identity]?.isCompleted == true, "the lecture's own progress is saved")
        #expect(savedSummary() == before, "no summary from a list without seen state or progress")
        controller.markSeen(course)
        await controller.settleWatchProgress()
        #expect(controller.listing(for: course)?.seenIDs == nil, "nothing is acknowledged from a cached list")
        controller.toggleAllDone(course)
        await controller.settleWatchProgress()
        #expect(controller.watchProgress.entries[RecordingsStudyState.identity(recording("b", course))] == nil, "no bulk tick of a cached list")

        list(["a", "b"], for: course)
        controller.refresh([course], selected: course)
        await settle("archive's list replaces the cached one") { controller.listing(for: course)?.isCached == false }
        let after = try #require(savedSummary())
        #expect(after.done == 1 && after.total == 2, "recomputed with the progress saved meanwhile")
        controller.windowClosed()
    }

    /// With no saved session (the owner never known) account A's cached lists are tied to A: when
    /// B becomes known they go from memory with the file, and B's own cache is read afresh.
    /// Mutation: drop `dropCachedListingsOfAnotherIdentity` from `webBeepAccountChanged`.
    @Test func anAccountChangeWithoutASessionDropsTheCachedLists() async throws {
        defer { cleanUp() }
        await seedCache(["a"], for: course, owner: 42)
        world.owner = 42
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        controller.pageAppeared()
        await settle("A's cache shown") { controller.listing(for: course)?.isCached == true }
        world.owner = 43
        controller.webBeepAccountChanged(to: 43)
        #expect(controller.listing(for: course)?.isCached != true, "A's list is not B's")
        await controller.settleListingCache()
        #expect(!FileManager.default.fileExists(atPath: cacheFile.path))
        controller.windowClosed()
    }

    /// The same holds for a change of site, whatever the path: the identity is checked where the
    /// cache is shown or read. Mutation: compare only the owner in the drop.
    @Test func aSiteChangeDropsTheCachedListsOnTheNextRead() async throws {
        defer { cleanUp() }
        await seedCache(["a"], for: course)
        world.owner = 42
        defaults.set(true, forKey: RecordingsController.enabledKey)
        let controller = makeController()
        controller.pageAppeared()
        await settle("cache shown") { controller.listing(for: course)?.isCached == true }
        site.id = "other"
        controller.pageAppeared()
        #expect(controller.listing(for: course)?.isCached != true)
        controller.windowClosed()
        controller.windowClosed()
    }

    /// A failed removal outlives the process: the next launch deletes the file, so a forgotten
    /// list can't come back. Fault injection: a read-only folder refuses the removal.
    /// Mutation: leave the flag unset (the file survives the relaunch and shows again).
    @Test func aFailedCacheDeletionIsRetriedAtTheNextLaunch() async throws {
        defer { cleanUp() }
        await seedCache(["a"], for: course)
        let first = try launched()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        first.turnOff()
        await first.settleListingCache()
        await settle("the failure is recorded") { defaults.bool(forKey: RecordingsController.listingCacheDeletionPendingKey) }
        for _ in 0..<2_000 { await Task.yield() }
        #expect(defaults.bool(forKey: RecordingsController.listingCacheDeletionPendingKey), "still pending after a failed removal")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(FileManager.default.fileExists(atPath: cacheFile.path))

        let second = makeController()
        await second.settleListingCache()
        await settle("the relaunch deleted the file") { !FileManager.default.fileExists(atPath: cacheFile.path) }
        await settle("and cleared the flag") { !defaults.bool(forKey: RecordingsController.listingCacheDeletionPendingKey) }
    }
}
