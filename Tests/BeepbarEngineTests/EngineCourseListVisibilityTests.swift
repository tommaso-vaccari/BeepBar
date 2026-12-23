import BeepbarCore
@testable import BeepbarEngine
import Foundation
import Testing

/// The window's course-list policy (#464, G4 and G7): 4.0.x `refreshOnWindowOpen`, `loadCourses`,
/// `endOperation` and `windowClosed`, driven by `.setCourseListVisible`.
@Suite(.timeLimit(.minutes(1)))
struct EngineCourseListVisibilityTests {
    private var courses: [RemoteCourseSummary] { [remoteCourse(1, "Analisi"), remoteCourse(2, "Fisica")] }

    /// `confirmed`: Moodle already answered once, with the list not visible.
    private func make(confirmed: Bool = false) async throws -> RunHarness { try await RunHarness.make(confirm: confirmed) }

    private func fetches(_ h: RunHarness) -> Int { h.install.api.fetchCount }

    /// Submits and waits for the command to be applied, and for a refresh it started to end.
    private func apply(_ h: RunHarness, _ command: EngineCommand) async {
        let generation = h.snapshot.generation
        #expect(h.engine.submit(command) == .ok)
        await h.until { $0.generation > generation && !$0.courses.isLoading }
    }

    private func show(_ h: RunHarness, _ visible: Bool = true) async { await apply(h, .setCourseListVisible(visible)) }

