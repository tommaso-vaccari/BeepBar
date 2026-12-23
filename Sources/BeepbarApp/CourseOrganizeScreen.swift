import AppKit
import SwiftUI
import BeepbarCore

// MARK: - Course menu (slice 3g, issue #344; boards AppCourseMenu, AppUnsync)

/// A course's menus and the «Non sincronizzati» page.
///
/// The sidebar's context menu follows AppCourseMenu: Apri, Mostra nel Finder, Sincronizza solo
/// questo corso, Apri su WeBeep, Rinomina la cartella…, Colore, Non sincronizzare più…. The board
/// draws «Colore» as a palette picker inside the menu, with the current hue selected. «Organizza le cartelle…»
/// is not in this menu on the board: it lives in the course page's toolbar and the Vista menu.
enum CourseOrganizeScreen {
    /// The course's page on the Moodle site, as «Apri su WeBeep» opens it.
    nonisolated static func webURL(base: URL, courseID: Int64) -> URL {
        base.appending(path: "course/view.php").appending(queryItems: [URLQueryItem(name: "id", value: String(courseID))])
    }

    /// `~/…` for a folder in the home directory, as the unsync alert names it.
    nonisolated static func displayPath(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        guard path == homePath || path.hasPrefix(homePath + "/") else { return path }
        return "~" + path.dropFirst(homePath.count)
    }

    /// SwiftUI's contextMenu cannot insert an NSMenuItem.view. Host only the synced sidebar
    /// row in AppKit so the board's palette can keep its exact geometry without changing other menus.
    @MainActor static func courseMenu(course: ShellCourseLink, authentication: WeBeepAuthenticationController, router: ShellRouter) -> NSMenu {
        let menu = NSMenu()
        let identity = authentication.courseMaterialsIdentity
        menu.autoenablesItems = false
        menu.minimumWidth = 240
        func item(_ title: String, enabled: Bool = true, key: String = "", action: @escaping @MainActor @Sendable () -> Void) {
            let target = CourseMenuAction(action)
            let item = NSMenuItem(title: title, action: #selector(CourseMenuAction.runMenuAction(_:)), keyEquivalent: key)
            item.target = target
            item.representedObject = target // NSMenuItem's target is weak.
            item.isEnabled = enabled
            if !key.isEmpty { item.keyEquivalentModifierMask = [.option, .command] }
            menu.addItem(item)
        }
        item(tr("Apri", "Open")) { router.go(.course(course.id)) }
        item(tr("Mostra nel Finder", "Show in Finder"), enabled: authentication.rootURL != nil && authentication.courseFolders[course.id] != nil, key: "r") {
            if let root = authentication.rootURL, let folder = authentication.courseFolders[course.id] {
                Finder.reveal(root.appending(path: folder, directoryHint: .isDirectory))
            }
        }
        item(tr("Sincronizza solo questo corso", "Sync Only This Course"), enabled: authentication.canSynchronizeCourse(course.id)) { authentication.synchronizeCourse(course.id) }
        item(tr("Apri su WeBeep", "Open on WeBeep")) {
            NSWorkspace.shared.open(webURL(base: authentication.selectedSite.baseURL, courseID: course.id))
        }
        menu.addItem(.separator())
        item(tr("Rinomina la cartella…", "Rename Folder…"), enabled: CourseMenuPolicy.canChangeCourse(authentication)) { router.renamingCourseID = course.id }
        // The mockup's Organize step 1 has no «Cartelle dei moduli…» button, so the per-module folder editor
        // lives here, next to the other folder actions of the course.
        item(tr("Cartelle dei moduli…", "Module Folders…"), enabled: CourseMenuPolicy.canChangeCourse(authentication)) { router.moduleFoldersCourseID = course.id }
        let selected = authentication.chosenCourseHues(for: [course.id])[course.id] ?? course.hueIndex
        let palette = CourseColorMenuView(selected: selected, enabled: authentication.courseColorScope != nil,
                                          courseID: course.id, menu: menu) { index, id in
            authentication.chooseCourseColor(index, for: id)
        }
        let row = NSMenuItem()
        let host = NSHostingView(rootView: palette)
        host.frame = NSRect(x: 0, y: 0, width: 240, height: 49)
        row.view = host
        menu.addItem(row)
        menu.addItem(.separator())
        item(tr("Non sincronizzare più…", "Stop Syncing…"), enabled: CourseMenuPolicy.canSetSync(authentication, courseID: course.id)) {
            guard identity == authentication.courseMaterialsIdentity else { return }
            router.unsyncingCourseID = course.id
        }
        return menu
    }

    @MainActor @ViewBuilder
    static func unsyncedMenu(course: ShellCourseLink, authentication: WeBeepAuthenticationController, open: @escaping (ShellPage) -> Void) -> some View {
        Button(tr("Sincronizza questo corso", "Sync This Course")) {
            open(.course(course.id))
        }
        .disabled(!CourseMenuPolicy.canSetSync(authentication, courseID: course.id))
        Button(tr("Apri su WeBeep", "Open on WeBeep")) {
            NSWorkspace.shared.open(webURL(base: authentication.selectedSite.baseURL, courseID: course.id))
        }
    }
}

/// When the course menu's folder actions are offered: the same conditions under which the
/// controller accepts them (`setCourse`, `renameFolder`), so an item is never enabled only to be
/// silently ignored.
enum CourseMenuPolicy {
    nonisolated static func canChangeCourse(syncing: Bool, loadingCourses: Bool, recoveryBlocked: Bool, savedList: Bool) -> Bool {
        !syncing && !loadingCourses && !recoveryBlocked && !savedList
    }

    @MainActor static func canChangeCourse(_ authentication: WeBeepAuthenticationController) -> Bool {
        canChangeCourse(syncing: authentication.isSyncActive, loadingCourses: authentication.isLoadingCourses,
                        recoveryBlocked: authentication.recoveryBlocked, savedList: authentication.isShowingSavedCourseList)
            && !authentication.folderRefusesCourseChanges
    }

    @MainActor static func canSetSync(_ authentication: WeBeepAuthenticationController, courseID: Int64) -> Bool {
        canChangeCourse(authentication) && authentication.renamingCourseID != courseID
    }
}

/// Today's per-module folder editor, reached from Organize's «Per modulo» choice.
struct CourseOrganizeSheet: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let courseID: Int64

    var body: some View {
        if let course = authentication.courses.first(where: { $0.id == courseID }) {
            ModuleDestinationsSheet(authentication: authentication, course: course)
        }
    }
}

// MARK: - Organize: identity, plan and decisions

/// Who an Organize result belongs to (see `WeBeepAuthenticationController.organizeIdentity`).
struct OrganizeIdentity: Equatable, Sendable {
    let rootID: UUID?
    let siteID: String
    let accountID: Int?
    let courseID: Int64
    let courseFolder: String
    /// Rejects signing out and back into the same account while a preview is open.
    var generation: Int = 0
}

/// What the flow learns when it opens: the layout on disk and the course's page on Moodle.
struct OrganizeContext: Sendable {
    let current: CourseLayout
    /// The names of the course's sections with files, for «Per modulo»'s subtitle.
    let moduleNames: [String]
    /// Nil only in the harness and in tests that fake the service.
    let contents: RemoteCourseContents?
}

