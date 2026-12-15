import Foundation
import BeepbarCore

// The menu bar panel of the new UI (wave 4, issue #347): every value it draws, decided by pure
// `nonisolated static` functions from plain inputs, so each board state is tested without a
// status item, a window or a controller (`MenuPanelModelTests`). The controller gathers the
// inputs on the main actor (`WeBeepAuthenticationController.refreshMenuBarSnapshot`) and stores
// the result in `MenuBarSnapshot.panel`; the panel's view reads only that snapshot, so opening the
// panel does no network, disk or database work.

/// What the menu bar icon shows. Three problem levels, as in #271:
/// dimmed = no connection / paused, ring = BeepBar retries by itself, dot = only the user can fix it.
enum MenuBarIconState: Equatable, Hashable, Sendable {
    case idle
    /// `progress` 0...1, or nil while the total isn't known yet (checking).
    case syncing(progress: Double?)
    /// Stop pressed: the fill drains back to empty, no pop.
    case cancelling
    case needsYou
    case retrying
    case dimmed
}

extension MenuBarIconState {
    /// The only place that ranks what the icon shows when several things are true at once.
    /// Highest first:
    /// 1. a pause the user sees (`visibleDataSaverPause`): always dimmed, even over a run;
    /// 2. a run in progress (checking, syncing, cancelling): its fill is never hidden;
    /// 3. files waiting for a choice (conflicts or Moodle's remote changes): the dot, also over
    ///    "retries by itself" and offline, like the panel's banner;
    /// 4. the last state's own level;
    /// 5. an expired Polimi sign-in, only where the icon would otherwise be idle.
    /// Exhaustive on purpose, no `default`: a new state or failure must be placed on a level here.
    nonisolated static func from(_ syncState: AppSyncState, pause: DataSaverPause?, progress: SyncProgress?,
                     pendingChoices: Bool, recordingsSignInExpired: Bool) -> MenuBarIconState {
        if pause != nil { return .dimmed }
        let base: MenuBarIconState = switch syncState {
        case .checking: .syncing(progress: nil)
        case .syncing:
            .syncing(progress: progress.flatMap { $0.total > 0 ? Double($0.completed) / Double($0.total) : nil })
        case .cancelling: .cancelling
        case .partial: .retrying
        case .failed(let failure): switch failure {
            case .connectivity: .dimmed
            case .serviceUnavailable, .partialSync: .retrying
            case .authenticationExpired, .incompatibleResponse, .credentialUnavailable, .local: .needsYou
            }
        case .conflicts, .recoveryBlocked, .loginRequired, .needsFolder: .needsYou
        case .starting, .readyUnchecked, .synced: .idle
        }
        switch base {
        case .syncing, .cancelling: return base
        case .idle, .needsYou, .retrying, .dimmed: break
        }
        if pendingChoices { return .needsYou }
        if base == .idle && recordingsSignInExpired { return .needsYou }
        return base
    }

    /// Accessibility label and tooltip. Bilingual like every string in the app.
    nonisolated var accessibilityText: String {
        switch self {
        case .idle: tr("BeepBar · tutto aggiornato", "BeepBar · up to date")
        case .syncing(let p):
            if let p { tr("BeepBar · sincronizzazione in corso, \(Int((p * 100).rounded()))%", "BeepBar · syncing, \(Int((p * 100).rounded()))%") }
            else { tr("BeepBar · controllo le novità", "BeepBar · checking for updates") }
        case .cancelling: tr("BeepBar · interrompo la sincronizzazione", "BeepBar · stopping the sync")
        case .needsYou: tr("BeepBar · serve una tua scelta", "BeepBar · needs your attention")
        case .retrying: tr("BeepBar · sincronizzazione incompleta, riprovo da solo", "BeepBar · sync incomplete, retrying on its own")
        case .dimmed: tr("BeepBar · in pausa o senza connessione", "BeepBar · paused or offline")
        }
    }
}

/// The panel's two course layouts (`.vtg`): cards in a column or a two-column grid. Stored as
/// the student's choice (`WeBeepAuthenticationController.menuPanelLayoutKey`).
enum MenuPanelLayout: String, CaseIterable, Equatable, Sendable { case list, grid }

/// How a card shows its lessons (`prog` in the prototype: «lezioni», «torta», «nascosto»).
/// Chosen in Settings (slice 3h); read from `menuPanelProgressKey` until that control exists.
enum MenuPanelProgressStyle: String, CaseIterable, Equatable, Sendable { case histogram, pie, hidden }

