import SwiftUI
import BeepbarCore

/// Slice 3c (issue #337 skeleton): a course's materials. Until 3c brings the file list it shows
/// what is known without reading the disk: the course's folder, what the last sync changed in it,
/// and the actions that work today («Apri la cartella», «Organizza le cartelle…»).
struct CourseMaterialsScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var router: ShellRouter
    let courseID: Int64

    private var folderURL: URL? {
        guard let root = authentication.rootURL, let folder = authentication.courseFolders[courseID] else { return nil }
        return root.appending(path: folder, directoryHint: .isDirectory)
    }

    private var lastSync: CourseSyncCount? {
        authentication.lastSyncSummary?.perCourse.first { $0.courseID == courseID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Materiali", "Materials"))
                .font(.headline)
            if let folderURL {
                Label(CoursesTableModel.displayPath(of: folderURL), systemImage: "folder")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if let lastSync {
                Text(tr("Ultima sincronizzazione: \(lastSync.added) nuovi, \(lastSync.updated) aggiornati",
                        "Last sync: \(lastSync.added) new, \(lastSync.updated) updated"))
                    .font(.callout)
            }
            HStack {
                Button(tr("Apri la cartella", "Open Folder")) {
                    if let folderURL { Finder.reveal(folderURL) }
                }
                .disabled(folderURL == nil)
                Button(tr("Organizza le cartelle…", "Organize Folders…")) { router.organizingCourseID = courseID }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