/// The preview as the sheet shows it: course-relative paths, counts and the Core's plan.
///
/// `CourseLayoutPreview` cannot be built outside the Core (its journal entry and fingerprint
/// are internal), so the app derives this value from it and keeps the original in `source` for
/// `apply`. The harness and the tests build plans directly, with no `source`: such a plan can
/// never be applied (`organizeApply` refuses it).
struct OrganizePlan: Equatable, Sendable {
    struct Move: Equatable, Sendable {
        /// Paths inside the course folder.
        let from: String
        let to: String
    }

    let layout: CourseLayout
    let moveEditedFiles: Bool
    let moves: [Move]
    /// Tracked files that stay where they are (already in place, placed by the user, or
    /// edited and kept), inside the course folder.
    let unmoved: [String]
    let trackedCount: Int
    /// Files waiting for a choice in «Da risolvere»: never moved by Organize.
    let waitingCount: Int
    /// Edited files kept in place because «Sposta anche i file con le tue note» is off.
    let keptEditedCount: Int
    let datesDoNotSeparateWeeks: Bool
    var source: CourseLayoutPreview?
    /// Admission identity captured before computing the preview, never at confirmation.
    var identity: OrganizeIdentity?

    static func make(_ preview: CourseLayoutPreview, courseFolder: String) -> OrganizePlan {
        let inside = { (path: RelativePath) in CourseOrganizeDecisions.insideCourse(path.value, courseFolder: courseFolder) }
        return OrganizePlan(layout: preview.layout, moveEditedFiles: preview.moveEditedFiles,
                            moves: preview.files.sorted { $0.oldPath.value.localizedStandardCompare($1.oldPath.value) == .orderedAscending }
                                .map { Move(from: inside($0.oldPath), to: inside($0.newPath)) },
                            unmoved: preview.unmoved.map(inside), trackedCount: preview.trackedCount,
                            waitingCount: preview.waitingForAChoice.count, keptEditedCount: preview.keptEdited.count,
                            datesDoNotSeparateWeeks: preview.datesDoNotSeparateWeeks, source: preview)
    }
}

/// The steps of AppSheetOrganize/AppOrganize2–4.
enum OrganizeStep: Int, Equatable, Sendable {
    case choose = 0, preview, moving, done

    /// What VoiceOver announces when the sheet moves to this step: the step bar is paint only, so
    /// without this a screen-reader user hears nothing when Continue swaps the whole content.
    var announcement: String {
        let names = [tr("Scegli", "Choose"), tr("Anteprima", "Preview"), tr("Sposto", "Moving"), tr("Fatto", "Done")]
        return tr("Passaggio \(rawValue + 1) di 4: \(names[rawValue])", "Step \(rawValue + 1) of 4: \(names[rawValue])")
    }
}

/// One folder of the «Adesso»/«Dopo» trees (`.otree`).
struct OrganizeTreeGroup: Equatable, Identifiable, Sendable {
    struct Line: Equatable, Sendable { let title: String; let moved: Bool }
    let name: String
    let count: Int
    /// At most three files, moved ones first; `more` counts the rest («+ altri N»).
    let lines: [Line]
    let more: Int
    var id: String { name }
}

/// The pure decisions of the Organize flow, covered by `CourseOrganizeTests`.
enum CourseOrganizeDecisions {
    /// Files shown per folder of «Dopo» before «+ altri N» (prototype `org.after`).
    nonisolated static let filesPerGroup = 3

    /// The choice preselected on step 1: away from WeBeep, «Per modulo» when the course has
    /// modules, else «Per settimana»; back to WeBeep from any other layout.
    nonisolated static func defaultTarget(current: CourseLayout, hasModules: Bool) -> CourseLayout {
        current == .webeep ? (hasModules ? .module : .week) : .webeep
    }

    /// «Continua» is off on the layout the course already has.
    nonisolated static func canContinue(target: CourseLayout, current: CourseLayout) -> Bool { target != current }

    /// «Organizza»/«Ripristina» moves files only from a preview of the chosen options that is
    /// on screen and current: never while it loads, after an error, or for another choice.
    nonisolated static func canApply(step: OrganizeStep, plan: OrganizePlan?, target: CourseLayout, moveEditedFiles: Bool, loading: Bool) -> Bool {
        guard step == .preview, !loading, let plan else { return false }
        return plan.layout == target && plan.moveEditedFiles == moveEditedFiles
    }

    /// A result is shown only for the sync folder, account and course it was computed for.
    nonisolated static func accepts(captured: OrganizeIdentity?, current: OrganizeIdentity?) -> Bool {
        guard let captured else { return false }
        return captured == current
    }