/// Everything a click in the panel can ask for. A plain `Sendable` value: the view hands it to
/// the dispatcher (`MenuPanelController.makeDispatcher`), which only hops with
/// `Task { @MainActor in … }`, so no click enters main-actor code from an AppKit callback.
enum MenuPanelAction: Equatable, Sendable {
    /// «Sincronizza ora» (⌘R).
    case synchronize
    /// «Ferma» (⌘.).
    case stopSync
    /// Today's menu action (`performMenuBarAction`), where the header shows it instead of Sync:
    /// «Riprova», «Riprova recupero», «Accedi», «Apri Impostazioni», «Apri conflitti».
    case primary
    case banner(ShellSyncPresentation.Action)
    /// The course's page in BeepBar.
    case openCourse(Int64)
    /// The course's page, for its new files («N file»).
    case openCourseFiles(Int64)
    /// «Riprendi»: the course's next lecture, through the menu Play path (`playNextRecording`).
    case play(RecordingMenuTarget)
    /// «Accedi con Polimi per riprodurre».
    case signInPolimi
    /// «In aula»: the course's latest lecture not done, ticked as attended in person.
    case markAttended(courseID: Int64, key: RecmanCourseKey)
    /// «Annulla» after «In aula» or after the hero's «Fatta» (both keep one `MenuPanelUndo` per course).
    case undoAttended(courseID: Int64)
    /// The hero's «Fatta»: that very lesson (`recordingID`, the one the hero shows) ticked as done,
    /// not the course's latest lecture (the prototype's `pmark(v, l, s)` with `l` = the hero lesson).
    case markRecordingDone(courseID: Int64, key: RecmanCourseKey, recordingID: String)
    /// «Mostra» in the summary card: the Novità page, on its files.
    case openNews
    case openApp, openFolder, openSettings, quit
    case setLayout(MenuPanelLayout)
}

/// One synced course as the panel needs it, read by the controller from what is already in
/// memory (the course list, the watch summaries, the last sync's counts).
struct MenuPanelCourseInput: Equatable, Sendable {
    var id: Int64
    /// The short name drawn on the card (NAML), as the sidebar shows it.
    var abbreviation: String
    var name: String
    var hueIndex: Int
    /// The archive key, `nil` for a course with no recordings code.
    var key: RecmanCourseKey?
    /// The course's watch summary, `nil` while no listing was ever loaded.
    var summary: CourseWatchSummary?
    /// What «Riprendi» plays: set only when `recordingMenuLines` would make the line clickable
    /// (a known account and a next lecture that passes `validatedNext`).
    var playTarget: RecordingMenuTarget?
    var canMarkAttended = true
    var archiveUnknown = false
    /// The next lecture's title, for the CTA (`RecordingsPresentation.title`).
    var nextTitle: String?
    /// The next lecture's id, what the hero's «Fatta» ticks.
    var nextRecordingID: String?
    var nextMinutes: Int?
    /// How much of the next lecture is already watched (1...99), nil when it is untouched or the
    /// committed entry is not known yet. The board's «Riprendi · 38%» shows this in place of the
    /// length once the lecture was started.
    var nextWatchedPercent: Int?
    /// Files the last sync added to this course.
    var newFiles = 0
    /// The newest of those files, for the «Ultimo: …» line without Recordings.
    var latestFileName: String?
}

/// The inputs of `MenuPanelModel.make`, all plain values.
struct MenuPanelInputs: Equatable, Sendable {
    var state: ShellSyncState
    var presentation: ShellSyncPresentation
    /// The running sync's progress, 0...1, when known (the header ring).
    var syncFraction: Double?
    var menuAction: MenuBarAction
    /// The title of `menuAction`, as today's menu shows it (`menuBarActionTitle`).
    var menuActionTitle: String
    var canSynchronize: Bool
    var hasRoot: Bool
    var layout: MenuPanelLayout = .list
    var progressStyle: MenuPanelProgressStyle = .histogram
    var courses: [MenuPanelCourseInput] = []
    /// The course whose «In aula» can still be undone.
    var undoCourseID: Int64?
    /// Supplied by the session lifecycle, never read from disk on panel opening (#347).
    var polimiExpiration: Date?
    var now: Date = Date()
}

/// The panel's header (`.hd`): the status icon, the title and subtitle, and one button.
struct MenuPanelHeader: Equatable, Sendable {
    enum Icon: Equatable, Sendable { case ok, warning, offline, syncing(Double) }
    enum Button: Equatable, Sendable {
        /// «Sincronizza ora», disabled when no sync can start.
        case sync(enabled: Bool)
        case stop
        /// Today's menu action in the button's place, with its symbol.
        case primary(symbol: String)
    }
    var icon: Icon
    var title: String
    var subtitle: String
    var button: Button
    /// The button's label and tooltip («Sincronizza ora (⌘R)», «Ferma (⌘.)», «Riprova recupero»).
    var buttonLabel: String
}

