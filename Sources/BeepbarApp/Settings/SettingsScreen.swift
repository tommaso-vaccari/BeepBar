import AppKit
import Combine
import SwiftUI
import BeepbarCore
import BeepbarEngine

// Slice 3h (#345): Settings in its own window, opened with ⌘, from the app menu, the sidebar gear,
// the account menu and the menu bar. Five tabs as in the mockup (`SettingsTab`); every control binds
// to the store that already owned the setting (see `SettingsTabs.swift`), nothing new is persisted.

/// Owns the Settings window. An AppKit window and not SwiftUI's `Settings` scene: BeepBar is an
/// accessory app driven from AppKit (the status item, notifications), and opening that scene
/// from there has no supported API on macOS 14 (`openSettings` needs a SwiftUI environment, the
/// `showSettingsWindow:` selector is private). The window is built on demand and dropped on close,
/// like the main window (quiet at rest).
@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let model = SettingsScreenModel()
    private var tabTitleObservation: AnyCancellable?

    /// `--shell-preview` only: the window number to capture.
    var windowNumberForPreview: Int? { window?.windowNumber }
    var windowForPreview: NSWindow? { window }
    /// The first-launch Tour places Settings itself (beside its callout): the top-left corner in AppKit
    /// screen coordinates, honoured by the first placement and by every re-centring while it is set.
    var tourTopLeft: CGPoint?
    var windowForTour: NSWindow? { window }
    /// `--shell-preview` only: the window frame, and a tab switch as the user's click would do it.
    var frameForPreview: NSRect { window?.frame ?? .zero }
    func selectTabForPreview(_ tab: SettingsTab) { model.tab = tab }
    /// `--palette-editor=new|calda|avviso`: the editor opens once the window is up (preview only).
    func openEditorForPreview(_ spec: String) {
        model.editorDraft = CustomPaletteConfig.demo(spec)
        model.showEditor = true
    }
    /// Whether the window was placed (centred) since it was built; later resizes keep its top edge.
    private var placed = false
    /// Sizes the window to the pane shown, as the mockup's `.setw` is (680 pt wide, height auto: a
    /// short tab such as Lezioni is shorter than Generali). The first fit centres the window; every
    /// later one (a tab change) keeps its top edge, as `.setw` is anchored at `top`. A pane taller
    /// than the screen is capped and scrolls inside (`SettingsScreen.scrollingTabBody`).
    /// `model.lockedHeight` is cleared on every tab change, so the new pane is measured at its natural height.
    private func fit(height: CGFloat) {
        guard let window, height > 0 else { return }
        let anchor = ConfigurationWindowController.shared.settingsAnchor
        let visible = anchor.visible ?? NSScreen.main?.visibleFrame
        let capped = min(height, (visible?.height ?? height) - SettingsScreen.titleBarHeight)
        if model.lockedHeight != capped { model.lockedHeight = capped }
        let target = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: SettingsScreen.width, height: capped + SettingsScreen.titleBarHeight))
        guard abs(window.frame.height - target.height) > 0.5 || !placed else { return }
        let proposed: NSRect
        if placed {
            proposed = NSRect(x: window.frame.minX, y: window.frame.maxY - target.height, width: target.width, height: target.height)
        } else if let top = tourTopLeft {
            proposed = NSRect(x: top.x, y: top.y - target.height, width: target.width, height: target.height)
        } else {
            let bounds = anchor.frame ?? visible ?? window.frame
            proposed = NSRect(x: (bounds.midX - target.width / 2).rounded(), y: (bounds.midY - target.height / 2).rounded(),
                              width: target.width, height: target.height)
        }
        placed = true
        let frame = visible.map { ConfigurationWindowController.constrained(proposed, toVisible: $0) } ?? proposed
        // Never animated: the mockup swaps the pane and its height in one frame.
        // `SettingsWindow` refuses any other height afterwards (SwiftUI's hosting view resizes a
        // non-resizable window to its own ideal height, which came out 31 pt too tall).
        (window as? SettingsWindow)?.pinnedHeight = nil
        window.setFrame(frame, display: true)
        (window as? SettingsWindow)?.pinnedHeight = frame.height
    }

    /// Settings belongs to the main window, never to its own remembered macOS placement.
    /// Also used after the first measured layout, when the final tab height is known.
    private func center(_ window: NSWindow) {
        let anchor = ConfigurationWindowController.shared.settingsAnchor
        guard let visible = anchor.visible ?? NSScreen.main?.visibleFrame else { window.center(); return }
        if let top = tourTopLeft {
            let frame = NSRect(x: top.x, y: top.y - window.frame.height, width: window.frame.width, height: window.frame.height)
            window.setFrame(ConfigurationWindowController.constrained(frame, toVisible: visible), display: true)
            return
        }
        let target = anchor.frame ?? visible
        let frame = NSRect(x: (target.midX - window.frame.width / 2).rounded(),
                           y: (target.midY - window.frame.height / 2).rounded(),
                           width: window.frame.width, height: window.frame.height)
        window.setFrame(ConfigurationWindowController.constrained(frame, toVisible: visible), display: true)
    }

    /// `--shell-preview` only: the window's content view drawn at 2x into a PNG.
    func writePreviewSnapshot(to path: String) {
        guard let view = window?.contentView?.superview ?? window?.contentView else { return }
        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    func close() { window?.close() }
    var isOpen: Bool { window?.isVisible == true }
    var isKey: Bool { window?.isKeyWindow == true }

    /// Opens Settings on the tab `section` maps to, or on the tab it was left on (General the first time).
    func show(_ authentication: WeBeepAuthenticationController, section: SettingsSection? = nil, previewForget: Bool = false) {
        if let section { model.tab = SettingsTab(section: section) }
        model.showForget = previewForget
        // Regular while Settings is open (#337 P1-1), before activating.
        AppWindowActivation.shared.recordings = { [weak authentication] in authentication?.recordingsIfCreated }
        AppWindowActivation.shared.opened(.settings)
        NSApp.activate()
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            center(window)
            window.makeKeyAndOrderFront(nil)
            return
        }
        model.lockedHeight = nil
        placed = false
        let controller = NSHostingController(rootView: SettingsScreen(authentication: authentication, model: model,
                                                                      onHeightChange: { [weak self] in self?.fit(height: $0) }))
        // The mockup's window is 680 pt wide and as tall as its tab: not resizable, sized by `fit`.
        controller.sizingOptions = []
        controller.sceneBridgingOptions = [.title]
        let window = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsScreen.width, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden // the title is the header's own centred 13 pt bold (`.seth h2`)
        window.isReleasedWhenClosed = false
        // The board's title is the tab's name («Generali»…). `.navigationTitle` only reaches a
        // window once it is key, so the title is also set here and follows every tab change.
        window.title = model.tab.title
        tabTitleObservation = model.$tab.dropFirst().sink { [weak window] tab in Task { @MainActor in window?.title = tab.title } }
        window.delegate = self
        self.window = window
        center(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// `nonisolated` with the body behind the main-actor hop, as `ConfigurationWindowController`
    /// (issue #30).
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, let window = self.window, !window.isVisible else { return }
            window.delegate = nil
            self.window = nil
            AppWindowActivation.shared.closed(.settings)
        }
    }
}

