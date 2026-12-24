import BeepbarCore
import BeepbarEngine
import Foundation

/// Everything `StatusItemController.menuNeedsUpdate(_:)` needs to draw the menu, precomputed
/// on the main actor and read back without touching any `@MainActor`-isolated member. See
/// `menuBarSnapshot` for why this exists.
struct MenuBarSnapshot: Sendable {
    let title: String
    let detail: String
    let actionTitle: String
    let openTitle: String
    let quitTitle: String
    /// Header of the recordings section ("Registrazioni"); unused while `recordingLines` is empty.
    let recordingsTitle: String
    /// One line per synced course with a known watch summary ("Analisi 2 — 12/30 · ~14 h"), at
    /// most `WeBeepAuthenticationController.maxRecordingMenuLines`, already in the current
    /// language. Empty means the menu has no recordings section at all.
    let recordingLines: [RecordingMenuLine]
    /// The «Tocco» icon's look and its label (wave 4, issue #347), pushed to the status item with
    /// `onMenuBarIconChange` in the same main-actor turn as the state.
    var iconState: MenuBarIconState = .idle
    /// Only `.synced` authorizes a completion pop; refreshed with syncState.
    var iconSyncSucceeded = false
    /// Everything the menu bar panel draws (`MenuPanelView`), in the current language.
    var panel: MenuPanelSnapshot = .empty
}

/// The lecture the panel's «In aula» just ticked, so its «Annulla» can untick it.
struct MenuPanelUndo: Equatable {
    /// A late accepted reversal must not clear a newer mark of the same lecture (#347).
    let id = UUID()
    let courseID: Int64
    let recording: RecmanRecording
}

/// What a click on a course's recordings line in the menu bar carries to the main actor: who,
/// which course, which archive key, and nothing else. The lecture itself is deliberately not in
/// it: the main actor re-resolves the course's *current* next lecture when the click arrives
/// (`WeBeepAuthenticationController.playNextRecording`), so a click on a menu drawn before a
/// checkpoint plays what the student is missing now. A plain `Sendable` value, because it is the
/// item's `representedObject` and is read by the `nonisolated` menu action, which must touch no
/// main-actor state (issue #30).
struct RecordingMenuTarget: Sendable, Equatable {
    /// The WeBeep account (`recordingsOwnerUserID`) the line was drawn for: a click on a menu
    /// drawn for another account is ignored.
    let owner: Int
    /// The WeBeep course the line stands for, which must still be synced when the click arrives.
    let courseID: Int64
    /// The archive key whose summary's `next` is played.
    let key: RecmanCourseKey
}

/// One recordings line as the menu draws it, in one language (`recordingMenuSection`).
/// `target` is nil for a line with nothing to play (every lecture done, or no known next
/// lecture): such a line stays grey and has no action.
struct RecordingMenuLine: Sendable, Equatable {
    let title: String
    /// "Riproduci: «Lezione 3»", only on a line with a target.
    let toolTip: String?
    let target: RecordingMenuTarget?
}

/// One recordings line in both languages, as `WeBeepAuthenticationController` keeps it between
/// rebuilds (a language switch needs no rebuild). `hint` and `target` are both set or both nil.
struct RecordingMenuEntry: Equatable {
    let text: BilingualText
    let hint: BilingualText?
    let target: RecordingMenuTarget?
}