    /// `path` without the course folder in front.
    nonisolated static func insideCourse(_ path: String, courseFolder: String) -> String {
        let prefix = courseFolder.hasSuffix("/") ? courseFolder : courseFolder + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    /// The folder a course-relative path sits in, at the first level; files directly in the
    /// course folder are grouped under `rootName`.
    nonisolated static func folder(of path: String, rootName: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count > 1 ? String(parts[0]) : rootName
    }

    nonisolated static func fileName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private nonisolated static func ordered(_ names: some Sequence<String>) -> [String] {
        names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// «Adesso»: today's folders with how many tracked files each holds.
    nonisolated static func before(_ plan: OrganizePlan, rootName: String) -> [OrganizeTreeGroup] {
        var counts: [String: Int] = [:]
        for path in plan.moves.map(\.from) + plan.unmoved { counts[folder(of: path, rootName: rootName), default: 0] += 1 }
        return ordered(counts.keys).map { OrganizeTreeGroup(name: $0, count: counts[$0]!, lines: [], more: 0) }
    }

    /// «Dopo»: the folders after the change, each with its first files, moved ones (blue) first.
    nonisolated static func after(_ plan: OrganizePlan, rootName: String) -> [OrganizeTreeGroup] {
        var files: [String: [OrganizeTreeGroup.Line]] = [:]
        for move in plan.moves { files[folder(of: move.to, rootName: rootName), default: []].append(.init(title: fileName(move.to), moved: true)) }
        for path in plan.unmoved { files[folder(of: path, rootName: rootName), default: []].append(.init(title: fileName(path), moved: false)) }
        return ordered(files.keys).map { name in
            // Moved files first, each part in the plan's order (stable: the Core lists them by
            // their old path).
            let all = files[name]!
            let lines = all.filter(\.moved) + all.filter { !$0.moved }
            return OrganizeTreeGroup(name: name, count: lines.count, lines: Array(lines.prefix(filesPerGroup)), more: max(0, lines.count - filesPerGroup))
        }
    }

    /// The mode's name after «Anteprima:» and «organizzati».
    nonisolated static func modeName(_ layout: CourseLayout) -> BilingualText {
        switch layout {
        case .module: BilingualText("per modulo", "by module")
        case .week: BilingualText("per settimana", "by week")
        case .webeep: BilingualText("come su WeBeep", "as on WeBeep")
        }
    }

    nonisolated static func choiceTitle(_ layout: CourseLayout) -> BilingualText {
        switch layout {
        case .module: BilingualText("Per modulo", "By module")
        case .week: BilingualText("Per settimana", "By week")
        case .webeep: BilingualText("Come su WeBeep", "As on WeBeep")
        }
    }

    /// The choice's second line; «Per modulo» names the first three sections of the course.
    nonisolated static func choiceSubtitle(_ layout: CourseLayout, moduleNames: [String]) -> BilingualText {
        switch layout {
        case .module:
            guard !moduleNames.isEmpty else {
                return BilingualText("Una cartella per ogni modulo, come nel programma del corso", "One folder per module, as in the course programme")
            }
            let list = moduleNames.prefix(3).enumerated().map { "\($0.offset + 1) · \($0.element)" }.joined(separator: ", ")
            return BilingualText("\(list), come nel programma del corso", "\(list), as in the course programme")
        case .week: return BilingualText("Una cartella per ogni settimana di lezione: comodo per ripassare in ordine", "One folder per week of lessons: handy for reviewing in order")
        case .webeep: return BilingualText("Le sezioni della pagina del corso", "The sections of the course page")
        }
    }

    /// «N di M file cambiano cartella. …» (step 2).
    nonisolated static func summary(_ plan: OrganizePlan) -> BilingualText {
        let moving = plan.moves.count
        guard moving > 0 else {
            return BilingualText("Nessuno dei \(plan.trackedCount) file cambia cartella. I file restano tutti sincronizzati.",
                                 "None of the \(englishCount(plan.trackedCount, "file", "files")) change folder. They all stay synced.")
        }
        return BilingualText("\(moving) di \(plan.trackedCount) file cambiano cartella. Nessun file viene riscaricato e restano tutti sincronizzati.",
                             "\(moving) of \(englishCount(plan.trackedCount, "file", "files")) change folder. Nothing is downloaded again and they all stay synced.")
    }

    /// What the preview leaves where it is and why, when anything: said, not hidden.
    nonisolated static func notes(_ plan: OrganizePlan) -> [BilingualText] {
        var notes: [BilingualText] = []
        if plan.waitingCount > 0 {
            notes.append(BilingualText("\(plan.waitingCount) file aspettano una tua scelta in «Da risolvere» e restano dove sono.",
                                       "\(englishCount(plan.waitingCount, "file is", "files are")) waiting for your choice in “To resolve” and stay where \(plan.waitingCount == 1 ? "it is" : "they are")."))
        }
        if plan.keptEditedCount > 0 {
            notes.append(BilingualText("\(plan.keptEditedCount) file con le tue note restano dove sono.",
                                       "\(englishCount(plan.keptEditedCount, "file", "files")) with your notes stay where \(plan.keptEditedCount == 1 ? "it is" : "they are")."))
        }
        if plan.datesDoNotSeparateWeeks {
            notes.append(BilingualText("Le date su WeBeep non distinguono le settimane di questo corso: molti file finiscono nella stessa cartella.",
                                       "The dates on WeBeep don't tell this course's weeks apart: many files end up in the same folder."))
        }
        return notes
    }

    nonisolated static func applyLabel(_ target: CourseLayout) -> BilingualText {
        target == .webeep ? BilingualText("Ripristina", "Restore") : BilingualText("Organizza", "Organize")
    }

    nonisolated static func progressText(moving: Int, abbreviation: String) -> BilingualText {
        BilingualText("Sposto \(moving) file di \(abbreviation) nelle nuove cartelle.",
                      "Moving \(englishCount(moving, "file", "files")) of \(abbreviation) into the new folders.")
    }

    nonisolated static func doneTitle(layout: CourseLayout, moved: Int, abbreviation: String) -> BilingualText {
        if layout == .webeep { return BilingualText("\(abbreviation) segue di nuovo WeBeep", "\(abbreviation) follows WeBeep again") }
        let mode = modeName(layout)
        return BilingualText("\(moved) file organizzati \(mode.italian)", "\(englishCount(moved, "file", "files")) organized \(mode.english)")
    }

    nonisolated static func doneText(layout: CourseLayout) -> BilingualText {
        layout == .webeep
            ? BilingualText("Le cartelle sono di nuovo le sezioni della pagina del corso.", "The folders are the sections of the course page again.")
            : BilingualText("I file nuovi che arrivano da WeBeep finiscono da soli nella cartella giusta. Puoi tornare indietro quando vuoi da «…» › Ripristina il layout di WeBeep.",
                            "New files from WeBeep land in the right folder on their own. You can go back whenever you like from “…” › Restore WeBeep Layout.")
    }

    /// The message an error shows, in both languages so it follows a language switch while it
    /// is on screen. `nil` for a cancellation, which is the user's choice, not a failure.
    nonisolated static func message(for error: Error, applying: Bool) -> BilingualText? {
        if error is CancellationError { return nil }
        if let error = error as? ModulePathMigrationError {
            switch error {
            case .planChanged:
                return BilingualText("Il corso è cambiato mentre guardavi l'anteprima: nessun file è stato spostato. Controlla la nuova anteprima.",
                                     "The course changed while you were looking at the preview: no file was moved. Check the new preview.")
            case .destinationOccupied(let path), .trackedPathCollision(let path), .normalizedPathCollision(let path):
                return BilingualText("In «\(path)» c'è già un altro elemento e BeepBar non lo sovrascrive. Spostalo o rinominalo, poi riprova.",
                                     "There is already something else at “\(path)” and BeepBar won't overwrite it. Move or rename it, then try again.")
            case .pendingRecovery, .pendingOperation:
                return BilingualText("BeepBar sta completando un'operazione interrotta su questa cartella. Riprova dopo la prossima sincronizzazione.",
                                     "BeepBar is finishing an interrupted operation on this folder. Try again after the next sync.")
            case .unresolvedMove:
                return BilingualText("Non tutti i file sono stati spostati. BeepBar completa lo spostamento alla prossima sincronizzazione, senza sovrascrivere nulla.",
                                     "Not every file was moved. BeepBar finishes the move at the next sync, without overwriting anything.")
            case .openConflict:
                return BilingualText("Alcuni file aspettano una tua scelta in «Da risolvere». Risolvili, poi riprova.",
                                     "Some files are waiting for your choice in “To resolve”. Resolve them, then try again.")
            case .invalidFolder:
                return BilingualText("Il percorso di una cartella non è valido o supera i limiti consentiti: nessun file è stato spostato.",
                                     "A folder path is invalid or exceeds the allowed limits: no file was moved.")
            default: break
            }
        }
        if error is PendingCourseFolderRenameError {
            return BilingualText("Una rinomina della cartella del corso non è ancora finita. Riprova dopo la prossima sincronizzazione.",
                                 "A rename of the course folder hasn't finished yet. Try again after the next sync.")
        }
        if error is RootOperationGateError {
            return BilingualText("BeepBar sta già lavorando su questa cartella. Riprova tra poco.", "BeepBar is already working on this folder. Try again in a moment.")
        }
        if error is URLError {
            return BilingualText("Impossibile leggere il corso da WeBeep. Controlla la connessione e riprova.",
                                 "Couldn't read the course from WeBeep. Check your connection and try again.")
        }
        return applying
            ? BilingualText("Organizzazione non riuscita. I file già spostati sono nelle nuove cartelle; gli altri vengono completati alla prossima sincronizzazione.",
                            "Organizing failed. Files already moved are in the new folders; the rest are completed at the next sync.")
            : BilingualText("Impossibile preparare l'anteprima. Nessun file è stato spostato.", "Couldn't prepare the preview. No file was moved.")
    }

    /// Shown instead of a result computed for another folder, account or course.
    nonisolated static let staleMessage = BilingualText(
        "Il corso, la cartella o l'account sono cambiati nel frattempo: questo risultato non vale più. Riapri «Organizza le cartelle…».",
        "The course, folder or account changed in the meantime: this result no longer applies. Open “Organize Folders…” again.")
}

// MARK: - Organize: service and flow

/// What the Organize flow needs from the app: `WeBeepAuthenticationController` in the app, a
/// fake in tests and in the harness. Every call that touches the sync folder runs in the Core,
/// off the main actor, under the controller's single `RootOperationGate`.
@MainActor protocol CourseOrganizeService: AnyObject {
    func organizeIdentity(courseID: Int64) -> OrganizeIdentity?
    func organizeOpen(courseID: Int64) async throws -> OrganizeContext
    func organizePreview(courseID: Int64, context: OrganizeContext, layout: CourseLayout, moveEditedFiles: Bool) async throws -> OrganizePlan
    func organizeApply(_ plan: OrganizePlan, progress: @escaping @Sendable (Int, Int) -> Void) async throws
}

extension WeBeepAuthenticationController: CourseOrganizeService {
    func organizeOpen(courseID: Int64) async throws -> OrganizeContext {
        let current = await courseLayout(courseID: courseID)
        let contents = try await organizeContents(courseID: courseID)
        let names = contents.sections.filter { $0.modules.contains { !$0.files.isEmpty } }.map(\.name)
        return OrganizeContext(current: current, moduleNames: names, contents: contents)
    }

    func organizePreview(courseID: Int64, context: OrganizeContext, layout: CourseLayout, moveEditedFiles: Bool) async throws -> OrganizePlan {
        guard let contents = context.contents, let identity = organizeIdentity(courseID: courseID) else { throw ModulePathMigrationError.planChanged }
        let preview = try await previewCourseLayout(courseID: courseID, to: layout, contents: contents, moveEditedFiles: moveEditedFiles)
        try validateOrganizeIdentity(identity)
        var plan = OrganizePlan.make(preview, courseFolder: identity.courseFolder)
        plan.identity = identity
        return plan
    }

    func organizeApply(_ plan: OrganizePlan, progress: @escaping @Sendable (Int, Int) -> Void) async throws {
        // A plan the Core did not compute (harness, tests) has nothing to apply.
        guard let source = plan.source, let identity = plan.identity else { throw ModulePathMigrationError.planChanged }
        try validateOrganizeIdentity(identity)
        try await applyCourseLayout(source, identity: identity, progress: progress)
    }
}

/// The «Organizza le cartelle» sheet's state, owned by `ShellRouter` so that «Continua in
/// background» can hide the sheet while the move goes on.
///
/// Invariants:
/// - nothing moves before `apply()`, and `apply()` only uses a plan the sheet is showing for the
///   options chosen (`CourseOrganizeDecisions.canApply`);
/// - every result is checked against the identity captured on open (`accepts`) and dropped,
///   with `staleMessage`, when the folder, account or course changed meanwhile;
/// - each new request cancels the previous one's task and bumps `generation`, so a late answer
///   to an older choice never replaces the current one;
/// - once the move has started it is not cancelled: the Core journals it and finishes it even
///   if interrupted, so the sheet offers no «Annulla» on step 3, only «Continua in background».
@MainActor final class CourseOrganizeFlow: ObservableObject {
    let courseID: Int64
    let abbreviation: String
    /// The course folder's name, for «Dopo»'s files that sit directly in it.
    let folderName: String
    private let service: CourseOrganizeService
    private let identity: OrganizeIdentity?

    @Published private(set) var step: OrganizeStep = .choose
    @Published private(set) var current: CourseLayout = .webeep
    @Published var target: CourseLayout = .module
    @Published private(set) var moveEditedFiles = true
    @Published private(set) var moduleNames: [String] = []
    @Published private(set) var plan: OrganizePlan?
    @Published private(set) var loading = true
    @Published private(set) var error: BilingualText?
    @Published private(set) var progress: (done: Int, total: Int) = (0, 0)
    /// The files the finished move changed, for step 4's title.
    @Published private(set) var moved = 0
    /// The layout before the last move, for step 4's «Annulla».
    @Published private(set) var previous: CourseLayout?
    /// «Continua in background»: the sheet is hidden, the move goes on.
    @Published var inBackground = false
    /// The sheet is gone for good: the router drops the flow.
    @Published private(set) var closed = false

    private var context: OrganizeContext?
    /// A failed/cancelled refresh must not let a later toggle reuse known-stale Moodle data.
    private var needsFreshContents = false
    /// The harness's flows draw their buttons as ready without a context; their service
    /// refuses every call, so nothing can be read or moved through them.
    private var previewOnly = false
    private var task: Task<Void, Never>?
    private var generation = 0



    init(courseID: Int64, abbreviation: String, folderName: String, restore: Bool, service: CourseOrganizeService) {
        self.courseID = courseID
        self.abbreviation = abbreviation
        self.folderName = folderName
        self.service = service
        identity = service.organizeIdentity(courseID: courseID)
        start(restore: restore)
    }

#if DEBUG
    /// The harness only: a flow drawn at a given step from a synthetic plan, with no service work.
    init(previewCourseID: Int64, abbreviation: String, folderName: String, service: CourseOrganizeService,
         step: OrganizeStep, current: CourseLayout, target: CourseLayout, moduleNames: [String], plan: OrganizePlan?, progress: (Int, Int) = (0, 0)) {
        courseID = previewCourseID
        self.abbreviation = abbreviation
        self.folderName = folderName
        self.service = service
        identity = nil
        self.step = step
        self.current = current
        self.target = target
        self.moduleNames = moduleNames
        self.plan = plan
        self.progress = progress
        moved = plan?.moves.count ?? 0
        previous = step == .done ? .webeep : nil
        loading = false
        previewOnly = true
    }
#endif

    var hasModules: Bool { !moduleNames.isEmpty }
    var canContinue: Bool { !loading && (context != nil || previewOnly) && CourseOrganizeDecisions.canContinue(target: target, current: current) }
    var canApply: Bool { CourseOrganizeDecisions.canApply(step: step, plan: plan, target: target, moveEditedFiles: moveEditedFiles, loading: loading) }

    private func start(restore: Bool) {
        let ticket = begin()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let context = try await service.organizeOpen(courseID: courseID)
                guard isCurrent(ticket) else { return }
                guard accepts() else { return reject() }
                self.context = context
                current = context.current
                moduleNames = context.moduleNames
                target = restore && context.current != .webeep ? .webeep : CourseOrganizeDecisions.defaultTarget(current: context.current, hasModules: !context.moduleNames.isEmpty)
                loading = false
                if restore && context.current != .webeep { continueToPreview() }
            } catch {
                guard isCurrent(ticket) else { return }
                fail(error, applying: false)
            }
        }
    }

