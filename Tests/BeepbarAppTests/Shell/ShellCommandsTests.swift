import Foundation
import struct BeepbarEngine.SyncCompletionSummary
import Testing
import BeepbarCore
import enum BeepbarEngine.CourseAbbreviation
@testable import BeepbarApp

/// The new UI's shell decisions (issue #337) as pure functions: which of the eleven sync states
/// shows, what its line says, which menu commands are enabled, and the one shortcut table the
/// menus, the window keys and the ⌘/ sheet share. Tests run with the Italian default
/// (`AppLanguage.current` is never switched here).
struct ShellCommandsTests {
    private static func summary(added: Int = 0, updated: Int = 0) -> SyncCompletionSummary {
        SyncCompletionSummary(completedAt: Date(), added: added, updated: updated, unchanged: 3, preservedLocal: 0, conflicts: 0, failures: 0)
    }

    private static func inputs(_ state: AppSyncState, _ edit: (inout ShellSyncState.Inputs) -> Void = { _ in }) -> ShellSyncState.Inputs {
        var inputs = ShellSyncState.Inputs(syncState: state, recordingsEnabled: true, lessonsToWatch: 2)
        edit(&inputs)
        return inputs
    }

    // MARK: Sync state

    /// Every one of the eleven states is reachable from real controller facts. Fails if a state
    /// becomes dead (the toolbar could never show it) or one input maps to the wrong state.
    @Test func everySyncStateHasItsTrigger() {
        let cases: [(ShellSyncState.Inputs, ShellSyncState)] = [
            (Self.inputs(.synced(Self.summary(added: 2))), .ok),
            (Self.inputs(.syncing), .syncing),
            (Self.inputs(.checking), .syncing),
            (Self.inputs(.cancelling), .syncing),
            (Self.inputs(.readyUnchecked) { $0.isSyncActive = true }, .syncing),
            (Self.inputs(.conflicts(2, nil)), .pending),
            (Self.inputs(.synced(Self.summary())) { $0.pendingChoices = 1 }, .pending),
            (Self.inputs(.synced(Self.summary())) { $0.polimiSignInNeeded = true }, .polimi),
            (Self.inputs(.loginRequired), .webeep),
            (Self.inputs(.failed(.authenticationExpired)), .webeep),
            (Self.inputs(.failed(.credentialUnavailable)), .webeep),
            (Self.inputs(.failed(.connectivity)), .offline),
            (Self.inputs(.synced(Self.summary())) { $0.dataSaverPaused = true }, .saver),
            (Self.inputs(.partial(Self.summary())), .incomplete),
            (Self.inputs(.failed(.serviceUnavailable)), .incomplete),
            (Self.inputs(.recoveryBlocked), .incomplete),
            (Self.inputs(.needsFolder), .nofolder),
            (Self.inputs(.synced(Self.summary(added: 1))) { $0.recordingsEnabled = false }, .norec),
            (Self.inputs(.synced(Self.summary())) { $0.lessonsToWatch = 0 }, .caughtup),
        ]
        for (inputs, expected) in cases {
            #expect(ShellSyncState.resolve(inputs) == expected, "\(inputs.syncState) → \(expected)")
        }
        #expect(Set(cases.map(\.1)) == Set(ShellSyncState.allCases), "every state is covered")
    }