    private func offline(_ h: RunHarness) { h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.network(.offline))) }
    private func online(_ h: RunHarness) { h.install.api.answer(RunHarness.token, .success(courses)) }

    /// A sync held in flight until `finish`.
    private func startRun(_ h: RunHarness) async -> PlainGate {
        let gate = PlainGate()
        h.runner.script { _, _ in
            await gate.wait()
            return FakeSyncRunner.progress()
        }
        #expect(h.engine.submit(.startSync(.all)) == .ok)
        await h.waitForRunnerToStart()
        return gate
    }

    private func finish(_ h: RunHarness, _ gate: PlainGate) async {
        gate.open()
        await h.until { !$0.sync.isActive && !$0.courses.isLoading }
    }

    // MARK: becoming visible

    @Test func becomingVisibleRefreshesUnlessConfirmedLessThanFiveMinutesAgo() async throws {
        let h = try await make()
        defer { h.remove() }
        #expect(fetches(h) == 0, "nothing is read for a list nobody sees")
        await show(h)
        #expect(fetches(h) == 1 && h.snapshot.courses.freshness == .current)
        await show(h, false)
        h.install.fakes.clock.advance(by: 299)
        await show(h)
        #expect(fetches(h) == 1)
        await show(h, false)
        h.install.fakes.clock.advance(by: 1)
        await show(h)
        #expect(fetches(h) == 2)
    }

    @Test func aRecentListInErrorIsRefreshed() async throws {
        let h = try await make()
        defer { h.remove() }
        await show(h)
        offline(h)
        await apply(h, .refreshCourses)
        await show(h, false)
        online(h)
        await show(h)
        #expect(fetches(h) == 3 && h.snapshot.courses.loadError == nil)
    }

    @Test func aListNotSignedInOrExpiredIsNotAskedFor() async throws {
        let h = try await make()
        defer { h.remove() }
        h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.invalidToken))
        await show(h)
        #expect(h.snapshot.account.state == .expired && fetches(h) == 1)
        await show(h)
        #expect(fetches(h) == 1)
        await apply(h, .signOut)
        await show(h)
        #expect(fetches(h) == 1 && h.snapshot.courses.loadError == nil && h.snapshot.lastRejection == nil)
    }

    // MARK: during a sync (#98)

    @Test func aRequestDuringASyncRunsWhenItEnds() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.install.fakes.clock.advance(by: 301)
        let run = await startRun(h)
        let during = fetches(h)
        await apply(h, .setCourseListVisible(true))
        #expect(fetches(h) == during)
        h.install.fakes.clock.advance(by: 301)
        run.open()
        await h.until { !$0.sync.isActive && !$0.courses.isLoading && $0.courses.freshness == .current }
        #expect(fetches(h) == during + 1)
    }

    @Test(arguments: [false, true]) func theRequestIsForgottenWithTheList(signsOut: Bool) async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.install.fakes.clock.advance(by: 301)
        let run = await startRun(h)
        let during = fetches(h)
        await apply(h, .setCourseListVisible(true))
        if signsOut {
            // Refused during a sync; a lost credential retires the run and the account.
            await apply(h, .credentialStorageFailed(.corrupt, epoch: h.snapshot.account.accountEpoch))
        } else {
            await apply(h, .setCourseListVisible(false))
        }
        run.open()
        await h.until { !$0.sync.isActive }
        await h.engine.awaitScopeWrites()
        #expect(fetches(h) == during && !h.snapshot.courses.isLoading)
    }

    @Test func anExplicitRefreshIsBusyDuringASyncVisibleOrNot() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        let run = await startRun(h)
        for visible in [false, true] {
            await apply(h, .setCourseListVisible(visible))
            await apply(h, .refreshCourses)
            #expect(h.snapshot.lastRejection == .busy)
        }
        await finish(h, run)
    }

    // MARK: network (#168)

    /// Nothing runs at rest for a user who only uses the menu bar.
    @Test func aFailureWithTheListNotVisibleWatchesNothing() async throws {
        let h = try await make()
        defer { h.remove() }
        offline(h)
        await apply(h, .refreshCourses)
        #expect(h.snapshot.courses.loadError != nil && h.install.fakes.network.subscriptionCount == 0)
    }

    @Test func hidingTheListEndsItsWatchForGood() async throws {
        let h = try await make()
        defer { h.remove() }
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        await show(h)
        await h.install.fakes.network.waitForWatchers(1)
        await apply(h, .setCourseListVisible(false))
        await h.install.fakes.network.waitForWatchers(0)
        h.install.fakes.network.update(reachable: true, constraint: .none)
        await apply(h, .refreshCourses)
        #expect(h.install.fakes.network.subscriptionCount == 1, "a failure out of sight subscribed again")
        online(h)
        await show(h)
        #expect(h.snapshot.courses.freshness == .current && h.snapshot.courses.loadError == nil)
    }

    /// 4.0.x `endOperation`: a list still failed for the connection is asked for when the sync ends.
    @Test func aConnectionFailureIsRetriedWhenTheSyncEnds() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        h.install.fakes.clock.advance(by: 301)
        await show(h)
        await h.install.fakes.network.waitForWatchers(1)
        let run = await startRun(h)
        online(h)
        run.open()
        await h.until { !$0.sync.isActive && !$0.courses.isLoading && $0.courses.loadError == nil && $0.courses.freshness == .current }
        await h.install.fakes.network.waitForWatchers(0)
    }

    /// The same when the sync's own request is the one that fails: once, then the watch.
    @Test func theSyncsOwnConnectionFailureIsRetriedWhenItEnds() async throws {
        let h = try await make()
        defer { h.remove() }
        h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.invalidResponse))
        await show(h)
        #expect(h.install.fakes.network.subscriptionCount == 0)
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        await h.runToEnd(ends: 1)
        await h.until { !$0.courses.isLoading }
        await h.install.fakes.network.waitForWatchers(1)
        #expect(fetches(h) == 3)
    }

    @Test func nothingIsAskedForWhileRecoveryIsBlocked() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: 1)
        h.install.fakes.clock.advance(by: 301)
        let before = fetches(h)
        await show(h)
        #expect(h.snapshot.courses.recoveryBlocked && fetches(h) == before && !h.snapshot.courses.isLoading)
    }

    // MARK: an account connects while the list is visible

    private func signIn(_ h: RunHarness, _ token: String, user: Int) async {
        h.install.fakes.validator.answer(token, .success(FakeAccountValidator.info(userID: user)))
        let callback = URL(string: "moodlemobile://token=" + Data("site:::\(token)".utf8).base64EncodedString())!
        let epoch = h.snapshot.account.accountEpoch
        #expect(h.engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
        await h.until { $0.account.accountEpoch > epoch && !$0.courses.isLoading }
        await h.engine.courseRuntime.rootTask?.value
        await h.until { !$0.courses.isLoading }
        await h.engine.awaitScopeWrites()
    }

    @Test func signingInWithTheListVisibleAsksOnce() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        await apply(h, .signOut)
        await show(h)
        let before = fetches(h)
        h.install.api.answer("again", userID: 1, .success(courses))
        await signIn(h, "again", user: 1)
        #expect(fetches(h) == before + 1 && h.snapshot.courses.freshness == .current)
    }

    @Test func signingInWithTheListNotVisibleAsksNothing() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        await apply(h, .signOut)
        let before = fetches(h)
        await signIn(h, "again", user: 1)
        #expect(fetches(h) == before && h.snapshot.courses.freshness == .unknown)
    }

    /// A renewal, and another account over the first: each connection is one request.
    @Test(arguments: [1, 2]) func signingInAgainAfterExpiryAsksOnce(user: Int) async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        await show(h)
        await apply(h, .expireCredential(epoch: h.snapshot.account.accountEpoch))
        let before = fetches(h)
        h.install.api.answer("again", userID: user, .success(courses))
        await signIn(h, "again", user: user)
        #expect(fetches(h) == before + 1 && h.snapshot.courses.freshness == .current)
        #expect(h.install.api.fetchedUserID("again") == user)
    }

    /// Moodle accepting the old token again is a reconnection that has just confirmed the list.
    @Test func anExpiredTokenAcceptedAgainAsksNothingMore() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        await show(h)
        let before = fetches(h)
        // A refresh already on the way when the expiry is reported: its success reconnects.
        h.install.api.answer(RunHarness.token, .success(courses), hold: true)
        let generation = h.snapshot.generation
        #expect(h.engine.submit(.refreshCourses) == .ok)
        await h.until { $0.generation > generation && $0.courses.isLoading }
        #expect(h.engine.submit(.expireCredential(epoch: h.snapshot.account.accountEpoch)) == .ok)
        await h.until { $0.account.state == .expired }
        h.install.api.release(RunHarness.token)
        await h.until { $0.account.state == .connected && !$0.courses.isLoading }
        await h.engine.awaitScopeWrites()
        #expect(fetches(h) == before + 1)
    }

    /// #98: the old account's answer, still on the way, does not stand in for the new account's.
    @Test func signingInDuringARefreshOfTheOldAccountAsksForTheNewOne() async throws {
        let h = try await make()
        defer { h.remove() }
        h.install.api.answer(RunHarness.token, .success([remoteCourse(9, "Vecchio")]), hold: true)
        let generation = h.snapshot.generation
        #expect(h.engine.submit(.setCourseListVisible(true)) == .ok)
        await h.until { $0.generation > generation && $0.courses.isLoading }
        let before = fetches(h)
        h.install.api.answer("second", userID: 2, .success(courses))
        await signIn(h, "second", user: 2)
        h.install.api.release(RunHarness.token)
        await h.engine.awaitScopeWrites()
        #expect(fetches(h) == before + 1 && h.snapshot.courses.courses.map(\.id).sorted() == [1, 2])
    }

    /// The watch's own request while recovery is blocked: none (4.0.x `loadCourses`).
    @Test func theWatchAsksNothingWhileRecoveryIsBlocked() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        h.install.fakes.clock.advance(by: 301)
        await show(h)
        await h.install.fakes.network.waitForWatchers(1)
        online(h)
        h.runner.script { _, _ in throw PendingCourseFolderRenameError() }
        await h.runToEnd(ends: 1)
        await h.until { !$0.courses.isLoading }
        try #require(h.snapshot.courses.recoveryBlocked)
        // The sync's end may not leave a watch: without one there is nothing to check.
        try #require(h.install.fakes.network.watcherCount == 1)
        let before = fetches(h)
        let pulls = h.install.fakes.network.pullCount
        h.install.fakes.network.update(reachable: true, constraint: .none)
        await h.install.fakes.network.waitForPulls(pulls + 1)
        // A retry would be queued ahead of this command.
        await apply(h, .acknowledgeNotifications(upToID: 0))
        #expect(fetches(h) == before && !h.snapshot.courses.isLoading)
    }

    // MARK: a folder change drops the request in flight

    private func makeWithFolders() async throws -> (RunHarness, String) {
        let h = try await RunHarness.make(confirm: false, withAccess: true)
        let other = h.install.root.appendingPathComponent("other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        return (h, other.path)
    }

    private func applied(_ h: RunHarness, _ command: EngineCommand) async {
        let generation = h.snapshot.generation
        #expect(h.engine.submit(command) == .ok)
        await h.until { $0.generation > generation }
    }

    /// A request held in flight: `command` starts it.
    private func holding(_ h: RunHarness, _ command: EngineCommand) async {
        h.install.api.answer(RunHarness.token, .success(courses), hold: true)
        await applied(h, command)
        #expect(h.snapshot.courses.isLoading)
    }

    private func choose(_ h: RunHarness, _ path: String) async {
        #expect(h.engine.submit(.setRoot(path)) == .ok)
        await h.until { $0.settings.rootPath == path }
    }

    /// Lets the held answers through and waits for what is in flight.
    private func release(_ h: RunHarness, _ token: String = RunHarness.token) async {
        h.install.api.release(token)
        await h.until { !$0.courses.isLoading }
        await h.engine.awaitScopeWrites()
    }

    @Test(arguments: [false, true])
    func aFolderChosenDuringAFirstLoadGetsTheList(explicit: Bool) async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await holding(h, explicit ? .refreshCourses : .setCourseListVisible(true))
        await choose(h, other)
        #expect(h.snapshot.courses.isLoading, "the dropped request was not made again")
        await release(h)
        #expect(h.snapshot.courses.freshness == .current && h.snapshot.courses.courses.count == 2)
        #expect(fetches(h) == 2)
    }

    /// An explicit request is owed also when a request the visible list had started answered for it.
    @Test func anExplicitRequestOutlivesHidingTheList() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await holding(h, .setCourseListVisible(true))
        await applied(h, .refreshCourses)
        await applied(h, .setCourseListVisible(false))
        await choose(h, other)
        #expect(h.snapshot.courses.isLoading)
        await release(h)
        #expect(h.snapshot.courses.freshness == .current && fetches(h) == 2)
    }

    @Test func aListHiddenSinceItsRequestIsNotAskedForAgain() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await holding(h, .setCourseListVisible(true))
        await applied(h, .setCourseListVisible(false))
        await choose(h, other)
        #expect(!h.snapshot.courses.isLoading)
        await release(h)
        #expect(h.snapshot.courses.freshness == .unknown && fetches(h) == 1)
        // Nothing is left owed for a later folder.
        await choose(h, h.install.root.path)
        #expect(!h.snapshot.courses.isLoading && fetches(h) == 1)
    }

    /// The replacement follows the watch's rules: a connection failure with the list visible waits for the network.
    @Test func aReplacementThatFailsForTheConnectionWatches() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        h.install.fakes.network.update(reachable: false, constraint: .none)
        await holding(h, .setCourseListVisible(true))
        h.install.api.answer(RunHarness.token, .failure(WeBeepAPIError.network(.offline)))
        await choose(h, other)
        await release(h)
        await h.until { !$0.courses.isLoading && $0.courses.loadError != nil }
        await h.install.fakes.network.waitForWatchers(1)
    }

    /// A folder only remembered while signed out is resolved at sign-in, here to another path.
    @Test func aFolderResolvedElsewhereAtSignInStillGetsTheList() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await apply(h, .signOut)
        let picked = h.install.root.appendingPathComponent("picked", isDirectory: true).path
        await choose(h, picked)
        // The same folder under another path by the time of the sign-in.
        h.install.access.map(picked, to: AccessibleRoot(path: other))
        await show(h)
        let before = fetches(h)
        h.install.api.answer("again", userID: 1, .success(courses), hold: true)
        h.install.fakes.validator.answer("again", .success(FakeAccountValidator.info(userID: 1)))
        let callback = try #require(URL(string: "moodlemobile://token=" + Data("site:::again".utf8).base64EncodedString()))
        #expect(h.engine.submit(.completeLogin(callbackURL: callback, cookies: [])) == .ok)
        await h.until { $0.settings.rootPath == other }
        #expect(h.snapshot.courses.isLoading, "the dropped request was not made again")
        await release(h, "again")
        #expect(h.snapshot.courses.freshness == .current && fetches(h) == before + 2)
    }

    @Test func signingOutDuringTheReplacementEndsIt() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await holding(h, .setCourseListVisible(true))
        await choose(h, other)
        #expect(h.snapshot.courses.isLoading)
        await applied(h, .signOut)
        await release(h)
        #expect(h.snapshot.account.state == .notConnected && h.snapshot.courses.courses.isEmpty)
        #expect(h.snapshot.courses.freshness == .unknown && !h.snapshot.courses.isLoading)
    }

    // MARK: a credential that cannot be read

    /// What a host sees when `command` finds the credential unreadable.
    private func losingTheAccount(_ command: EngineCommand) async throws -> (EngineSnapshot, Set<String>) {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.install.fakes.clock.advance(by: 301)
        h.install.fakes.credentials.failLoads(with: .corrupt)
        let before = h.snapshot.generation
        #expect(h.engine.submit(command) == .ok)
        await h.until { $0.generation > before }
        let events = await h.events().filter { $0.generation == before + 1 }.map { "\($0.event)" }
        return (h.snapshot, Set(events))
    }

    @Test func anUnreadableCredentialFoundByShowingTheListShowsAsForARefresh() async throws {
        let (shown, shownEvents) = try await losingTheAccount(.setCourseListVisible(true))
        let (asked, askedEvents) = try await losingTheAccount(.refreshCourses)
        #expect(shown.account.state == .notConnected && asked.account.state == .notConnected)
        #expect(shown.root.state == asked.root.state && shown.root.state != .authorized)
        #expect(shown.courses.courses.isEmpty && shown.courses.freshness == asked.courses.freshness)
        // `.status` is only the visibility command's own answer.
        #expect(shownEvents.subtracting(["status"]) == askedEvents && askedEvents.contains("courses"))
    }

    // MARK: folder changes and shutdown

    /// 4.0.x: a folder whose records cannot be read is asked about with a new list, visible or not.
    @Test func aFolderChangeMayAskForTheListWhileItIsHidden() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await apply(h, .refreshCourses)
        h.install.scopes.failScopeReads()
        await choose(h, other)
        // The refresh starts only once the records could not be read, so "not loading" alone is true too early.
        await h.until { fetches(h) == 2 && !$0.courses.isLoading }
        #expect(fetches(h) == 2)
    }

    @Test func aFolderChangeDuringARefreshOfARecentListMakesItAgain() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await show(h)
        await holding(h, .refreshCourses)
        await choose(h, other)
        #expect(h.snapshot.courses.isLoading)
        await release(h)
        #expect(fetches(h) == 3)
    }

    @Test func aFolderChangeWithNothingInFlightAsksNothing() async throws {
        let (h, other) = try await makeWithFolders()
        defer { h.remove() }
        await show(h)
        await choose(h, other)
        await h.engine.awaitScopeWrites()
        #expect(!h.snapshot.courses.isLoading && fetches(h) == 1)
    }

    @Test func nothingIsAskedForDuringShutdown() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        h.install.fakes.clock.advance(by: 301)
        let run = await startRun(h)
        await applied(h, .setCourseListVisible(true))
        h.engine.requestShutdown()
        run.open()
        await h.until { $0.isShutDown }
        #expect(fetches(h) == 1 && !h.snapshot.courses.isLoading)
    }

    // MARK: a folder rename or an Organize move in progress

    private func folderOfCourse1(_ h: RunHarness) -> String? { h.snapshot.courses.courses.first { $0.id == 1 }?.folder }

    /// A list loaded across a rename would put the old name back, on screen and in the folder's records.
    @Test func showingTheListDuringARenameKeepsTheNewName() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        await applied(h, .renameCourseFolder(id: 1, name: "Mia"))
        await h.until { $0.courses.renamingCourseID == nil }
        h.install.fakes.clock.advance(by: 301)
        h.install.api.answer(RunHarness.token, .success([remoteCourse(1, "Analisi Due"), remoteCourse(2, "Fisica")]))
        let gate = PlainGate()
        h.install.scopes.holdNextRename(gate)
        await applied(h, .renameCourseFolder(id: 1, name: "Nuovo"))
        h.install.scopes.holdNextUpserts(1)
        await applied(h, .setCourseListVisible(true))
        // Whatever was started reaches its write before the rename goes on.
        if h.snapshot.courses.isLoading {
            for await message in h.install.scopes.started where message == "upsert:1" { break }
        }
        gate.open()
        await h.until { $0.courses.renamingCourseID == nil }
        h.install.scopes.releaseUpsert()
        await h.until { !$0.courses.isLoading && $0.courses.freshness == .current }
        await h.engine.awaitScopeWrites()
        #expect(folderOfCourse1(h) == "Nuovo")
        #expect(try await h.install.database.scope(rootID: h.install.rootID, courseID: 1)?.localFolder == "Nuovo")
        #expect(fetches(h) == 2)
    }

    @Test func theWatchsRetryWaitsForARename() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        offline(h)
        h.install.fakes.network.update(reachable: false, constraint: .none)
        h.install.fakes.clock.advance(by: 301)
        await show(h)
        await h.install.fakes.network.waitForWatchers(1)
        let gate = PlainGate()
        h.install.scopes.holdNextRename(gate)
        await applied(h, .renameCourseFolder(id: 1, name: "Nuovo"))
        online(h)
        let before = fetches(h)
        let pulls = h.install.fakes.network.pullCount
        h.install.fakes.network.update(reachable: true, constraint: .none)
        await h.install.fakes.network.waitForPulls(pulls + 1)
        await apply(h, .acknowledgeNotifications(upToID: 0))
        #expect(fetches(h) == before && !h.snapshot.courses.isLoading)
        gate.open()
        await h.until { !$0.courses.isLoading && $0.courses.loadError == nil && $0.courses.renamingCourseID == nil }
        #expect(fetches(h) == before + 1 && folderOfCourse1(h) == "Nuovo")
    }

    /// `submit` refuses it; one already queued behind the rename is refused when it runs.
    @Test func aRefreshAskedDuringARenameIsRefused() async throws {
        let h = try await make(confirmed: true)
        defer { h.remove() }
        let gate = PlainGate()
        h.install.scopes.holdNextRename(gate)
        await applied(h, .renameCourseFolder(id: 1, name: "Nuovo"))
        #expect(h.engine.submit(.refreshCourses) == .busy)
        let generation = h.snapshot.generation
        let intake = await h.engine.intake
        #expect(intake.enqueue(.refreshCourses) == .ok)
        await h.until { $0.generation > generation }
        #expect(h.snapshot.lastRejection == .busy && !h.snapshot.courses.isLoading && fetches(h) == 1)
        gate.open()
        await h.until { $0.courses.renamingCourseID == nil }
        #expect(folderOfCourse1(h) == "Nuovo")
        #expect(try await h.install.database.scope(rootID: h.install.rootID, courseID: 1)?.localFolder == "Nuovo")
    }
}