/// The calm banner under the header (`.calm` with its amber dot).
struct MenuPanelBanner: Equatable, Sendable {
    var title: String
    var subtitle: String
    var button: String
    var action: MenuPanelAction
}

/// One course card (`.pcard`), every text already resolved.
struct MenuPanelCard: Equatable, Sendable, Identifiable {
    /// What a row shows at its right edge (`.pmv`) and a tile under its name (`.phist.wide`, `.ppie`).
    enum Progress: Equatable, Sendable {
        case histogram([LessonProgress])
        case pie(fraction: Double, count: String)
    }
    /// The row's hover button (`.pqp`): plays the lesson the expanded row's capsule would play.
    struct QuickPlay: Equatable, Sendable {
        var label: String
        var action: MenuPanelAction
    }
    /// The card's action row (`.rcw`).
    enum Action: Equatable, Sendable {
        /// The play CTA: `title` (list only), `detail` (the length), its label and what it does.
        case play(title: String, detail: String, label: String, action: MenuPanelAction)
        /// «Accedi con Polimi per riprodurre» (grid «Accedi»).
        case signIn(title: String)
        /// «Tutte le N lezioni fatte» (grid «Tutte fatte»).
        case done(String)
        case course(String)
        /// «N file nuovi».
        case files(String)
        /// «Niente di nuovo dall'ultima sincronizzazione», muted.
        case nothing(String)
    }
    enum Mark: Equatable, Sendable {
        case mark(label: String, action: MenuPanelAction)
        case undo(label: String, action: MenuPanelAction)
    }

    var id: Int64
    var abbreviation: String
    var name: String
    /// The card's heading (`cardTitle`): «Parallel Computing», but «NAML» for a long name.
    var title: String
    var hueIndex: Int
    /// «4 da guardare», «Tutte fatte», «2 file nuovi» (the row's second line; the time left is in `statusLine`).
    var meta: String
    /// The row's «1 nuova» chip (`.pnw`); zero hides it.
    var newLessons: Int
    /// New files: the expanded row's «N file nuovi» button.
    var files: Int
    /// The grid tile's corner count (`.nbg`): lessons plus files.
    var cornerCount: Int
    var progress: Progress?
    /// The status word beside the progress (list only).
    var status: ProgressStatus?
    /// The progress row's accessibility label («12 di 30 lezioni fatte, 2 lezioni nuove»).
    var progressLabel: String
    var action: Action
    var mark: Mark?
    /// «Apri NAML in BeepBar».
    var openLabel: String
    /// «Mostra i 2 file nuovi».
    var filesLabel: String
    /// The expanded row's first line (`.pxs`): «10 di 24 lezioni fatte · ~15 h ancora da guardare»;
    /// empty for a course with no lessons known.
    var statusLine = ""
    var quickPlay: QuickPlay? = nil
    /// «N file nuovi», the expanded row's files button (`.pxbtn.nw`) and the files-only capsule.
    var filesTitle = ""
}

/// The block under the header (`.pnext`): the lesson to resume across all courses, or a one-line summary.
enum MenuPanelHero: Equatable, Sendable {
    struct Resume: Equatable, Sendable {
        var courseID: Int64
        var abbreviation: String
        var hueIndex: Int
        /// «Riprendi» for a lesson already started, else «Prossima lezione».
        var eyebrow: String
        var title: String
        /// «62% · 37 min rimasti», «Da iniziare · 1 h 38», «Accedi con Polimi per riprodurre».
        var subtitle: String
        /// The bar (`.pn-bar`); nil when the sign-in is needed.
        var fraction: Double?
        var needsSignIn: Bool
        var playLabel: String
        var playAction: MenuPanelAction
        var mark: MenuPanelCard.Mark?
        var openLabel: String
    }
    struct Summary: Equatable, Sendable {
        enum Icon: Equatable, Sendable { case calm, files }
        var icon: Icon
        var title: String
        var subtitle: String
        /// «Mostra» (files), none when everything is calm.
        var button: String?
    }
    case resume(Resume)
    case summary(Summary)
}