    /// When several facts hold, the most urgent wins: a running sync over everything, a missing
    /// folder or WeBeep sign-in over pending files, pending files over Polimi, Polimi over
    /// offline, offline over Data Saver, Data Saver over an incomplete run.
    @Test func syncStatePrecedence() {
        #expect(ShellSyncState.resolve(Self.inputs(.syncing) { $0.pendingChoices = 3; $0.dataSaverPaused = true }) == .syncing)
        #expect(ShellSyncState.resolve(Self.inputs(.needsFolder) { $0.isSyncActive = true }) == .syncing, "work in progress always shows")
        #expect(ShellSyncState.resolve(Self.inputs(.needsFolder) { $0.pendingChoices = 3 }) == .nofolder)
        #expect(ShellSyncState.resolve(Self.inputs(.loginRequired) { $0.pendingChoices = 3; $0.polimiSignInNeeded = true }) == .webeep)
        #expect(ShellSyncState.resolve(Self.inputs(.failed(.connectivity)) { $0.pendingChoices = 1 }) == .pending)
        #expect(ShellSyncState.resolve(Self.inputs(.conflicts(1, nil)) { $0.polimiSignInNeeded = true }) == .pending)
        #expect(ShellSyncState.resolve(Self.inputs(.failed(.connectivity)) { $0.polimiSignInNeeded = true }) == .polimi)
        #expect(ShellSyncState.resolve(Self.inputs(.failed(.connectivity)) { $0.dataSaverPaused = true }) == .offline)
        #expect(ShellSyncState.resolve(Self.inputs(.partial(Self.summary())) { $0.dataSaverPaused = true }) == .saver)
        #expect(ShellSyncState.resolve(Self.inputs(.partial(Self.summary())) { $0.recordingsEnabled = false }) == .incomplete)
    }

    /// Polimi only matters with Recordings on; «caught up» needs a run with nothing new and a
    /// known zero to watch (an unknown count is not zero).
    @Test func upToDateVariants() {
        #expect(ShellSyncState.resolve(Self.inputs(.synced(Self.summary())) { $0.recordingsEnabled = false; $0.polimiSignInNeeded = true }) == .norec)
        #expect(ShellSyncState.resolve(Self.inputs(.synced(Self.summary())) { $0.lessonsToWatch = nil }) == .ok)
        #expect(ShellSyncState.resolve(Self.inputs(.synced(Self.summary(updated: 1))) { $0.lessonsToWatch = 0 }) == .ok)
        #expect(ShellSyncState.resolve(Self.inputs(.readyUnchecked) { $0.lessonsToWatch = 0 }) == .ok)
    }

    /// "WeBeep" is Polimi's Moodle: another university's student must not read it (#823).
    @Test func syncAndOrganizeTextsNameTheSite() {
        let details = ShellSyncPresentation.Details(failedCourse: "NAML", platform: "Moodle")
        let expired = ShellSyncPresentation.make(.webeep, details)
        let incomplete = ShellSyncPresentation.make(.incomplete, details)
        let organize = [
            CourseOrganizeDecisions.modeName(.webeep, platform: "Moodle"), CourseOrganizeDecisions.choiceTitle(.webeep, platform: "Moodle"),
            CourseOrganizeDecisions.doneTitle(layout: .webeep, moved: 1, abbreviation: "NAML", platform: "Moodle"),
            CourseOrganizeDecisions.doneText(layout: .webeep, platform: "Moodle"), CourseOrganizeDecisions.doneText(layout: .module, platform: "Moodle"),
        ].flatMap { [$0.italian, $0.english] }
        for text in [expired.line, expired.title, incomplete.subtitle, CourseOrganizeScreen.openOnSiteTitle("Moodle")] + organize {
            #expect(!text.contains("WeBeep"), "\(text)")
        }
        #expect(expired.title == "Accesso a Moodle scaduto")
        #expect(ShellSyncPresentation.make(.webeep, .init()).title == "Accesso a WeBeep scaduto")
    }

