import BeepbarCore
import SwiftUI

/// A course the «Aggiungi» sheet offers (`Corso`): the long label (with the ID when two courses
/// share a name, `RecordingsPresentation.manualCourseLabels`) for the menu, the short name for the
/// closed popup.
struct AddWebexCourse: Equatable, Identifiable {
    let id: Int64
    let label: String
    let abbreviation: String
}

/// «Aggiungi una lezione da un link Webex» (`.sheet`, issue #342, slice 3e): the Webex link, an
/// optional title and an optional course. It replaces `AddWebexLessonSheet` on the Watchlist and
/// behind ⌘N; the course page keeps that form until slice 3b.
///
/// `add` is today's store call (`RecordingsController.addManualLesson` through
/// `ShellAddWebexLessonSheet`), with its rules: the link is validated by the store, a duplicate is
/// refused, and the account that was signed in when the sheet opened is the only one it may write
/// for. The sheet closes only on success; a refusal stays on screen with the store's own reason
/// under the form and the typed values kept.
struct AddWebexSheet: View {
    let courses: [AddWebexCourse]
    let add: (_ link: String, _ title: String, _ course: Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>
    @Environment(\.dismiss) private var dismiss
    @State private var link: String
    @State private var title = ""
    @State private var course: Int64?
    @State private var problem: String?

    /// `initialLink` and `initialCourse` are for the harness and previews: the live sheet opens empty.
    init(courses: [AddWebexCourse], initialLink: String = "", initialCourse: Int64? = nil,
         add: @escaping (String, String, Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>) {
        self.courses = courses
        self.add = add
        _link = State(initialValue: initialLink)
        _course = State(initialValue: initialCourse)
    }

    var body: some View {
        SheetBase(
            title: tr("Aggiungi una lezione da un link Webex", "Add a lesson from a Webex link"),
            message: tr("Funziona con le registrazioni dei corsi che non hai su WeBeep, o con un seminario. Titolo e corso sono facoltativi: se li lasci vuoti li prendo dalla registrazione.",
                        "Works with recordings of courses you don't have on WeBeep, or with a seminar. Title and course are optional: if you leave them empty I take them from the recording."),
            width: ComponentMetrics.addSheetWidth
        ) {
            VStack(alignment: .leading, spacing: ComponentMetrics.form.vertical) {
                row(tr("Link Webex", "Webex link")) {
                    ComponentField(label: tr("https://politecnicomilano.webex.com/…", "https://politecnicomilano.webex.com/…"), text: $link)
                        .accessibilityLabel(tr("Link Webex", "Webex link"))
                }
                row(tr("Titolo", "Title")) {
                    ComponentField(label: tr("Seminario: Scientific Machine Learning", "Seminar: Scientific Machine Learning"), text: $title)
                        .accessibilityLabel(tr("Titolo (facoltativo)", "Title (optional)"))
                }
                row(tr("Corso", "Course")) { coursePopup }
                if let problem {
                    // The store's own reason (invalid link, already added, not editable, not saved).
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small))
                        .foregroundStyle(BeepbarStyle.Tokens.warnInk.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, ComponentMetrics.form.width + ComponentMetrics.form.horizontal)
                }
            }
        } actions: {
            ComponentButton(title: tr("Annulla", "Cancel")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            ComponentButton(title: tr("Aggiungi alla watchlist", "Add to Watchlist"), kind: .primary, action: submit)
                .keyboardShortcut(.defaultAction)
                .disabled(!AddWebexForm.canSubmit(link: link))
        }
        .onChange(of: link) { problem = nil }
        .onChange(of: course) { problem = nil }
    }

    /// `.frm`: the label right-aligned in a 120 pt column, the control filling the rest.
    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: ComponentMetrics.form.horizontal) {
            Text(label)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .frame(width: ComponentMetrics.form.width, alignment: .trailing)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// `.pop`: the closed popup names the course by its short name; the menu lists the full labels.
    private var coursePopup: some View {
        Menu {
            Picker(tr("Corso", "Course"), selection: $course) {
                Text(tr("Nessuno", "None")).tag(Int64?.none)
                ForEach(courses) { Text($0.label).tag(Optional($0.id)) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            ComponentPopup(title: courses.first { $0.id == course }?.abbreviation ?? tr("Nessuno", "None"))
                .allowsHitTesting(false)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(tr("Corso (facoltativo)", "Course (optional)"))
    }

    private func submit() {
        guard AddWebexForm.canSubmit(link: link) else { return }
        let result = add(link, title, course)
        if case .success = result { dismiss() }
        problem = AddWebexForm.problem(for: result)
    }
}

#if DEBUG
#Preview("AppSheetAdd") {
    AddWebexSheet(courses: WatchlistSample.addCourses,
                  initialLink: "https://politecnicomilano.webex.com/recordingservice/sites/…/playback/4f2c", initialCourse: 101) { _, _, _ in .success(()) }
        .padding(24).background(BeepbarStyle.Tokens.surface.color)
}
#endif
