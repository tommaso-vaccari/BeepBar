import AppKit
import Foundation
import os
import struct BeepbarEngine.SyncCompletionSummary
import enum BeepbarEngine.AppFailure
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The menu bar panel and the «Tocco» icon (wave 4, issue #347). The pure model is checked state
/// by state; the controller's pushes, the quit path and the isolation rules of issues #30/#31
/// are checked by behaviour and by source. Every test says what it proves and the mutation that
/// turns it red. The language is never switched: the assertions read the Italian default.
@MainActor
struct MenuPanelTests {
    private let naml = RecmanCourseKey(courseCode: "054301", academicYear: 2026)!

    private func inputs(_ state: ShellSyncState, action: MenuBarAction = .synchronize, canSynchronize: Bool = true,
                        layout: MenuPanelLayout = .list, progress: MenuPanelProgressStyle = .histogram,
                        courses: [MenuPanelCourseInput] = [], undo: Int64? = nil, fraction: Double? = nil) -> MenuPanelInputs {
        let presentation = ShellSyncPresentation.make(state, .init(lastSync: "10:42", newFiles: 2, pendingChoices: 3, retryAt: "11:42"))
        return MenuPanelInputs(state: state, presentation: presentation, syncFraction: fraction, menuAction: action,
                               menuActionTitle: "Azione di oggi", canSynchronize: canSynchronize, hasRoot: true,
                               layout: layout, progressStyle: progress, courses: courses, undoCourseID: undo)
    }

    private func lecture(_ id: String = "n1") -> RecmanRecording {
        RecmanRecording(id: id, courseCode: naml.courseCode, academicYear: naml.academicYear, title: "Lezione 10", recordedAt: Date(timeIntervalSince1970: 0),
                        kind: "Lezione", duration: "88 min", size: nil, previewURL: URL(string: "https://example.invalid/\(id)")!)
    }

    private func course(summary: CourseWatchSummary? = CourseWatchSummary(done: 9, total: 14, remainingMinutes: 412, unknownDurationCount: 0, newCount: 2),
                        files: Int = 3, key: Bool = true, target: Bool = true) -> MenuPanelCourseInput {
        MenuPanelCourseInput(id: 101, abbreviation: "NAML", name: "Numerical Analysis", hueIndex: 1, key: key ? naml : nil, summary: summary,
                             playTarget: target ? RecordingMenuTarget(owner: 7, courseID: 101, key: naml) : nil,
                             nextTitle: "Lezione 10", nextMinutes: 88, newFiles: files, latestFileName: "Lecture 9.pdf")
    }

    // MARK: Icon

    private static let iconSummary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 0), added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0)
    /// One representative of every icon level that draws differently (`.cancelling` is drawn exactly
    /// as `.syncing`: the animator drains the fill, the still image is the same).
    private static let iconStates: [MenuBarIconState] = [.idle, .syncing(progress: nil), .syncing(progress: 0.4), .needsYou, .retrying, .dimmed]

    /// Every sync state has its icon level (#271): calm, syncing, needs the user, retrying, dimmed.
    /// Mutation: map any state to another level. Offline and paused used to be two icons; both
    /// are `.dimmed` now. The old per-`ShellSyncState` table is gone: the icon reads `AppSyncState`.
    @Test func iconStateFollowsEverySyncState() {
        func level(_ state: AppSyncState, progress: SyncProgress? = nil, expired: Bool = false) -> MenuBarIconState {
            MenuBarIconState.from(state, pause: nil, progress: progress, pendingChoices: false, recordingsSignInExpired: expired)
        }
        #expect(level(.synced(Self.iconSummary)) == .idle)
        #expect(level(.starting) == .idle)
        #expect(level(.checking) == .syncing(progress: nil))
        #expect(level(.cancelling) == .cancelling)
        #expect(level(.loginRequired) == .needsYou)
        #expect(level(.needsFolder) == .needsYou)
        #expect(level(.partial(Self.iconSummary)) == .retrying)
        #expect(level(.failed(.connectivity)) == .dimmed)
        #expect(level(.synced(Self.iconSummary), expired: true) == .needsYou, "an expired Polimi sign-in needs the user")
        #expect(level(.syncing, expired: true) == .syncing(progress: nil), "but never hides a sync in progress")
        // Progress maps to the fill: completed / total, or unknown while the total is.
        func progress(_ completed: Int, _ total: Int) -> SyncProgress {
            SyncProgress(completed: completed, total: total, added: 0, updated: 0, preservedLocal: 0, unchanged: completed, conflicts: 0, failures: 0, perCourse: [])
        }
        #expect(level(.syncing, progress: progress(2, 5)) == .syncing(progress: 0.4))
        #expect(level(.syncing, progress: progress(0, 0)) == .syncing(progress: nil))
    }

    /// The order when several things are true at once: pause, run, pending choice, state, Polimi.
    /// Mutation: swap or drop any rung of `MenuBarIconState.from`.
    @Test func iconPriority() {
        func level(_ state: AppSyncState, pause: DataSaverPause? = nil, pending: Bool = false, expired: Bool = false) -> MenuBarIconState {
            MenuBarIconState.from(state, pause: pause, progress: nil, pendingChoices: pending, recordingsSignInExpired: expired)
        }
        // A pause always reads as a pause, also during a check or a sync.
        for state: AppSyncState in [.synced(Self.iconSummary), .checking, .syncing, .cancelling, .failed(.connectivity), .loginRequired] {
            #expect(level(state, pause: .hotspot, pending: true, expired: true) == .dimmed, "\(state)")
        }
        // A run in progress is never hidden by a waiting choice.
        #expect(level(.checking, pending: true) == .syncing(progress: nil))
        #expect(level(.syncing, pending: true) == .syncing(progress: nil))
        #expect(level(.cancelling, pending: true) == .cancelling)
        // At rest a waiting choice wins over idle, retrying and offline.
        for state: AppSyncState in [.synced(Self.iconSummary), .readyUnchecked, .partial(Self.iconSummary), .failed(.serviceUnavailable), .failed(.connectivity)] {
            #expect(level(state, pending: true) == .needsYou, "\(state)")
        }
        #expect(level(.partial(Self.iconSummary), expired: true) == .retrying)
        #expect(level(.failed(.connectivity), expired: true) == .dimmed)
    }

    /// Remote changes alone raise the dot on the status item with the panel never opened, and
    /// resolving them drops it (#379). Mutation: don't pass the pending count to the icon.
    @Test func remoteChangesUpdateTheClosedPanelsIcon() throws {
        let controller = try makeController()
        var icons: [MenuBarIconState] = []
        controller.onMenuBarIconChange = { icons.append($0) }
        controller.setSyncStateForTesting(.synced(ShellPreview.lastSync))
        controller.setConflictsForTesting([], remoteChanges: ShellPreview.pendingChanges)
        #expect(controller.menuBarSnapshot.iconState == .needsYou)
        #expect(icons.last == .needsYou)
        controller.setSyncStateForTesting(.syncing)
        #expect(icons.last == .syncing(progress: nil))
        controller.setSyncStateForTesting(.synced(ShellPreview.lastSync))
        #expect(icons.last == .needsYou)
        controller.setConflictsForTesting([], remoteChanges: [])
        #expect(icons.last == .idle)
    }

    /// The icon's words say the state (it is never only a drawing), with the percentage while
    /// syncing. Mutation: drop the percent, or give two states the same label.
    @Test func iconLabelNamesTheState() {
        #expect(MenuBarIconState.syncing(progress: 0.29).accessibilityText.hasSuffix("29%"))
        #expect(MenuBarIconState.syncing(progress: 0.4).accessibilityText == "BeepBar · sincronizzazione in corso, 40%")
        #expect(MenuBarIconState.syncing(progress: nil).accessibilityText == "BeepBar · controllo le novità")
        let labels = [MenuBarIconState.idle, .syncing(progress: nil), .cancelling, .needsYou, .retrying, .dimmed].map(\.accessibilityText)
        #expect(Set(labels).count == labels.count, "each level is told apart")
    }

    /// The drawn icon is a template (so macOS tints it for the menu bar) and each state
    /// draws differently. Mutations: drop `isTemplate`; skip a state's mark or the badge.
    @Test func iconImagesAreTemplatesAndDiffer() throws {
        var bitmaps: [MenuBarIconState: Data] = [:]
        for state in Self.iconStates {
            let image = MenuBarIcon.image(for: state, fill: state == .syncing(progress: 0.4) ? 0.4 : 0)
            #expect(image.isTemplate)
            #expect(image.size == MenuBarIcon.size)
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 72, pixelsHigh: 72, bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 72, height: 72))
            NSGraphicsContext.restoreGraphicsState()
            let data = try #require(rep.representation(using: .png, properties: [:]))
            bitmaps[state] = data
        }
        #expect(Set(bitmaps.values).count == Self.iconStates.count, "every state draws its own icon")
    }

    // MARK: Header and banner

    /// Every board state: the banner exactly when the state has one, the header's icon as each
    /// board draws it, «Ferma» while syncing, otherwise «Sincronizza ora». Mutations: drop the
    /// banner, show the sync button while syncing, map a state to another icon (e.g. pending
    /// back to the warning tone).
    @Test func everyStateBuildsItsHeaderAndBanner() {
        for state in ShellSyncState.allCases {
            let input = inputs(state, fraction: state == .syncing ? 0.4 : nil)
            let panel = MenuPanelModel.make(input)
            #expect(panel.state == state)
            #expect((panel.banner != nil) == (input.presentation.banner != nil), "\(state)")
            if let banner = input.presentation.banner { #expect(panel.banner?.action == .banner(banner.action)) }
            #expect(panel.header.title == input.presentation.title)
            // The boards' header icons (`hdOk`, `hdWarn`, `hdOff`, `hdSync`): Pending and Polimi
            // keep the green tick under their banner (#347).
            let expected: MenuPanelHeader.Icon = switch state {
            case .ok, .norec, .caughtup, .pending, .polimi: .ok
            case .webeep, .incomplete, .nofolder: .warning
            case .offline, .saver: .offline
            case .syncing: .syncing(0.4)
            }
            #expect(panel.header.icon == expected, "\(state)")
            #expect(panel.header.button == (state == .syncing ? .stop : .sync(enabled: true)), "\(state)")
        }
        #expect(MenuPanelModel.make(inputs(.pending)).banner?.action == .banner(.resolve))
        #expect(MenuPanelModel.make(inputs(.polimi)).banner?.action == .banner(.signInPolimi))
        #expect(MenuPanelModel.make(inputs(.webeep)).banner?.action == .banner(.signInWeBeep))
        #expect(MenuPanelModel.make(inputs(.nofolder)).banner?.action == .banner(.chooseFolder))
    }

    /// Today's menu action stays one click away: «Sincronizza ora» enabled exactly when
    /// `canSynchronize`; «Annulla sincronizzazione» as Stop; any other action in the button's
    /// place unless the banner already offers it. Mutations: ignore `canSynchronize`; drop the
    /// primary branch; make `bannerCovers` always true or always false.
    @Test func headerButtonKeepsTodaysMenuAction() {
        #expect(MenuPanelModel.header(inputs(.ok, canSynchronize: false)).button == .sync(enabled: false))
        #expect(MenuPanelModel.header(inputs(.ok, canSynchronize: true)).button == .sync(enabled: true))
        #expect(MenuPanelModel.header(inputs(.ok, action: .cancelSync)).button == .stop)
        let retry = MenuPanelModel.header(inputs(.incomplete, action: .retryRecovery))
        #expect(retry.button == .primary(symbol: "arrow.clockwise"))
        #expect(retry.buttonLabel == "Azione di oggi")
        #expect(MenuPanelModel.header(inputs(.ok, action: .retryCredentialStorage)).button == .primary(symbol: "arrow.clockwise"))
        // The banner already says «Accedi» / «Risolvi» / «Scegli»: the header keeps Sync.
        #expect(MenuPanelModel.header(inputs(.webeep, action: .signIn, canSynchronize: false)).button == .sync(enabled: false))
        #expect(MenuPanelModel.header(inputs(.pending, action: .openConflicts)).button == .sync(enabled: true))
        #expect(MenuPanelModel.header(inputs(.nofolder, action: .openSettings, canSynchronize: false)).button == .sync(enabled: false))
        #expect(MenuPanelModel.bannerCovers(.signIn, banner: .signInWeBeep))
        #expect(!MenuPanelModel.bannerCovers(.signIn, banner: nil))
        #expect(!MenuPanelModel.bannerCovers(.retryRecovery, banner: .resolve))
    }

    // MARK: Cards

    /// A course with lessons, in the list: meta with the time left, chips, the histogram with
    /// its word, «Riprendi» playing the course's target, «In aula». Mutations: drop the target
    /// (the click would open the page), drop the mark, swap done and remaining.
    @Test func listCardShowsLessonsPlayAndMark() {
        let card = MenuPanelModel.card(course(), inputs: inputs(.ok))
        // 7 Dec compact row: the time left moved from the meta line to the expanded row's status line.
        #expect(card.meta == "5 da guardare")
        #expect(card.statusLine == "9 di 14 lezioni fatte · ~7 h ancora da guardare")
        #expect(card.newLessons == 2 && card.files == 3 && card.cornerCount == 5, "the tile's corner count is lessons plus files")
        guard case .histogram(let lessons)? = card.progress else { Issue.record("histogram expected"); return }
        #expect(lessons.count == 14 && lessons.filter(\.isDone).count == 9 && lessons.filter(\.isNew).count == 2)
        #expect(card.status != nil)
        guard case .play(let title, let detail, _, let action) = card.action else { Issue.record("play expected"); return }
        #expect(title == "Lezione 10" && detail == "1 h 28")
        #expect(action == .play(RecordingMenuTarget(owner: 7, courseID: 101, key: naml)))
        #expect(card.mark == .mark(label: "Seguita in aula: segna l'ultima lezione come fatta", action: .markAttended(courseID: 101, key: naml)))
        #expect(card.progressLabel == "9 di 14 lezioni fatte, 2 lezioni nuove")
    }

    /// 7 Dec revision: list and grid share one card (`prow`); only the view differs, so the layout
    /// must not change any value, and the grid tile's corner badge reads `cornerCount` (lessons plus
    /// files). Mutation: make the model branch on the layout again, or drop the corner count.
    @Test func gridCardIsTheListCard() {
        let list = MenuPanelModel.card(course(), inputs: inputs(.ok))
        let grid = MenuPanelModel.card(course(), inputs: inputs(.ok, layout: .grid))
        #expect(grid == list)
        #expect(grid.cornerCount == 5 && grid.newLessons == 2 && grid.files == 3)
        guard case .play(let title, _, _, _) = grid.action else { Issue.record("play expected"); return }
        #expect(title == "Lezione 10")
    }

    /// The new-lesson chip agrees in number, as the boards write it: «1 nuova», «2 nuove». It read
    /// «1 nuove» on the panel (#347). Mutation: go back to a plain «N nuove».
    @Test func newLessonChipIsSingularForOne() {
        #expect(ComponentMaterialChips.newLessonsText(1) == "1 nuova")
        #expect(ComponentMaterialChips.newLessonsText(2) == "2 nuove")
        #expect(ComponentMaterialChips.newLessonsText(5) == "5 nuove")
    }

    /// The card's heading follows the boards: a one- or two-word name is written whole
    /// («Parallel Computing»), a longer one by its abbreviation («NAML»), with WeBeep's code
    /// prefix and bracketed year dropped. Mutations: always use the abbreviation, always the
    /// name, or keep the code prefix.
    @Test func cardTitleIsTheNameWhenShort() {
        #expect(MenuPanelModel.cardTitle(name: "Parallel Computing", abbreviation: "PC") == "Parallel Computing")
        #expect(MenuPanelModel.cardTitle(name: "054303 - Quantum Physics [2026-27]", abbreviation: "QP") == "Quantum Physics")
        #expect(MenuPanelModel.cardTitle(name: "Numerical Analysis for Machine Learning", abbreviation: "NAML") == "NAML")
        #expect(MenuPanelModel.cardTitle(name: "Numerical Methods for Partial Differential Equations", abbreviation: "NMPDE") == "NMPDE")
        #expect(MenuPanelModel.cardTitle(name: "Fisica", abbreviation: "FISI") == "Fisica")
        #expect(MenuPanelModel.cardTitle(name: "[2026]", abbreviation: "X") == "X", "a name with no words keeps the abbreviation")
        #expect(MenuPanelModel.card(course(), inputs: inputs(.ok)).title == "Numerical Analysis", "the card carries the heading")
    }

    /// The panel's 34 pt tile draws a five-letter abbreviation whole instead of a blank square
    /// (#347: NMPDE showed its colour alone). Mutation: raise `minimumLabelSize` back to 7.5.
    @Test func panelTileFitsFiveLetters() throws {
        let size = try #require(CourseTileIcon.fallbackLabelSize("NMPDE", size: PanelMetrics.cardTile.width))
        #expect(CourseTileIcon.measuredWidth("NMPDE", size) <= PanelMetrics.cardTile.width - 2 * CourseTileIcon.labelInset)
    }

    /// The three progress styles. Mutation: ignore the style (always the histogram).
    @Test func progressStyleChoosesTheRow() {
        if case .pie(let fraction, let count)? = MenuPanelModel.card(course(), inputs: inputs(.ok, progress: .pie)).progress {
            #expect(abs(fraction - 9.0 / 14) < 0.001)
            #expect(count == "9/14")
        } else { Issue.record("pie expected") }
        let hidden = MenuPanelModel.card(course(), inputs: inputs(.ok, progress: .hidden))
        #expect(hidden.progress == nil, "«nascosto» draws no lesson progress")
        #expect(hidden.statusLine == MenuPanelModel.card(course(), inputs: inputs(.ok)).statusLine, "the expanded row still says how many lessons are done")
    }

    /// Without Recordings (or without a known summary) the card shows its new files only, as
    /// the «norec» board; with none, «Niente di nuovo». Mutations: keep the play action on a
    /// norec card; drop the files action.
    @Test func norecCardShowsFiles() {
        let card = MenuPanelModel.card(course(), inputs: inputs(.norec))
        #expect(card.meta == "3 file nuovi")
        #expect(card.action == .files("3 file nuovi"))
        #expect(card.filesLabel == "Mostra i 3 file nuovi")
        #expect(card.progress == nil && card.status == nil, "the compact row has no progress line without lessons; the latest file is the hero's, not the row's")
        #expect(card.mark == nil)
        // One card for both layouts: the count is the files and the tile's corner badge.
        #expect(card.files == 3 && card.cornerCount == 3)
        #expect(MenuPanelModel.card(course(), inputs: inputs(.norec, layout: .grid)) == card)
        let empty = MenuPanelModel.card(course(summary: nil, files: 0), inputs: inputs(.ok))
        #expect(empty.action == .nothing("Niente di nuovo dall'ultima sincronizzazione") && empty.progress == nil && empty.meta == "Nessuna novità")
    }

    /// Polimi sign-in needed: the card asks to sign in instead of playing; a course all done
    /// says so and offers no mark; caught up hides the files; the undo replaces the mark on the
    /// course that was ticked. Mutations: play while signed out; mark a finished course; ignore
    /// `undoCourseID`.
    @Test func cardActionsFollowTheState() {
        #expect(MenuPanelModel.card(course(), inputs: inputs(.polimi)).action == .signIn(title: "Accedi con Polimi per riprodurre"))
        let done = MenuPanelModel.card(course(summary: CourseWatchSummary(done: 12, total: 12, remainingMinutes: 0, unknownDurationCount: 0)), inputs: inputs(.ok))
        #expect(done.action == .done("Tutte le 12 lezioni fatte") && done.mark == nil)
        #expect(MenuPanelModel.card(course(), inputs: inputs(.caughtup)).files == 0)
        #expect(MenuPanelModel.card(course(), inputs: inputs(.ok, undo: 101)).mark == .undo(label: "Annulla l'ultima lezione segnata come fatta", action: .undoAttended(courseID: 101)))
        #expect(MenuPanelModel.card(course(key: false), inputs: inputs(.ok)).mark == nil, "no key, nothing to tick")
        let noTarget = MenuPanelModel.card(course(target: false), inputs: inputs(.ok))
        guard case .play(_, _, _, let action) = noTarget.action else { Issue.record("play expected"); return }
        #expect(action == .openCourse(101), "no valid next lecture: the click opens the course")
    }

    /// Completing the final lecture must leave Undo available in both layouts (#347).
    /// Moving Undo back under `remaining > 0` removes the only way to reverse this mark.
    @Test func lastLectureStillOffersUndo() {
        let completed = course(summary: CourseWatchSummary(done: 1, total: 1, remainingMinutes: 0, unknownDurationCount: 0))
        for layout in MenuPanelLayout.allCases {
            let card = MenuPanelModel.card(completed, inputs: inputs(.caughtup, layout: layout, undo: 101))
            #expect(card.mark == .undo(label: "Annulla l'ultima lezione segnata come fatta", action: .undoAttended(courseID: 101)))
            #expect(MenuPanelModel.card(completed, inputs: inputs(.caughtup, layout: layout)).mark == nil)
        }
    }

    /// A failed run keeps the prior success and retry in the drawn panel; sign-out clears both
    /// timing and the cached session expiry, even without siteInfo ever being loaded (#347).
    @Test func failureRetainsTimingAndSignOutClearsIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "menu-panel-\(UUID().uuidString)")
        let controller = WeBeepAuthenticationController(testRootURL: root, rootID: UUID(), deleteCredential: {}, defaults: MemoryCountingDefaults.isolated())
        controller.setAutomaticSync(enabled: true, interval: 3_600)
        await controller.settleEngineForTesting()
        controller.setSyncStateForTesting(.synced(ShellPreview.lastSync))
        let now = ShellPreview.lastSync.completedAt.addingTimeInterval(60)
        controller.setMenuPanelRecordingsForTesting(enabled: true, expiration: now.addingTimeInterval(7 * 86_400))
        let expectedTime = AccountPresentation.syncTimeText(ShellPreview.lastSync.completedAt, now: now, calendar: .current, locale: BeepbarStyle.locale)
        for failure in [AppFailure.connectivity, .serviceUnavailable, .authenticationExpired] {
            controller.setSyncStateForTesting(.failed(failure))
            let panel = MenuPanelModel.make(controller.menuPanelInputs(now: now))
            #expect(panel.header.subtitle.contains(expectedTime))
            #expect(panel.header.subtitle.contains("riprovo alle") == (failure != .connectivity))
        }
        await controller.signOut()
        let cleared = controller.menuPanelInputs(now: now)
        #expect(cleared.polimiExpiration == nil)
        #expect(!cleared.presentation.subtitle.contains(expectedTime))
        #expect(!cleared.presentation.subtitle.contains("riprovo alle"))
        // Force the retry presentation without starting another run: stale cached scheduling
        // would leak here even though login-required normally hides the retry (#347).
        controller.menuPanelStateOverride = .incomplete
        #expect(!controller.menuPanelInputs(now: now).presentation.subtitle.contains("riprovo alle"))
    }

    /// Switching from a successful root A to never-synced B must clear A's time, including
    /// subsequent failed/offline subtitles. Removing the root timing reset leaks A's time (#347).
    @Test func changingRootClearsPanelTiming() async throws {
        let fixture = FileManager.default.temporaryDirectory.appending(path: "menu-panel-roots-\(UUID().uuidString)")
        let folderA = fixture.appending(path: "A")
        let folderB = fixture.appending(path: "B")
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let database = try SyncDatabase(url: fixture.appending(path: "state.sqlite"))
        let rootID = UUID()
        try await database.registerRoot(id: rootID, canonicalPath: folderA.path)
        // A confirmed account: a folder chosen without one is only remembered (#581).
        let account = FakeAccount(courses: [(101, "Corso")])
        let controller = WeBeepAuthenticationController(testRootURL: folderA, database: database, rootID: rootID,
                                                       apiClient: account.client, downloader: account.downloader,
                                                       credentialVault: account.vault, deleteCredential: {},
                                                       defaults: MemoryCountingDefaults.isolated())
        await controller.loadEngineCoursesForTesting()
        controller.setSyncStateForTesting(.synced(ShellPreview.lastSync))
        let now = ShellPreview.lastSync.completedAt.addingTimeInterval(60)
        let previousTime = AccountPresentation.syncTimeText(ShellPreview.lastSync.completedAt, now: now, calendar: .current, locale: BeepbarStyle.locale)
        #expect(MenuPanelModel.make(controller.menuPanelInputs(now: now)).header.subtitle.contains(previousTime))

        await controller.useRootForTesting(folderB)
        #expect(controller.rootURL == folderB.resolvingSymlinksInPath())
        #expect(controller.syncState == .readyUnchecked)
        controller.refreshMenuPanel()
        #expect(controller.menuBarSnapshot.panel.header.subtitle == "Non ancora sincronizzato")
        #expect(!controller.menuBarSnapshot.panel.header.subtitle.contains(previousTime))
        for failure in [AppFailure.connectivity, .serviceUnavailable] {
            controller.setSyncStateForTesting(.failed(failure))
            let subtitle = MenuPanelModel.make(controller.menuPanelInputs(now: now)).header.subtitle
            #expect(!subtitle.contains(previousTime))
            #expect(!subtitle.contains("ultimo aggiornamento"))
        }
    }

    /// Offline promises a retry on network return, even with an automatic attempt registered.
    /// Removing the offline guard appends a second, scheduled retry promise (#347).
    @Test func offlineSubtitleOmitsScheduledRetry() async throws {
        let controller = try makeController()
        controller.setAutomaticSync(enabled: true, interval: 3_600)
        await controller.settleEngineForTesting()
        controller.setSyncStateForTesting(.synced(ShellPreview.lastSync))
        let now = ShellPreview.lastSync.completedAt.addingTimeInterval(60)
        let previousTime = AccountPresentation.syncTimeText(ShellPreview.lastSync.completedAt, now: now, calendar: .current, locale: BeepbarStyle.locale)
        controller.setSyncStateForTesting(.failed(.connectivity))
        let subtitle = MenuPanelModel.make(controller.menuPanelInputs(now: now)).header.subtitle
        #expect(subtitle == "riprovo appena torna la rete · ultimo aggiornamento: \(previousTime)")
        #expect(!subtitle.contains("riprovo alle"))
        controller.setSyncStateForTesting(.failed(.serviceUnavailable))
        #expect(controller.menuPanelInputs(now: now).presentation.subtitle.contains("riprovo alle"), "the schedule is still known outside offline")
    }

    /// With no complete sync ever, the menu says the incomplete one's time, as the tray read model Windows
    /// draws does, also after a failure (#896).
    @Test(.timeLimit(.minutes(1))) func aSyncNeverCompleteKeepsItsTimeAfterAFailure() async throws {
        let fixture = try await ScriptedRunFixture.make()
        defer { fixture.remove() }
        let controller = fixture.controller
        #expect(await controller.syncForTesting(fixture.runner, result: ScriptedSyncRunner.progress(failures: 1)))
        let at = try #require(controller.lastSyncAt)

        let run = try #require(await controller.startRunForTesting(fixture.runner))
        await controller.failRunForTesting(run, with: WeBeepAPIError.transport(500))

        let now = at.addingTimeInterval(60)
        let time = AccountPresentation.syncTimeText(at, now: now, calendar: .current, locale: BeepbarStyle.locale)
        #expect(controller.menuPanelInputs(now: now).presentation.subtitle.contains("ultimo aggiornamento: \(time)"))
    }

    /// A manual run cannot postpone an already registered automatic attempt; turning automatic
    /// sync off removes its estimate. Guards against deriving it from the last run (#347).
    @Test func manualRunDoesNotRescheduleThePanelEstimate() async throws {
        let controller = try makeController()
        controller.setAutomaticSync(enabled: true, interval: 3_600)
        await controller.settleEngineForTesting()
        controller.menuPanelStateOverride = .incomplete
        let before = controller.menuPanelInputs().presentation.subtitle.components(separatedBy: "riprovo alle ").last
        #expect(controller.menuPanelInputs().presentation.subtitle.contains("riprovo alle"))
        let futureRun = SyncCompletionSummary(completedAt: Date().addingTimeInterval(5 * 86_400), added: 0, updated: 0,
                                              unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 0, perCourse: [])
        controller.setSyncStateForTesting(.synced(futureRun))
        #expect(controller.menuPanelInputs().presentation.subtitle.components(separatedBy: "riprovo alle ").last == before)
        controller.setAutomaticSync(enabled: false)
        await controller.settleEngineForTesting()
        #expect(!controller.menuPanelInputs().presentation.subtitle.contains("riprovo alle"))
    }

    /// The label row: lessons and time, «Tutto fatto», or new files. Mutation: count done
    /// lessons, or claim «Tutto fatto» with no summary known.
    @Test func sectionDetailSumsTheCourses() {
        #expect(MenuPanelModel.sectionDetail(state: .ok, courses: [course(), course()]) == "10 da guardare · ~14 h")
        #expect(MenuPanelModel.sectionDetail(state: .caughtup, courses: [course()]) == "Tutto fatto")
        #expect(MenuPanelModel.sectionDetail(state: .ok, courses: [course(summary: nil)]) == "3 file nuovi")
        #expect(MenuPanelModel.sectionDetail(state: .norec, courses: [course(files: 0)]) == "Nessuna novità")
    }

    /// The bars from a summary, the lesson length, the next attempt and the failed course.
    /// Mutations: put the new lessons first; forget the leading zero; let the retry time be in
    /// the past or exist with automatic sync off.
    @Test func helpersFollowTheBoard() {
        let bars = MenuPanelModel.lessons(for: CourseWatchSummary(done: 2, total: 5, remainingMinutes: 0, unknownDurationCount: 0, newCount: 2))
        #expect(bars.map(\.watched) == [1, 1, 0, 0, 0])
        #expect(bars.map(\.isNew) == [false, false, false, true, true])
        #expect(MenuPanelModel.lessons(for: CourseWatchSummary(done: 9, total: 3, remainingMinutes: 0, unknownDurationCount: 0)).count == 3)
        #expect(MenuPanelModel.durationText(65) == "1 h 05")
        #expect(MenuPanelModel.durationText(45) == "45 min")
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(MenuPanelModel.nextAttempt(lastRun: now.addingTimeInterval(-60), interval: 3600, automatic: true, now: now) == now.addingTimeInterval(3540))
        #expect(MenuPanelModel.nextAttempt(lastRun: now.addingTimeInterval(-7200), interval: 3600, automatic: true, now: now) == now)
        #expect(MenuPanelModel.nextAttempt(lastRun: now, interval: 3600, automatic: false, now: now) == nil)
        let summary = SyncCompletionSummary(completedAt: now, added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 1, perCourse: [
            CourseSyncCount(courseID: 1, courseFolder: "A", added: 1, updated: 0),
            CourseSyncCount(courseID: 2, courseFolder: "Parallel", added: 0, updated: 0, courseFailure: "timeout"),
        ])
        #expect(MenuPanelModel.failedCourse(summary, abbreviations: [2: "PC"]) == "PC")
        #expect(MenuPanelModel.failedCourse(summary, abbreviations: [:]) == "Parallel")
    }

    /// A course that failed in the last run and was then deselected no longer marks the panel as
    /// failing; a failing course still selected is reported. Mutation: ignore `enabledIDs`.
    @Test func failedCourseIgnoresDeselectedCourses() {
        let summary = SyncCompletionSummary(completedAt: Date(timeIntervalSince1970: 10_000), added: 0, updated: 0, unchanged: 0, preservedLocal: 0, conflicts: 0, failures: 2, perCourse: [
            CourseSyncCount(courseID: 1, courseFolder: "Gone", added: 0, updated: 0, courseFailure: "timeout"),
            CourseSyncCount(courseID: 2, courseFolder: "Kept", added: 0, updated: 0, courseFailure: "timeout"),
        ])
        #expect(MenuPanelModel.failedCourse(summary, abbreviations: [:], enabledIDs: [2]) == "Kept")
        #expect(MenuPanelModel.failedCourse(summary, abbreviations: [:], enabledIDs: [3]) == nil)
        #expect(MenuPanelModel.failedCourse(summary, abbreviations: [:], enabledIDs: []) == nil)
    }

    /// «In aula» ticks the newest lecture that is known, not done and editable. Mutation: pick
    /// the oldest, or ignore `checkboxEnabled`.
    @Test func attendedLectureIsTheNewestOpenOne() {
        let old = RecmanRecording(id: "a", courseCode: naml.courseCode, academicYear: 2026, title: "1", recordedAt: Date(timeIntervalSince1970: 1), kind: "", duration: "", size: nil, previewURL: URL(string: "https://example.invalid/a")!)
        let mid = RecmanRecording(id: "b", courseCode: naml.courseCode, academicYear: 2026, title: "2", recordedAt: Date(timeIntervalSince1970: 2), kind: "", duration: "", size: nil, previewURL: URL(string: "https://example.invalid/b")!)
        let new = RecmanRecording(id: "c", courseCode: naml.courseCode, academicYear: 2026, title: "3", recordedAt: Date(timeIntervalSince1970: 3), kind: "", duration: "", size: nil, previewURL: URL(string: "https://example.invalid/c")!)
        let open = RecordingsPresentation.WatchRow(known: true, fraction: 0, completed: false, pending: false, canEdit: true)
        let done = RecordingsPresentation.WatchRow(known: true, fraction: 1, completed: true, pending: false, canEdit: true)
        let locked = RecordingsPresentation.WatchRow(known: true, fraction: 0, completed: false, pending: true, canEdit: true)
        #expect(MenuPanelModel.attendedLecture([old, mid, new]) { _ in open } == new)
        #expect(MenuPanelModel.attendedLecture([old, mid, new]) { $0.id == "c" ? done : open } == mid)
        #expect(MenuPanelModel.attendedLecture([old, mid, new]) { $0.id == "a" ? open : locked } == old)
        #expect(MenuPanelModel.attendedLecture([old]) { _ in .unknown } == nil)
    }

    // MARK: Controller

    /// Which clicks leave the panel open (their effect shows in place) and which close it.
    /// Mutation: close on Sync or on «In aula».
    @Test func closesPanelOnlyForActionsThatLeaveIt() {
        for action: MenuPanelAction in [.synchronize, .stopSync, .setLayout(.grid), .markAttended(courseID: 1, key: naml), .markRecordingDone(courseID: 1, key: naml, recordingID: "a"), .undoAttended(courseID: 1)] {
            #expect(!MenuPanelController.closesPanel(action), "\(action)")
        }
        for action: MenuPanelAction in [.primary, .banner(.resolve), .openCourse(1), .openCourseFiles(1), .signInPolimi, .openApp, .openFolder, .openSettings, .quit] {
            #expect(MenuPanelController.closesPanel(action), "\(action)")
        }
    }

    /// The panel's «Esci» goes through `performMenuQuit`: the sync is drained before
    /// `terminate`, never a bare terminate. Mutation: call `terminate` before awaiting the drain,
    /// or return nil for `.quit`.
    @Test(.timeLimit(.minutes(2))) func panelQuitDrainsBeforeItTerminates() async throws {
        let controller = try makeController()
        var drainedWhenTerminated: Bool?
        let task = try #require(MenuPanelController.perform(.quit, authentication: controller) { drainedWhenTerminated = controller.menuQuitDrained })
        #expect(drainedWhenTerminated == nil, "nothing terminates before the drain")
        await task.value
        #expect(drainedWhenTerminated == true)
    }

    /// The view's dispatch hops: the handler never runs inside the call, only after a main-actor
    /// turn. Mutation: call the handler synchronously in `makeDispatcher`.
    @Test func dispatcherHopsToTheMainActor() async {
        var received: [MenuPanelAction] = []
        let dispatch = MenuPanelController.makeDispatcher { received.append($0) }
        dispatch(.openApp)
        #expect(received.isEmpty, "nothing ran before the hop")
        for _ in 0..<20 where received.isEmpty { await Task.yield() }
        #expect(received == [.openApp])
    }

    /// A right click or Control-click opens today's menu; a plain left click the panel.
    /// Mutation: ignore Control, or test the wrong button bit.
    @Test func secondaryClickIsRightOrControl() {
        #expect(StatusItemController.isSecondaryClick(pressedButtons: 0b10, modifiers: []))
        #expect(StatusItemController.isSecondaryClick(pressedButtons: 0b01, modifiers: .control))
        #expect(!StatusItemController.isSecondaryClick(pressedButtons: 0b01, modifiers: []))
        #expect(!StatusItemController.isSecondaryClick(pressedButtons: 0b01, modifiers: .command))
    }

    @Test func statusItemPressLeavesDismissalToTheToggle() {
        let frame = NSRect(x: 1200, y: 875, width: 24, height: 24)
        let notification = Notification(name: NSWindow.didResignKeyNotification)
        let closeCount = OSAllocatedUnfairLock(initialState: 0)
        let close: @Sendable () -> Void = { closeCount.withLock { $0 += 1 } }
        MenuPanelController.makeResignObserver(buttonFrame: frame, close: close, mousePress: { NSPoint(x: 1212, y: 887) })(notification)
        #expect(closeCount.withLock { $0 } == 0)
        MenuPanelController.makeResignObserver(buttonFrame: frame, close: close, mousePress: { NSPoint(x: 1188, y: 887) })(notification)
        MenuPanelController.makeResignObserver(buttonFrame: frame, close: close, mousePress: { nil })(notification)
        #expect(closeCount.withLock { $0 } == 2)
    }

    /// The panel hangs 6 pt under the icon with the icon 150 pt from its right edge, inside the
    /// screen. Mutation: drop the clamp or the offset.
    @Test func panelFrameHangsUnderTheIcon() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let frame = MenuPanelController.frame(size: NSSize(width: 380, height: 500), anchor: NSRect(x: 1200, y: 875, width: 24, height: 24), screen: screen)
        #expect(frame.maxY == 869 && frame.minX == 1212 - 230)
        let clamped = MenuPanelController.frame(size: NSSize(width: 380, height: 500), anchor: NSRect(x: 1420, y: 875, width: 24, height: 24), screen: screen)
        #expect(clamped.maxX == 1432)
    }

    /// The controller pushes the open panel once per change and never while it is closed (quiet
    /// at rest); the icon and the banner follow remote changes in the same turn. Mutations: push while closed; drop the identical-snapshot guard; drop the `remoteChanges`
    /// refresh.
    @Test func controllerPushesOnlyToTheOpenPanel() throws {
        let controller = try makeController()
        controller.setCoursesForTesting(MenuPanelPreview.courses)
        controller.setEnabledCourseIDsForTesting([101, 102])
        var panels: [MenuPanelSnapshot] = []
        var icons: [MenuBarIconState] = []
        controller.onMenuPanelChange = { panels.append($0) }
        controller.onMenuBarIconChange = { icons.append($0) }
        controller.setSyncStateForTesting(.synced(ShellPreview.lastSync))
        #expect(panels.isEmpty, "a closed panel is never pushed")

        controller.refreshMenuPanel()
        controller.isMenuPanelShown = true
        #expect(controller.menuBarSnapshot.panel.cards.map(\.id) == [101, 102])
        controller.setConflictsForTesting([], remoteChanges: ShellPreview.pendingChanges)
        #expect(panels.count == 1)
        #expect(panels.last?.banner?.action == .banner(.resolve), "remote changes count as choices to make")
        #expect(controller.menuBarSnapshot.iconState == .needsYou)
        controller.setConflictsForTesting([], remoteChanges: ShellPreview.pendingChanges)
        #expect(panels.count == 1, "an identical panel is not pushed again")
        controller.setSyncStateForTesting(.syncing)
        #expect(icons.last == .syncing(progress: nil))
        #expect(panels.last?.header.button == .stop)
    }

    @Test func manualLessonsUpdatePanelAndCombineWithArchive() throws {
        let controller = try makeController()
        let manualOnly = RemoteCourseSummary(id: 200, shortName: "NMPDE", displayName: "NMPDE", isVisible: true, startDate: nil, endDate: nil)
        controller.setCoursesForTesting([MenuPanelPreview.courses[0], manualOnly])
        controller.setEnabledCourseIDsForTesting([101, 200])
        controller.setMenuPanelRecordingsForTesting(enabled: true)
        let archiveKey = try #require(RecmanCourseKey(course: MenuPanelPreview.courses[0]))
        controller.setWatchSummariesForTesting([archiveKey: CourseWatchSummary(done: 1, total: 2, remainingMinutes: 10, unknownDurationCount: 0)])
        var lessons = ManualWebexLessons()
        _ = try lessons.add(link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/1234567890abcdef1234567890abcdef", title: "One", courseName: "NMPDE", courseID: 200)
        _ = try lessons.add(link: "https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/abcdef1234567890abcdef1234567890", title: "Two", courseName: "NAML", courseID: 101)
        controller.setPanelManualLessonsForTesting(lessons)
        let initial = controller.menuPanelInputs()
        #expect(initial.courses.first { $0.id == 101 }?.summary?.total == 3)
        let manual = try #require(initial.courses.first { $0.id == 200 })
        #expect(manual.summary?.total == 1)
        let card = MenuPanelModel.card(manual, inputs: initial)
        #expect(card.mark == nil)
        #expect(card.action == .course(tr("Apri lezioni", "Open lessons")))
        controller.setWatchSummariesForTesting([:])
        var linked = lessons.lessons[1]
        linked.progress = RecordingWatchProgress.setManual(nil, done: true)
        let replaced = lessons.replace(linked)
        #expect(replaced)
        controller.setPanelManualLessonsForTesting(lessons)
        let partial = controller.menuPanelInputs()
        let incomplete = try #require(partial.courses.first { $0.id == 101 })
        #expect(incomplete.archiveUnknown)
        #expect(MenuPanelModel.card(incomplete, inputs: partial).action == .course(tr("Apri lezioni", "Open lessons")))
        controller.refreshMenuPanel()
        controller.isMenuPanelShown = true
        var updates: [MenuPanelSnapshot] = []
        controller.onMenuPanelChange = { updates.append($0) }
        lessons.remove(id: lessons.lessons[0].id)
        controller.setPanelManualLessonsForTesting(lessons)
        let updated = try #require(updates.last?.cards.first { $0.id == 200 })
        #expect(updated.progress == nil)
    }

    /// At launch only the stored summaries exist (no Recman list yet): a course with stored
    /// recordings must not count its linked lessons, or the card would flash a wrong total.
    /// Mutation: build the panel from the stored lessons without `applyingVisibility`.
    @Test func panelCountsNoHiddenLinkedLessonsAtLaunch() throws {
        let controller = try makeController()
        let course = MenuPanelPreview.courses[0]
        controller.setCoursesForTesting([course])
        controller.setEnabledCourseIDsForTesting([course.id])
        controller.setMenuPanelRecordingsForTesting(enabled: true)
        let key = try #require(RecmanCourseKey(course: course))
        let found = WeBeepLinkedRecordings.lessons(courseID: course.id, links: [RemoteContentLink(moduleID: 1, moduleName: "Lecture 01 - October 25, 2026", sectionName: "R",
            url: URL(string: "https://politecnicomilano.webex.com/webappng/sites/politecnicomilano/recording/0123456789abcdef0123456789abcdef/playback")!)])
        var lessons = ManualWebexLessons()
        _ = lessons.adopt(found)
        controller.setPanelManualLessonsForTesting(lessons)
        controller.setWatchSummariesForTesting([key: CourseWatchSummary(done: 1, total: 2, remainingMinutes: 10, unknownDurationCount: 0)])
        #expect(controller.menuPanelInputs().courses.first { $0.id == course.id }?.summary?.total == 2, "Recman's stored total only")
        controller.setWatchSummariesForTesting([:])
        #expect(controller.menuPanelInputs().courses.first { $0.id == course.id }?.summary?.total == 1, "no Recman data: the linked lesson fills in")
    }

    /// The layout switch is saved and read back by the next launch. Mutation: skip the write.
    @Test func layoutIsSavedAcrossLaunches() throws {
        let defaults = try #require(UserDefaults(suiteName: "menu-panel-\(UUID().uuidString)"))
        let first = try makeController(defaults: defaults)
        first.isMenuPanelShown = true  // the switch lives in the open panel
        first.setMenuPanelLayout(.grid)
        #expect(first.menuBarSnapshot.panel.layout == .grid)
        let second = try makeController(defaults: defaults)
        #expect(second.menuPanelLayout == .grid)
    }

    private func makeController(defaults: UserDefaults? = nil) throws -> WeBeepAuthenticationController {
        let root = FileManager.default.temporaryDirectory.appending(path: "menu-panel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // The folder's id too: without both the engine has no folder, and schedules nothing.
        return WeBeepAuthenticationController(testRootURL: root, rootID: UUID(), defaults: defaults ?? UserDefaults(suiteName: "menu-panel-\(UUID().uuidString)"))
    }

    // MARK: Isolation guards (issues #30, #31)

    /// Source guard: outside comments, the panel's files and the status item contain none of
    /// the hops the hard rules forbid. Mutation: use `MainActor.assumeIsolated` or
    /// `DispatchQueue.main.async` in any of them.
    @Test func panelFilesHaveNoForbiddenHops() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BeepbarApp")
        for name in ["MenuBar/MenuPanelController.swift", "MenuBar/MenuPanelView.swift", "MenuBar/MenuPanelIcon.swift", "MenuBar/MenuPanelModel.swift", "Components/ComponentPanel.swift", "App/BeepbarApp.swift"] {
            let url = sources.appendingPathComponent(name)
            guard let source = try? String(contentsOf: url, encoding: .utf8) else {
                Issue.record("\(name) not found at \(url.path): the source guard can't run")
                continue
            }
            var code = source.split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
                .joined(separator: "\n")
            if name == "App/BeepbarApp.swift" {
                let start = try #require(code.range(of: "final class StatusItemController"))
                let end = try #require(code.range(of: "final class ConfigurationWindowController", range: start.upperBound..<code.endIndex))
                code = String(code[start.lowerBound..<end.lowerBound])
                #expect(code.contains("Task { @MainActor in panel.toggle() }"), "the click reaches the panel through the hop")
            }
            for forbidden in ["DispatchQueue.main", "assumeIsolated", "RunLoop.main.perform", "afterDelay"] {
                #expect(!code.contains(forbidden), "\(name) must not use \(forbidden) (issue #30)")
            }
        }
    }

    /// Compile-time guard, never run: what AppKit calls is callable from a nonisolated
    /// synchronous context. Marking any of these `@MainActor` (the issue #30 crash) makes this
    /// fail to compile.
    nonisolated private static func appKitEntryPointsAreNonisolated(_ status: StatusItemController, _ panel: MenuPanelController, _ event: NSEvent, _ window: MenuPanelWindow) {
        _ = window.canBecomeKey
        _ = window.canBecomeMain
        status.statusItemClicked(nil)
        _ = StatusItemController.isSecondaryClick(pressedButtons: 0, modifiers: [])
        _ = MenuBarIcon.image(for: .idle)
        let close: @Sendable () -> Void = {}
        _ = MenuPanelController.makeLocalMonitor(panel: 0, button: 0, close: close)(event)
        MenuPanelController.makeGlobalMonitor(close: close)(event)
        MenuPanelController.makeResignObserver(buttonFrame: nil, close: close)(Notification(name: NSWindow.didResignKeyNotification))
        MenuPanelController.makeClose(panel, motionToken: 0)()
        MenuPanelController.makeDispatcher { _ in }(.openApp)
    }

    /// Proves the status item toggle decision: a click on an open panel closes it, and a click
    /// right after an outside dismissal (monitor / resign key on the same mouse-down) is that same
    /// click and is ignored instead of reopening. Fails if `.ignore` is removed (the click
    /// reopens the panel) or if an open panel is not closed.
    @Test func statusItemClickTogglesAndNeverReopensAfterItsOwnDismissal() {
        typealias C = MenuPanelController
        #expect(C.toggleDecision(isShown: true, closing: false, sinceOutsideDismissal: nil) == .close)
        #expect(C.toggleDecision(isShown: false, closing: false, sinceOutsideDismissal: nil) == .open)
        // The mouse-down closed the panel just before the toggle hop ran: no close-then-reopen.
        #expect(C.toggleDecision(isShown: false, closing: false, sinceOutsideDismissal: 0.02) == .ignore)
        #expect(C.toggleDecision(isShown: true, closing: true, sinceOutsideDismissal: 0.02) == .ignore)
        // A later click opens as usual, also mid-fade of a dismissal that is old.
        #expect(C.toggleDecision(isShown: false, closing: false, sinceOutsideDismissal: 2) == .open)
        #expect(C.toggleDecision(isShown: true, closing: true, sinceOutsideDismissal: nil) == .open)
    }
}