    /// The lines the toolbar and the sidebar footer show, with the prototype's copy, and the stop
    /// button only while syncing.
    @Test func syncPresentationLines() {
        let details = ShellSyncPresentation.Details(lastSync: "10:42", newFiles: 3, pendingChoices: 2, retryAt: "11:42", failedCourse: "NAML")
        let ok = ShellSyncPresentation.make(.ok, details)
        #expect(ok.line == "Aggiornato alle 10:42" && ok.tone == .ok && !ok.showsStop && ok.banner == nil)
        #expect(ok.subtitle == "alle 10:42 · 3 file nuovi")
        let syncing = ShellSyncPresentation.make(.syncing, details)
        #expect(syncing.showsStop && syncing.tone == .syncing && syncing.line == "Sincronizzazione…")
        let pending = ShellSyncPresentation.make(.pending, details)
        #expect(pending.banner?.title == "2 file da risolvere" && pending.banner?.action == .resolve && pending.tone == .warning)
        #expect(ShellSyncPresentation.make(.polimi, details).banner?.action == .signInPolimi)
        #expect(ShellSyncPresentation.make(.webeep, details).banner?.action == .signInWeBeep)
        #expect(ShellSyncPresentation.make(.nofolder, details).banner?.action == .chooseFolder)
        #expect(ShellSyncPresentation.make(.offline, details).tone == .muted)
        #expect(ShellSyncPresentation.make(.saver, details).line == "In pausa · Risparmio dati")
        let incomplete = ShellSyncPresentation.make(.incomplete, details)
        #expect(incomplete.line == "Incompleta · riprovo alle 11:42")
        #expect(incomplete.subtitle == "WeBeep non risponde per NAML · riprovo alle 11:42")
        #expect(ShellSyncPresentation.make(.caughtup, details).subtitle == "alle 10:42 · nessuna novità")
        #expect(ShellSyncPresentation.make(.ok, .init()).line == "Non ancora sincronizzato")
        for state in ShellSyncState.allCases where state != .syncing {
            #expect(!ShellSyncPresentation.make(state, details).showsStop, "\(state) offers Sincronizza ora")
        }
    }

    // MARK: Menu policy

    private static let naml = ShellCourseLink(id: 1, abbreviation: "NAML", name: "Numerical Analysis for Machine Learning", hueIndex: 0)
    private static let window = MenuCommandContext(hasWindow: true, page: .home, courses: [naml], canSynchronize: true, hasRoot: true,
                                                   showsRecordings: true, canAddWebexLesson: true)

    /// Sync now and stop never are both enabled; neither when nothing can sync.
    @Test func syncCommandsFollowTheSync() {
        var context = Self.window
        #expect(MenuCommandPolicy.isEnabled(.syncNow, in: context) && !MenuCommandPolicy.isEnabled(.stopSync, in: context))
        context.isSyncActive = true
        #expect(!MenuCommandPolicy.isEnabled(.syncNow, in: context) && MenuCommandPolicy.isEnabled(.stopSync, in: context))
        context.isSyncActive = false
        context.canSynchronize = false
        #expect(!MenuCommandPolicy.isEnabled(.syncNow, in: context) && !MenuCommandPolicy.isEnabled(.stopSync, in: context))
    }

    /// Navigation is off during onboarding; the Watchlist needs Recordings; a course must be in
    /// the synced list; back needs a history.
    @Test func navigationCommands() {
        var context = Self.window
        #expect(MenuCommandPolicy.isEnabled(.home, in: context) && MenuCommandPolicy.isEnabled(.watchlist, in: context))
        #expect(MenuCommandPolicy.isEnabled(.openCourse(1), in: context) && !MenuCommandPolicy.isEnabled(.openCourse(2), in: context))
        #expect(!MenuCommandPolicy.isEnabled(.back, in: context))
        context.canGoBack = true
        #expect(MenuCommandPolicy.isEnabled(.back, in: context))
        context.showsRecordings = false
        #expect(!MenuCommandPolicy.isEnabled(.watchlist, in: context) && !MenuCommandPolicy.isEnabled(.addWebexLesson, in: context))
        context.needsOnboarding = true
        for command in [ShellCommand.home, .news, .search, .shortcuts, .openCourse(1), .back] {
            #expect(!MenuCommandPolicy.isEnabled(command, in: context), "\(command) during onboarding")
        }
        #expect(MenuCommandPolicy.isEnabled(.settings, in: context) && MenuCommandPolicy.isEnabled(.quit, in: context))
    }

