import BeepbarCore
import SwiftUI

/// What one line of a course's lesson list shows (`.row` on the course page, issue #339).
///
/// Unlike `LessonRowModel` (Home, Watchlist) there is no course chip: the page is one course. The
/// title carries the lesson's number («15 · Gradient descent»), and the controls keep the states
/// today's Recordings table has: the checkbox hidden while the stored state is unknown and
/// disabled while a save of it is in flight, Play disabled without a session, a spinner while the
/// lecture opens.
struct CourseLessonRowModel: Identifiable, Equatable {
    let id: String
    var title: String
    /// The line under the title (date, «Nuova ·», the kind when it is not a plain lesson).
    var subtitle: String
    var hueIndex: Int
    var isDone = false
    var isNew = false
    /// 0...1 for a lesson started and not finished; nil draws no bar.
    var progress: Double?
    /// The right-hand text: the length, or what is left of a lesson in progress.
    var meta: String
    var isInWatchlist = false
    /// The stored state is known; false hides the checkbox (it keeps its place) because an empty
    /// box would say «not done» for a lesson the store may say is done.
    var checkboxVisible = true
    /// A click on the checkbox can be saved now (known, editable, no save in flight).
    var checkboxEnabled = true
    var playEnabled = true
    /// The lecture is being opened: a spinner stands before the length.
    var isOpening = false

    var watchlistSymbol: String { isInWatchlist ? "bookmark.fill" : "bookmark" }

    /// What VoiceOver reads after the title: the status as a word (the dot and the bold title carry
    /// it visually only), then the date line and the length. Parts that are empty are dropped.
    var accessibilityValue: String {
        var parts: [String] = []
        if isDone { parts.append(tr("Fatta", "Done")) }
        else if let progress, progress.isFinite, progress > 0 {
            parts.append(tr("In corso, \(Int((min(1, progress) * 100).rounded()))%", "In progress, \(Int((min(1, progress) * 100).rounded()))%"))
        } else if isNew { parts.append(tr("Nuova", "New")) }
        else { parts.append(tr("Da fare", "To do")) }
        if isOpening { parts.append(tr("Apertura in corso", "Opening")) }
        parts.append(contentsOf: [subtitle, meta].filter { !$0.isEmpty })
        return parts.joined(separator: ", ")
    }
}

/// A lesson of the course page as a 40 pt row (`.row`): done checkbox, title and date, progress
/// bar, length, Play, and a Watchlist action that appears on hover, focus or selection.
/// Structure only: the page supplies selection, the context menu and every action.
struct CourseLessonRow: View {
    let model: CourseLessonRowModel
    var isSelected = false
    var completionOrder = 0
    var play: () -> Void = {}
    var toggleDone: () -> Void = {}
    var toggleWatchlist: () -> Void = {}
    /// The first rows of a course page carry the Tour's targets (the done circle, the progress bar).
    var tourMarks = false
    @State private var hovering = false
    @FocusState private var focused: Control?
    private enum Control: Hashable { case done, play, watchlist }

    nonisolated static func bookmarkVisible(isInWatchlist: Bool, showsActions: Bool) -> Bool {
        isInWatchlist || showsActions
    }