    func choose(_ layout: CourseLayout) {
        guard step == .choose else { return }
        target = layout
    }

    /// «Continua»: step 2, with the Core's preview of the choice.
    func continueToPreview() {
        guard step == .choose, canContinue else { return }
        step = .preview
        runPreview()
    }

    /// «Sposta anche i file con le tue note»: the preview is computed again for the new option.
    func setMoveEditedFiles(_ on: Bool) {
        guard step == .preview, on != moveEditedFiles else { return }
        moveEditedFiles = on
        runPreview()
    }

    /// «Indietro»: back to the choice; the preview in flight is dropped.
    func back() {
        guard step == .preview else { return }
        _ = begin()
        loading = false
        plan = nil
        error = nil
        step = .choose
    }

    /// «Annulla» / Esc before the move, «Fine» after it: closes the sheet. Before the move this
    /// cancels the preview in flight, and nothing on disk has changed.
    func close() {
        guard step != .moving else { return }
        _ = begin()
        loading = false
        closed = true
    }

    /// «Continua in background» on step 3.
    func continueInBackground() {
        guard step == .moving else { return }
        inBackground = true
    }

    /// Step 4's «Annulla»: the preview of going back to the previous layout. It still has to be
    /// confirmed, like any move (deviation from the prototype's immediate undo, see NOTES).
    func undo() {
        guard step == .done, let previous else { return }
        current = target
        target = previous
        self.previous = nil
        step = .preview
        runPreview()
    }