    /// Window- and page-bound commands: closing needs a window, organising a course page,
    /// the folder a root.
    @Test func pageBoundCommands() {
        var context = Self.window
        #expect(MenuCommandPolicy.isEnabled(.closeWindow, in: context) && !MenuCommandPolicy.isEnabled(.organizeFolders, in: context))
        context.page = .course(1)
        #expect(MenuCommandPolicy.isEnabled(.organizeFolders, in: context))
        #expect(context.currentCourse == Self.naml)
        context.hasRoot = false
        #expect(!MenuCommandPolicy.isEnabled(.openFolder, in: context))
        let closed = MenuCommandContext()
        #expect(!MenuCommandPolicy.isEnabled(.closeWindow, in: closed) && !MenuCommandPolicy.isEnabled(.organizeFolders, in: closed))
    }

    /// Items owned by a later slice are listed but disabled whatever the context; with
    /// `assumeWired` their own condition applies (player commands need the player, file commands
    /// a selection). Fails if a pending item became clickable with nothing behind it.
    @Test func slicePendingCommandsStayDisabled() {
        var context = Self.window
        context.page = .course(1)
        context.isPlayerOpen = true
        context.keyWindow = .player
        context.fileSelected = true
        context.lessonsSelected = 2
        let pending = ShellCommand.fixed.filter { $0.owner != nil }
        #expect(pending.contains(.rename) && pending.contains(.nextLesson) && pending.contains(.undo))
        for command in pending {
            #expect(!MenuCommandPolicy.isEnabled(command, in: context), "\(command) waits for \(command.owner ?? "")")
        }
        #expect(MenuCommandPolicy.isEnabled(.rename, in: context, assumeWired: true))
        context.fileSelected = false
        #expect(!MenuCommandPolicy.isEnabled(.rename, in: context, assumeWired: true))
        #expect(MenuCommandPolicy.isEnabled(.playPause, in: context))
        context.isPlayerOpen = false
        #expect(!MenuCommandPolicy.isEnabled(.playPause, in: context))
        #expect(!MenuCommandPolicy.isEnabled(.markDone, in: context), "study commands require the Lecture page")
    }

    /// The menus' enabled flags come from the policy, so the two cannot disagree.
    @Test func menuItemsUseThePolicy() {
        var context = Self.window
        context.isSyncActive = true
        for menu in ShellMenuID.allCases {
            for case .item(let item) in ShellMenuCatalog.entries(menu, context: context) {
                #expect(item.isEnabled == MenuCommandPolicy.isEnabled(item.command, in: context), "\(menu) \(item.command)")
            }
        }
        let file = ShellMenuCatalog.entries(.file, context: context)
        #expect(file.contains { if case .item(let item) = $0 { item.command == .stopSync } else { false } }, "the File menu offers Ferma while syncing")
    }

    // MARK: Shortcut table

    /// No two commands bound by the window share a ⌘ shortcut (Sincronizza ora and Ferma differ),
    /// and the courses' ⌘4… follow the sidebar order.
    @Test func windowShortcutsAreUnique() {
        let courses = (1...7).map { ShellCourseLink(id: Int64($0), abbreviation: "C\($0)", name: "Course \($0)", hueIndex: 0) }
        var context = Self.window
        context.courses = courses
        let items = ShellMenuCatalog.windowKeyCommands(context: context)
        let combos = items.compactMap(\.shortcut)
        #expect(combos.count == Set(combos).count, "duplicate shortcuts: \(combos.map(\.menuGlyph))")
        #expect(items.allSatisfy { $0.shortcut?.bindsInMenu == true })
        #expect(items.contains { $0.command == .stopSync } && items.contains { $0.command == .syncNow } && items.contains { $0.command == .back })
        let courseKeys = items.filter { if case .openCourse = $0.command { true } else { false } }.map { $0.shortcut?.menuGlyph }
        #expect(courseKeys == ["⌘4", "⌘5", "⌘6", "⌘7", "⌘8", "⌘9"], "the seventh course has no digit")
        #expect(items.first { $0.command == .home }?.shortcut == .command("1"))
        #expect(items.first { $0.command == .watchlist }?.shortcut == .command("2"))
        #expect(items.first { $0.command == .news }?.shortcut == .command("3"))
    }