/// The tab Settings shows; kept while the app runs so ⌘, reopens where the user was.
@MainActor final class SettingsScreenModel: ObservableObject {
    @Published var tab: SettingsTab = .general {
        // A new pane is measured at its natural height before the window is sized to it.
        didSet { if tab != oldValue { lockedHeight = nil } }
    }
    /// `--shell-preview --forget` only: opens the study-data alert for the Account board.
    @Published var showForget = false
    /// `--shell-preview --palette-editor=…` only: opens the custom palette editor on a demo draft.
    @Published var showEditor = false
    var editorDraft: CustomPaletteConfig?
    /// Content height of the pane shown; nil until measured (and again after every tab change).
    /// While nil the screen lays out at its natural height; once set the window is sized to it.
    @Published var lockedHeight: CGFloat?
}

/// The mockup's Settings (`.setw`): the tab strip under the title, then the tab's groups of rows.
///
/// Every control writes straight to the controller or store that owned the setting before 3h; the
/// views hold no preference of their own. Rows that exist in today's page but not in the mockup
/// (`SettingsFeature`) keep today's wording and behaviour, placed in the closest tab.
struct SettingsScreen: View {
    /// The mockup's `.setw` width.
    static let width: CGFloat = 680
    /// The standard title bar of a titled window.
    /// The title is drawn in the content (`.seth`), under the transparent title bar: no extra height.
    static let titleBarHeight: CGFloat = 0

    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var model: SettingsScreenModel
    /// The content's height under the title bar, reported to the window.
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @State private var showSignOutConfirmation = false
    @State private var showForgetConfirmation = false
    @State private var showPrivacy = false
    @AppStorage(SettingsAppearance.key) private var appearance = "auto"
    /// Sparkle's setting isn't observable; mirror it so the switch reflects changes immediately.
    @State private var checksForUpdates = UpdaterController.shared.automaticallyChecksForUpdates
    @State private var installsUpdates = UpdaterController.shared.automaticallyInstallsUpdates
    @State private var terminalFeedback: BilingualText?
    @ObservedObject private var launchAtLogin = LaunchAtLoginController.shared
    @State private var windowSize = ShellWindowSizeModel()
    @ObservedObject private var palette = PaletteController.shared
    @State private var showPaletteEditor = false

    private struct SettingsIdentity: Hashable { let language: AppLanguage; let palette: Int }