    /// «Organizza»/«Ripristina»: the only place files move, after the user's explicit choice.
    func apply() {
        guard canApply, let plan else { return }
        guard accepts() else { return reject() }
        let ticket = begin()
        step = .moving
        error = nil
        progress = (0, plan.moves.count)
        let report = ProgressRelay { [weak self] done, total in
            guard let self, self.isCurrent(ticket), self.step == .moving else { return }
            if done > self.progress.done { self.progress = (done, total) }
        }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                guard isCurrent(ticket), accepts() else { return reject() }
                try await service.organizeApply(plan, progress: report.send)
                guard isCurrent(ticket) else { return }
                guard accepts() else { inBackground = false; return reject() }
                moved = plan.moves.count
                previous = current
                current = plan.layout
                self.plan = nil
                step = .done
                // Hidden and done: nothing left to say, so the sheet does not come back.
                if inBackground { closed = true }
            } catch {
                guard isCurrent(ticket) else { return }
                step = .preview
                inBackground = false
                fail(error, applying: true)
                // The Core reports a changed plan before moving anything: show the new one.
                if case ModulePathMigrationError.planChanged? = error as? ModulePathMigrationError { runPreview(keepingError: true, refreshingContents: true) }
            }
        }
    }

    private func runPreview(keepingError: Bool = false, refreshingContents: Bool = false) {
        guard let context else { return }
        needsFreshContents = needsFreshContents || refreshingContents
        let refreshContents = needsFreshContents
        let ticket = begin()
        let layout = target, moveEdited = moveEditedFiles
        plan = nil
        if !keepingError { error = nil }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                guard accepts() else { return reject() }
                var context = context
                if refreshContents {
                    // A changed remote plan must not loop over the sheet's cached Moodle page.
                    context = try await service.organizeOpen(courseID: courseID)
                    guard isCurrent(ticket) else { return }
                    guard accepts() else { return reject() }
                    self.context = context
                    needsFreshContents = false
                    moduleNames = context.moduleNames
                }
                let plan = try await service.organizePreview(courseID: courseID, context: context, layout: layout, moveEditedFiles: moveEdited)
                guard isCurrent(ticket) else { return }
                guard accepts() else { return reject() }
                self.plan = plan
                loading = false
            } catch {
                guard isCurrent(ticket) else { return }
                fail(error, applying: false)
            }
        }
    }

    /// A new request: the previous task is cancelled and its late answers ignored.
    private func begin() -> Int {
        task?.cancel()
        generation += 1
        loading = true
        return generation
    }

    private func isCurrent(_ ticket: Int) -> Bool { ticket == generation && !Task.isCancelled }

    private func accepts() -> Bool {
        CourseOrganizeDecisions.accepts(captured: identity, current: service.organizeIdentity(courseID: courseID))
    }

    private func reject() {
        loading = false
        plan = nil
        context = nil
        if step == .moving { step = .preview }
        error = CourseOrganizeDecisions.staleMessage
    }

    private func fail(_ error: Error, applying: Bool) {
        loading = false
        guard let message = CourseOrganizeDecisions.message(for: error, applying: applying) else { return }
        self.error = message
    }
}

/// Carries the Core's progress, reported off the main actor, to the flow with a main-actor hop.
private final class ProgressRelay: Sendable {
    private let update: @MainActor (Int, Int) -> Void
    init(_ update: @escaping @MainActor (Int, Int) -> Void) { self.update = update }
    @Sendable func send(_ done: Int, _ total: Int) {
        Task { @MainActor [update] in update(done, total) }
    }
}

// MARK: - Organize: views

/// The sheet in the window (AppSheetOrganize, AppOrganize2–4): a 640 pt glass card 60 pt below
/// the toolbar over the scrim, as `.sheet.org` draws it, not a system sheet.
struct CourseOrganizeOverlay: View {
    @ObservedObject var flow: CourseOrganizeFlow
    var showInFinder: () -> Void = {}
    /// Unused by step 1 (the boards have no such button); the editor moved to the course menu.
    var editModuleFolders: (() -> Void)?
    var onClosed: () -> Void = {}

    /// +1 going forward through the steps, -1 going back: the new step slides in from that side
    /// (`.sheet.org.fwd/.bwd`, `step-in` .3 s ease, 16 pt).
    @State private var direction: CGFloat = 1
    @State private var closing = false