/// Everything the panel draws, in one language. Rebuilt with `MenuBarSnapshot` on the main actor.
struct MenuPanelSnapshot: Equatable, Sendable {
    var state: ShellSyncState
    var header: MenuPanelHeader
    var banner: MenuPanelBanner?
    var hero: MenuPanelHero? = nil
    var layout: MenuPanelLayout
    var progressStyle: MenuPanelProgressStyle
    /// «I tuoi corsi».
    var sectionTitle: String
    /// «4 da guardare · ~6 h», «Tutto fatto», «2 file nuovi».
    var sectionDetail: String
    var cards: [MenuPanelCard]
    /// Shown instead of the cards when no course is synced.
    var emptyText: String
    var listLabel: String
    var gridLabel: String
    var layoutLabel: String
    var openTitle: String
    var folderLabel: String
    var settingsLabel: String
    var quitLabel: String
    /// The footer's folder tile works only with a courses folder.
    var canOpenFolder: Bool
    var polimiCountdown: String? = nil

    /// The value before the first refresh; never shown (the init refreshes at once).
    static let empty = MenuPanelSnapshot(
        state: .ok, header: MenuPanelHeader(icon: .ok, title: "", subtitle: "", button: .sync(enabled: false), buttonLabel: ""),
        banner: nil, layout: .list, progressStyle: .histogram, sectionTitle: "", sectionDetail: "", cards: [], emptyText: "",
        listLabel: "", gridLabel: "", layoutLabel: "", openTitle: "", folderLabel: "", settingsLabel: "", quitLabel: "", canOpenFolder: false)
}

enum MenuPanelModel {
    /// The whole panel for `inputs`.
    nonisolated static func make(_ inputs: MenuPanelInputs, cachedCards: [MenuPanelCard]? = nil, cachedDetail: String? = nil) -> MenuPanelSnapshot {
        let banner = inputs.presentation.banner.map {
            MenuPanelBanner(title: $0.title, subtitle: $0.subtitle, button: $0.button, action: .banner($0.action))
        }
        let cards = cachedCards ?? inputs.courses.map { card($0, inputs: inputs) }
        return MenuPanelSnapshot(
            state: inputs.state,
            header: header(inputs),
            banner: banner,
            hero: hero(inputs),
            layout: inputs.layout,
            progressStyle: inputs.progressStyle,
            sectionTitle: tr("I tuoi corsi", "Your courses"),
            sectionDetail: cachedDetail ?? sectionDetail(state: inputs.state, courses: inputs.courses),
            cards: cards,
            emptyText: tr("Nessun corso sincronizzato", "No synced courses"),
            listLabel: tr("Elenco", "List"),
            gridLabel: tr("Griglia", "Grid"),
            layoutLabel: tr("Vista dei corsi", "Course view"),
            openTitle: tr("Apri BeepBar", "Open BeepBar"),
            folderLabel: tr("Apri la cartella dei corsi (⇧⌘O)", "Open the courses folder (⇧⌘O)"),
            settingsLabel: tr("Impostazioni (⌘,)", "Settings (⌘,)"),
            quitLabel: tr("Esci da BeepBar (⌘Q)", "Quit BeepBar (⌘Q)"),
            canOpenFolder: inputs.hasRoot,
            polimiCountdown: inputs.state == .polimi || inputs.state == .norec ? nil : polimiCountdown(expiration: inputs.polimiExpiration, now: inputs.now)
        )
    }

    /// Estimated days left in the ten-day session; the server can expire it sooner (#347).
    /// Round up so a live session with less than a day left never claims to be expired.
    nonisolated static func polimiCountdown(expiration: Date?, now: Date) -> String? {
        guard let expiration, expiration > now else { return nil }
        let days = Int(ceil(min(RecordingsSessionStore.maximumAge, expiration.timeIntervalSince(now)) / 86_400))
        return tr("Accesso Polimi scade tra \(italianCount(days, "giorno", "giorni"))",
                  "Polimi sign-in expires in \(englishCount(days, "day", "days"))")
    }

    /// The header: the icon by the presentation's tone, and the button.
    /// - A running sync (or today's «Annulla sincronizzazione») shows «Ferma».
    /// - Today's menu action shows in the button's place when it is not «Sincronizza ora» and the
    ///   banner does not already offer it (`bannerCovers`): «Riprova», «Riprova recupero», a sign-in
    ///   or Settings without a banner. So every action of today's menu stays one click away.
    /// - Otherwise «Sincronizza ora», enabled exactly when today's `canSynchronize` allows a sync.
    nonisolated static func header(_ inputs: MenuPanelInputs) -> MenuPanelHeader {
        let presentation = inputs.presentation
        let icon = headerIcon(inputs.state, fraction: inputs.syncFraction)
        let button: MenuPanelHeader.Button
        let label: String
        if inputs.state == .syncing || inputs.menuAction == .cancelSync {
            button = .stop
            label = tr("Ferma (⌘.)", "Stop (⌘.)")
        } else if inputs.menuAction != .synchronize, !bannerCovers(inputs.menuAction, banner: presentation.banner?.action) {
            button = .primary(symbol: primarySymbol(inputs.menuAction))
            label = inputs.menuActionTitle
        } else {
            button = .sync(enabled: inputs.canSynchronize)
            label = tr("Sincronizza ora (⌘R)", "Sync now (⌘R)")
        }
        return MenuPanelHeader(icon: icon, title: presentation.title, subtitle: presentation.subtitle, button: button, buttonLabel: label)
    }

