import AppKit
import SwiftUI
import Foundation
import BeepbarEngine
import Testing
@testable import BeepbarApp
@testable import BeepbarCore

/// Synthetic, in-memory fixtures: none of these tests resolves, opens or writes a real file.
struct NewsModelTests {
    /// #918 A11-F02: playing a lesson in News with an expired Polimi session starts the sign-in
    /// instead of doing nothing.
    @MainActor @Test func playingALessonWithoutASessionSignsIn() {
        var calls: [String] = []
        let signIn = { calls.append("signIn") }, play = { calls.append("play") }
        NewsScreen.playLesson(access: .needsSignIn(nil), signIn: signIn, play: play)
        NewsScreen.playLesson(access: .ready, signIn: signIn, play: play)
        #expect(calls == ["signIn", "play"])
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }
    private let today = Date(timeIntervalSince1970: 1_800_000_000)
    private func summary() -> SyncCompletionSummary {
        let first = CourseSyncCount(courseID: 1, courseFolder: "Course 1", added: 1, updated: 1,
            items: [SyncedItem(id: "new", name: "New.pdf", kind: .added), SyncedItem(id: "updated", name: "Updated.pdf", kind: .updated)],
            failedItems: [FailedSyncItem(id: "failure", name: "Failed.pdf", reason: "Synthetic failure")], courseFailure: "Synthetic course failure",
            movedItems: [MovedSyncItem(id: "moved", name: "Moved.pdf", folder: "Archive", outcome: .moved),
                         MovedSyncItem(id: "kept", name: "Kept.pdf", folder: "Archive", outcome: .keptEdited)])
        let second = CourseSyncCount(courseID: 2, courseFolder: "Course 2", added: 1, updated: 0,
            items: [SyncedItem(id: "new", name: "Another.pdf", kind: .added)])
        return SyncCompletionSummary(completedAt: today, added: 2, updated: 1, unchanged: 0,
            preservedLocal: 1, conflicts: 0, failures: 2, perCourse: [first, second])
    }
    private func change(_ kind: RemoteChange.Kind, edited: Bool = true) throws -> RemoteChange {
        RemoteChange(rootID: UUID(), courseID: 1, remoteID: "synthetic", kind: kind,
                     relativePath: try RelativePath("Course/Notes.pdf"), targetPath: try RelativePath("Course/Archive/Notes.pdf"),
                     newRemoteID: kind == .reuploaded ? "new" : nil, localSHA256: "local", isLocallyModified: edited, detectedAt: today)
    }
    private func conflict() throws -> ConflictRecord {
        ConflictRecord(id: UUID(), rootID: UUID(), remoteID: "conflict", relativePath: try RelativePath("Course/Homework.ipynb"),
            incomingPath: try RelativePath(internal: ".beepbar/conflicts/synthetic"), baseSHA256: "base", localSHA256: "local",
            remoteSHA256: "remote", remoteRevision: "2", detectedAt: today, status: .open)
    }

    /// All last-sync rows survive, with their original IDs, failure reasons and current folder.
    /// A summary containing only errors or moves must not quietly turn into an empty materials page.
    @Test func materialsPreserveEveryActivityRowAndOpenTarget() throws {
        let value = summary()
        let original = ActivityTableModel.rows(summary: value, filter: .all, courseNames: [1: "First", 2: "Second"])
        let items = NewsModel.materials(summary: value, courseNames: [1: "First", 2: "Second"], platform: "WeBeep")
        #expect(items.compactMap(\.activity) == original)
        #expect(items.count == 7)
        #expect(Set(items.map(\.id)).count == 7)
        #expect(items.first?.subtitle == "Synthetic course failure")
        #expect(items.first?.file == nil)
        let moved = try #require(items.first { $0.change == .moved })
        #expect(moved.file == ShellSelectedFile(id: "moved", name: "Moved.pdf"))
        #expect(moved.activity?.folder == "Archive")
        #expect(items.first { $0.change == .failed }?.file == nil)
    }