    /// The sheet is mounted through its exit (`sheet-out` .18 s), so the router is told only after it.
    var body: some View {
        OverlayHost(isPresented: !flow.inBackground && !flow.closed, kind: .sheet, top: 60, dismiss: { flow.close() }) { card }
            .onChange(of: flow.closed, initial: true) { _, closed in
                guard closed, !closing else { return }
                closing = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(260))
                    onClosed()
                }
            }
            .onChange(of: flow.step) { old, new in
                direction = new.rawValue >= old.rawValue ? 1 : -1
                AccessibilityNotification.Announcement(new.announcement).post()
            }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: ComponentMetrics.sheet.gap) {
            ComponentSteps(titles: [tr("Scegli", "Choose"), tr("Anteprima", "Preview"), tr("Sposto", "Moving"), tr("Fatto", "Done")],
                           current: flow.step.rawValue)
            // Everything under the step bar is replaced with a slide-in; the bar itself stays.
            Group {
                switch flow.step {
                case .choose: choose
                case .preview: preview
                case .moving: moving
                case .done: done
                }
            }
            .id(flow.step)
            .transition(.asymmetric(insertion: .offset(x: 16 * direction).combined(with: .opacity), removal: .identity))
        }
        .motionAnimation(BeepbarStyle.Motion.ease(0.3), value: flow.step)
        .padding(ComponentMetrics.sheet.padding)
        .frame(width: 640, alignment: .leading)
        .organizeSheetFill(ComponentMetrics.sheet.radius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Organizza le cartelle", "Organize Folders"))
        .accessibilityAddTraits(.isModal)
    }

    private func heading(_ text: String) -> some View {
        // `.sheet h2` inherits the body's line-height 1.35.
        Text(text).font(BeepbarStyle.font(BeepbarStyle.TypeSize.headline, .bold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
            .cssLineHeight(size: BeepbarStyle.TypeSize.headline)
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            // `.sheet p`: 12 pt, line-height 1.45.
            .cssLineHeight(1.45, size: BeepbarStyle.TypeSize.small).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var errorLine: some View {
        if let error = flow.error {
            Text(error.text).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).foregroundStyle(BeepbarStyle.Tokens.warnInk.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var choose: some View {
        heading(tr("Come vuoi organizzare le cartelle di \(flow.abbreviation)?", "How do you want to organize \(flow.abbreviation)'s folders?"))
        paragraph(tr("WeBeep divide i file nelle sezioni della pagina del corso. Puoi tenerli così o riordinarli in un modo che segue lo studio. In ogni caso i file restano sincronizzati: quando arriva un file nuovo finisce nella cartella giusta.",
                     "WeBeep splits files into the sections of the course page. You can keep them that way or rearrange them to follow how you study. Either way the files stay synced: a new file lands in the right folder."))
        VStack(spacing: 8) {
            ForEach([CourseLayout.module, .week, .webeep], id: \.self) { layout in
                ComponentChoice(title: CourseOrganizeDecisions.choiceTitle(layout).text,
                                subtitle: CourseOrganizeDecisions.choiceSubtitle(layout, moduleNames: flow.moduleNames).text,
                                selected: flow.target == layout,
                                badges: badges(layout)) { flow.choose(layout) }
                    .disabled(flow.loading || (layout == .module && !flow.hasModules))
            }
        }
        errorLine
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(tr("Annulla", "Cancel")) { flow.close() }.buttonStyle(BeepbarButtonStyle()).keyboardShortcut(.cancelAction)
            Button(tr("Continua", "Continue")) { flow.continueToPreview() }.buttonStyle(BeepbarButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction).disabled(!flow.canContinue)
        }.padding(.top, 4)
    }

    private func badges(_ layout: CourseLayout) -> [String] {
        var result: [String] = []
        if layout == .module && flow.current != .module { result.append(tr("Consigliato", "Recommended")) }
        if layout == flow.current { result.append(tr("Adesso", "Current")) }
        return result
    }

    @ViewBuilder private var preview: some View {
        heading(tr("Anteprima: ", "Preview: ") + CourseOrganizeDecisions.modeName(flow.target).text)
        if let plan = flow.plan {
            paragraph(CourseOrganizeDecisions.summary(plan).text)
            OrganizeTrees(before: CourseOrganizeDecisions.before(plan, rootName: flow.folderName),
                          after: CourseOrganizeDecisions.after(plan, rootName: flow.folderName))
            ForEach(CourseOrganizeDecisions.notes(plan), id: \.italian) { paragraph($0.text) }
        } else if flow.loading {
            HStack(spacing: 8) {
                ComponentSpinner()
                paragraph(tr("Preparo l'anteprima…", "Preparing the preview…"))
            }.frame(maxWidth: .infinity, minHeight: 120)
        }
        errorLine
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Sposta anche i file con le tue note", "Also move files with your notes")).font(.system(size: 13))
                Text(tr("«I tuoi file» restano comunque dove li hai messi.", "“Your files” stay where you put them anyway."))
                    .font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }.foregroundStyle(BeepbarStyle.Tokens.label.color)
            Spacer(minLength: 12)
            ComponentToggle(label: tr("Sposta anche i file con le tue note", "Also move files with your notes"),
                            isOn: Binding(get: { flow.moveEditedFiles }, set: { flow.setMoveEditedFiles($0) }))
        }
        HStack(spacing: 8) {
            Button(tr("Indietro", "Back")) { flow.back() }.buttonStyle(BeepbarButtonStyle())
            Spacer(minLength: 0)
            Button(tr("Annulla", "Cancel")) { flow.close() }.buttonStyle(BeepbarButtonStyle()).keyboardShortcut(.cancelAction)
            Button(CourseOrganizeDecisions.applyLabel(flow.target).text) { flow.apply() }.buttonStyle(BeepbarButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction).disabled(!flow.canApply)
        }.padding(.top, 4)
    }

    @ViewBuilder private var moving: some View {
        VStack(spacing: 10) {
            OrganizeRing()
            heading(tr("Sposto i file…", "Moving the files…"))
            paragraph(CourseOrganizeDecisions.progressText(moving: flow.progress.total, abbreviation: flow.abbreviation).text).frame(maxWidth: 440)
            OrganizeProgressBar(fraction: flow.progress.total == 0 ? 0 : Double(flow.progress.done) / Double(flow.progress.total))
            paragraph(tr("Puoi chiudere questa finestra e continuare a usare BeepBar.", "You can close this window and keep using BeepBar.")).frame(maxWidth: 440)  // `.odone p`
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 12).padding(.bottom, 4)
        HStack {
            Spacer(minLength: 0)
            Button(tr("Continua in background", "Continue in Background")) { flow.continueInBackground() }
                .buttonStyle(BeepbarButtonStyle()).keyboardShortcut(.cancelAction)
        }.padding(.top, 4)
    }

    @ViewBuilder private var done: some View {
        VStack(spacing: 10) {
            OrganizeDoneMark()
            heading(CourseOrganizeDecisions.doneTitle(layout: flow.current, moved: flow.moved, abbreviation: flow.abbreviation).text)
            paragraph(CourseOrganizeDecisions.doneText(layout: flow.current).text).frame(maxWidth: 440)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 12).padding(.bottom, 4)
        HStack(spacing: 8) {
            Button(tr("Annulla", "Undo")) { flow.undo() }.buttonStyle(BeepbarButtonStyle()).disabled(flow.previous == nil)
            Spacer(minLength: 0)
            Button(tr("Mostra nel Finder", "Show in Finder"), action: showInFinder).buttonStyle(BeepbarButtonStyle())
            Button(tr("Fine", "Done")) { flow.close() }.buttonStyle(BeepbarButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
        }.padding(.top, 4)
    }
}

/// `.otrees`: «Adesso», an arrow, «Dopo» (columns 1fr 20 1.35fr, 8 pt gaps). Long previews
/// scroll inside a 380 pt frame instead of pushing the sheet's buttons off the window.
private struct OrganizeTrees: View {
    let before: [OrganizeTreeGroup]
    let after: [OrganizeTreeGroup]
    /// The trees' own height, measured: the frame follows it up to 380 pt, then scrolls.
    @State private var height: CGFloat = 0
    private let limit: CGFloat = 380

    var body: some View {
        ScrollView {
            trees.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollDisabled(height <= limit)
        .scrollIndicators(height <= limit ? .never : .automatic)
        .frame(height: min(limit, height))
    }

    private var trees: some View {
        OrganizeTreeColumns {
            tree(tr("Adesso", "Now"), before, animated: false)
            // `.oarr .ic`: the prototype's own 16 pt arrow in the tertiary ink.
            PanelSVGGlyph("M5 12h13M13 7l5 5-5 5", size: 16).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
            tree(tr("Dopo", "After"), after, animated: true)
        }
    }

    /// `animated` is the «Dopo» column: its folders rise in one after the other (`.ofo`, 35 ms apart) and
    /// its files appear after 120 ms, those that moved flying in from the left (`.ofl.mv`).
    private func tree(_ heading: String, _ groups: [OrganizeTreeGroup], animated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            // Every line takes the body's CSS line-height (1.35): without it the trees' rows sat 1 pt tighter than the boards'.
            Text(heading).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).cssLineBox(size: 11).padding(.bottom, 4)
            ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                HStack(spacing: 6) {
                    PanelSVGGlyph.folder(size: 12).foregroundStyle(BeepbarStyle.Tokens.secondary.color)  // `.ic.xs`
                    Text(group.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail).cssLineBox(size: 12)
                    Spacer(minLength: 4)
                    Text(tr("\(group.count) file", englishCount(group.count, "file", "files")))
                        .font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).cssLineBox(size: 11)
                }.foregroundStyle(BeepbarStyle.Tokens.label.color)
                    .modifier(TreeRowMotion(enabled: animated, style: .fadeUp, delay: Double(groupIndex) * 0.035))
                ForEach(Array(group.lines.enumerated()), id: \.offset) { lineIndex, line in
                    Text(line.title).font(.system(size: 11)).lineLimit(1).truncationMode(.tail).cssLineBox(size: 11)
                        .foregroundStyle((line.moved ? BeepbarStyle.Tokens.newInk : BeepbarStyle.Tokens.secondary).color)
                        .padding(.leading, 18)
                        .modifier(TreeRowMotion(enabled: animated, style: line.moved ? .flyIn : .fadeIn,
                                                delay: line.moved ? 0.14 + Double(groupIndex + lineIndex) * 0.04 : 0.12,
                                                duration: line.moved ? 0.42 : 0.26))
                }
                if group.more > 0 {
                    Text(tr("+ altri \(group.more)", "+ \(group.more) more")).font(.system(size: 11)).cssLineBox(size: 11)
                        .foregroundStyle(BeepbarStyle.Tokens.secondary.color).padding(.leading, 18)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: 10))
    }
}

