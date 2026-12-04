import AppKit
import SwiftUI
import Foundation
import Testing
@testable import BeepbarApp
@testable import BeepbarCore

/// Synthetic, in-memory fixtures: none of these tests resolves, opens or writes a real file.
struct NewsModelTests {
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
    private func change(_ kind: RemoteChange.Kind) throws -> RemoteChange {
        RemoteChange(rootID: UUID(), courseID: 1, remoteID: "synthetic", kind: kind,
                     relativePath: try RelativePath("Course/Notes.pdf"), targetPath: try RelativePath("Course/Archive/Notes.pdf"),
                     newRemoteID: kind == .reuploaded ? "new" : nil, localSHA256: "local", isLocallyModified: true, detectedAt: today)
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
        for filter in ActivityFilter.allCases {
            let groups = NewsModel.groups(items: rows, tab: .files, filter: filter, calendar: calendar)
            #expect(groups.flatMap(\.items).compactMap(\.activity) == ActivityTableModel.rows(summary: value, filter: filter, courseNames: [:]))
        }
        #expect(NewsModel.groups(items: rows, tab: .lessons, filter: .all, calendar: calendar).isEmpty)
        #expect(NewsModel.groups(items: rows, tab: .resolve, filter: .all, calendar: calendar).isEmpty)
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
                for _ in 0..<50 {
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