    /// The header's status icon by state, as the boards draw it (the prototype's `hdOk`, `hdWarn`,
    /// `hdOff`, `hdSync`). Files to resolve and an expired Polimi sign-in keep the green tick:
    /// the materials are up to date and the amber banner below says what is needed. The shared
    /// presentation gives pending a warning tone for the toolbar, which painted the panel's icon
    /// amber against the Pending board (#347). Exhaustive with no `default`.
    nonisolated static func headerIcon(_ state: ShellSyncState, fraction: Double?) -> MenuPanelHeader.Icon {
        switch state {
        case .ok, .norec, .caughtup, .pending, .polimi: .ok
        case .webeep, .incomplete, .nofolder: .warning
        case .offline, .saver: .offline
        case .syncing: .syncing(min(1, max(0, fraction ?? 0.3)))
        }
    }

    /// Whether the banner's button already does what today's menu action would.
    nonisolated static func bannerCovers(_ action: MenuBarAction, banner: ShellSyncPresentation.Action?) -> Bool {
        switch (action, banner) {
        case (.openConflicts, .resolve?), (.signIn, .signInWeBeep?), (.retryCredentialStorage, .signInWeBeep?), (.openSettings, .chooseFolder?): true
        default: false
        }
    }

    nonisolated static func primarySymbol(_ action: MenuBarAction) -> String {
        switch action {
        case .retryCredentialStorage, .retryRecovery: "arrow.clockwise"
        case .signIn: "person.crop.circle"
        case .openSettings: "gearshape"
        case .openConflicts: "exclamationmark.circle"
        case .cancelSync: "stop.fill"
        case .synchronize: "arrow.triangle.2.circlepath"
        }
    }

    /// The label row's right side (`labelRight`): without Recordings the new files; with nothing
    /// left to watch «Tutto fatto»; else the lessons to watch and the time left. With Recordings
    /// on but no course's lessons known yet, the files line is shown rather than claiming
    /// «Tutto fatto».
    nonisolated static func sectionDetail(state: ShellSyncState, courses: [MenuPanelCourseInput]) -> String {
        let files = courses.reduce(0) { $0 + $1.newFiles }
        let known = courses.compactMap(\.summary).filter { $0.total > 0 }
        if state == .norec || known.isEmpty {
            return files > 0 ? tr(italianCount(files, "file nuovo", "file nuovi"), englishCount(files, "new file", "new files")) : tr("Nessuna novità", "No new files")
        }
        let remaining = known.reduce(0) { $0 + max(0, $1.total - $1.done) }
        if remaining == 0 && courses.contains(where: \.archiveUnknown) { return "" }
        if state == .caughtup || remaining == 0 { return tr("Tutto fatto", "All done") }
        let minutes = known.reduce(0) { $0 + $1.remainingMinutes }
        let count = tr("\(remaining) da guardare", "\(remaining) to watch")
        return RecordingWatchProgress.remainingTimeText(minutes: minutes).map { "\(count) · \($0)" } ?? count
    }

