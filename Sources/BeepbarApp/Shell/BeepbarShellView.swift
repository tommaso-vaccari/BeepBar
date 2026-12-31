import AppKit
import SwiftUI
import BeepbarCore
import BeepbarEngine

/// The main window's content (issue #337): a `NavigationSplitView` with the sidebar
/// (`ShellSidebar`) and one page, a toolbar with «Indietro», the page's title, the sync state, the
/// search field (⌘F); the shortcuts sheet is on ⌘/. Settings is its own window
/// (`SettingsWindowController`).
///
/// Only the new UI pages are hosted here. Unsynced course clicks request an in-window
/// confirmation before changing selection or starting the existing sync action (#335).
struct BeepbarShellView: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var recordings: RecordingsController
    @ObservedObject var router: ShellRouter
    @ObservedObject private var lectureLayout = LectureLayoutPreference.shared
    /// Owned here so the account menu shares one dialog with Settings' Account section.
    @State private var showSignOutConfirmation = false
    /// The window's size, for the aura behind the sidebar column (`ShellAuraLayer`).
    /// Written on every resize frame, read only by the aura (`ShellWindowSizeModel`): not state the shell body observes.
    @State private var windowSize = ShellWindowSizeModel()
    /// Only a threshold crossing invalidates the shell, rather than every live-resize frame.
    @State private var compactCourseLayout = true
    /// The window's subtitle as a hosted page set it (`WindowSubtitleReader`), for the title bar.
    @State private var windowSubtitle = ""
    /// The palette generation is part of the page identity (see `pageIdentity`).
    @ObservedObject private var paletteController = PaletteController.shared
    @State private var searchFocused = false
    @State private var lectureFullscreen = false
    @State private var lectureFullscreenWindow: NSWindow?
    @State private var lectureFullscreenTransition = false
    @State private var lectureSavedColumns: NavigationSplitViewVisibility?
    @State private var lecturePendingNativeControls = false
    /// The onboarding page was on screen since the shell was last built: the shell that follows plays `.win.hello`.
    @State private var cameFromOnboarding = false

    /// Only the main shell rebuilds on a language change: onboarding owns its current step in
    /// transient @State, which must survive EN/IT switches on Folder and Account (#346).
    nonisolated enum PageIdentity: Hashable {
        case onboarding
        case shell(AppLanguage, palette: Int)
    }

    /// A language-independent onboarding branch preserves navigation without persisting steps. The
    /// shell is rebuilt on a language change and on a palette change (`PaletteController.generation`):
    /// a token is read when a view is built, so views that drew with the old palette must be replaced.
    nonisolated static func pageIdentity(needsOnboarding: Bool, language: AppLanguage, palette: Int = 0) -> PageIdentity {
        needsOnboarding ? .onboarding : .shell(language, palette: palette)
    }

    var body: some View {
        page
            .respectReducedMotion()
            .environment(\.locale, authentication.language.locale)
            .id(Self.pageIdentity(needsOnboarding: authentication.needsOnboarding, language: authentication.language, palette: paletteController.generation))
            .modifier(FirstCoursePickerHost(authentication: authentication))
            .tourOverlay(authentication: authentication, router: router)
            .onChange(of: authentication.needsOnboarding) { _, needsOnboarding in
                if needsOnboarding { leaveLectureFullscreen() }
            }
    }

    @ViewBuilder private var page: some View {
        switch Self.pageIdentity(needsOnboarding: authentication.needsOnboarding, language: authentication.language, palette: paletteController.generation) {
        case .onboarding:
            OnboardingScreen(authentication: authentication)
                .frame(width: OnboardingMetrics.width, height: OnboardingMetrics.height)
                .navigationTitle(ShellRouter.windowTitle(page: router.page, courseName: nil, needsOnboarding: true))
                .onAppear { cameFromOnboarding = true }
        case .shell:
            NavigationSplitView(columnVisibility: $router.columnVisibility) {
                ShellSidebar(authentication: authentication, recordings: recordings, router: router,
                             open: { router.go($0) }, openSettings: openSettings,
                             requestSignOut: { showSignOutConfirmation = true })
                    .windowHello(cameFromOnboarding, part: .sidebar)
            } detail: {
                detail
            }
            // The SwiftUI minimum is the window's below the toolbar: the hosting controller adds
            // the title bar's safe area to it (`sizingOptions = [.minSize]`), so the whole
            // window's minimum is `contentMinSize` (Codex round 2 P2: it measured 960 × 652).
            .frame(minWidth: ConfigurationWindowController.contentMinSize.width,
                   minHeight: ConfigurationWindowController.contentMinSize.height - ConfigurationWindowController.toolbarHeight)
            .onGeometryChange(for: Bool.self) { CourseScreen.usesCompactLayout(windowWidth: $0.size.width) } action: {
                compactCourseLayout = $0
            }
            // The sidebar button next to the traffic lights, over both columns, so it stays where
            // it is when the sidebar hides (⌃⌘S and the Vista menu do the same). Not in the 7 Dec
            // board; kept by the owner's decision (14 Dec).
            .overlay(alignment: .topLeading) {
                ToolbarButton(systemImage: "sidebar.left", accessibilityLabel: tr("Mostra/Nascondi barra laterale (⌃⌘S)", "Show/Hide Sidebar (⌃⌘S)"),
                              isOn: false) { perform(.toggleSidebar) }
                    .padding(.leading, ShellTitleBarMetrics.sidebarButtonLeading)
                    .padding(.top, ShellTitleBarMetrics.lightsCentreY - ShellTitleBarMetrics.sidebarButtonSize / 2)
                    .ignoresSafeArea()
            }
            // `.win.hello`: the welcome after onboarding; the flag is consumed once the shell is on screen.
            .windowHello(cameFromOnboarding, part: .window)
            .onAppear { cameFromOnboarding = false }
            // The window's own translucent background (`--win`); the sidebar panel floats on it.
            .background {
                ShellWindowBackground(reportingSizeTo: windowSize)
            }
            // The aura's blobs are placed in window coordinates in both layers, and take the
            // course's colour on a course page (`ShellAura.colours`).
            .environment(\.shellWindowSize, windowSize)
            .environment(\.shellAuraHue, auraHue)
            .environment(\.shellSearchQuery, $router.searchQuery)
            .modifier(ComponentMaterialsOverlayHost(scope: .window))
            .environment(\.openLecture, openLecture)
            // Opening a course or Novità reads the last sync's file news (#384); a newer sync
            // while that page stays open is read as well, so its badge never shows beside it.
            .onChange(of: shownPage, initial: true) { _, next in markFileNewsSeen(opening: next) }
            .onChange(of: authentication.lastSyncSummaryIdentity) { markFileNewsSeen(opening: shownPage) }
            .onChange(of: shownPage) { previous, next in
                if case .lecture = previous, case .lecture = next { return }
                if case .lecture(let route) = previous { recordings.leaveInlineLecture(route) }
            }
            .onChange(of: recordings.presentedLecture) { _, selected in
                guard let selected, case .lecture(let current) = router.page,
                      current.owner == recordings.manualLessonOwner, selected.owner == current.owner,
                      RecordingsStudyState.identity(current.recording) != RecordingsStudyState.identity(selected.recording) else { return }
                router.go(.lecture(LectureRoute.make(recording: selected.recording, preferredID: current.courseID,
                    courses: authentication.courses, manual: recordings.manualLessons, owner: current.owner)))
            }
            .background { shortcuts }
            // The ⌘/ sheet, «Aggiungi una lezione» and the module folders are drawn in the window over the
            // mockup's scrim and animate in and out (`.kbs`, `.sheet`): see `OverlayHost`.
            .overlaySheet(isPresented: $router.showsShortcuts, kind: .keys, top: 44) { ShortcutsSheet() }
            .overlaySheet(isPresented: $router.addingWebexLesson) {
                #if DEBUG
                if let sample = WatchlistSample.active { WatchlistSample.addSheet(sample) } else { ShellAddWebexLessonSheet(authentication: authentication, recordings: recordings) }
                #else
                ShellAddWebexLessonSheet(authentication: authentication, recordings: recordings)
                #endif
            }
            .overlaySheet(item: Binding(get: { router.moduleFoldersCourseID.map(OrganizingCourse.init) }, set: { router.moduleFoldersCourseID = $0?.id })) {
                CourseOrganizeSheet(authentication: authentication, courseID: $0.id)
                    .clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.sheet.radius, style: .continuous))
            }
            // Slice 3g: Organize, rename and unsync are drawn in the window, over the scrim, as
            // the boards draw them (`.sheet`/`.alert` at 60 pt from the top), not as system sheets.
            .overlay { courseOverlays.ignoresSafeArea() }
            .onChange(of: router.organizingCourseID, initial: true) { _, id in
                guard id != nil else { return }
                router.openOrganize(service: authentication,
                                    abbreviation: { id in ShellLiveState.groups(authentication).synced.first { $0.id == id }?.abbreviation ?? "" },
                                    folderName: { id in authentication.courseFolders[id] ?? "" })
            }
            .overlayAlert(
                isPresented: Binding(get: { router.syncingCourseID != nil }, set: { if !$0 { router.syncingCourseID = nil } }),
                title: tr("Vuoi sincronizzare questo corso?", "Sync this course?"),
                message: tr("I materiali del corso verranno scaricati nella cartella che hai scelto.", "The course materials will be downloaded to your chosen folder."),
                symbol: "arrow.triangle.2.circlepath", confirmTitle: tr("Sincronizza", "Sync")) {
                    // Recheck admission at the action: a saved list cannot change scope (#98).
                    guard let id = router.syncingCourseID,
                          router.syncingCourseIdentity == authentication.courseMaterialsIdentity,
                          CourseMenuPolicy.canRequestSync(authentication, courseID: id),
                          let course = authentication.courses.first(where: { $0.id == id }) else { return }
                    authentication.requestCourseSync([course])
                    guard authentication.enabledCourseIDs.contains(id) else { return }
                    router.go(.course(id))
                }
            .modifier(SignOutConfirmation(authentication: authentication, isPresented: $showSignOutConfirmation))
            .onAppear { [authentication] in
                recordings.shellLectureOpener = { openLecture($0, $1) }
                router.courseConfirmationIdentity = { [weak authentication] in authentication?.courseMaterialsIdentity }
                router.courseNeedsSyncConfirmation = { [weak authentication] id in
                    guard let authentication else { return false }
                    return !authentication.enabledCourseIDs.contains(id) && authentication.courses.contains { $0.id == id }
                }
            }
            .onChange(of: authentication.courseMaterialsIdentity) {
                router.syncingCourseID = nil
                router.unsyncingCourseID = nil
            }
            .modifier(DropdownHost())
            .opacity(lectureFullscreen ? 0 : 1)
            .allowsHitTesting(!lectureFullscreen)
            .accessibilityHidden(lectureFullscreen)
            .overlay {
                if lectureFullscreen, let window = lectureFullscreenWindow, case .lecture(let route) = shownPage {
                    ShellLectureFullscreen(recordings: recordings, route: route, window: window,
                        open: { if route.owner == recordings.manualLessonOwner { openLecture($0, route.courseID) } }, toggle: toggleLectureFullscreen,
                        exit: { if let window = lectureFullscreenWindow { toggleLectureFullscreen(window) } },
                        nativeControls: {
                            lecturePendingNativeControls = true
                            leaveLectureFullscreen()
                        })
                        .ignoresSafeArea()
                }
            }
            .onChange(of: shownPage) { previous, page in
                // Next within the same course keeps the Space; navigation to another course exits.
                if case .lecture(let old) = previous, case .lecture(let next) = page,
                   old.courseID == next.courseID, old.owner == next.owner { return }
                lecturePendingNativeControls = false
                leaveLectureFullscreen()
            }
            #if DEBUG
            // Harness only: `--lecture-focus-sim=<delay s>[,<delay s>…]` toggles the real focus mode at each
            // delay (cumulative), since the sample page has no live player to press F on.
            .task {
                guard LectureSample.shellMode,
                      let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--lecture-focus-sim=") }) else { return }
                for delay in arg.dropFirst("--lecture-focus-sim=".count).split(separator: ",").compactMap({ Double($0) }) {
                    try? await Task.sleep(for: .seconds(delay))
                    if let window = NSApp.windows.first(where: { $0 is ConfigurationWindow }) { toggleLectureFullscreen(window) }
                }
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
                guard let window = notification.object as? NSWindow, window === lectureFullscreenWindow else { return }
                lectureFullscreenTransition = false
                if !lectureFullscreen { leaveLectureFullscreen() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
                guard let window = notification.object as? NSWindow, window === lectureFullscreenWindow else { return }
                lectureFullscreenTransition = false
                restoreLectureLayout()
                lectureFullscreenWindow = nil
                if lecturePendingNativeControls {
                    lecturePendingNativeControls = false
                    recordings.lecturePlayer?.presentNativeVideo()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
                guard let window = notification.object as? NSWindow, window === lectureFullscreenWindow else { return }
                // The window is going away: AppKit tears the Space down itself, and a toggle on a
                // closing window would leave `lectureFullscreenTransition` set with no didExit to
                // clear it. Only the in-memory layout is restored (it is not persisted).
                lecturePendingNativeControls = false
                lectureFullscreenTransition = false
                restoreLectureLayout()
                lectureFullscreenWindow = nil
            }
        }
    }

    @ViewBuilder private var courseOverlays: some View {
        if let flow = router.organizeFlow {
            CourseOrganizeOverlay(flow: flow,
                                  showInFinder: { revealCourse(flow.courseID) },
                                  editModuleFolders: { router.moduleFoldersCourseID = flow.courseID },
                                  onClosed: { router.closeOrganize(flow) })
                .id(ObjectIdentifier(flow))
        } else if let id = router.unsyncingCourseID, let course = courseLink(id) {
            CourseUnsyncAlert(authentication: authentication, course: course) { router.unsyncingCourseID = nil }
        } else if let id = router.renamingCourseID, let course = courseLink(id) {
            CourseRenameSheet(authentication: authentication, course: course) { router.renamingCourseID = nil }
        }
    }

    private func courseLink(_ id: Int64) -> ShellCourseLink? {
        let groups = ShellLiveState.groups(authentication)
        return (groups.synced + groups.unsynced).first { $0.id == id }
    }

    private func revealCourse(_ id: Int64) {
        guard let root = authentication.rootURL, let folder = authentication.courseFolders[id] else { return }
        Finder.reveal(root.appending(path: folder, directoryHint: .isDirectory))
    }

    /// The subtitle of a page that sets its own through `.navigationSubtitle` (the Watchlist).
    private var pageSubtitle: String { windowSubtitle }

    private var showsRecordings: Bool { recordings.isEnabled }
    private var syncedIDs: Set<Int64> { authentication.enabledCourseIDs }
    private var shownPage: ShellPage { ShellPage.shown(router.page, syncedCourseIDs: syncedIDs, showsRecordings: showsRecordings, lectureOwner: recordings.manualLessonOwner) }

    private var auraHue: CourseHue? {
        guard case .course(let id) = shownPage,
              let index = ShellLiveState.groups(authentication).synced.first(where: { $0.id == id })?.hueIndex,
              CoursePalette.hues.indices.contains(index) else { return nil }
        return CoursePalette.hues[index]
    }

    private var courseName: String? {
        // A lecture's title is «NAML › Lezione 15» (AppLecture).
        if case .lecture(let route) = shownPage {
            guard let id = route.courseID, let course = authentication.courses.first(where: { $0.id == id }) else { return nil }
            let abbreviation = CourseAbbreviation.make(course.displayName)
            // The lesson's number comes from the course order (`LectureModel.numbers`), not from its title.
            var model = recordings.lectureModel(for: route)
#if DEBUG
            if LectureSample.shellMode { model = LectureSample.model }
#endif
            guard let number = model.numbers[route.recording.id] else { return abbreviation }
            let head = tr("Lezione \(number)", "Lesson \(number)")
            return "\(abbreviation) › \(head)"
        }
        guard case .course(let id) = shownPage else { return nil }
        return authentication.courses.first { $0.id == id }.map { CourseAbbreviation.make($0.displayName) }
    }

    // MARK: Detail

    /// The identity is the kind of page, not the course: a per-course identity would end and
    /// restart the Recordings page (`pageDisappeared`/`pageAppeared`, a refresh) on every click in
    /// the sidebar. The course's own content follows `RecordingsController.selectDestination`.
    @ViewBuilder private var detail: some View {
        // The mockup's `.tbar` (60 pt) is drawn here, not by a native toolbar; the page starts
        // below it (the pane's own 8 pt padding then lands them at the board's 68 pt).
        VStack(spacing: 0) {
            titleBar
            // The page is an overlay of an empty flexible view, so nothing it draws can size the
            // window: the hosting controller turns the SwiftUI minimum into the window's minimum
            // (`sizingOptions = [.minSize]`), and a wrapping text asked for its minimum at zero
            // width reports one word per line. An empty Watchlist's placeholder (or any banner)
            // made the whole shell ~1900 pt tall, pushing the title bar and the sidebar's top out
            // of the window. The window's minimum is the shell's explicit `minWidth`/`minHeight`.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    pageContent
                        .tourTarget(.page)
                        // Resets the page's creation time, which the staggered entrances (`pageEntrance`) are keyed to.
                        .modifier(ShellPageBirth())
                        .id(pageKind)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        // `.content { padding-top: 8px }`: the panes start 68 pt from the top, under the 60 pt bar.
                        // The course page, Novità and Non sincronizzati already carry that 8 pt themselves.
                        .padding(.top, pageKind == "home" || pageKind == "watchlist" || pageKind == "lecture" ? ShellMetrics.contentTopPadding : 0)
                }
        }
        .ignoresSafeArea(.container, edges: .top)
        .modifier(ComponentMaterialsOverlayHost(scope: .page))
        .background { WindowPageTitle(title: ShellRouter.windowTitle(page: shownPage, courseName: courseName, needsOnboarding: false)).frame(width: 0, height: 0) }
        .modifier(ShellSubtitleModifier(subtitle: subtitle))
    }

    private var pageKind: String {
        switch shownPage {
        case .home: "home"
        case .watchlist: "watchlist"
        case .news: "news"
        case .course: "course"
        case .unsynced: "unsynced"
        case .lecture: "lecture"
        }
    }

    @ViewBuilder private var pageContent: some View {
        switch shownPage {
        case .home: HomeScreen(authentication: authentication, open: open, addLesson: { router.addingWebexLesson = true })
        case .watchlist: WatchlistScreen(authentication: authentication, recordings: recordings, addLesson: { router.addingWebexLesson = true })
        case .news: NewsScreen(authentication: authentication, router: router)
                .pageEntrance(duration: BeepbarStyle.Motion.pageDuration)
        case .course(let id): CourseScreen(authentication: authentication, recordings: recordings, router: router, courseID: id, compactLayout: compactCourseLayout)
        case .unsynced: HomeScreen(authentication: authentication, open: open, addLesson: { router.addingWebexLesson = true })
        case .lecture(let route):
            #if DEBUG
            if LectureSample.shellMode {
                LectureSampleView(dark: PreviewFlags.isDark, fullscreen: false)
            } else { liveLecture(route) }
            #else
            liveLecture(route)
            #endif
        }
    }

    @ViewBuilder private func liveLecture(_ route: LectureRoute) -> some View {
        LectureMaterialsHost(authentication: authentication, route: route) { showsMaterials, source in
            LectureScreen(recordings: recordings, model: recordings.lectureModel(for: route), player: recordings.lecturePlayer,
                          open: { if route.owner == recordings.manualLessonOwner { openLecture($0, route.courseID) } },
                          video: {
                              if !lectureFullscreen {
                                  LectureInlineVideo(player: recordings.lecturePlayer, recordingID: route.recording.id,
                                      onWindowClose: { recordings.leaveInlineLecture(route) }, toggleFullscreen: toggleLectureFullscreen)
                              }
                          },
                          materials: { if let source { CourseMaterialsContent(source: source, router: router, embedded: true).id(source.identity) } },
                          showsMaterials: showsMaterials)
                .task(id: "\(route.hashValue)-\(recordings.access == .ready)") { recordings.ensureLectureScope(route) }
        }
    }

    private func toggleLectureFullscreen(_ window: NSWindow) {
        guard !lectureFullscreenTransition else { return }
        if lectureFullscreen {
            leaveLectureFullscreen()
        } else {
            lectureFullscreenWindow = window
            // Presentation state only: never write the student's panel preferences to defaults.
            lectureSavedColumns = router.columnVisibility
            router.columnVisibility = .detailOnly
            lectureFullscreen = true
            if !window.styleMask.contains(.fullScreen) {
                lectureFullscreenTransition = true
                window.toggleFullScreen(nil)
            }
        }
    }

    private func restoreLectureLayout() {
        lectureFullscreen = false
        if let columns = lectureSavedColumns { router.columnVisibility = columns }
        lectureSavedColumns = nil
    }

    private func leaveLectureFullscreen() {
        guard let window = lectureFullscreenWindow else { return }
        restoreLectureLayout()
        // If navigation happens during entry, didEnter completes the deferred exit.
        guard !lectureFullscreenTransition else { return }
        if window.styleMask.contains(.fullScreen) {
            lectureFullscreenTransition = true
            window.toggleFullScreen(nil)
        } else {
            lectureFullscreenWindow = nil
            if lecturePendingNativeControls {
                lecturePendingNativeControls = false
                recordings.lecturePlayer?.presentNativeVideo()
            }
        }
    }

    /// Row actions enter the shell before starting today's playback flow. Neither the route
    /// nor its model creates a player, lists a course, or resolves a stream.
    private func openLecture(_ recording: RecmanRecording, _ preferredID: Int64?) {
        let route = LectureRoute.make(recording: recording, preferredID: preferredID,
                                      courses: authentication.courses, manual: recordings.manualLessons, owner: recordings.manualLessonOwner)
        router.go(.lecture(route))
        recordings.playFromLecture(route)
    }

    /// The window subtitle the shell sets, or `nil` where the hosted page sets its own: today's
    /// Recordings page (the Watchlist) publishes the course summary («2026 / 27 · … registrazioni
    /// …») and an outer subtitle, even an empty one, would hide it.
    private var subtitle: String? {
        switch shownPage {
        case .watchlist: return nil
        case .home:
            return ShellSubtitle.home(date: PreviewClock.now, lessonsToWatch: lessonsToWatch, newFiles: authentication.lastSyncSummary?.added ?? 0,
                                      locale: BeepbarStyle.locale, calendar: PreviewClock.calendar)
        case .news:
            return ShellSubtitle.activity(changes: ActivityTableModel.changeCount(authentication.lastSyncSummary),
                                          pending: ShellLiveState.pendingChoices(authentication))
        // The title is the course's short name, the subtitle its full name (the board's).
        case .course(let id):
            return authentication.courses.first { $0.id == id }?.displayName ?? ""
        case .lecture(let route): return LectureModel.day(route.recording.recordedAt)
        default: return ""
        }
    }

    /// The lessons left in the synced courses, from the stored watch summaries; `nil` while
    /// Recordings is off or no summary has been read yet, so Home never claims «0 da guardare».
    private var lessonsToWatch: Int? {
#if DEBUG
        // The harness has no Recordings controller: Home's sample supplies the board's count (27).
        if let sample = HomeSample.active { return HomeModel.make(courses: sample.source.courses(), toResolve: 0, query: "").toWatchTotal }
#endif
        guard showsRecordings else { return nil }
        let keys = authentication.courses.filter { syncedIDs.contains($0.id) }.compactMap(RecmanCourseKey.init(course:))
        let summaries = keys.compactMap { authentication.watchSummaries[$0] }
        guard !summaries.isEmpty else { return nil }
        return summaries.reduce(0) { $0 + max(0, $1.total - $1.done) }
    }

    // MARK: Toolbar

    private var presentation: ShellSyncPresentation {
#if DEBUG
        ShellLiveState.syncPresentation(authentication, recordings: recordings, override: router.previewSyncState)
#else
        ShellLiveState.syncPresentation(authentication, recordings: recordings)
#endif
    }

    /// Reads the file news of the opened page (#384). The screenshot harness keeps the sample counts
    /// visible instead (the board's sidebar shows «4» beside the open course and «9» beside Novità),
    /// so the badges can be compared with the prototype; DEBUG preview only, never in a release.
    private func markFileNewsSeen(opening page: ShellPage) {
#if DEBUG
        if ShellPreview.isRunning { return }
#endif
        authentication.markFileNewsSeen(opening: page)
    }

    /// The mockup's toolbar (`.tbar`), the same on every page and in the board's order: «Indietro»
    /// and «Avanti» in one capsule, the page's title and subtitle, the course's own actions, the
    /// sync state with its words and its button (Sincronizza ora, or Ferma while a sync runs), the
    /// search capsule «Cerca» (`ShellSearchField`, 200 pt as `.srch`, compact on narrow course
    /// windows) and the shortcuts button last, each in its 36 pt glass capsule (`ShellCap`).
    /// It is the window's only toolbar: today's pages keep their own actions in a bar at the top
    /// of their content (`PageActionBar`), so nothing a page adds can push a shell control out of
    /// the bar. Drawn in the content, not as an `NSToolbar` (see `ShellTitleBarMetrics`).
    /// `ShellGeometryTests.toolbarKeepsEveryControlAtTheMinimum` pins every control at the minimum window.
    private var titleBar: some View {
        let presentation = presentation
        return HStack(spacing: ShellTitleBarMetrics.gap) {
            if router.columnVisibility == .detailOnly { Color.clear.frame(width: ShellTitleBarMetrics.sidebarHiddenClearance - ShellTitleBarMetrics.padding.leading) }
            ShellCap {
                ToolbarButton(systemImage: "chevron.left", accessibilityLabel: tr("Indietro (⌘[)", "Back (⌘[)"), iconSize: 11, iconWeight: .semibold) { perform(.back) }
                    .disabled(!router.canGoBack)
                ToolbarButton(systemImage: "chevron.right", accessibilityLabel: tr("Avanti (⌘])", "Forward (⌘])"), iconSize: 11, iconWeight: .semibold) { goForward() }
                    .disabled(!router.canGoForward)
            }
            ShellTitleBlock(title: ShellRouter.windowTitle(page: shownPage, courseName: courseName, needsOnboarding: false),
                            subtitle: subtitle ?? pageSubtitle)
                .frame(maxWidth: .infinity, alignment: .leading)
            // The course page's own actions (the board's «Organizza», folder and «…», issue #339).
            if case .course(let id) = shownPage {
                ShellCap {
                    CourseToolbarActions(authentication: authentication, recordings: recordings, courseID: id,
                                         organize: { router.organizingCourseID = id },
                                         openFolder: { revealCourse(id) },
                                         stopSyncing: { router.unsyncingCourseID = id },
                                         compactLayout: compactCourseLayout)
                }
            }
            // A lecture's own actions (AppLecture): open the recording in the browser, copy its link.
            if case .lecture(let route) = shownPage {
                // Previous / next lesson of the course (same action as the Lesson menu's, ⌥⌘→ for next).
                // Not in the 7 Dec board; kept by the owner's decision (14 Dec), like the toggle below.
                let model = recordings.lectureModel(for: route)
                ShellCap {
                    ToolbarButton(systemImage: "chevron.left", accessibilityLabel: tr("Lezione precedente", "Previous lesson"), iconSize: 11, iconWeight: .semibold) {
                        if let previous = model.previous, route.owner == recordings.manualLessonOwner { openLecture(previous, route.courseID) }
                    }.disabled(model.previous == nil)
                    ToolbarButton(systemImage: "chevron.right", accessibilityLabel: tr("Lezione successiva", "Next lesson"), iconSize: 11, iconWeight: .semibold) {
                        if let next = model.next, route.owner == recordings.manualLessonOwner { openLecture(next, route.courseID) }
                    }.disabled(model.next == nil)
                }
                // Show or hide the «Prossime lezioni» card (⌥⌘L); the video takes the full width when hidden.
                ShellCap {
                    ToolbarButton(systemImage: "sidebar.right",
                                  accessibilityLabel: lectureLayout.nextLessonsHidden
                                      ? tr("Mostra prossime lezioni (⌥⌘L)", "Show next lessons (⌥⌘L)")
                                      : tr("Nascondi prossime lezioni (⌥⌘L)", "Hide next lessons (⌥⌘L)")) { lectureLayout.toggle() }
                }
                ShellCap {
                    let loading = recordings.openingAction(for: route.recording)
                    let copied = recordings.copiedRecordingIdentity == RecordingsStudyState.identity(route.recording)
                    ToolbarButton(systemImage: loading == .browser ? "hourglass" : "globe",
                                  accessibilityLabel: tr("Apri nel browser", "Open in Browser")) {
                        recordings.openInBrowser(route.recording)
                    }.disabled(loading == .browser)
                    ToolbarButton(systemImage: loading == .copyLink ? "hourglass" : (copied ? "checkmark" : "link"),
                                  accessibilityLabel: copied ? tr("Link copiato", "Link copied") : tr("Copia il link", "Copy Link")) {
                        recordings.copyLink(route.recording)
                    }.disabled(loading == .copyLink)
                }.disabled(recordings.access != .ready || route.owner != recordings.manualLessonOwner)
            }
            ShellCap {
                ShellSyncLine(presentation: presentation, fontSize: ShellMetrics.syncLineSize, gap: ShellTitleBarMetrics.statusGap)
                    .fixedSize()
                    .padding(ShellTitleBarMetrics.statusPadding)
                if presentation.showsStop {
                    ToolbarButton(systemImage: "stop.fill", accessibilityLabel: tr("Ferma (⌘.)", "Stop (⌘.)"), entrance: .pop) { perform(.stopSync) }
                } else {
                    ToolbarButton(systemImage: "arrow.triangle.2.circlepath",
                                  accessibilityLabel: authentication.enabledCourseIDs.isEmpty ? tr("Attiva almeno un corso", "Enable at least one course") : tr("Sincronizza ora (⌘R)", "Sync now (⌘R)"),
                                  entrance: .settle) { perform(.syncNow) }
                        .disabled(!authentication.canSynchronize)
                        .tourTarget(.syncButton)
                }
            }
            ShellCap(horizontalPadding: ShellTitleBarMetrics.searchPadding, gap: ShellTitleBarMetrics.searchGap) {
                PanelSVGGlyph(ProtoGlyph.layers(for: "magnifyingglass") ?? [], size: ShellTitleBarMetrics.searchIcon)
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .accessibilityHidden(true)
                ShellSearchField(text: $router.searchQuery, isFocused: $searchFocused)
            }
            .frame(width: courseSearchWidth)
            // The capsule itself shows the focus, in the board's focus colour, not the system ring.
            .overlay { if searchFocused { Capsule().strokeBorder(BeepbarStyle.Tokens.focus.color, lineWidth: 1.5).allowsHitTesting(false) } }
            ShellCap {
                ToolbarButton(systemImage: "keyboard", accessibilityLabel: tr("Scorciatoie da tastiera (⌘/)", "Keyboard shortcuts (⌘/)")) { perform(.shortcuts) }
            }
        }
        // `align-items: center` in the 48 pt left under the 12 pt top padding.
        .frame(height: ShellTitleBarMetrics.height - ShellTitleBarMetrics.padding.top)
        .padding(ShellTitleBarMetrics.padding)
        .background { TitleBarDragArea() }
        .background { WindowSubtitleReader(subtitle: $windowSubtitle).frame(width: 0, height: 0) }
    }

    // MARK: Navigation

    /// Only course pages need the compact toolbar; other pages retain their board width.
    private var courseSearchWidth: CGFloat {
        if case .course = shownPage, compactCourseLayout {
            return BeepbarStyle.CourseLayout.compactSearchWidth
        }
        return BeepbarStyle.CourseLayout.searchWidth
    }

    /// Every way into a page from the hosted pages (Home's «Risolvi», «Dettagli»).
    private func open(_ route: ShellRoute) {
        let target = ShellRouter.resolve(route, storedDestination: recordings.study.destination, showsRecordings: showsRecordings)
        if case .settings(let section) = target {
            SettingsWindowController.shared.show(authentication, section: section)
        } else {
            router.open(target)
        }
    }

    /// «Avanti», skipping pages that can no longer be drawn, as «Indietro» does.
    private func goForward() {
        let synced = syncedIDs, recordingsOn = showsRecordings
        router.forward { ShellPage.shown($0, syncedCourseIDs: synced, showsRecordings: recordingsOn, lectureOwner: recordings.manualLessonOwner) == $0 }
    }

    private func openSettings() {
        SettingsWindowController.shared.show(authentication)
    }

    /// Navigation moves this window's router directly (so a window hosted by a test behaves as the
    /// app's); every other command goes to `ShellCommandCenter`, behind a main-actor hop.
    private func perform(_ command: ShellCommand) {
        let context = ShellCommandCenter.context(authentication: authentication, router: router, hasWindow: true)
        switch command {
        case .home, .watchlist, .news, .openCourse, .back, .shortcuts:
            guard MenuCommandPolicy.isEnabled(command, in: context) else { return }
            switch command {
            case .home: router.go(.home)
            case .watchlist: router.go(.watchlist)
            case .news: router.go(.news)
            case .openCourse(let id): router.go(.course(id))
            case .shortcuts: router.showsShortcuts = true
            default:
                let synced = syncedIDs, recordingsOn = showsRecordings
                router.back { ShellPage.shown($0, syncedCourseIDs: synced, showsRecordings: recordingsOn, lectureOwner: recordings.manualLessonOwner) == $0 }
            }
        case .toggleSidebar:
            guard MenuCommandPolicy.isEnabled(command, in: context) else { return }
            router.toggleSidebar()
        default:
            Task { @MainActor in ShellCommandCenter.shared.perform(command) }
        }
    }

    // MARK: Shortcuts

    /// The window's key equivalents, from the same table as the app menus
    /// (`ShellMenuCatalog.windowKeyCommands`). BeepBar is an accessory app: its menu bar shows
    /// only while the player makes it a regular app, so the main window binds the ⌘ shortcuts
    /// itself on invisible buttons, tried before the main menu. Each runs through
    /// `ShellCommandCenter.perform`, which checks `MenuCommandPolicy` again.
    private var shortcuts: some View {
        // Commands owned by a later slice are left out, not just disabled: their keys (⌘Z, ⌘D)
        // must keep reaching the text fields and the system menus until the slice wires them.
        let context = ShellCommandCenter.context(authentication: authentication, router: router, hasWindow: true)
        // Study shortcuts belong to the Lezione menu, never invisible page buttons:
        // a capital F typed into the toolbar search must remain text.
        let items = ShellMenuCatalog.windowKeyCommands(context: context).filter {
            $0.command.owner == nil && $0.command != .markDone && $0.command != .addToWatchlist
        }
        return Group {
            ForEach(items, id: \.command) { item in
                if let shortcut = item.shortcut {
                    Button("") { perform(item.command) }
                        .keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.eventModifiers)
                        .disabled(!item.isEnabled)
                }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// Sets the window subtitle only when the shell has one (see `BeepbarShellView.subtitle`). The
/// branch is stable per page: the detail is identified by the kind of page.
private struct ShellSubtitleModifier: ViewModifier {
    let subtitle: String?

    func body(content: Content) -> some View {
        if let subtitle {
            content.navigationSubtitle(subtitle)
        } else {
            content
        }
    }
}

/// `sheet(item:)` needs an `Identifiable`.
private struct OrganizingCourse: Identifiable {
    let id: Int64
}

/// The toolbar's search capsule (`.srch`): magnifier, «Cerca», 200 pt on the board, narrowed by
/// the shell on compact course windows (#339). An `NSSearchField` without
/// its bezel, so the toolbar's glass is the capsule, ⌘F finds it (`focusSearch`) and the query
/// stays the router's (`ShellRouter.searchQuery`, the hook slices 3b and 3c search with).
///
/// The text arrives through `controlTextDidChange`, an AppKit callback: it is `nonisolated` and
/// hops to the main actor before touching the binding (hard rule, issue #30).
struct ShellSearchField: NSViewRepresentable {
    @Binding var text: String
    /// Whether the field holds the cursor: the toolbar capsule shows it (the system focus ring is
    /// a rectangle that ignores the capsule's shape).
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, isFocused: $isFocused) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: BeepbarStyle.TypeSize.body)
        // `.srch`: the magnifier is the capsule's own 14 pt icon, the placeholder is `--sec`.
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        (field.cell as? NSSearchFieldCell)?.cancelButtonCell = nil // `.srch input` has no clear button; Esc clears
        field.textColor = BeepbarStyle.Tokens.label.dynamicNSColor
        field.placeholderAttributedString = NSAttributedString(string: tr("Cerca", "Search"), attributes: [
            .foregroundColor: BeepbarStyle.Tokens.secondary.dynamicNSColor, .font: NSFont.systemFont(ofSize: BeepbarStyle.TypeSize.body)])
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.sendsSearchStringImmediately = true
        field.toolTip = tr("Cerca in corsi, lezioni e file (⌘F)", "Search courses, lessons and files (⌘F)")
        field.setAccessibilityLabel(tr("Cerca", "Search"))
        field.delegate = context.coordinator
        let coordinator = context.coordinator
        field.onFocusChange = { [weak coordinator] in coordinator?.setFocused($0) }
        coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.isFocused = $isFocused
        guard context.coordinator.lastQuery != text else { return }
        context.coordinator.lastQuery = text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var isFocused: Binding<Bool>
        var lastQuery: String?
        weak var field: NSSearchField?

        init(text: Binding<String>, isFocused: Binding<Bool>) {
            self.text = text
            self.isFocused = isFocused
        }

        func setFocused(_ value: Bool) {
            // Never while SwiftUI is updating the view that triggered the change.
            Task { @MainActor [weak self] in
                guard let self, self.isFocused.wrappedValue != value else { return }
                self.isFocused.wrappedValue = value
            }
        }

        nonisolated func controlTextDidChange(_ notification: Notification) {
            Task { @MainActor [weak self] in
                guard let self, let field = self.field, self.text.wrappedValue != field.stringValue else { return }
                self.lastQuery = field.stringValue
                self.text.wrappedValue = field.stringValue
            }
        }
    }

    /// Esc clears the query and lets go of the field in one press, as the system toolbar search
    /// did before this field replaced `.searchable` (`escapeClearsTheQueryThenLetsGo`). The
    /// field editor clears the query through normal text editing before releasing focus.
    ///
    /// The field takes the cursor only when the student asks for it: a click, or ⌘F through
    /// `focus()`. AppKit's key view loop would otherwise hand it the cursor, placeholder selected,
    /// as soon as the window opens.
    final class Field: NSSearchField {
        override class var cellClass: AnyClass? {
            get { Cell.self }
            set {}
        }
        var onFocusChange: (Bool) -> Void = { _ in }
        private var focusRequested = false

        override var acceptsFirstResponder: Bool { focusRequested && super.acceptsFirstResponder }

        /// ⌘F: the explicit request.
        @discardableResult func focus() -> Bool {
            focusRequested = true
            let taken = window?.makeFirstResponder(self) ?? false
            if !taken { focusRequested = false }
            return taken
        }

        override func mouseDown(with event: NSEvent) {
            focusRequested = true
            super.mouseDown(with: event)
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocusChange(true) }
            return became
        }

        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            focusRequested = false
            onFocusChange(false)
        }
    }

    final class Cell: NSSearchFieldCell {
        private lazy var editor: Editor = {
            let editor = Editor()
            editor.isFieldEditor = true
            return editor
        }()

        override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
    }

    final class Editor: NSTextView {
        override func doCommand(by selector: Selector) {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else {
                super.doCommand(by: selector)
                return
            }
            if !string.isEmpty {
                insertText("", replacementRange: NSRange(location: 0, length: (string as NSString).length))
            }
            window?.makeFirstResponder(nil)
        }
    }
}