    /// The board has three full-width cards: a wide page must not reserve an empty fourth column.
    @Test func pendingGridCapsAtThreeAndWrapsNarrowWindows() {
        #expect(NewsMetrics.columns(width: 1008) == 3)
        #expect(NewsMetrics.columns(width: 720) == 2)
        #expect(NewsMetrics.columns(width: 400) == 1)
    }

    /// Status badges count only actual new/updated files, while the list still includes errors.
    /// News names a lesson added by hand by its title alone (#918): it has no number to show.
    @Test func aLessonWithoutANumberIsItsTitle() {
        let recording = RecmanRecording(id: "a", courseCode: "058167", academicYear: 2026, title: "Linked",
                                        recordedAt: Date(timeIntervalSince1970: 0), kind: "Lezione", duration: "", size: nil,
                                        previewURL: URL(string: "https://onlineservices.polimi.it/")!)
        #expect(NewsModel.lessonTitle(recording, number: nil) == "Linked")
        #expect(NewsModel.lessonTitle(recording, number: 3) == "Lezione 3 · Linked")
    }

    @Test func fileBadgeExcludesProblemAndMoveNotices() {
        let items = NewsModel.materials(summary: summary(), courseNames: [:], platform: "WeBeep")
        #expect(NewsModel.fileCount(items) == 3)
    }