extension View {
    /// CSS `line-height: 1.35` for a text that always stays on one line: a box of exactly `size × 1.35`.
    /// `cssLineHeight` also sets `lineSpacing`, which SwiftUI adds under a single line too, so the tree's
    /// rows came out about 1 pt taller than the boards' (`.ofl`: 14.85 pt + 3 pt gap).
    fileprivate func cssLineBox(size: CGFloat) -> some View { frame(height: size * CSSLineHeight.body) }
}

/// Applies an `AppearMotion` only to the «Dopo» tree.
private struct TreeRowMotion: ViewModifier {
    let enabled: Bool
    let style: AppearMotion.Style
    let delay: Double
    var duration: Double = 0.26
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.appearMotion(style, delay: delay, duration: duration) } else { content }
    }
}

/// The `.otrees` grid: three subviews at 1fr, 20 pt and 1.35fr with 8 pt gaps, top-aligned;
/// the arrow is centred vertically on the taller tree, as the board draws it.
private struct OrganizeTreeColumns: Layout {
    private let gap: CGFloat = 8
    private let arrow: CGFloat = 20

    private func widths(_ total: CGFloat) -> (CGFloat, CGFloat) {
        let free = max(0, total - arrow - 2 * gap)
        return (free / 2.35, free * 1.35 / 2.35)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let (left, right) = widths(width)
        let height = max(subviews[0].sizeThatFits(.init(width: left, height: nil)).height,
                         subviews[2].sizeThatFits(.init(width: right, height: nil)).height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (left, right) = widths(bounds.width)
        subviews[0].place(at: bounds.origin, proposal: .init(width: left, height: nil))
        subviews[1].place(at: CGPoint(x: bounds.minX + left + gap + arrow / 2, y: bounds.midY), anchor: .center, proposal: .init(width: arrow, height: nil))
        subviews[2].place(at: CGPoint(x: bounds.minX + left + 2 * gap + arrow, y: bounds.minY), proposal: .init(width: right, height: nil))
    }
}

/// `.odone .hi.ok`: the green disc pops from scale .4 (`ok-pop` .45 s spring) and its check is drawn
/// left to right (`chk-draw` .3 s ease, after .12 s). Plays when the step appears.
private struct OrganizeDoneMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var popped = false
    @State private var drawn = false
    var body: some View {
        Circle().fill(BeepbarStyle.Tokens.ok.color).frame(width: 44, height: 44)
            .overlay {
                // The prototype's own check (`.ic.l` at 24 pt, stroke 2.8), not the SF glyph.
                PanelSVGGlyph.check(size: 24).foregroundStyle(.white)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: drawn || reduceMotion ? 44 : 0)
                    }
            }
            .scaleEffect(popped || reduceMotion ? 1 : 0.4).opacity(popped || reduceMotion ? 1 : 0)
            .onAppear {
                withAnimation(BeepbarStyle.Motion.spring(0.45)) { popped = true }
                withAnimation(BeepbarStyle.Motion.ease(0.3).delay(0.12)) { drawn = true }
            }
            .accessibilityHidden(true)
    }
}

/// `.hi.ring` at 44 pt: a still arc, the progress bar below says how far the move is.
private struct OrganizeRing: View {
    var body: some View {
        ZStack {
            Circle().stroke(BeepbarStyle.Tokens.new.color.opacity(0.2), lineWidth: 3.5)
            Circle().trim(from: 0, to: 0.3).stroke(BeepbarStyle.Tokens.new.color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 36, height: 36).frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

/// `.pbar` 320 × 4 with the `--new` fill.
private struct OrganizeProgressBar: View {
    let fraction: Double
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(BeepbarStyle.Tokens.fill2.color)
            Capsule().fill(BeepbarStyle.Tokens.new.color).frame(width: 320 * min(1, max(0, fraction)))
        }
        .frame(width: 320, height: 4)
        // `.odone .pbar span` fills with `cubic-bezier(.45,0,.2,1)`: each reported step glides.
        .motionAnimation(BeepbarStyle.Motion.organizeFill, value: fraction)
        .accessibilityElement().accessibilityLabel(tr("Avanzamento", "Progress"))
        .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded()))%")
    }
}

// MARK: - Unsync alert and rename sheet