/// Only the list the student first sees is preselected. A later refresh cannot silently
/// expand a pending choice or restore a course the student unchecked (#1064).
nonisolated struct FirstCourseSelection {
    private(set) var selected: Set<Int64>

    init(ids: [Int64]) { selected = Set(ids) }

    mutating func set(_ id: Int64, enabled: Bool) {
        if enabled { selected.insert(id) } else { selected.remove(id) }
    }

    mutating func setAll(_ enabled: Bool, ids: [Int64]) {
        selected = enabled ? Set(ids) : []
    }

    mutating func reconcile(ids: [Int64]) { selected.formIntersection(ids) }
}

private struct FirstCoursePickerHost: ViewModifier {
    let authentication: WeBeepAuthenticationController
    @ObservedObject private var tour = TourController.shared

    func body(content: Content) -> some View {
        // Wait through both the welcome animation and the tour. The tour owns keyboard
        // events during its scenes, including Escape, which also skips this sheet.
        let identity = authentication.coursePickerIdentity
        let visible = authentication.canShowCoursePicker && identity == authentication.courseMaterialsIdentity
            && !authentication.needsOnboarding
            && !tour.isActive && !TourHost.isDue(authentication, tour: tour)
        content
            .disabled(visible)
            .overlaySheet(isPresented: Binding(get: { visible }, set: { shown in
                if !shown, let identity { authentication.finishCoursePicker(identity: identity, selected: []) }
            }), top: nil, glass: true) {
                if let identity {
                    FirstCoursePicker(courses: authentication.courses, loading: authentication.isLoadingCourses) { selected in
                        authentication.finishCoursePicker(identity: identity, selected: selected)
                    }
                    .id(identity)
                }
            }
    }
}

