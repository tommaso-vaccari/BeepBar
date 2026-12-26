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
/// optional title and a course. Every entry point uses this sheet; a course page fixes the
/// destination while Watchlist and ⌘N offer an optional course.
///
/// `add` is today's store call (`RecordingsController.addManualLesson` through
/// `ShellAddWebexLessonSheet`), with its rules: the link is validated by the store, a duplicate is
/// refused, and the account that was signed in when the sheet opened is the only one it may write
/// for. The sheet closes only on success; a refusal stays on screen with the store's own reason
/// under the form and the typed values kept.
struct AddWebexSheet: View {
    let courses: [AddWebexCourse]
    var fixedCourse: AddWebexCourse?
    let add: (_ link: String, _ title: String, _ course: Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>
    private let dismiss = SheetDismiss()
    @State private var flow: AddWebexFlow

    /// `initialLink` and `initialCourse` are for the harness and previews: the live sheet opens empty.
    init(courses: [AddWebexCourse], initialLink: String = "", initialCourse: Int64? = nil, fixedCourse: AddWebexCourse? = nil,
         add: @escaping (String, String, Int64?) -> Result<Void, RecordingsController.ManualLessonFailure>) {
        self.courses = courses
        self.fixedCourse = fixedCourse
        self.add = add
        _flow = State(initialValue: AddWebexFlow(link: initialLink, course: fixedCourse?.id ?? initialCourse))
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
                    ComponentField(label: tr("https://politecnicomilano.webex.com/…", "https://politecnicomilano.webex.com/…"), text: $flow.link)
                        .accessibilityLabel(tr("Link Webex", "Webex link"))
                }
                row(tr("Titolo", "Title")) {
                    ComponentField(label: tr("Seminario: Scientific Machine Learning", "Seminar: Scientific Machine Learning"), text: $flow.title)
                        .accessibilityLabel(tr("Titolo (facoltativo)", "Title (optional)"))
                }
                row(tr("Corso", "Course")) { coursePopup }
                if let problem = flow.problem {
                    // The store's own reason (invalid link, already added, not editable, not saved),
                    // resolved here, at render, so a language switch changes it.
                    Label(problem.text, systemImage: "exclamationmark.triangle")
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
                .disabled(!flow.canSubmit)
        }
        .onChange(of: flow.link) { flow.edited() }
        .onChange(of: flow.course) { flow.edited() }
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
    @ViewBuilder private var coursePopup: some View {
        if let fixedCourse {
            Text(fixedCourse.label).font(.system(size: 13)).foregroundStyle(BeepbarStyle.Tokens.label.color)
        } else {
        ComponentMenuButton(accessibilityLabel: tr("Corso (facoltativo)", "Course (optional)"), items: {
            [ComponentMenu.Item(id: "none", title: tr("Nessuno", "None"), checked: flow.course == nil, action: { flow.course = nil })]
                + courses.map { course in ComponentMenu.Item(id: "\(course.id)", title: course.label, checked: flow.course == course.id, action: { flow.course = course.id }) }
        }, label: {
            ComponentPopupLabel(title: courses.first { $0.id == flow.course }?.abbreviation ?? tr("Nessuno", "None"))
        }, trailing: false).fixedSize()
        }
    }

    private func submit() {
        if flow.submit(add) { dismiss() }
    }
}

#if DEBUG
#Preview("AppSheetAdd") {
    AddWebexSheet(courses: WatchlistSample.addCourses,
                  initialLink: "https://politecnicomilano.webex.com/recordingservice/sites/…/playback/4f2c", initialCourse: 101) { _, _, _ in .success(()) }
        .padding(24).background(BeepbarStyle.Tokens.surface.color)
}
#endif