    /// The ⌘/ sheet shows each command's own shortcut, never a copy, and every command a menu
    /// shows with a ⌘ key is either on the sheet or a course/menu-only item.
    @Test func sheetAndMenusShareOneTable() {
        let rows = ShellShortcutTable.groups.flatMap(\.rows)
        #expect(ShellShortcutTable.groups.map(\.title) == ["Ovunque", "File", "Lezioni"])
        for row in rows where !row.commands.isEmpty {
            #expect(row.keys == ShellShortcutTable.mergedTokens(row.commands.compactMap(\.shortcut)), "\(row.label)")
        }
        #expect(rows.first { $0.commands == [.home, .watchlist, .news] }?.keys == ["⌘", "1–3"])
        #expect(rows.first { $0.commands == [.previewPrevious, .previewNext] }?.keys == ["←", "→"])
        #expect(rows.first { $0.commands == [.zoomIn, .zoomOut] }?.keys == ["⌘", "+", "−"])
        #expect(rows.first { $0.commands == [.shortcuts] }?.keys == ["⌘", "/"])
        let onSheet = Set(rows.flatMap(\.commands))
        let menuOnly: Set<ShellCommand> = [.toggleNextLessons, .quit, .toggleSidebar, .closeWindow, .showInFinder, .nextLesson, .copyLessonLink, .openWithDefaultApp, .selectAllToWatch]
        for command in ShellCommand.fixed where command.shortcut?.bindsInMenu == true {
            #expect(onSheet.contains(command) || menuOnly.contains(command), "\(command) has a ⌘ key but is not on the sheet")
        }
    }

    @Test func keyCombosDescribeThemselves() {
        #expect(KeyCombo.command("o", .shift).menuGlyph == "⇧⌘O")
        #expect(KeyCombo(key: .space).tokens == ["Spazio"])
        #expect(!KeyCombo(key: .space).bindsInMenu, "bare keys stay with the focused control")
        #expect(ShellShortcutTable.mergedTokens([.command("1"), .command("3")]) == ["⌘", "1", "3"], "not consecutive: no range")
        #expect(ShellShortcutTable.mergedTokens([.command("r"), KeyCombo(key: .space)]) == ["⌘", "R", "Spazio"])
    }

    // MARK: Sidebar and courses

    /// Short names the sidebar and menus use: the code before « - », brackets and connecting
    /// words go; single words keep four letters.
    @Test func courseAbbreviations() {
        #expect(CourseAbbreviation.make("Numerical Analysis for Machine Learning") == "NAML")
        #expect(CourseAbbreviation.make("054307 - Parallel Computing [2025-26]") == "PC")
        #expect(CourseAbbreviation.make("Quantum Physics (Ing. Fisica)") == "QP")
        #expect(CourseAbbreviation.make("Economia e organizzazione aziendale") == "EOA")
        #expect(CourseAbbreviation.make("Fisica") == "FISI")
        #expect(CourseAbbreviation.make("") == "")
    }

    @Test func firstCoursePickerStartsWithAllAndHonorsIndividualChoices() {
        var selection = FirstCourseSelection(ids: [1, 2, 3])
        #expect(selection.selected == [1, 2, 3])
        selection.set(2, enabled: false)
        #expect(selection.selected == [1, 3])
        // A refresh must not add an unseen new course or submit a removed course (#1064).
        selection.reconcile(ids: [1, 2, 4])
        #expect(selection.selected == [1])
        selection.setAll(false, ids: [1, 2, 4])
        #expect(selection.selected.isEmpty)
        selection.setAll(true, ids: [1, 2, 4])
        #expect(selection.selected == [1, 2, 4])
    }