    var body: some View {
        let showsActions = LessonRow.actionsVisible(hovering: hovering, selected: isSelected, focusWithin: focused != nil)
        HStack(spacing: ComponentMetrics.row.gap) {
            DoneCheckbox(isDone: model.isDone, label: model.isDone ? tr("Segna come da fare", "Mark as to do") : tr("Segna come fatta", "Mark as done"), toggle: toggleDone, cascade: completionOrder)
                .focused($focused, equals: .done)
                .tourTarget(tourMarks && model.checkboxVisible ? .lessonCheckbox : nil)
                .disabled(!model.checkboxEnabled)
                .opacity(model.checkboxVisible ? 1 : 0)
                .accessibilityHidden(!model.checkboxVisible)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, model.isNew && !model.isDone ? .bold : .medium))
                    .foregroundStyle((model.isDone ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.label).color)
                    .motionAnimation(BeepbarStyle.Motion.ease, value: model.isDone)  // `.row .ttl2 b { transition: color .25s }`
                    .lineLimit(1)
                    .cssLineHeight(size: BeepbarStyle.TypeSize.body)  // `.row` inherits line-height 1.35: 17.6 pt + 14.9 pt
                Text(model.subtitle)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .lineLimit(1)
                    .cssLineHeight(size: BeepbarStyle.TypeSize.caption)
            }
            Spacer(minLength: 0)
            if model.isOpening { ComponentSpinner() }
            if let progress = model.progress { LessonProgressBar(fraction: progress, hueIndex: model.hueIndex).tourTarget(tourMarks ? .lessonProgress : nil).accessibilityHidden(true) }
            Text(model.meta)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .lineLimit(1)
                .accessibilityHidden(true)
            // A lesson in the Watchlist keeps its bookmark at rest, so the length makes room for it.
            if idleBookmark { Color.clear.frame(width: Self.idleBookmarkRoom, height: 1) }
        }
        .padding(.horizontal, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: BeepbarStyle.Radius.row, style: .continuous))
        // `.row .acts`: positioned over the row's right edge (right 6), not part of its layout, so the
        // length stays where it is and the actions cover it with a 20 pt fade (`padding-left:20px;
        // background: linear-gradient(90deg, transparent, var(--row-h|row-s) 20px)`), opacity 0 at rest.
        .overlay(alignment: .trailing) { actions(showsActions: showsActions) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.rowHover, value: showsActions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title)
        .accessibilityValue(model.accessibilityValue)
        // The keyboard selection (↑ ↓, Return plays) is otherwise only a background colour.
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text(LessonRow.playActionLabel)) { if model.playEnabled { play() } }
        .accessibilityAction(named: Text(LessonRow.watchlistActionLabel(isInWatchlist: model.isInWatchlist))) { toggleWatchlist() }
    }

    /// Whether the bookmark of a lesson in the Watchlist stays drawn while the actions are hidden.
    private var idleBookmark: Bool { model.isInWatchlist }
    /// Keeps the length 4 pt clear of the 28 pt bookmark that sits 6 pt from the edge: 38 pt from the edge,
    /// less the row's 8 pt padding and the 10 pt gap.
    private static let idleBookmarkRoom: CGFloat = 20

    @ViewBuilder private func actions(showsActions: Bool) -> some View {
        let fadeTo = isSelected ? BeepbarStyle.Tokens.rowSelected.color : BeepbarStyle.Tokens.rowHover.color
        let bookmarkShown = Self.bookmarkVisible(isInWatchlist: model.isInWatchlist, showsActions: showsActions)
        HStack(spacing: 0) {
            // Only while the play button is there: a bare bookmark at rest has nothing to fade over.
            if showsActions { LinearGradient(colors: [fadeTo.opacity(0), fadeTo], startPoint: .leading, endPoint: .trailing).frame(width: 20) }
            HStack(spacing: 2) {
                IconButton(systemImage: "play.fill", label: LessonRow.playActionLabel, glyphSize: 14, action: play)
                    .focused($focused, equals: .play)
                    .disabled(!model.playEnabled)
                    .opacity(showsActions ? 1 : 0)
                    .allowsHitTesting(showsActions)
                IconButton(systemImage: model.watchlistSymbol,
                           label: LessonRow.watchlistActionLabel(isInWatchlist: model.isInWatchlist),
                           isOn: model.isInWatchlist, glyphSize: 16, action: toggleWatchlist)
                    .focused($focused, equals: .watchlist)
                    .opacity(bookmarkShown ? 1 : 0)
                    .allowsHitTesting(bookmarkShown)
            }
            .background(showsActions ? fadeTo : .clear)
        }
        .padding(.trailing, 6)
        .allowsHitTesting(showsActions || model.isInWatchlist)
    }

    private var rowBackground: Color {
        if isSelected { return BeepbarStyle.Tokens.rowSelected.color }
        return hovering ? BeepbarStyle.Tokens.rowHover.color : .clear
    }
}