    /// One course row or tile (`prow` in the prototype, 7 Dec revision). A course whose lessons are
    /// not known (Recordings off, or no listing loaded yet) is drawn as the «norec» row: its new
    /// files only. The row is the same in both layouts; only the view differs.
    nonisolated static func card(_ course: MenuPanelCourseInput, inputs: MenuPanelInputs) -> MenuPanelCard {
        let files = inputs.state == .caughtup ? 0 : course.newFiles
        let filesLabel = files == 1 ? tr("Mostra il file nuovo", "Show the new file") : tr("Mostra i \(files) file nuovi", "Show the \(files) new files")
        let filesTitle = tr(italianCount(files, "file nuovo", "file nuovi"), englishCount(files, "new file", "new files"))
        let openLabel = tr("Apri \(course.abbreviation) in BeepBar", "Open \(course.abbreviation) in BeepBar")
        let summary = inputs.state == .norec ? nil : course.summary.flatMap { $0.total > 0 ? $0 : nil }

        guard let summary else {
            let meta = files > 0 ? filesTitle : tr("Nessuna novità", "No new files")
            return MenuPanelCard(
                id: course.id, abbreviation: course.abbreviation, name: course.name,
                title: cardTitle(name: course.name, abbreviation: course.abbreviation), hueIndex: course.hueIndex, meta: meta,
                newLessons: 0, files: files, cornerCount: files,
                progress: nil, status: nil, progressLabel: meta,
                action: files > 0 ? .files(filesTitle) : .nothing(tr("Niente di nuovo dall'ultima sincronizzazione", "Nothing new since the last sync")),
                mark: nil, openLabel: openLabel, filesLabel: filesLabel, filesTitle: filesTitle)
        }

        let done = min(summary.done, summary.total)
        let remaining = summary.total - done
        let fresh = min(summary.newCount ?? 0, remaining)
        let lessons = lessons(for: summary, nextPercent: course.nextWatchedPercent)
        let meta: String
        if remaining == 0 && course.archiveUnknown {
            meta = tr("Lezioni aggiunte: \(done)/\(summary.total)", "Linked lessons: \(done)/\(summary.total)")
        } else if remaining == 0 {
            meta = tr("Tutte fatte", "All done")
        } else {
            meta = tr("\(remaining) da guardare", "\(remaining) to watch")
        }
        let timeLeft = RecordingWatchProgress.remainingTimeText(minutes: summary.remainingMinutes)
        let statusLine = tr("\(done) di \(summary.total) lezioni fatte", "\(done) of \(englishCount(summary.total, "lesson", "lessons")) done")
            + (remaining > 0 ? timeLeft.map { tr(" · \($0) ancora da guardare", " · \($0) left to watch") } ?? "" : "")
        let freshLabel = fresh == 1 ? tr("1 lezione nuova", "1 new lesson") : tr("\(fresh) lezioni nuove", "\(fresh) new lessons")
        let progressLabel = tr("\(done) di \(summary.total) lezioni fatte", "\(done) of \(englishCount(summary.total, "lesson", "lessons")) done") + (fresh > 0 ? ", " + freshLabel : "")
        let progress: MenuPanelCard.Progress? = switch inputs.progressStyle {
        case .histogram: .histogram(lessons)
        case .pie: .pie(fraction: lessons.watchedFraction, count: "\(done)/\(summary.total)")
        case .hidden: nil
        }

        let action: MenuPanelCard.Action
        var quickPlay: MenuPanelCard.QuickPlay?
        if remaining == 0 && course.archiveUnknown {
            action = .course(tr("Apri lezioni", "Open lessons"))
        } else if remaining == 0 {
            action = .done(tr("Tutte le \(summary.total) lezioni fatte", "All \(summary.total) lessons done"))
        } else if !course.canMarkAttended && course.playTarget == nil {
            action = .course(tr("Apri lezioni", "Open lessons"))
        } else if inputs.state == .polimi {
            action = .signIn(title: tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play"))
        } else {
            let title = course.nextTitle ?? tr("Prossima lezione", "Next lesson")
            let label = WeBeepAuthenticationController.recordingMenuHint(title: title)
            let play = course.playTarget.map(MenuPanelAction.play) ?? .openCourse(course.id)
            action = .play(title: title, detail: course.nextWatchedPercent.map { "\($0)%" } ?? course.nextMinutes.map(durationText) ?? "",
                           label: tr(label.italian, label.english), action: play)
            quickPlay = .init(label: tr(label.italian, label.english), action: play)
        }
        var mark: MenuPanelCard.Mark?
        // The last mark makes remaining zero; it must still be reversible (#347).
        if inputs.undoCourseID == course.id {
            mark = .undo(label: tr("Annulla l'ultima lezione segnata come fatta", "Undo the last lesson marked as done"), action: .undoAttended(courseID: course.id))
        } else if remaining > 0, course.canMarkAttended, let key = course.key {
            mark = .mark(label: tr("Seguita in aula: segna l'ultima lezione come fatta", "Attended in class: mark the latest lesson as done"),
                         action: .markAttended(courseID: course.id, key: key))
        }
        return MenuPanelCard(
            id: course.id, abbreviation: course.abbreviation, name: course.name,
            title: cardTitle(name: course.name, abbreviation: course.abbreviation), hueIndex: course.hueIndex, meta: meta,
            newLessons: fresh, files: files, cornerCount: fresh + files,
            progress: progress, status: course.archiveUnknown ? nil : lessons.status,
            progressLabel: progressLabel, action: action, mark: mark, openLabel: openLabel, filesLabel: filesLabel,
            statusLine: statusLine, quickPlay: quickPlay, filesTitle: filesTitle)
    }

    /// The block under the header (`phero` in the prototype). The lesson to resume across the
    /// courses: a lesson already started comes first, then the newest next lecture. «Prossima
    /// lezione» is what each course's play path would start, so the card never promises a lesson the
    /// button does not play. Without lessons to watch it is a summary: the new files («Mostra»), or
    /// «Tutto in pari». `nil` (no block) when there is nothing to say.
    nonisolated static func hero(_ inputs: MenuPanelInputs) -> MenuPanelHero? {
        let known = inputs.state == .norec ? [] : inputs.courses.filter { ($0.summary?.total ?? 0) > 0 }
        let polimi = inputs.state == .polimi
        if inputs.state != .caughtup {
            let candidates = known.filter { course in
                guard let summary = course.summary else { return false }
                return summary.done < summary.total && course.nextTitle != nil
            }
            let ranked = candidates.enumerated().sorted { lhs, rhs in
                let (a, b) = (lhs.element, rhs.element)
                let (sa, sb) = (a.nextWatchedPercent != nil, b.nextWatchedPercent != nil)
                if sa != sb { return sa }
                let (da, db) = (a.summary?.next?.recordedAt ?? .distantPast, b.summary?.next?.recordedAt ?? .distantPast)
                return da != db ? da > db : lhs.offset < rhs.offset
            }
            if let course = ranked.first?.element, let title = course.nextTitle {
                let percent = course.nextWatchedPercent ?? 0
                let started = percent > 0
                let left = course.nextMinutes.map { max(1, Int((Double($0) * Double(100 - percent) / 100).rounded())) }
                let subtitle: String
                if polimi { subtitle = tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play") }
                else if started { subtitle = left.map { tr("\(percent)% · \(durationText($0)) rimasti", "\(percent)% · \(durationText($0)) left") } ?? "\(percent)%" }
                else { subtitle = course.nextMinutes.map { tr("Da iniziare · \(durationText($0))", "Not started · \(durationText($0))") } ?? tr("Da iniziare", "Not started") }
                let hint = WeBeepAuthenticationController.recordingMenuHint(title: title)
                var mark: MenuPanelCard.Mark?
                if inputs.undoCourseID == course.id {
                    mark = .undo(label: tr("Annulla l'ultima lezione segnata come fatta", "Undo the last lesson marked as done"), action: .undoAttended(courseID: course.id))
                } else if !polimi, course.canMarkAttended, let key = course.key, let recordingID = course.nextRecordingID {
                    mark = .mark(label: tr("Segna «\(title)» come fatta", "Mark “\(title)” as done"),
                                 action: .markRecordingDone(courseID: course.id, key: key, recordingID: recordingID))
                }
                return .resume(.init(
                    courseID: course.id, abbreviation: course.abbreviation, hueIndex: course.hueIndex,
                    eyebrow: started ? tr("Riprendi", "Resume") : tr("Prossima lezione", "Next lesson"), title: title, subtitle: subtitle,
                    fraction: polimi ? nil : Double(percent) / 100, needsSignIn: polimi,
                    playLabel: polimi ? tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play") : tr(hint.italian, hint.english),
                    playAction: polimi ? .signInPolimi : course.playTarget.map(MenuPanelAction.play) ?? .openCourse(course.id),
                    mark: mark, openLabel: tr("Apri \(course.abbreviation) in BeepBar", "Open \(course.abbreviation) in BeepBar")))
            }
        }
        if known.isEmpty {
            let files = inputs.courses.reduce(0) { $0 + $1.newFiles }
            guard files > 0 else { return nil }
            let withFiles = inputs.courses.filter { $0.newFiles > 0 }
            let last = withFiles.last(where: { $0.latestFileName != nil })?.latestFileName
            let courses = withFiles.count
            let place = tr(courses == 1 ? "in 1 corso" : "in \(courses) corsi", courses == 1 ? "in 1 course" : "in \(courses) courses")
            return .summary(.init(icon: .files, title: tr(italianCount(files, "file nuovo", "file nuovi"), englishCount(files, "new file", "new files")),
                                  subtitle: place + (last.map { tr(" · ultimo: \($0)", " · latest: \($0)") } ?? ""), button: tr("Mostra", "Show")))
        }
        return .summary(.init(icon: .calm, title: tr("Tutto in pari", "All caught up"),
                              subtitle: inputs.state == .caughtup ? tr("Hai visto tutte le lezioni · nessuna novità", "You've watched every lesson · nothing new")
                                                                  : tr("Hai visto tutte le lezioni. Ti avviso quando ne arriva una nuova.", "You've watched every lesson. I'll tell you when a new one arrives."),
                              button: nil))
    }

    /// The card's heading, as the boards write it (the prototype's `short`): a name of one or two
    /// meaningful words is readable whole («Parallel Computing», «Quantum Physics»), while its
    /// initials («PC», «QP») say little; a longer name takes the sidebar's abbreviation («NAML»).
    /// The code prefix («054301 - ») and bracketed years are dropped as `CourseAbbreviation` does.
    nonisolated static func cardTitle(name: String, abbreviation: String) -> String {
        var text = name
        if let dash = text.range(of: " - "), text[..<dash.lowerBound].allSatisfy({ $0.isNumber || $0.isWhitespace }) {
            text = String(text[dash.upperBound...])
        }
        text = text.replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^)]*\\)", with: " ", options: .regularExpression)
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let meaningful = words.filter { !CourseAbbreviation.connectives.contains($0.lowercased()) }
        guard !meaningful.isEmpty, meaningful.count <= 2 else { return abbreviation }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The histogram's bars from a summary, which keeps counts but not each lesson: the lessons
    /// done first (full), then the rest empty, the newest `newCount` of them outlined as new.
    /// The order matches the archive's (oldest first, so the new ones are at the end); a lesson
    /// started but not finished shows empty, since the summary does not keep its position.
    ///
    /// `nextPercent` is how much of the next lesson (the one the card offers to play) is watched:
    /// the board draws that lesson's bar part-filled (`pcard`: `h: prog%`, at least 14 %), right
    /// after the done ones. Only 1...99 counts; the bar is still not done.
    nonisolated static func lessons(for summary: CourseWatchSummary, nextPercent: Int? = nil) -> [LessonProgress] {
        let total = max(0, summary.total)
        let done = min(max(0, summary.done), total)
        let fresh = min(max(0, summary.newCount ?? 0), total - done)
        let partial = nextPercent.flatMap { (1...99).contains($0) ? Double($0) / 100 : nil }
        return (0..<total).map { index in
            if index < done { return LessonProgress(watched: 1) }
            return LessonProgress(watched: index == done ? partial ?? 0 : 0, isNew: index >= total - fresh)
        }
    }