    @Test func issue1064SidebarMarksOnlyCoursesWithAnAttributedFailure() {
        let failure = FailedSyncItem(id: "a", name: "a.pdf", reason: "I/O")
        let refused = FailedSyncItem(id: "b", name: "b.pdf", reason: "404", refused: true)
        let summary = SyncCompletionSummary(completedAt: .distantPast, added: 0, updated: 0, unchanged: 0,
            preservedLocal: 0, conflicts: 0, failures: 3, perCourse: [
                CourseSyncCount(courseID: 1, courseFolder: "A", added: 0, updated: 0, courseFailure: "Offline"),
                CourseSyncCount(courseID: 2, courseFolder: "B", added: 0, updated: 0, failedItems: [failure]),
                CourseSyncCount(courseID: 3, courseFolder: "C", added: 0, updated: 0, failedItems: [refused]),
                CourseSyncCount(courseID: 4, courseFolder: "D", added: 0, updated: 0)
            ])
        #expect(ShellSidebar.failedCourseIDs(summary) == [1, 2])
        #expect(ShellSidebar.failedCourseIDs(nil).isEmpty)
    }

    /// Synced courses in «Corsi», the rest in «Non sincronizzati», in the given order, filtered
    /// by the query on either name; colours do not change when the query hides a course.
    @Test func sidebarGroups() {
        let courses: [(id: Int64, name: String)] = [(3, "Parallel Computing"), (1, "Numerical Analysis for Machine Learning"), (2, "Fisica Tecnica")]
        let all = ShellSidebarModel.groups(courses: courses, enabledIDs: [1, 3], newCounts: [3: 4])
        #expect(all.synced.map(\.id) == [3, 1] && all.unsynced.map(\.id) == [2])
        #expect(all.synced.first?.newCount == 4 && all.synced.last?.newCount == 0)
        let filtered = ShellSidebarModel.groups(courses: courses, enabledIDs: [1, 3], query: "naml")
        #expect(filtered.synced.map(\.id) == [1] && filtered.unsynced.isEmpty)
        #expect(filtered.synced.first?.hueIndex == all.synced.last?.hueIndex)
        #expect(ShellSidebarModel.groups(courses: courses, enabledIDs: [], query: "tecnica").unsynced.map(\.id) == [2])
    }

    @Test func webURLOpensTheCoursePage() throws {
        let base = try #require(URL(string: "https://webeep.polimi.it/"))
        #expect(CourseOrganizeScreen.webURL(base: base, courseID: 42).absoluteString == "https://webeep.polimi.it/course/view.php?id=42")
    }
}

// MARK: Codex review round 1 (#337)

extension ShellCommandsTests {
    /// P1-2: the player's commands follow the key window, not just an open player. With a lecture
    /// playing behind Settings or the main window, ⌘−, Space and F must stay with those windows.
    /// Fails if the policy goes back to `isPlayerOpen` alone.
    @Test func playerCommandsNeedThePlayerWindowKey() {
        var context = Self.window
        context.isPlayerOpen = true
        let playerCommands: [ShellCommand] = [.playPause, .back10, .forward10, .faster, .slower, .fullScreen, .zoomIn, .zoomOut]
        for key: ShellWindowRole? in [.main, .settings, nil] {
            context.keyWindow = key
            for command in playerCommands {
                #expect(!MenuCommandPolicy.isEnabled(command, in: context), "\(command) with \(String(describing: key)) key")
            }
            #expect(!MenuCommandPolicy.isEnabled(.markDone, in: context, assumeWired: true), "no lesson selected, player not key")
        }
        context.keyWindow = .player
        for command in playerCommands {
            #expect(MenuCommandPolicy.isEnabled(command, in: context), "\(command) with the player key")
        }
        #expect(!MenuCommandPolicy.isEnabled(.markDone, in: context), "native Done is button-only")
        context.isPlayerOpen = false
        #expect(!MenuCommandPolicy.isEnabled(.playPause, in: context), "a key role without a player enables nothing")
        // Player first: it is the only one of the three that can be key at once with another.
        #expect(ShellWindowRole.keyRole(mainIsKey: true, settingsIsKey: false, playerIsKey: true) == .player)
        #expect(ShellWindowRole.keyRole(mainIsKey: false, settingsIsKey: true, playerIsKey: false) == .settings)
        #expect(ShellWindowRole.keyRole(mainIsKey: true, settingsIsKey: false, playerIsKey: false) == .main)
        #expect(ShellWindowRole.keyRole(mainIsKey: false, settingsIsKey: false, playerIsKey: false) == nil)
    }