private struct FirstCoursePicker: View {
    let courses: [RemoteCourseSummary]
    let loading: Bool
    let finish: (Set<Int64>) -> Void
    @State private var selection: FirstCourseSelection

    init(courses: [RemoteCourseSummary], loading: Bool, finish: @escaping (Set<Int64>) -> Void) {
        self.courses = courses
        self.loading = loading
        self.finish = finish
        _selection = State(initialValue: FirstCourseSelection(ids: courses.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Quali corsi vuoi sincronizzare?", "Which courses do you want to sync?"))
                .font(.title2.bold())
            Text(tr("Se selezioni tutti i corsi, sincronizzeremo anche quelli nuovi. Puoi cambiare questa scelta in Impostazioni.",
                    "Selecting all courses also syncs future courses. You can change this in Settings."))
                .foregroundStyle(.secondary)
            Toggle(tr("Seleziona tutti", "Select all"), isOn: Binding(
                get: { selection.selected.count == courses.count },
                set: { selection.setAll($0, ids: courses.map(\.id)) }))
                .fontWeight(.semibold)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(courses) { course in
                        Toggle(isOn: Binding(
                            get: { selection.selected.contains(course.id) },
                            set: { selection.set(course.id, enabled: $0) })) {
                            Text(verbatim: course.displayName).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
            }
            .frame(maxHeight: 240)
            Divider()
            HStack {
                ComponentButton(title: tr("Salta", "Skip")) { finish([]) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                ComponentButton(title: tr("Avvia sincronizzazione", "Start syncing"), kind: .primary) {
                    finish(selection.selected)
                }
                .disabled(loading || selection.selected.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(.checkbox)
        .padding(22)
        .frame(width: 460)
        .onChange(of: courses) { selection.reconcile(ids: courses.map(\.id)) }
    }
}