    private var isPolimi: Bool { authentication.selectedSite.university == .polimi }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.lockedHeight == nil { tabBody } else { scrollingTabBody }
        }
        .windowPopEntrance(settings: true)
        .respectReducedMotion()
        .ignoresSafeArea(.container, edges: .top)
        .frame(width: Self.width)
        .frame(height: model.lockedHeight)
        .fixedSize(horizontal: false, vertical: model.lockedHeight == nil)
        // The window is as tall as the tab (the mockup's `.setw`). The hosting controller's own
        // preferred size leaves out the title bar's safe area, which left the window that much too
        // short, so the height is measured here and the window sized by `SettingsWindowController`.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
        .background { ShellWindowBackground(reportingSizeTo: windowSize) }
        .environment(\.shellWindowSize, windowSize)
        .overlayAlert(isPresented: $showForgetConfirmation,
                      title: tr("Dimenticare i dati di studio?", "Forget study data?"),
                      message: tr("Perdi le lezioni segnate come fatte, la watchlist e il punto in cui eri in ogni video. I file dei corsi non vengono toccati.",
                                  "You lose the lessons marked as done, the watchlist and where you were in each video. Course files are not touched."),
                      symbol: "trash", confirmTitle: tr("Dimentica", "Forget"), destructive: true, cancelFirst: true, solidConfirm: true) {
            authentication.recordings.forgetStudyData()
        }
        .onChange(of: model.showForget, initial: true) { _, on in if on { showForgetConfirmation = true; model.showForget = false } }
        .onChange(of: model.showEditor, initial: true) { _, on in if on { showPaletteEditor = true; model.showEditor = false } }
        .navigationTitle(model.tab.title)
        .overlaySheet(isPresented: $showPrivacy, top: nil, glass: true) { PrivacyNoticeView() }
        // The custom palette editor grows from the Aspetto tab (`.sheet.pes`, 96 pt from the top).
        .overlaySheet(isPresented: $showPaletteEditor, top: 96) { PaletteEditorSheet(palettes: palette, initial: model.editorDraft) }
        .modifier(SignOutConfirmation(authentication: authentication, isPresented: $showSignOutConfirmation))
        .modifier(DropdownHost())
        // On the root, not on one row: modifiers on a row can run once per row.
        .task {
            await launchAtLogin.refresh()
            await authentication.refreshNotificationAuthorization()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await launchAtLogin.refresh()
                await authentication.refreshNotificationAuthorization()
            }
        }
        // A language or palette change rebuilds the whole window (a token is read when a view is built).
        .id(SettingsIdentity(language: authentication.language, palette: palette.generation))
        .environment(\.locale, authentication.language.locale)
        .environment(\.motionAlertTravel, 170)
    }

    /// `.seth`: padding 10 12, the tab's name (`h2`, 13 pt bold) over the tab strip, 6 pt apart,
    /// above a hairline.
    private var header: some View {
        VStack(spacing: 6) {
            Text(model.tab.title)
                .font(.system(size: BeepbarStyle.TypeSize.body, weight: .bold))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .frame(height: BeepbarStyle.TypeSize.body * 1.35)
            ComponentTabs(items: SettingsTab.allCases.map { .init(id: $0.rawValue, title: $0.title, symbol: $0.symbol) },
                          selection: Binding(get: { model.tab.rawValue }, set: { model.tab = SettingsTab(rawValue: $0) ?? .general }))
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: BeepbarStyle.hairline) }
    }

    /// After the window size is locked: the pane scrolls inside the fixed window when taller than
    /// it (indicators only when needed), and `.id` gives every pane a fresh scroll position at the top.
    private var scrollingTabBody: some View {
        ScrollView(.vertical) { tabBody }
            .scrollBounceBehavior(.basedOnSize)
            .id(model.tab)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var tabBody: some View {
        VStack(alignment: .leading, spacing: ComponentMetrics.settingsBody.gap) {
            MotionCascade {
            switch model.tab {
            case .general: general
            case .look: SettingsLookView(authentication: authentication, palettes: palette, edit: { showPaletteEditor = true })
            case .sync: sync
            case .lessons: lessons
            case .account: account
            case .advanced: advanced
            }
            }
        }
        // A new tab rebuilds its groups so they rise in again.
        .id(model.tab)
        .padding(.top, ComponentMetrics.settingsBody.top).padding(.horizontal, ComponentMetrics.settingsBody.horizontal)
        .padding(.bottom, ComponentMetrics.settingsBody.bottom)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Helpers

    private func toggle(_ feature: SettingsFeature, _ title: String, _ subtitle: String? = nil, first: Bool = false,
                        isOn: Binding<Bool>, dot: ColorToken? = nil) -> some View {
        ComponentFormRow(title: title, subtitle: subtitle, first: first, dot: dot) {
            ComponentToggle(label: title, isOn: isOn)
        }.accessibilityIdentifier(feature.rawValue)
    }

    private func button(_ title: String, kind: BeepbarButtonStyle.Kind = .regular, action: @escaping () -> Void) -> some View {
        ComponentButton(title: title, kind: kind, action: action)
    }

    // MARK: Generali

    @ViewBuilder private var general: some View {
        ComponentSettingsGroup(title: tr("Avvio e aspetto", "Startup and appearance")) {
            ComponentFormRow(title: tr("Apri BeepBar al login", "Open BeepBar at login"), subtitle: startupDetail, first: true) {
                if launchAtLogin.status == .requiresApproval && launchAtLogin.errorMessage == nil {
                    ComponentLink(title: tr("Apri Impostazioni di Sistema…", "Open System Settings…")) { launchAtLogin.openSystemSettings() }
                        .accessibilityIdentifier(SettingsFeature.backgroundActivityLink.rawValue)
                }
                ComponentToggle(label: tr("Apri BeepBar al login", "Open BeepBar at login"), isOn: Binding(
                    get: { launchAtLogin.isOn },
                    set: { enabled in Task { await launchAtLogin.setEnabled(enabled) } }))
                    .disabled(!launchAtLogin.canChange)
            }.accessibilityIdentifier(SettingsFeature.openAtLogin.rawValue)
            ComponentFormRow(title: tr("Lingua", "Language")) {
                ComponentPopupMenu(label: tr("Lingua", "Language"),
                                   options: AppLanguage.allCases.map { .init(value: $0, title: $0.nativeName) },
                                   selection: Binding(get: { authentication.language }, set: { authentication.setLanguage($0) }))
            }.accessibilityIdentifier(SettingsFeature.language.rawValue)
            ComponentFormRow(title: tr("Tema e palette", "Theme and palette"),
                             subtitle: tr("Chiaro, scuro, colori dell’app e dei corsi.", "Light, dark, the app's and the courses' colours.")) {
                button(tr("Apri Aspetto", "Open Appearance")) { model.tab = .look }
            }.accessibilityIdentifier("open-appearance")
        }
        ComponentSettingsGroup(title: tr("Cartella dei materiali", "Materials folder")) {
            ComponentFormRow(title: authentication.rootURL.map { ($0.path as NSString).abbreviatingWithTildeInPath }
                                ?? tr("Nessuna cartella scelta", "No folder chosen"),
                             subtitle: folderActionBlock ?? authentication.rootError?.text ?? authentication.rootMessage?.text ?? tr("Una sottocartella per corso. Per spostarla usa «Cambia…»: spostarla nel Finder interrompe la sincronizzazione.",
                                          "One subfolder per course. To move it use “Change…”: moving it in the Finder stops syncing."),
                             first: true,
                             leading: { ComponentFileIcon(folder: true, folderBase: OnboardingMetrics.rowFolderBase) }) {
                if let rootURL = authentication.rootURL {
                    button(tr("Mostra", "Show")) { Finder.reveal(rootURL) }
                        .accessibilityLabel(tr("Mostra nel Finder", "Show in Finder"))
                }
                button(authentication.rootURL == nil ? tr("Scegli cartella…", "Choose folder…") : tr("Cambia…", "Change…")) { authentication.chooseRoot() }
                    // An organize move refuses a folder change (#344): disabled, not silently ignored.
                    .disabled(folderActionBlock != nil)
            }.accessibilityIdentifier(SettingsFeature.materialsFolder.rawValue)
        }
        ComponentSettingsGroup(title: tr("Pannello nella barra dei menu", "Menu bar panel")) {
            ComponentFormRow(title: tr("Corsi", "Courses"), first: true) {
                ComponentSegment(items: [.init(id: "list", title: tr("Elenco", "List")), .init(id: "grid", title: tr("Griglia", "Grid"))],
                                 selection: Binding(get: { authentication.menuPanelLayout.rawValue },
                                                    set: { if let value = MenuPanelLayout(rawValue: $0) { authentication.setMenuPanelLayout(value) } }))
            }
            ComponentFormRow(title: tr("Avanzamento", "Progress"),
                             subtitle: tr("Le barre e la torta usano il colore del corso; lo stato è il pallino con la parola.",
                                          "Bars and pie use the course colour; the state is the dot with its word.")) {
                ComponentSegment(items: [.init(id: "hist", title: tr("Istogramma", "Histogram")), .init(id: "pie", title: tr("Torta", "Pie")),
                                         .init(id: "none", title: tr("Nascosto", "Hidden"))], selection: Binding(get: { authentication.menuPanelProgressStyle == .histogram ? "hist" : authentication.menuPanelProgressStyle == .hidden ? "none" : "pie" },
                                                                                                      set: { authentication.setMenuPanelProgressStyle($0 == "none" ? .hidden : $0 == "pie" ? .pie : .histogram) }))
            }
        }
    }

    /// Under «Apri BeepBar al login»: today's footer states first (an error, the app outside
    /// Applications, a macOS approval), else the mockup's line.
    private var startupDetail: String {
        if launchAtLogin.isUpdating { return tr("Aggiornamento dell'avvio al login in corso…", "Updating login startup…") }
        if launchAtLogin.status == nil { return tr("Controllo dell'avvio al login in corso…", "Checking login startup…") }
        if let error = launchAtLogin.errorMessage { return error.text }
        if launchAtLogin.location != .applications && !launchAtLogin.isOn {
            return tr("Sposta BeepBar nella cartella Applicazioni per aprirla al login.", "Move BeepBar to the Applications folder to open it at login.")
        }
        if launchAtLogin.status == .requiresApproval {
            return tr("È disattivata in Impostazioni di Sistema, dove puoi riattivarla.", "It's turned off in System Settings, where you can turn it back on.")
        }
        return tr("Resta nella barra dei menu e controlla le novità.", "Stays in the menu bar and checks for news.")
    }

    // MARK: Sincronizzazione

    @ViewBuilder private var sync: some View {
        ComponentSettingsGroup(title: tr("Quando", "When")) {
            // The mockup has one row for «Controlla le novità»; the former «Sincronizzazione
            // automatica» switch (parity #10) is its last choice, «Solo manuale» (value 0).
            ComponentFormRow(title: tr("Controlla le novità", "Check for news"), subtitle: lastSyncLine + " " + tr("Sincronizza ora con ⌘R.", "Sync now with ⌘R."), first: true) {
                let choices = SyncSettingsModel.intervalChoices
                ComponentPopupMenu(label: tr("Controlla le novità", "Check for news"),
                                   options: choices.map { .init(value: $0.seconds, title: $0.title) }
                                       + [.init(value: SyncSettingsModel.manualOnly, title: tr("Solo manuale", "Manual only"))],
                                   selection: Binding(get: {
                                       SyncSettingsModel.selection(automaticEnabled: authentication.automaticSyncEnabled,
                                                                   storedInterval: authentication.automaticSyncInterval, choices: choices.map(\.seconds))
                                   }, set: { value in
                                       let change = SyncSettingsModel.change(selection: value)
                                       if let interval = change.interval { authentication.setAutomaticSyncInterval(interval) }
                                       if change.automaticEnabled != authentication.automaticSyncEnabled { authentication.setAutomaticSync(enabled: change.automaticEnabled) }
                                   }))
            }.accessibilityIdentifier(SettingsFeature.frequency.rawValue)
            toggle(.syncNewCourses, tr("Sincronizza automaticamente i nuovi corsi", "Automatically sync new courses"),
                   tr("Include i nuovi corsi dalla prossima sincronizzazione.", "Include new courses in the next sync."),
                   isOn: Binding(get: { authentication.syncNewCourses }, set: { authentication.setNewCourseSync($0) }))
                .disabled(!authentication.canSetNewCourseSync)
            toggle(.dataSaver, tr("Risparmio dati", "Data Saver"),
                   tr("Su hotspot o rete a consumo aspetto il Wi-Fi per i file grandi.",
                      "On a hotspot or metered network I wait for Wi-Fi for large files."),
                   isOn: Binding(get: { authentication.dataSaverEnabled }, set: { authentication.setDataSaver(enabled: $0) }))
            ComponentFormRow(title: tr("Notifiche", "Notifications"), subtitle: notificationsDetail) {
                if authentication.notificationsEnabled && authentication.notificationAuthorization == .denied {
                    ComponentLink(title: tr("Apri Impostazioni di Sistema…", "Open System Settings…")) { Self.openNotificationSettings() }
                        .accessibilityIdentifier(SettingsFeature.notificationsSystemSettingsLink.rawValue)
                }
                ComponentToggle(label: tr("Notifiche", "Notifications"), isOn: Binding(
                    get: { authentication.notificationsEnabled },
                    set: { enabled in Task { await authentication.setNotifications(enabled: enabled) } }))
            }.accessibilityIdentifier(SettingsFeature.notifications.rawValue)
        }
        ComponentSettingsGroup(title: tr("Corsi", "Courses")) {
            ComponentFormRow(title: tr("Elenco dei corsi", "Course list"),
                             subtitle: courseRefreshBlock ?? authentication.courseLoadError?.text ?? SyncLineModel.courseCounts(total: authentication.courses.count, synced: authentication.enabledCourseIDs.count),
                             first: true) {
                button(tr("Aggiorna i corsi", "Refresh courses")) { authentication.loadCourses() }
                    .disabled(courseRefreshBlock != nil)
            }
            ComponentFormRow(title: tr("File esclusi", "Excluded files"),
                             subtitle: settingsCourseID == nil ? tr("Sincronizza prima un corso per consultarne i file esclusi.", "Sync a course first to view its excluded files.") : tr("File che hai spostato nel Cestino: non vengono più scaricati.", "Files you moved to the Trash are no longer downloaded.")) {
                ComponentMenuButton.pill(title: tr("Mostra…", "Show…"), items: {
                    settingsCourses.map { course in ComponentMenu.Item(id: "\(course.id)", title: course.displayName, action: { openCourseFromSettings(course.id, excluded: true) }) }
                }).disabled(settingsCourseID == nil)
            }
            ComponentFormRow(title: tr("Organizzazione delle cartelle", "Folder organization"),
                             subtitle: organizeActionBlock ?? organizeSubtitle) {
                ComponentMenuButton.pill(title: tr("Organizza…", "Organize…"), items: {
                    settingsCourses.map { course in ComponentMenu.Item(id: "\(course.id)", title: course.displayName, action: { openCourseFromSettings(course.id, excluded: false) }) }
                }).disabled(organizeActionBlock != nil)
            }
        }
    }

    private var organizeSubtitle: String {
        let platform = authentication.selectedSite.platformName
        return platform == "WeBeep" ? tr("Tutti i corsi seguono le sezioni di WeBeep. Puoi organizzarli per modulo o per settimana.", "Courses follow WeBeep’s sections. You can organize them by module or by week.")
            : tr("Tutti i corsi seguono le sezioni di \(platform). Puoi organizzarli per modulo o per settimana.", "Courses follow \(platform)’s sections. You can organize them by module or by week.")
    }

    /// Recheck live eligibility before navigation; folder mutations remain in the existing
    /// Organize service, with its identity and operation admission guards.
    private func openCourseFromSettings(_ id: Int64, excluded: Bool) {
        guard settingsCourses.contains(where: { $0.id == id }), excluded || organizeActionBlock == nil else { return }
        let main = ConfigurationWindowController.shared
        main.show(authentication, route: .page(.course(id)))
        if excluded { main.router.settingsExcludedCourseID = id }
        else { main.router.organizingCourseID = id }
        SettingsWindowController.shared.close()
    }

    private var settingsCourses: [RemoteCourseSummary] { authentication.courses.filter { authentication.enabledCourseIDs.contains($0.id) } }
    private var settingsCourseID: Int64? { settingsCourses.first?.id }

    private var folderActionBlock: String? {
        if authentication.organizeMoveInProgress { return tr("Attendi la fine dello spostamento delle cartelle.", "Wait for the folder move to finish.") }
        if authentication.isSyncActive { return tr("Ferma la sincronizzazione prima di cambiare cartella.", "Stop syncing before changing folders.") }
        return nil
    }

    private var courseRefreshBlock: String? {
        if authentication.accountState != .connected || !authentication.hasStoredCredential { return tr("Accedi in Account per aggiornare i corsi.", "Sign in under Account to refresh courses.") }
        if authentication.recoveryBlocked { return tr("Completa il recupero locale prima di aggiornare i corsi.", "Complete local recovery before refreshing courses.") }
        if authentication.isLoadingCourses { return tr("Aggiornamento dei corsi in corso…", "Refreshing courses…") }
        if authentication.isSyncActive { return tr("Attendi la fine della sincronizzazione per aggiornare i corsi.", "Wait for sync to finish before refreshing courses.") }
        return nil
    }

    private var organizeActionBlock: String? {
        if let folderActionBlock { return folderActionBlock }
        if settingsCourseID == nil { return tr("Scegli prima un corso da sincronizzare.", "Choose a course to sync first.") }
        if authentication.rootURL == nil { return tr("Scegli prima la cartella dei materiali in Generali.", "Choose the materials folder in General first.") }
        if authentication.folderRefusesCourseChanges, let message = authentication.rootMessage { return message.text }
        if !CourseMenuPolicy.canChangeCourse(authentication) { return tr("Attendi un elenco dei corsi aggiornato e il completamento del recupero locale.", "Wait for a current course list and for local recovery to finish.") }
        return nil
    }

    private var lastSyncLine: String {
        SyncLineModel.lastSync(authentication.lastSyncAt, now: PreviewClock.now, calendar: PreviewClock.calendar, locale: authentication.language.locale)
    }

    private var notificationsDetail: String {
        if authentication.notificationsEnabled && authentication.notificationAuthorization == .denied {
            return tr("macOS blocca le notifiche di BeepBar. Puoi consentirle in Impostazioni di Sistema.", "macOS is blocking BeepBar's notifications. You can allow them in System Settings.")
        }
        return tr("Materiali nuovi, scelte da fare, accesso scaduto, piattaforma non raggiungibile.", "New materials, choices to make, expired sign-in, platform unreachable.")
    }

    /// BeepBar's own page in System Settings → Notifications.
    private static func openNotificationSettings() {
        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.tvaccari.beepbar"
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Lezioni

    @ViewBuilder private var lessons: some View {
        if isPolimi {
            LessonsSettings(recordings: authentication.recordings)
        } else {
            ComponentSettingsGroup(title: tr("Registrazioni", "Recordings")) {
                ComponentFormRow(title: tr("Lezioni registrate", "Recorded lectures"),
                                 subtitle: tr("Le lezioni registrate sono disponibili solo per il Politecnico di Milano.",
                                              "Recorded lectures are only available for Politecnico di Milano."), first: true) { EmptyView() }
            }
        }
    }

    // MARK: Account

    @ViewBuilder private var account: some View {
        ComponentSettingsGroup(title: tr("\(authentication.selectedSite.platformName) · materiali", "\(authentication.selectedSite.platformName) · materials")) {
            if !authentication.hasStoredCredential {
                ComponentFormRow(title: tr("Università", "University"), subtitle: accountActionBlock, first: true) {
                    MoodleSitePicker(authentication: authentication)
                        .disabled(authentication.isAuthenticating || authentication.isVerifying || authentication.organizeMoveInProgress)
                }.accessibilityIdentifier(SettingsFeature.moodleSite.rawValue)
            }
            accountRow(first: authentication.hasStoredCredential)
            if let feedback = authentication.authenticationFeedback {
                ComponentFormRow(title: feedback.text) { EmptyView() }
            }
        }
        if isPolimi {
            AccountPolimiSettings(recordings: authentication.recordings, showForget: $showForgetConfirmation)
        }
        if let recordings = authentication.recordingsForPrivacy {
            SessionDeletionWarning(recordings: recordings)
        }
    }

    private var accountActionBlock: String? {
        if authentication.organizeMoveInProgress { return tr("Attendi la fine dello spostamento delle cartelle prima di modificare l'account.", "Wait for the folder move to finish before changing the account.") }
        if authentication.isAuthenticating { return tr("Accesso in corso…", "Signing in…") }
        if authentication.isVerifying { return tr("Verifica dell'account in corso…", "Verifying account…") }
        if authentication.isSyncActive { return tr("Attendi la fine della sincronizzazione per uscire dall'account.", "Wait for sync to finish before signing out.") }
        if authentication.isLoadingCourses { return tr("Attendi l'aggiornamento dei corsi per uscire dall'account.", "Wait for courses to refresh before signing out.") }
        return nil
    }

    private func accountRow(first: Bool) -> some View {
        let name = AccountPresentation.displayName(fullName: authentication.accountFullName, email: nil, siteName: authentication.selectedSite.platformName)
        let busy = authentication.isVerifying || authentication.isAuthenticating
        let subtitle: String
        let dot: ColorToken
        switch authentication.accountState {
        case .connected: (subtitle, dot) = (tr("Collegato", "Connected"), BeepbarStyle.Tokens.ok)
        case .expired: (subtitle, dot) = (tr("Accesso scaduto", "Sign-in expired"), BeepbarStyle.Tokens.warn)
        case .notConnected: (subtitle, dot) = (tr("Nessun account collegato", "No account connected"), BeepbarStyle.Tokens.tertiary)
        }
        return ComponentFormRow(title: authentication.hasStoredCredential ? name : authentication.selectedSite.displayName,
                                subtitle: accountActionBlock ?? subtitle, first: first, dot: dot,
                                leading: { ComponentAvatar(initials: authentication.hasStoredCredential ? AccountPresentation.initials(name) : "?") }) {
            if busy { ComponentSpinner() }
            button(tr("Verifica", "Verify")) { authentication.validateConnection() }
                .disabled(!authentication.hasStoredCredential || busy || authentication.organizeMoveInProgress)
                .accessibilityIdentifier(SettingsFeature.verify.rawValue)
            if AccountPresentation.showsSignOut(hasStoredCredential: authentication.hasStoredCredential, credentialUnreadable: authentication.credentialUnreadable) {
                button(tr("Esci", "Sign Out")) { showSignOutConfirmation = true }
                    .disabled(AccountPresentation.signOutDisabled(isSyncActive: authentication.isSyncActive, isLoadingCourses: authentication.isLoadingCourses,
                                                                  isVerifying: authentication.isVerifying, isAuthenticating: authentication.isAuthenticating)
                               || authentication.organizeMoveInProgress)
                    .accessibilityIdentifier(SettingsFeature.signOut.rawValue)
            }
            if AccountPresentation.showsSignIn(accountState: authentication.accountState) {
                button(authentication.accountState == .expired ? tr("Accedi di nuovo", "Sign in again") : tr("Accedi", "Sign in"), kind: .primary) { authentication.startLogin() }
                    .disabled(busy || authentication.organizeMoveInProgress)
                    .accessibilityIdentifier(SettingsFeature.signIn.rawValue)
            }
        }.accessibilityIdentifier(SettingsFeature.accountStatus.rawValue)
    }

    // MARK: Avanzate

    @ViewBuilder private var advanced: some View {
        ComponentSettingsGroup(title: tr("Aggiornamenti", "Updates")) {
            ComponentFormRow(title: "BeepBar \(appVersion)", subtitle: updateLine, first: true) {
                button(tr("Cerca aggiornamenti…", "Check for updates…")) { UpdaterController.shared.checkForUpdates() }
                    .accessibilityIdentifier(SettingsFeature.checkForUpdates.rawValue)
            }.accessibilityIdentifier(SettingsFeature.version.rawValue)
            // The mockup's single switch. «Controlla automaticamente» (decision 6) only shows when
            // checks were turned off earlier, so that setting can still be turned back on.
            if !checksForUpdates {
                toggle(.automaticUpdates, tr("Controlla automaticamente gli aggiornamenti", "Check for updates automatically"),
                       isOn: Binding(get: { checksForUpdates }, set: { checksForUpdates = $0; UpdaterController.shared.automaticallyChecksForUpdates = $0 }))
            }
            ComponentFormRow(title: tr("Installa gli aggiornamenti da solo", "Install updates automatically")) {
                ComponentToggle(label: tr("Installa gli aggiornamenti da solo", "Install updates automatically"),
                                isOn: Binding(get: { checksForUpdates && installsUpdates }, set: {
                                    UpdaterController.shared.automaticallyInstallsUpdates = $0
                                    installsUpdates = $0
                                    checksForUpdates = UpdaterController.shared.automaticallyChecksForUpdates
                                }))
            }
        }
        ComponentSettingsGroup(title: tr("Terminale", "Terminal")) {
            terminalRows
            AgentSettingsRows(host: authentication.engineHost)
        }
        // The bundled notice remains reachable without retaining a separate Privacy section.
        HStack {
            ComponentLink(title: tr("Informativa privacy", "Privacy notice")) { showPrivacy = true }
                .accessibilityIdentifier(SettingsFeature.privacyNotice.rawValue)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var terminalRows: some View {
        if let command = TerminalSettingsSection.offeredCommand(bundlePath: TerminalSettingsSection.effectiveBundlePath,
                                                                isOnReadOnlyVolume: TerminalSettingsSection.runningFromReadOnlyVolume()) {
            ComponentFormRow(title: tr("Comando «beepbar»", "“beepbar” command"),
                             subtitle: tr("Sincronizza e controlla lo stato dal Terminale: beepbar sync, beepbar status.",
                                          "Sync and check the status from Terminal: beepbar sync, beepbar status."), first: true) {
                button(tr("Installa il comando", "Install command")) {
                    terminalFeedback = TerminalSettingsSection.installCommand(bundlePath: TerminalSettingsSection.effectiveBundlePath)
                }
            }.accessibilityIdentifier(SettingsFeature.terminalCommand.rawValue)
            // The manual route (copy the command) shows only once the install reported something.
            if let terminalFeedback {
                ComponentFormRow(title: terminalFeedback.text) {
                    button(tr("Copia il comando", "Copy command")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }.accessibilityIdentifier(SettingsFeature.copyCommand.rawValue)
                }
                ComponentFormRow(title: command) { EmptyView() }
                    .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
        } else {
            ComponentFormRow(title: tr("Comando «beepbar»", "“beepbar” command"),
                             subtitle: tr("BeepBar sta girando da una posizione temporanea (immagine disco, Download o app non ancora spostata). Sposta BeepBar nella cartella Applicazioni, riaprilo e torna qui per il comando.",
                                          "BeepBar is running from a temporary location (a disk image, Downloads, or an app not moved yet). Move BeepBar to the Applications folder, reopen it and come back here for the command."),
                             first: true) { EmptyView() }
                .accessibilityIdentifier(SettingsFeature.terminalCommand.rawValue)
        }
    }

    /// «Ultimo controllo oggi alle 9:00.» from Sparkle's own record; nothing until it has checked.
    private var updateLine: String? {
        guard let date = UpdaterController.shared.lastUpdateCheckDate else { return nil }
        let time = ClockText.time(date)
        return Calendar.current.isDate(date, inSameDayAs: PreviewClock.now)
            ? tr("Ultimo controllo oggi alle \(time).", "Last checked today at \(time).")
            : tr("Ultimo controllo il \(date.formatted(.dateTime.day().month(.abbreviated))) alle \(time).", "Last checked on \(date.formatted(.dateTime.day().month(.abbreviated))) at \(time).")
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return tr("Sviluppo", "Development") }
        return version
    }
}

/// "Allow agents" and the folder agents download into (#601). Both are changed here only, so the
/// rows keep their own copy instead of observing the engine.
struct AgentSettingsRows: View {
    let host: EngineHost
    @State private var allowed: Bool
    @State private var folder: URL

    init(host: EngineHost) {
        self.host = host
        _allowed = State(initialValue: host.engine.snapshot().settings.agentAccess)
        _folder = State(initialValue: host.agentDownloadFolder)
    }

    var body: some View {
        ComponentFormRow(title: tr("Consenti agli agenti", "Allow agents"),
                         subtitle: tr("Un assistente AI può usare il comando «beepbar» per cercare corsi, scaricare materiali e avviare la sincronizzazione.",
                                      "An AI assistant can use the “beepbar” command to search courses, download material and start a sync.")) {
            ComponentToggle(label: tr("Consenti agli agenti", "Allow agents"),
                            isOn: Binding(get: { allowed }, set: { value in
                                if host.submit(.updateSettings([.agentAccess(value)])) == .ok { allowed = value }
                            }))
        }.accessibilityIdentifier(SettingsFeature.agentAccess.rawValue)
        ComponentFormRow(title: tr("Cartella dei download degli agenti", "Agent download folder"),
                         subtitle: (folder.path as NSString).abbreviatingWithTildeInPath) {
            ComponentButton(title: tr("Cambia…", "Change…"), kind: .regular, action: chooseFolder)
        }.accessibilityIdentifier(SettingsFeature.agentDownloads.rawValue)
    }

    /// A sheet on the Settings window, so the panel has the keyboard. A folder inside the materials
    /// folder is refused by the download itself.
    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.message = tr("Scegli dove salvare i file scaricati dagli agenti.", "Choose where files downloaded by agents are saved.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window, completionHandler: Self.makeSheetHandler { response in
            guard response == .OK, let url = panel.url else { return }
            host.agentDownloadFolder = url.standardizedFileURL
            folder = host.agentDownloadFolder
        })
    }

    /// Built outside the main actor: a closure written in a method of this view gets the runtime
    /// executor check, which crashed AppKit callbacks after the Mac woke from sleep (#30, #241, #793).
    nonisolated static func makeSheetHandler(
        _ handle: @escaping @MainActor @Sendable (NSApplication.ModalResponse) -> Void
    ) -> @Sendable (NSApplication.ModalResponse) -> Void {
        { response in Task { @MainActor in handle(response) } }
    }
}

// MARK: - Lezioni

/// The Lessons tab for Polimi: the Recordings switch and the player's preferences. Each control
/// writes to the store the player already reads (`RecordingsController`, the player's speed key).
private struct LessonsSettings: View {
    @ObservedObject var recordings: RecordingsController
    /// Looked up when the tab opens: a few `stat` calls, never per render.
    @State private var ffmpegFound = LessonsSettingsModel.ffmpegFound()
    /// Bumped when any preference changes, so the popups below are re-read from the stores: a
    /// speed or audio choice made in the player shows here while Settings is open. The value shown
    /// is never a copy kept in `@State`.
    @State private var preferencesChanged = 0

    var body: some View {
        lessonGroups
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in preferencesChanged &+= 1 }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in ffmpegFound = LessonsSettingsModel.ffmpegFound() }
    }

    @ViewBuilder private var lessonGroups: some View {
        ComponentSettingsGroup(title: tr("Registrazioni", "Recordings")) {
            ComponentFormRow(title: tr("Mostra le lezioni registrate", "Show recorded lectures"),
                             subtitle: !recordings.isEnabled && !recordings.canTurnOn
                                ? tr("Collega prima il tuo account WeBeep.", "Connect your WeBeep account first.")
                                : tr("Serve l'accesso Polimi (vedi Account). Senza, BeepBar sincronizza solo i materiali.",
                                     "Needs the Polimi sign-in (see Account). Without it, BeepBar only syncs materials."),
                             first: true) {
                ComponentToggle(label: tr("Mostra le lezioni registrate", "Show recorded lectures"),
                                isOn: Binding(get: { recordings.isEnabled }, set: { recordings.setEnabled($0) }))
                    .disabled(!recordings.isEnabled && !recordings.canTurnOn)
            }.accessibilityIdentifier(SettingsFeature.recordings.rawValue)
            // Today's threshold (`RecordingWatchProgress.completionThreshold`), a fixed value.
            ComponentFormRow(title: tr("Segna come fatta oltre il", "Mark as done past"),
                             subtitle: tr("Le lezioni che segni «In aula» contano sempre come fatte.", "Lessons you mark “In class” always count as done.")) {
                ComponentPopupMenu(label: tr("Segna come fatta oltre il", "Mark as done past"),
                                   options: [.init(value: 0, title: "\(LessonsSettingsModel.completionPercent)%")], selection: .constant(0)).disabled(true)
            }
        }
        ComponentSettingsGroup(title: tr("Player", "Player")) {
            ComponentFormRow(title: tr("Velocità predefinita", "Default speed"), first: true) {
                ComponentPopupMenu(label: tr("Velocità predefinita", "Default speed"),
                                   options: RecordingPlayerPolicy.speeds.map { .init(value: $0, title: RecordingPlayerPolicy.speedLabel($0)) },
                                   selection: Binding(get: { _ = preferencesChanged; return DefaultSpeedModel.current(.standard) },
                                                      set: { DefaultSpeedModel.set($0, .standard) }))
            }
            ComponentFormRow(title: tr("Audio migliorato", "Enhanced audio"), subtitle: LessonsSettingsModel.audioDetail(ffmpegFound: ffmpegFound)) {
                ComponentPopupMenu(label: tr("Audio migliorato", "Enhanced audio"),
                                   options: LessonsSettingsModel.AudioChoice.allCases.map { .init(value: $0, title: $0.title) },
                                   selection: Binding(get: { _ = preferencesChanged; return .init(preference: recordings.audioPreference) },
                                                      set: { recordings.setAudioPreference($0.preference) }))
                    .disabled(!ffmpegFound)
            }.accessibilityIdentifier(SettingsFeature.audioEnhancement.rawValue)
            // Today's skip, a fixed value.
            ComponentFormRow(title: tr("Salti con ← →", "Skip with ← →")) {
                ComponentPopupMenu(label: tr("Salti con ← →", "Skip with ← →"),
                                   options: [.init(value: 0, title: tr("\(LessonsSettingsModel.skipSeconds) secondi", "\(LessonsSettingsModel.skipSeconds) seconds"))],
                                   selection: .constant(0)).disabled(true)
            }
            ComponentFormRow(title: tr("Mostra nel Centro di controllo", "Show in Control Center"),
                             subtitle: tr("Play, pausa e titolo della lezione in «In riproduzione».", "Play, pause and the lecture title in “Now Playing”.")) {
                ComponentToggle(label: tr("Mostra nel Centro di controllo", "Show in Control Center"), isOn: Binding(get: { _ = preferencesChanged; return recordings.controlCenterEnabled }, set: { recordings.setControlCenterEnabled($0) }))
            }
        }
    }
}

