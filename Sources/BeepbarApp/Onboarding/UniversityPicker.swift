import SwiftUI
import BeepbarCore

/// What is typed and which row the arrow keys are on. Kept apart from the selection: selecting a
/// university resets the site's caches and settings (`selectSite`), so moving through the list must
/// not select every row on the way (#1066).
nonisolated struct UniversitySearch: Equatable {
    var query = "" {
        didSet { if query != oldValue { cursor = nil } }
    }
    private(set) var cursor: MoodleUniversity?

    /// Alphabetical for a reader, Polimi in its own place. `MoodleUniversity.allCases` keeps Polimi first
    /// and compares code points; the engine and Windows read that order, so this one stays here.
    static let universities = MoodleUniversity.allCases.sorted {
        $0.displayName.compare($1.displayName, options: [.caseInsensitive, .diacriticInsensitive],
                               locale: Locale(identifier: "it_IT")) == .orderedAscending
    }

    /// Every typed word starts a word of the name, or the id («unipd», «polimi»), in any order.
    /// Word starts and not any substring: a short query would otherwise match the middle of most names.
    var results: [MoodleUniversity] {
        let words = Self.words(query)
        guard !words.isEmpty else { return Self.universities }
        return Self.universities.filter { university in
            let targets = Self.words(university.displayName) + [university.id.lowercased()]
            return words.allSatisfy { word in targets.contains { $0.hasPrefix(word) } }
        }
    }

    /// Return belongs to the list while something is typed or a row is under the cursor; otherwise it
    /// is the window's Continue.
    var ownsReturn: Bool { !query.isEmpty || cursor != nil }

    /// What Return chooses: the row under the cursor, or the first result of a search.
    var returnChoice: MoodleUniversity? { cursor ?? (Self.words(query).isEmpty ? nil : results.first) }

    /// One row up or down, stopping at the ends. The first press starts from the selected row when it
    /// is listed, otherwise from the first one.
    mutating func move(_ offset: Int, selection: MoodleUniversity) {
        let list = results
        guard !list.isEmpty else { return }
        if let index = list.firstIndex(of: cursor ?? selection) {
            cursor = list[min(max(index + offset, 0), list.count - 1)]
        } else {
            cursor = list.first
        }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "it_IT"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// Every university in one searchable list: same row, type and weight for all, Polimi included (#1066).
/// Shared by onboarding and by Settings' popover.
struct UniversityList: View {
    let selection: MoodleUniversity
    @Binding var search: UniversitySearch
    let height: CGFloat
    /// The popover opens to search; onboarding leaves the focus where the window put it.
    var focusesSearch = false
    let choose: (MoodleUniversity) -> Void
    @FocusState private var searchFocused: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let results = search.results
        ScrollViewReader { scroll in
            VStack(spacing: 8) {
                TextField(tr("Cerca la tua università", "Search for your university"), text: $search.query)
                    .componentFieldStyle(fillsWidth: true)
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onSubmit { if let choice = search.returnChoice { pick(choice) } }
                    .accessibilityIdentifier("university-search")
                ScrollView {
                    // Not lazy: about fifty one-line rows, and VoiceOver and scrollTo need them all.
                    VStack(spacing: 2) {
                        ForEach(results) { university in
                            UniversityRow(university: university, selected: university == selection,
                                          underCursor: university == search.cursor) { pick(university) }
                        }
                    }.frame(maxWidth: .infinity).padding(4)
                }
                // Before the overlay: with no rows the scroll view has no width of its own to give the text.
                .frame(maxWidth: .infinity)
                .overlay {
                    if results.isEmpty {
                        Text(tr("Nessuna università trovata", "No universities found"))
                            .font(.system(size: 13)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                            .accessibilityIdentifier("university-empty")
                    }
                }
                .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.choice.radius))
                .clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.choice.radius))
                .hairlineRing(cornerRadius: ComponentMetrics.choice.radius)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(tr("Università", "University"))
            }
            .frame(height: height)
            .onAppear {
                scroll.scrollTo(selection.id, anchor: .center)
                if focusesSearch { searchFocused = true }
            }
            .onChange(of: search) { old, new in
                if let cursor = new.cursor {
                    scroll.scrollTo(cursor.id)
                    // The keyboard focus stays in the field, so VoiceOver does not see the cursor move.
                    AccessibilityNotification.Announcement(cursor.displayName).post()
                } else if new.query.isEmpty, old != new {
                    scroll.scrollTo(selection.id, anchor: .center)
                } else if let first = new.results.first {
                    scroll.scrollTo(first.id, anchor: .top)
                }
            }
        }
        .opacity(enabled ? 1 : ComponentInteraction.choiceDisabledOpacity)
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        search.move(offset, selection: selection)
        return .handled
    }

    private func pick(_ university: MoodleUniversity) {
        choose(university)
        search = UniversitySearch()
    }
}

private struct UniversityRow: View {
    let university: MoodleUniversity
    let selected: Bool
    let underCursor: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.row.gap) {
                ComponentRadio(selected: selected)
                Text(university.displayName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(BeepbarStyle.Tokens.label.color)
            .padding(.horizontal, ComponentMetrics.row.horizontal).frame(height: 36)
            .background((selected ? BeepbarStyle.Tokens.rowSelected : hovering || underCursor ? BeepbarStyle.Tokens.rowHover : ComponentTokens.clear).color,
                        in: RoundedRectangle(cornerRadius: ComponentMetrics.row.radius))
            .overlay {
                if underCursor {
                    RoundedRectangle(cornerRadius: ComponentMetrics.row.radius)
                        .strokeBorder(BeepbarStyle.Tokens.accent.color, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Tab goes from the search field to the next control, not through fifty rows: the arrows do that.
        .focusable(false)
        .onHover { hovering = $0 }
        .help(university.displayName)
        .accessibilityLabel(university.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("university-\(university.id)")
        .id(university.id)
    }
}

/// The same list for Settings, where a row has room for a button only.
struct UniversityPopoverButton: View {
    let selection: MoodleUniversity
    let choose: (MoodleUniversity) -> Void
    @State private var open = false
    @State private var search = UniversitySearch()

    var body: some View {
        Button { search = UniversitySearch(); open = true } label: { ComponentPopupLabel(title: selection.displayName) }
            .buttonStyle(ComponentPressStyle()).fixedSize().componentFocus(ComponentMetrics.popup.radius)
            .accessibilityLabel(tr("Università", "University")).accessibilityValue(selection.displayName)
            .accessibilityIdentifier("settings-university")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                UniversityList(selection: selection, search: $search, height: 320, focusesSearch: true) {
                    choose($0)
                    open = false
                }.frame(width: 400).padding(12)
            }
    }
}
