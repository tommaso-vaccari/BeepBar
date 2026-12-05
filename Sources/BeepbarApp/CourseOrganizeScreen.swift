import AppKit
import SwiftUI
import BeepbarCore

/// Slice 3g (issue #337 skeleton): organising courses. Until 3g lands:
/// - a course's context menu in the sidebar offers what works today (open, Finder, WeBeep,
///   «Organizza le cartelle…», today's module destinations); the mockup's rename, colour and
///   «Non sincronizzare più…» are listed and disabled, and stay reachable on Home's course table;
/// - a course that is not synced offers «Sincronizza questo corso» (today's switch) and WeBeep;
/// - the «Non sincronizzati» page is today's course table, where that switch lives.
enum CourseOrganizeScreen {
    /// The course's page on the Moodle site, as «Apri su WeBeep» opens it.
    nonisolated static func webURL(base: URL, courseID: Int64) -> URL {
        base.appending(path: "course/view.php").appending(queryItems: [URLQueryItem(name: "id", value: String(courseID))])
    }

    @MainActor @ViewBuilder
    static func courseMenu(course: ShellCourseLink, authentication: WeBeepAuthenticationController, router: ShellRouter) -> some View {
        Button(tr("Apri", "Open")) { router.go(.course(course.id)) }
        Button(tr("Mostra nel Finder", "Show in Finder")) {
            if let root = authentication.rootURL, let folder = authentication.courseFolders[course.id] {
                Finder.reveal(root.appending(path: folder, directoryHint: .isDirectory))
            }
        }
        .disabled(authentication.rootURL == nil || authentication.courseFolders[course.id] == nil)
        Button(tr("Apri su WeBeep", "Open on WeBeep")) {
            NSWorkspace.shared.open(webURL(base: authentication.selectedSite.baseURL, courseID: course.id))
        }
        Divider()
        Button(tr("Organizza le cartelle…", "Organize Folders…")) { router.organizingCourseID = course.id }
        Button(tr("Rinomina la cartella…", "Rename Folder…")) {}.disabled(true)
        Button(tr("Colore", "Colour")) {}.disabled(true)
        Divider()
        Button(tr("Non sincronizzare più…", "Stop Syncing…")) {}.disabled(true)
    }

    @MainActor @ViewBuilder
    static func unsyncedMenu(course: ShellCourseLink, authentication: WeBeepAuthenticationController, open: @escaping (ShellPage) -> Void) -> some View {
        Button(tr("Sincronizza questo corso", "Sync This Course")) {
            if let summary = authentication.courses.first(where: { $0.id == course.id }) {
                authentication.setCourse(summary, enabled: true)
            }
        }
        .disabled(authentication.isSyncActive || authentication.isLoadingCourses)
        Button(tr("Apri su WeBeep", "Open on WeBeep")) {
            NSWorkspace.shared.open(webURL(base: authentication.selectedSite.baseURL, courseID: course.id))
        }
    }
}

/// «Organizza le cartelle…» for one course: today's module destinations sheet.
struct CourseOrganizeSheet: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let courseID: Int64

    var body: some View {
        if let course = authentication.courses.first(where: { $0.id == courseID }) {
            ModuleDestinationsSheet(authentication: authentication, course: course)
        }
    }
}

/// The «Non sincronizzati» page: today's course table, where a course is switched back on.
struct UnsyncedScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let open: (ShellRoute) -> Void

    var body: some View {
        HomePage(authentication: authentication, open: open)
    }
}