// MARK: - Account · Polimi

/// The Account tab's Polimi groups: the recordings sign-in, the email Webex needs, and «Dati di
/// studio». Rules and texts are today's (`RecordingsController`), laid out as the mockup.
private struct AccountPolimiSettings: View {
    @ObservedObject var recordings: RecordingsController
    @Binding var showForget: Bool
    @State private var draft = ""
    /// What `draft` was last filled with, so a late suggestion never overwrites what the student typed.
    @State private var source = ""

    private var emailState: RecordingsController.EmailFieldState {
        RecordingsController.emailFieldState(draft: draft, confirmed: recordings.confirmedEmail)
    }

    var body: some View {
        ComponentSettingsGroup(title: tr("Polimi · registrazioni delle lezioni", "Polimi · lecture recordings")) {
            accessRow
            if recordings.isEnabled { emailRow }
        }
        ComponentSettingsGroup(title: tr("Dati di studio", "Study data")) {
            ComponentFormRow(title: tr("Lezioni fatte, watchlist e posizioni nei video", "Lessons done, watchlist and positions in videos"),
                             subtitle: recordings.canForgetStudyData ? tr("Restano solo su questo Mac.", "They stay on this Mac only.") : tr("Collega prima il tuo account WeBeep.", "Connect your WeBeep account first."), first: true) {
                ComponentButton(title: tr("Dimentica…", "Forget…"), kind: .destructive) { showForget = true }
                    .disabled(!recordings.canForgetStudyData)
            }.accessibilityIdentifier(SettingsFeature.forgetStudyData.rawValue)
        }
    }

