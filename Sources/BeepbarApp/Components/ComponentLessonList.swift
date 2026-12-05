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
}

/// A lesson of the course page as a 40 pt row (`.row`): done checkbox, title and date, progress
/// bar, length, and Play / Watchlist actions that appear on hover, focus or selection.
/// Structure only: the page supplies selection, the context menu and every action.
struct CourseLessonRow: View {
    let model: CourseLessonRowModel
    var isSelected = false
    var completionOrder = 0
    var play: () -> Void = {}
    var toggleDone: () -> Void = {}
    var toggleWatchlist: () -> Void = {}
    @State private var hovering = false
    @FocusState private var focused: Control?
    private enum Control: Hashable { case done, play, watchlist }

    var body: some View {
        let showsActions = LessonRow.actionsVisible(hovering: hovering, selected: isSelected, focusWithin: focused != nil)
        HStack(spacing: ComponentMetrics.row.gap) {
            DoneCheckbox(isDone: model.isDone, label: model.isDone ? tr("Segna come da fare", "Mark as to do") : tr("Segna come fatta", "Mark as done"), toggle: toggleDone, cascade: completionOrder)
                .focused($focused, equals: .done)
                .disabled(!model.checkboxEnabled)
                .opacity(model.checkboxVisible ? 1 : 0)
                .accessibilityHidden(!model.checkboxVisible)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, model.isNew && !model.isDone ? .bold : .medium))
                    .foregroundStyle((model.isDone ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.label).color)
                    .motionAnimation(BeepbarStyle.Motion.ease, value: model.isDone)  // `.row .ttl2 b { transition: color .25s }`
                    .lineLimit(1)
                Text(model.subtitle)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.isOpening { ComponentSpinner() }
            if let progress = model.progress { LessonProgressBar(fraction: progress, hueIndex: model.hueIndex) }
            Text(model.meta)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .lineLimit(1)
        }
        .padding(.horizontal, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: BeepbarStyle.Radius.row, style: .continuous))
        .overlay(alignment: .trailing) {
            HStack(spacing: 2) {
                IconButton(systemImage: "play.fill", label: LessonRow.playActionLabel, action: play)
                    .focused($focused, equals: .play)
                    .disabled(!model.playEnabled)
                IconButton(systemImage: model.isInWatchlist ? "bookmark.fill" : "bookmark",
                           label: LessonRow.watchlistActionLabel(isInWatchlist: model.isInWatchlist),
                           isOn: model.isInWatchlist, action: toggleWatchlist)
                    .focused($focused, equals: .watchlist)
            }
            .padding(.leading, 20)
            .padding(.trailing, 6)
            .background(LinearGradient(colors: [.clear, rowBackground], startPoint: .leading, endPoint: UnitPoint(x: 0.4, y: 0.5)))
            .opacity(showsActions ? 1 : 0)
            // `.row .acts { translate: 6px 0; transition: opacity .12s, translate .22s var(--ease) }`
            .offset(x: showsActions ? 0 : 6)
            .motionAnimation(BeepbarStyle.Motion.ease(0.22), value: showsActions)
            .allowsHitTesting(showsActions)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover, value: showsActions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title)
        .accessibilityValue(model.subtitle)
        // The hover buttons leave the accessibility tree with their opacity: the same actions
        // stay on the row itself so VoiceOver never depends on hover (as `LessonRow`, #336).
        .accessibilityAction(named: Text(LessonRow.playActionLabel)) { if model.playEnabled { play() } }
        .accessibilityAction(named: Text(LessonRow.watchlistActionLabel(isInWatchlist: model.isInWatchlist))) { toggleWatchlist() }
    }

    private var rowBackground: Color {
        if isSelected { return BeepbarStyle.Tokens.rowSelected.color }
        return hovering ? BeepbarStyle.Tokens.rowHover.color : .clear
    }
}