    /// P1-3: «Apri con l'app predefinita» (⌘↓) and «Mostra nel Finder» (⌥⌘R) are wired to the
    /// file selected in Novità: enabled only with a selection, only while Novità is shown, named
    /// in the File menu, and dispatched to today's Activity call with the right flag. Fails if the
    /// items go back to a pending slice, ignore the page, or swap their Finder flag.
    @Test func fileCommandsActOnTheNewsSelection() {
        let file = ShellSelectedFile(id: "remote-42", name: "Lezione 3.pdf")
        #expect(ShellCommand.openWithDefaultApp.owner == nil && ShellCommand.showInFinder.owner == nil)
        var context = Self.window
        context.page = .news
        #expect(!MenuCommandPolicy.isEnabled(.openWithDefaultApp, in: context) && !MenuCommandPolicy.isEnabled(.showInFinder, in: context))
        context.selectedFile = ShellCommandCenter.menuSelection(page: .news, activitySelection: file)
        context.fileSelected = context.selectedFile != nil
        #expect(MenuCommandPolicy.isEnabled(.openWithDefaultApp, in: context) && MenuCommandPolicy.isEnabled(.showInFinder, in: context))
        let entries = ShellMenuCatalog.entries(.file, context: context)
        #expect(entries.contains(.header("Lezione 3.pdf")), "the File menu names the selected file")
        #expect(ShellCommandCenter.menuSelection(page: .home, activitySelection: file) == nil, "a selection left in Novità is not opened from Home")
        #expect(ShellCommandCenter.menuSelection(page: nil, activitySelection: file) == nil)
        let open = ShellCommandCenter.fileRequest(.openWithDefaultApp, file: file)
        #expect(open?.id == "remote-42" && open?.name == "Lezione 3.pdf" && open?.showInFinder == false)
        let finder = ShellCommandCenter.fileRequest(.showInFinder, file: file)
        #expect(finder?.id == "remote-42" && finder?.showInFinder == true)
        #expect(ShellCommandCenter.fileRequest(.rename, file: file) == nil)
        #expect(ShellCommand.openWithDefaultApp.shortcut?.menuGlyph == "⌘↓" && ShellCommand.showInFinder.shortcut?.menuGlyph == "⌥⌘R")
    }

    /// P1-4: a sidebar filtered by the search keeps each course's own ⌘-digit, the one the Vista
    /// menu and the window keys bind. Fails if the digits are numbered from the filtered list.
    @Test func filteredSidebarKeepsTheUnfilteredDigits() {
        let courses = ["NAML", "AMSC", "PC", "NMPDE", "QP"].enumerated().map {
            ShellCourseLink(id: Int64($0.offset + 1), abbreviation: $0.element, name: $0.element, hueIndex: 0)
        }
        let filtered = courses.filter { $0.abbreviation == "PC" || $0.abbreviation == "QP" }
        #expect(ShellShortcutTable.sidebarGlyphs(shown: filtered, unfiltered: courses) == [3: "⌘6", 5: "⌘8"])
        #expect(ShellShortcutTable.sidebarGlyphs(shown: courses, unfiltered: courses)[1] == "⌘4")
        // The window key that opens PC is the same digit.
        #expect(ShellShortcutTable.command(forDigit: 6, courses: courses.map(\.id)) == .openCourse(3))
    }