    @ViewBuilder private var accessRow: some View {
        switch recordings.access {
        case .signingIn:
            ComponentFormRow(title: tr("Accesso Polimi", "Polimi sign-in"), subtitle: tr("Accesso al Politecnico in corso…", "Signing in to Polimi…"), first: true) {
                ComponentSpinner()
            }.accessibilityIdentifier(SettingsFeature.polimiSignIn.rawValue)
        case .needsSignIn(let problem):
            ComponentFormRow(title: tr("Accesso Polimi", "Polimi sign-in"),
                             subtitle: problem?.message.text ?? tr("Serve l'accesso al Politecnico. Le lezioni restano, ma per riprodurle devi accedere di nuovo.",
                                                              "Polimi sign-in needed. Lessons stay, but to play them you need to sign in again."),
                             first: true, dot: BeepbarStyle.Tokens.warn) {
                ComponentButton(title: tr("Accedi con Polimi", "Sign in with Polimi"), kind: .primary) { recordings.signIn() }
            }.accessibilityIdentifier(SettingsFeature.polimiSignIn.rawValue)
        case .ready:
            let days = recordings.sessionExpiration.map { max(0, Calendar.current.dateComponents([.day], from: PreviewClock.now, to: $0).day ?? 0) }
            let expiring = days.map { $0 <= 7 } ?? false
            ComponentFormRow(title: tr("Accesso Polimi", "Polimi sign-in"),
                             subtitle: expiring
                                ? tr("Scade tra \(days ?? 0) giorni. Quando scade le lezioni restano, ma per riprodurle devi accedere di nuovo.",
                                     "Expires in \(englishCount(days ?? 0, "day", "days")). When it does, lessons stay, but to play them you need to sign in again.")
                                : tr("Collegato", "Connected"),
                             first: true, dot: expiring ? BeepbarStyle.Tokens.warn : BeepbarStyle.Tokens.ok) {
                ComponentButton(title: tr("Accedi di nuovo", "Sign in again"), kind: expiring ? .primary : .regular) { recordings.signIn() }
            }
                .accessibilityIdentifier(SettingsFeature.polimiSignIn.rawValue)
        case .off:
            ComponentFormRow(title: tr("Accesso Polimi", "Polimi sign-in"),
                             subtitle: tr("Attiva «Mostra le lezioni registrate» in Lezioni per accedere.", "Turn on “Show recorded lectures” in Lessons to sign in."), first: true) { EmptyView() }
                .accessibilityIdentifier(SettingsFeature.polimiSignIn.rawValue)
        }
    }