/// «Non sincronizzare più ABBR?» (AppUnsync): the course stays on disk, its updates stop.
struct CourseUnsyncAlert: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let course: ShellCourseLink
    let dismiss: () -> Void
    @State private var presented = true
    @State private var identity: UUID

    init(authentication: WeBeepAuthenticationController, course: ShellCourseLink, dismiss: @escaping () -> Void) {
        self.authentication = authentication
        self.course = course
        self.dismiss = dismiss
        _identity = State(initialValue: authentication.courseMaterialsIdentity)
    }

    /// Runs the exit (`alertout`, .16 s) before the router drops the alert.
    private func close() {
        presented = false
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(200)); dismiss() }
    }

    var body: some View {
        OverlayHost(isPresented: presented, kind: .alert, top: nil, dismiss: close) {
            ComponentAlert(title: tr("Non sincronizzare più \(course.abbreviation)?", "Stop syncing \(course.abbreviation)?"),
                           message: message) {
                // `.ai.th.ci`: the course's picture when it has one (the same cache as the sidebar tile).
                CourseTileIcon(abbreviation: course.abbreviation, hueIndex: course.hueIndex, courseID: course.id, size: 56, cornerRadius: 14)
                    .environment(\.courseArtworkCache, authentication.courseArtwork)
            } actions: {
                Button(tr("Non sincronizzare", "Stop syncing")) {
                    guard identity == authentication.courseMaterialsIdentity,
                          CourseMenuPolicy.canSetSync(authentication, courseID: course.id),
                          let summary = authentication.courses.first(where: { $0.id == course.id }) else { return }
                    authentication.setCourse(summary, enabled: false)
                    close()
                }
                .buttonStyle(BeepbarButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                .disabled(identity != authentication.courseMaterialsIdentity || !CourseMenuPolicy.canSetSync(authentication, courseID: course.id))
                Button(tr("Annulla", "Cancel"), action: close).buttonStyle(BeepbarButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
    }

    private var message: String {
        let folder = authentication.courseFolders[course.id] ?? course.name
        let place = authentication.rootURL.map { CourseOrganizeScreen.displayPath($0.appending(path: folder, directoryHint: .isDirectory)) } ?? folder
        return tr("I file restano in \(place) ma non arrivano più aggiornamenti. Le sue lezioni spariscono da BeepBar, tranne quelle in watchlist. Puoi riattivarlo dalla barra laterale.",
                  "The files stay in \(place) but no more updates arrive. Its lessons disappear from BeepBar, except those in Watchlist. You can turn it back on from the sidebar.")
    }
}

/// «Rinomina la cartella…»: today's folder rename (`renameFolder`), in a sheet of the new UI.
struct CourseRenameSheet: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let course: ShellCourseLink
    let dismiss: () -> Void
    @State private var name = ""
    @State private var submitted = false
    @State private var presented = true

    /// Runs the exit (`sheet-out`, .18 s) before the router drops the sheet.
    private func close() {
        presented = false
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(220)); dismiss() }
    }

    var body: some View {
        OverlayHost(isPresented: presented, kind: .sheet, top: 60, dismiss: close) {
            SheetBase(title: tr("Rinomina la cartella di \(course.abbreviation)", "Rename \(course.abbreviation)'s folder"),
                      message: tr("I file restano sincronizzati: BeepBar sposta la cartella e continua a usarla.", "The files stay synced: BeepBar moves the folder and keeps using it.")) {
                TextField(tr("Nome della cartella", "Folder name"), text: $name).componentFieldStyle().onSubmit(rename)
                if let error = authentication.courseRenameErrors[course.id] {
                    Text(error).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).foregroundStyle(BeepbarStyle.Tokens.warnInk.color)
                }
            } actions: {
                Button(tr("Annulla", "Cancel"), action: close).buttonStyle(BeepbarButtonStyle()).keyboardShortcut(.cancelAction)
                Button(tr("Rinomina", "Rename"), action: rename).buttonStyle(BeepbarButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || authentication.renamingCourseID != nil || !CourseMenuPolicy.canChangeCourse(authentication))
            }
        }
        .onAppear { name = authentication.courseFolders[course.id] ?? course.name }
        // Closes once the rename it started has ended without an error.
        .onChange(of: authentication.renamingCourseID) { _, renaming in
            if submitted, renaming == nil, authentication.courseRenameErrors[course.id] == nil { close() }
        }
    }

    private func rename() {
        guard let summary = authentication.courses.first(where: { $0.id == course.id }) else { return }
        submitted = true
        authentication.renameFolder(for: summary, to: name)
    }
}

private extension View {
    /// `.sheet.lgm`: `rgba(248,248,251,.82)` over a 26 px blur at 1.8 saturation, a hairline rim and the
    /// 0 18 44 -12 shadow. On macOS 26 `glassEffect` tinted the sheet grey-purple and let the cover show
    /// through, so the sheet is drawn as the mockup describes it: a flat translucent fill over a material.
    func organizeSheetFill(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(ComponentTokens.glassMenu.color, in: shape)
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.36), radius: 22, y: 18)
    }
}

/// The sidebar's course menus, built once per course and rebuilt only when something they read
/// changes. `courseMenu` makes an `NSMenu` and a hosted colour palette for each course, and the
/// sidebar asked for all of them on every body (~200 ms per run in the profile). The AppKit
/// right-click still reads a prebuilt menu (#30): this only decides when to build it, on the main
/// actor, from the same inputs `courseMenu` reads, so an enabled state or an action target can
/// never be older than the state the sidebar draws.
@MainActor final class CourseMenuMemo {
    struct Fingerprint: Equatable {
        let course: ShellCourseLink
        let owner: ObjectIdentifier
        let router: ObjectIdentifier
        let language: String
        let identity: UUID
        let hasFolder: Bool
        let hasRoot: Bool
        let canSynchronize: Bool
        let canChange: Bool
        let canSetSync: Bool
        let colorsEnabled: Bool
        let chosenHue: Int?
        let site: URL
    }
    private var menus: [Int64: (fingerprint: Fingerprint, menu: NSMenu)] = [:]
    /// How many menus were built, for tests.
    private(set) var builds = 0

    func menu(course: ShellCourseLink, authentication: WeBeepAuthenticationController, router: ShellRouter) -> NSMenu {
        let fingerprint = Fingerprint(course: course, owner: ObjectIdentifier(authentication), router: ObjectIdentifier(router),
            language: String(describing: AppLanguage.current), identity: authentication.courseMaterialsIdentity,
            hasFolder: authentication.courseFolders[course.id] != nil, hasRoot: authentication.rootURL != nil,
            canSynchronize: authentication.canSynchronizeCourse(course.id), canChange: CourseMenuPolicy.canChangeCourse(authentication),
            canSetSync: CourseMenuPolicy.canSetSync(authentication, courseID: course.id),
            colorsEnabled: authentication.courseColorScope != nil,
            chosenHue: authentication.chosenCourseHues(for: [course.id])[course.id], site: authentication.selectedSite.baseURL)
        if let stored = menus[course.id], stored.fingerprint == fingerprint { return stored.menu }
        builds += 1
        let menu = CourseOrganizeScreen.courseMenu(course: course, authentication: authentication, router: router)
        menus[course.id] = (fingerprint, menu)
        return menu
    }
}