    /// A lesson's length as the prototype writes it (`hm`): «45 min», «1 h 05».
    nonisolated static func durationText(_ minutes: Int) -> String {
        let minutes = max(0, minutes)
        let hours = minutes / 60
        let rest = minutes % 60
        return hours > 0 ? "\(hours) h \(rest < 10 ? "0" : "")\(rest)" : "\(rest) min"
    }

    /// When the next automatic attempt runs (parity #15: derived from the chosen interval, not
    /// stored): the last run's end plus the interval, never in the past (a Mac that slept past it
    /// retries at the next check, so `now` stands in). `nil` with automatic sync off.
    nonisolated static func nextAttempt(lastRun: Date?, interval: Int, automatic: Bool, now: Date) -> Date? {
        guard automatic, interval > 0, let lastRun else { return nil }
        return max(lastRun.addingTimeInterval(TimeInterval(interval)), now)
    }

    /// The course WeBeep did not answer for, from the last run's per-course failures: the first
    /// failed course's short name, `nil` when none failed as a whole.
    /// `enabledIDs`: a course the user stopped syncing since the last run no longer counts as failing.
    nonisolated static func failedCourse(_ summary: SyncCompletionSummary?, abbreviations: [Int64: String], enabledIDs: Set<Int64>? = nil) -> String? {
        guard let failed = summary?.perCourse.first(where: { $0.courseFailure != nil && enabledIDs?.contains($0.courseID) ?? true }) else { return nil }
        return abbreviations[failed.courseID] ?? failed.courseFolder
    }

    /// The hero's «Fatta» lecture: `id` when it is still known, not completed and editable.
    nonisolated static func recording(withID id: String, in recordings: [RecmanRecording], row: (RecmanRecording) -> RecordingsPresentation.WatchRow) -> RecmanRecording? {
        recordings.first { $0.id == id && { let value = row($0); return value.known && !value.completed && value.checkboxEnabled }($0) }
    }

    /// The lecture «In aula» ticks: the most recent one that is known, not completed and editable
    /// (the prototype's `latest`: the newest lesson not done, the one just attended in person).
    /// `nil` when the listing is not loaded or nothing qualifies; the caller then opens the course.
    nonisolated static func attendedLecture(_ recordings: [RecmanRecording], row: (RecmanRecording) -> RecordingsPresentation.WatchRow) -> RecmanRecording? {
        recordings
            .filter { let value = row($0); return value.known && !value.completed && value.checkboxEnabled }
            .max { ($0.recordedAt, $0.id) < ($1.recordedAt, $1.id) }
    }
}