    private var emailRow: some View {
        ComponentFormRow(title: tr("Email del Politecnico", "Polimi email"), subtitle: note) {
            ComponentField(label: tr("Email del Politecnico", "Polimi email"), text: $draft).frame(width: 230)
                .disabled(!recordings.canConfirmEmail).onSubmit(confirm)
            // The mockup shows the field alone: the button appears only once there is something to confirm or remove.
            if canConfirm {
                ComponentButton(title: emailState == .removable ? tr("Rimuovi", "Remove") : tr("Conferma", "Confirm"), action: confirm)
            }
        }
        .accessibilityIdentifier(SettingsFeature.polimiEmail.rawValue)
        .task {
            await recordings.prepareEmailField()
            fill()
        }
        .onChange(of: recordings.confirmedEmail) { _, _ in fill() }
    }

    private var canConfirm: Bool {
        guard recordings.canConfirmEmail else { return false }
        switch emailState {
        case .ready, .removable: return true
        case .empty, .confirmed, .invalid: return false
        }
    }

    /// Today's notes (#148): where the address came from and what it is for.
    private var note: String? {
        if !recordings.canConfirmEmail {
            return tr("Accedi di nuovo a WeBeep per inserire l'indirizzo.", "Sign in to WeBeep again to enter the address.")
        }
        switch emailState {
        case .invalid: return tr("Serve un indirizzo del Politecnico (…@mail.polimi.it o …@polimi.it).", "A Polimi address is needed (…@mail.polimi.it or …@polimi.it).")
        case .confirmed: return tr("Per riconoscere i corsi delle registrazioni.", "To recognise the recordings' courses.")
        case .empty: return tr("Per riconoscere i corsi delle registrazioni.", "To recognise the recordings' courses.")
        case .ready, .removable: return tr("Resta su questo Mac e viene cancellata con l'accesso al Politecnico.", "It stays on this Mac and is deleted with the Polimi sign-in.")
        }
    }