    /// Visible words are checked independently of IDs: swapping labels would otherwise let a
    /// “Keep Mine” button call Use Remote while a callback-only test stayed green.
    @Test func visibleChoiceLabelsMapToExistingActions() throws {
        let conflictEntry = NewsPending.conflict(try conflict())
        let moved = NewsPending.remote(try change(.moved))
        let removed = NewsPending.remote(try change(.removed))
        let uploaded = NewsPending.remote(try change(.reuploaded))
        let expected: [(NewsPending, [(String, NewsChoice)])] = [
            (conflictEntry, [("Mantieni la mia", .conflict(.keepLocal)), ("Usa la versione remota", .conflict(.useRemote))]),
            (moved, [("Sposta la mia versione", .remote(.moveMine)), ("Lascia qui", .remote(.leaveHere))]),
            (removed, [("Tieni", .remote(.keep)), ("Sposta nel Cestino", .remote(.trash))]),
            (uploaded, [("Sostituisci la copia nuova con la mia versione", .remote(.replaceNewCopy)),
                        ("Tieni entrambe", .remote(.keepBoth)), ("Sposta la mia nel Cestino", .remote(.trash))])
        ]
        for (pending, choices) in expected {
            #expect(pending.choices == choices.map { $0.1 })
            for (label, action) in choices { #expect(action.title(for: pending) == label) }
        }
    }

    /// Calendar days sort newest first but a day's rows retain the summary's course/file order.
    /// In particular the board's 09:58 row must stay ahead of its 10:41 row.
    @Test func groupsSortDaysAndKeepBoardOrderWithinEachDay() {
        let rows = NewsModel.materials(summary: summary(), courseNames: [:], platform: "WeBeep")
        let old = NewsItem(id: "old", courseID: 1, title: "Older.pdf", subtitle: "", date: today.addingTimeInterval(-172800), activity: rows[1].activity)
        let yesterday = NewsItem(id: "yesterday", courseID: 1, title: "Yesterday.pdf", subtitle: "", date: today.addingTimeInterval(-86400), activity: rows[1].activity)
        let grouped = NewsModel.groups(items: [old] + rows + [yesterday], tab: .all, filter: .all, calendar: calendar)
        #expect(grouped.count == 3)
        #expect(grouped.map { $0.items.count } == [7, 1, 1])
        #expect(grouped[0].items.map(\.id) == rows.map(\.id))
        #expect(grouped[0].title(now: today, calendar: calendar) == "Oggi")
        #expect(grouped[1].title(now: today, calendar: calendar) == "Ieri")
    }

    /// Every retained filter yields exactly the old rows, including kept copies under Problems
    /// and moves only under All; board tabs never cause a pending choice to disappear from its model.
    @Test func lastSyncFiltersMatchActivityExactly() throws {
        let value = summary()
        let rows = NewsModel.materials(summary: value, courseNames: [:], platform: "WeBeep")
        let lesson = NewsItem(id: "lesson", courseID: 1, title: "Lesson", subtitle: "", date: today, activity: nil, lessonID: "lesson")
        for tab in NewsTab.allCases {
            for filter in ActivityFilter.allCases {
                let visible = NewsModel.groups(items: rows + [lesson], tab: tab, filter: filter, calendar: calendar).flatMap(\.items)
                let expected = tab == .lessons || tab == .resolve ? [] : ActivityTableModel.rows(summary: value, filter: filter, courseNames: [:])
                #expect(visible.compactMap(\.activity) == expected)
                // New lessons follow the same membership as Activity’s new-file rows.
                let showsLesson = (tab == .all || tab == .lessons) && (filter == .all || filter == .new)
                #expect(visible.filter(\.isLesson).map(\.id) == (showsLesson ? [lesson.id] : []))
            }
        }
        #expect(NewsPending.list(conflicts: [try conflict()], changes: [try change(.removed)]).count == 2)
    }

    /// First launch, an unchanged sync and an empty filter are different truthful states.
    @Test func emptyStatesDistinguishUnknownUnchangedAndFiltered() {
        #expect(NewsModel.empty(hasSync: false, items: [], visible: []) == .noSync)
        #expect(NewsModel.empty(hasSync: true, items: [], visible: []) == .upToDate)
        let items = NewsModel.materials(summary: summary(), courseNames: [:], platform: "WeBeep")
        #expect(NewsModel.empty(hasSync: true, items: items, visible: []) == .filtered)
        #expect(NewsModel.empty(hasSync: true, items: items, visible: NewsModel.groups(items: items, tab: .all, filter: .all, calendar: calendar)) == .none)
    }

    /// All existing help copy survives, including the two different Trash outcomes.
    @Test func pendingCopyMatchesCurrentChoices() throws {
        let expected: [(NewsPending, [String])] = [
            (.conflict(try conflict()), ["La copia sul Mac resta com’è", "Sostituisce la copia locale"]),
            (.remote(try change(.moved)), ["Con le tue modifiche; se il nome è preso, con un numero", "Gli aggiornamenti arriveranno qui"]),
            (.remote(try change(.removed)), ["Resta sul Mac come file tuo", "Si può recuperare dal Cestino"]),
            (.remote(try change(.reuploaded)), ["La copia nuova va nel Cestino", "La tua resta com’è, fuori dalla sincronizzazione", "Resta la copia nuova"])
        ]
        for (pending, subtitles) in expected {
            #expect(pending.choices.map { $0.subtitle(for: pending) } == subtitles)
        }
        #expect(NewsPending.remote(try change(.removed, edited: false)).message(platform: "WeBeep") == "Non è più su WeBeep.")
        #expect(NewsPending.remote(try change(.removed)).message(platform: "WeBeep") == "Non è più su WeBeep. L’hai modificato.")
    }

    /// Empty Lessons is about lessons, regardless of material rows or last-sync availability.
    @Test func lessonsEmptyStateNamesLessons() {
        let items = NewsModel.materials(summary: summary(), courseNames: [:], platform: "WeBeep")
        for hasSync in [false, true] {
            #expect(NewsModel.empty(hasSync: hasSync, items: items, visible: [], tab: .lessons) == .noLessons)
            #expect(NewsModel.empty(hasSync: hasSync, items: [], visible: [], tab: .lessons) == .noLessons)
        }
        let lesson = NewsItem(id: "lesson", courseID: 1, title: "Lesson", subtitle: "", date: today, activity: nil, lessonID: "lesson")
        #expect(NewsModel.empty(hasSync: true, items: [lesson], visible: [], tab: .lessons) == .filtered)
    }

    /// Destination labels use the folder name; card metadata uses the board's separators.
    @Test func pendingMetadataUsesFolderNames() throws {
        let pending = NewsPending.remote(try change(.moved))
        #expect(pending.cardSubtitle == "Course")
        #expect(pending.targetFolder == "Archive")
        #expect(pending.message(platform: "WeBeep") == "Su WeBeep ora è in “Archive”. L’hai modificato, quindi è rimasto qui.")
        #expect(NewsPending.remote(try change(.reuploaded)).message(platform: "WeBeep") == "Su WeBeep è stato ricaricato in “Archive”. La tua copia è modificata. Prima di spostarla nel Cestino o sostituire quella nuova, BeepBar verifica che il download sia disponibile.")
        let removed = RemoteChange(rootID: UUID(), courseID: 1, remoteID: "rules", kind: .removed,
            relativePath: try RelativePath("NAML/Esami/Exam.pdf"), localSHA256: "local", isLocallyModified: false)
        #expect(NewsPending.remote(removed).cardSubtitle == "NAML · Esami")
    }

    /// Yesterday has a named day, while today's lesson includes its localized clock time.
    @Test func lessonTimesUseRelativeDays() throws {
        let morning = try #require(calendar.date(bySettingHour: 9, minute: 58, second: 0, of: today))
        let lesson = NewsItem(id: "lesson", courseID: 1, title: "Lesson", subtitle: "", date: morning, activity: nil, lessonID: "lesson")
        #expect(lesson.timeText(now: morning, calendar: calendar) == "oggi 9:58")
        #expect(lesson.timeText(now: morning.addingTimeInterval(86400), calendar: calendar) == "ieri")
        #expect(lesson.timeText(now: morning.addingTimeInterval(172800), calendar: calendar) != "ieri")
    }

    /// Opening errors cannot replace a move explanation or failure reason, or erase the folder.
    @MainActor @Test func renderedProblemsKeepDetailsAndFolder() async throws {
        let items = NewsModel.materials(summary: summary(), courseNames: [:], platform: "WeBeep")
        let problems: [String?] = [nil, "Synthetic opening problem"]
        for item in items where item.change == .moved || item.change == .failed || item.change == .keptCopy {
            for problem in problems {
                let text = try await newsRenderedText(NewsMaterialRow(item: item, link: nil, selected: false,
                    problem: problem, time: "", open: {}, reveal: {}, course: {}))
                #expect(text.contains(item.subtitle))
                #expect(text.contains(item.activity?.folder ?? "missing folder"))
                if let problem { #expect(text.contains(problem)) }
            }
        }
        let component = ComponentRow(title: "File", subtitle: "Explanation", problem: "Problem") {} trailing: {}
        #expect(component.problemToken == BeepbarStyle.Tokens.warn)
    }

    /// The card is fed the detection note, board metadata and course dot, and renders its choices;
    /// the footer keeps today's promise. Static SwiftUI text is not published to an in-process
    /// accessibility walk, so the strings are checked on the exact values the card passes to
    /// `ComponentResolutionCard`, and the rendered tree proves the choices actually appear.
    @MainActor @Test func renderedPendingKeepsDetectionAndFooter() async throws {
        let record = try conflict()
        let pending = NewsPending.conflict(record)
        let card = NewsPendingCard(pending: pending, platform: "WeBeep", locked: false, resolving: false,
            resolveConflict: { _, _ in }, resolveRemote: { _, _ in }, reveal: {}, hueIndex: 1)
        #expect(pending.detectedText == "Rilevato \(record.detectedAt.relativeText)")
        #expect(NewsPending.footer == "BeepBar non sposta né cancella un file che hai modificato, e non cancella mai niente da solo: scegli tu.")
        #expect(pending.cardSubtitle.contains("Course"))
        let text = try await newsRenderedText(VStack { card; NewsPendingFooter() })
        #expect(text.contains("Mantieni la mia"))
        #expect(text.contains("Usa la versione remota"))
        let removed = RemoteChange(rootID: UUID(), courseID: 1, remoteID: "rules", kind: .removed,
            relativePath: try RelativePath("NAML/Esami/Exam.pdf"), localSHA256: "local", isLocallyModified: false)
        #expect(NewsPending.remote(removed).cardSubtitle == "NAML · Esami")
        #expect(card.subtitleDot.light == CoursePalette.hues[1].light)
        #expect(card.subtitleDot.dark == CoursePalette.hues[1].dark)
    }

    /// One parameter controls highlighting without changing option order or resolution actions.
    /// Proves the owner decision of #343: no pending choice is highlighted by default, so the
    /// page never presents a file-moving choice (e.g. sending a copy to the Trash) as the default.
    @MainActor @Test func noChoiceIsHighlightedByDefault() throws {
        let pending = NewsPending.remote(try change(.removed))
        let card = NewsPendingCard(pending: pending, platform: "WeBeep", locked: false, resolving: false,
            resolveConflict: { _, _ in }, resolveRemote: { _, _ in }, reveal: {})
        #expect(NewsMetrics.recommendedIndex == nil)
        #expect(card.recommendedIndex == nil)
        var configurable = card
        configurable.recommendedIndex = nil
        #expect(configurable.recommendedIndex == nil)
        configurable.recommendedIndex = 1
        #expect(configurable.recommendedIndex == 1)
        #expect(configurable.pending.choices == [.remote(.keep), .remote(.trash)])
    }

    /// The full source snapshot, including root/id/path, must reach exactly its existing callback.
    /// A wrong action, a swapped record, or any unavailable action is caught independently of UI copy.
    @Test func pendingChoicesDispatchOriginalRecordsAndExactActions() throws {
        let record = try conflict()
        let changes = try [change(.moved), change(.removed), change(.reuploaded)]
        let list = NewsPending.list(conflicts: [record], changes: changes)
        #expect(list.map(\.id) == [record.id] + changes.map(\.id))
        #expect(list[0].choices == [.conflict(.keepLocal), .conflict(.useRemote)])
        #expect(list[1].choices == [.remote(.moveMine), .remote(.leaveHere)])
        #expect(list[2].choices == [.remote(.keep), .remote(.trash)])
        #expect(list[3].choices == [.remote(.replaceNewCopy), .remote(.keepBoth), .remote(.trash)])
        for pending in list {
            for choice in pending.choices {
                var calls: [NewsChoice] = []
                pending.perform(choice, conflict: { received, action in
                    #expect(received == record); calls.append(.conflict(action))
                }, remote: { received, action in
                    if case .remote(let expected) = pending { #expect(received == expected) }
                    else { Issue.record("Conflict dispatched as remote") }
                    calls.append(.remote(action))
                })
                #expect(calls == [choice])
            }
        }
        var invalidCalls = 0
        list[0].perform(.remote(.trash), conflict: { _, _ in invalidCalls += 1 }, remote: { _, _ in invalidCalls += 1 })
        list[2].perform(.remote(.keepBoth), conflict: { _, _ in invalidCalls += 1 }, remote: { _, _ in invalidCalls += 1 })
        #expect(invalidCalls == 0)
    }

    /// Arrow navigation changes selection only, including ends and an absent/filtered selection.
    @Test func keyboardSelectionIsBoundedAndDoesNotNeedAFile() {
        let items = NewsModel.materials(summary: summary(), courseNames: [:], platform: "WeBeep")
        #expect(NewsModel.nextSelection(nil, step: 1, items: items) == items.first?.id)
        #expect(NewsModel.nextSelection(nil, step: -1, items: items) == items.last?.id)
        #expect(NewsModel.nextSelection(items.first?.id, step: -1, items: items) == items.first?.id)
        #expect(NewsModel.nextSelection(items.last?.id, step: 1, items: items) == items.last?.id)
        #expect(NewsModel.nextSelection(nil, step: 1, items: []) == nil)
    }

    /// Home's all-news route and the to-resolve shortcut share News, with a one-shot scroll request.
    @MainActor @Test func homeAndResolveRoutesLandOnNews() throws {
        let router = ShellRouter()
        router.go(.news)
        #expect(router.page == .news)
        #expect(!router.openedToResolve)
        router.go(.home)
        router.goToResolve()
        #expect(router.page == .news)
        #expect(router.openedToResolve)
        let request = try #require(router.activityScrollRequest)
        #expect(request.target == .toResolve)
        #expect(router.consumeActivityRequest(request))
        #expect(!router.consumeActivityRequest(request))
    }

    /// Press the actual rendered buttons, not a second test-only mapping. Reversing either
    /// button callback or binding it to another record fails these assertions.
    @MainActor @Test func renderedChoiceButtonsDispatchTheirOwnAction() async throws {
        let cases = [NewsPending.conflict(try conflict()), .remote(try change(.moved)), .remote(try change(.removed)), .remote(try change(.reuploaded))]
        AssistiveClient.acquire()
        defer { AssistiveClient.release() }
        for pending in cases {
            var calls: [NewsChoice] = []
            let host = NSHostingView(rootView: NewsPendingCard(pending: pending, platform: "WeBeep", locked: false, resolving: false,
                resolveConflict: { record, action in
                    #expect(pending == .conflict(record)); calls.append(.conflict(action))
                }, resolveRemote: { record, action in
                    #expect(pending == .remote(record)); calls.append(.remote(action))
                }, reveal: {}).frame(width: 350))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.alphaValue = 0
            window.orderFront(nil)
            defer { window.close() }
            for choice in pending.choices {
                var found: AnyObject?
                for _ in 0..<750 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(20))
                    found = newsAccessibilityElements(window).first { $0.accessibilityIdentifier?() == "news-choice-\(choice.id)" }
                    if found != nil { break }
                }
                let button = try #require(found)
                #expect(button.accessibilityPerformPress?() == true)
                #expect(calls.last == choice)
            }
            #expect(calls == pending.choices)
        }
    }
}

@MainActor private func newsAccessibilityElements(_ element: Any, depth: Int = 0) -> [AnyObject] {
    guard depth < 40 else { return [] }
    let object = element as AnyObject
    let children: [Any] = (object.accessibilityChildren?() ?? nil) ?? []
    return [object] + children.flatMap { newsAccessibilityElements($0, depth: depth + 1) }
}

/// Inspect accessibility text only: no screenshots, file operations or real controller state.
@MainActor private func newsRenderedText(_ content: some View) async throws -> String {
    AssistiveClient.acquire()
    defer { AssistiveClient.release() }
    let host = NSHostingView(rootView: content.frame(width: 600))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.orderFront(nil)
    defer { window.close() }
    // SwiftUI publishes its accessibility tree asynchronously: poll until it appears instead of
    // trusting a fixed sleep, which left the text empty on a loaded machine.
    // The tree fills in over several passes (buttons first, static text later), so wait until
    // the same non-empty text is read on consecutive polls rather than stopping at the first read.
    var text = ""
    var stableReads = 0
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
        let current = newsAccessibilityElements(window).flatMap { element -> [String] in
            // Static text publishes its string as the value attribute; buttons use the label.
            // The protocol getters (label, title, value), read the way MeasuredShell does.
            return MeasuredShell.strings(of: element)
        }.joined(separator: "\n")
        stableReads = (!current.isEmpty && current == text) ? stableReads + 1 : 0
        text = current
        if stableReads >= 5 { break }
    }
    return text
}