    /// P2-1: every shortcut of the prototype's menus (`menuDefs`) and ⌘/ sheet (`keyGroups`) in
    /// `docs/new-ui/design/Prototipo.dc.html`, written out here rather than derived from the code,
    /// so a changed or dropped key fails against the design (⌘A was missing).
    @Test func shortcutsMatchThePrototype() {
        let prototype: [(ShellCommand, String)] = [
            (.settings, "⌘,"), (.quit, "⌘Q"),
            (.syncNow, "⌘R"), (.stopSync, "⌘."), (.addWebexLesson, "⌘N"),
            (.preview, "Spazio"), (.previewPrevious, "←"), (.previewNext, "→"),
            (.openWithDefaultApp, "⌘↓"), (.showInFinder, "⌥⌘R"), (.rename, "⏎"), (.moveToTrash, "⌘⌫"),
            (.openFolder, "⇧⌘O"), (.closeWindow, "⌘W"),
            (.undo, "⌘Z"), (.selectAllToWatch, "⌘A"), (.deselect, "esc"), (.search, "⌘F"),
            (.home, "⌘1"), (.watchlist, "⌘2"), (.news, "⌘3"),
            (.playPause, "Spazio"), (.back10, "←"), (.forward10, "→"), (.faster, ">"), (.slower, "<"),
            (.markDone, "⇧⌘D"), (.addToWatchlist, "⌘D"), (.nextLesson, "⌥⌘→"), (.fullScreen, "F"),
            (.zoomIn, "⌘+"), (.zoomOut, "⌘−"), (.copyLessonLink, "⇧⌘C"),
            (.shortcuts, "⌘/"), (.back, "⌘["),
        ]
        for (command, glyph) in prototype {
            #expect(command.shortcut?.menuGlyph == glyph, "\(command): \(command.shortcut?.menuGlyph ?? "none") instead of \(glyph)")
        }
        #expect(ShellShortcutTable.courseShortcut(position: 0)?.menuGlyph == "⌘4")
        #expect(ShellShortcutTable.courseShortcut(position: 5)?.menuGlyph == "⌘9")
        #expect(ShellShortcutTable.courseShortcut(position: 6) == nil)
    }
}

extension ShellCommandsTests {
    /// Both study commands are wired in Lezione only for the shown Lecture in the main window.
    @Test func studyMenuCommandsFollowTheLecturePage() {
        let recording = RecmanRecording(id: "lecture", courseCode: "054321", academicYear: 2026,
            title: "Fixture", recordedAt: .distantPast, kind: "", duration: "", size: nil,
            previewURL: URL(string: "https://example.invalid/lecture")!)
        var context = MenuCommandContext()
        context.hasWindow = true
        context.showsRecordings = true
        context.keyWindow = .main
        context.page = .lecture(LectureRoute(recording: recording, courseID: 101, owner: 42))
        for command: ShellCommand in [.markDone, .addToWatchlist] {
            #expect(command.owner == nil)
            #expect(MenuCommandPolicy.isEnabled(command, in: context))
            var other = context
            other.page = .home
            #expect(!MenuCommandPolicy.isEnabled(command, in: other))
            other = context
            other.keyWindow = .settings
            #expect(!MenuCommandPolicy.isEnabled(command, in: other))
            other = context
            other.showsRecordings = false
            #expect(!MenuCommandPolicy.isEnabled(command, in: other))
        }
        #expect(ShellCommand.markDone.shortcut == .command("d", .shift))
        #expect(ShellCommand.addToWatchlist.shortcut == .command("d"))
    }
}