    private func confirm() {
        guard canConfirm else { return }
        recordings.confirmEmail(draft)
        draft = ""
        source = ""
        fill()
    }

    private func fill() {
        let latest = recordings.confirmedEmail?.value ?? ""
        if draft == source { draft = latest }
        source = latest
    }
}

/// Failed deletions that need a retry (parity decision 3: shown only after an error, as today).
struct SessionDeletionWarning: View {
    @ObservedObject var recordings: RecordingsController

    var body: some View {
        if recordings.studyDeletionFailed || recordings.sessionDeletionFailed {
            ComponentSettingsGroup(title: tr("Da risolvere", "To resolve")) {
                if recordings.studyDeletionFailed {
                    ComponentFormRow(title: tr("La cronologia precedente non è più usata, ma alcuni file non sono stati eliminati dal Mac.",
                                               "Previous history is no longer used, but some files could not be deleted from your Mac."), first: true) {
                        ComponentButton(title: tr("Riprova a eliminare la cronologia", "Retry deleting history")) { recordings.retryStudyDeletion() }
                    }.accessibilityIdentifier(SettingsFeature.retryStudyDeletion.rawValue)
                }
                if recordings.sessionDeletionFailed {
                    ComponentFormRow(title: tr("Cancellazione della sessione non riuscita: cookie ed email potrebbero essere ancora sul disco. Disattiva Registrazioni e riprova.",
                                               "Session deletion failed: cookies and email may still be on disk. Turn Recordings off and retry."), first: !recordings.studyDeletionFailed) {
                        ComponentButton(title: tr("Riprova la cancellazione", "Retry deletion")) { recordings.retrySessionDeletion() }
                            .disabled(recordings.isEnabled)
                    }.accessibilityIdentifier(SettingsFeature.retrySessionDeletion.rawValue)
                }
            }
        }
    }
}

#if DEBUG
// One preview per board of slice 3h (#345): the sample controller, no real account or network.
@MainActor private func settingsBoard(_ tab: SettingsTab) -> some View {
    let model = SettingsScreenModel()
    model.tab = tab
    return SettingsScreen(authentication: ShellPreview.sampleController(), model: model)
}
#Preview("AppSettings") { settingsBoard(.general) }
#Preview("AppSettingsDark") { settingsBoard(.general).preferredColorScheme(.dark) }
#Preview("AppSettingsSync") { settingsBoard(.sync) }
#Preview("AppSettingsLessons dark") { settingsBoard(.lessons).preferredColorScheme(.dark) }
#Preview("AppSettingsAccount") { settingsBoard(.account) }
#Preview("AppSettingsAdvanced") { settingsBoard(.advanced) }
#endif

/// The Settings window: its title bar is transparent and the title is drawn in the content, so
/// the traffic lights move to the mockup's `.seth .lights` (left 14, top 14, 12 pt circles: centres
/// 20 pt from the left and top).
final class SettingsWindow: NSWindow {
    /// The height `SettingsWindowController.fit` chose for the pane; any other resize request
    /// (SwiftUI's hosting view asks for its own ideal size) keeps the top edge and this height.
    var pinnedHeight: CGFloat?
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        if let pinnedHeight, abs(frame.height - pinnedHeight) > 0.5 {
            frame.origin.y = frame.maxY - pinnedHeight
            frame.size.height = pinnedHeight
        }
        super.setFrame(frame, display: flag)
    }
    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        if titleVisibility != .hidden { titleVisibility = .hidden }
        TrafficLights.place(in: self, centre: CGPoint(x: 20, y: 20), barHeight: 30)
    }
}
