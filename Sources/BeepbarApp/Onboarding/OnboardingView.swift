import SwiftUI
import BeepbarCore

/// Controller adapter for onboarding. All validation and actions stay in today's controllers;
/// the presentation reads only their already-known state (#346).
struct OnboardingView: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @State private var step: OnboardingModel.Step

    init(authentication: WeBeepAuthenticationController) {
        self.authentication = authentication
#if DEBUG
        _step = State(initialValue: Self.previewInitialStep ?? .welcome)
#else
        _step = State(initialValue: .welcome)
#endif
    }

#if DEBUG
    /// `--shell-preview --page=onboarding-host --onboarding-step=N` only: the step the hosted
    /// onboarding opens on, so the harness can check that a language switch keeps it (#346).
    static var previewInitialStep: OnboardingModel.Step?
#endif

    var body: some View {
        presentation(language: authentication.language)
    }

    /// Builds the actual child values without changing global language or controller state.
    /// Every child resolving its own text needs this input now that onboarding keeps its identity.
    func presentation(language: AppLanguage) -> OnboardingPresentation<OnboardingRecordingsRow> {
        OnboardingPresentation(
            model: OnboardingModel(step: step, site: authentication.selectedSite,
                                   rootURL: authentication.rootURL,
                                   busy: OnboardingModel.isBusy(authenticating: authentication.isAuthenticating,
                                                                verifying: authentication.isVerifying,
                                                                hasStoredCredential: authentication.hasStoredCredential)),
            language: language,
            connected: authentication.hasStoredCredential,
            accountName: authentication.accountFullName,
            signingIn: authentication.isAuthenticating || authentication.isVerifying,
            feedback: authentication.authenticationFeedback,
            folderError: folderError,
            changeStep: { step = $0 },
            chooseUniversity: { university in
                authentication.selectSite(OnboardingModel.site(for: university, current: authentication.selectedSite))
            },
            chooseSite: { id in
                if let site = OnboardingModel.validatedSite(id: id) { authentication.selectSite(site) }
            },
            chooseRoot: { authentication.chooseRoot() },
            signIn: { authentication.startLogin() },
            complete: { authentication.completeOnboarding() },
            setLanguage: { authentication.setLanguage($0) }
        ) {
            OnboardingRecordingsRow(recordings: authentication.recordings, language: language)
        }
    }

    private var folderError: String? {
        if let error = authentication.rootError ?? authentication.rootMessage { return error.text }
        if case .failed = authentication.syncState, authentication.rootURL == nil { return authentication.syncState.detail }
        return nil
    }
}

/// Pure-value three-step page shared by production, board previews and the isolated harness.
/// Closures are explicit so a fixture cannot accidentally sign in or choose a real folder.
struct OnboardingPresentation<Recordings: View>: View {
    let model: OnboardingModel
    let language: AppLanguage
    var connected = false
    var accountName: String? = nil
    var signingIn = false
    var feedback: BilingualText? = nil
    var folderError: String? = nil
    var folderDisplayPath: String? = nil
    var changeStep: (OnboardingModel.Step) -> Void = { _ in }
    var chooseUniversity: @MainActor (MoodleUniversity) -> Void = { _ in }
    var chooseSite: @MainActor (String) -> Void = { _ in }
    var chooseRoot: () -> Void = {}
    var signIn: () -> Void = {}
    var complete: () -> Void = {}
    var setLanguage: (AppLanguage) -> Void = { _ in }
    @ViewBuilder var recordings: Recordings
    @State private var showPrivacy = false
    @State private var showGuide = false
    /// +1 going forward, -1 going back: the step's blocks slide in from that side (`.obw.back`).
    @State private var direction: CGFloat = 1
    /// «Inizia a usare BeepBar» plays the window's exit (`obout`, .26 s) before it completes.
    @State private var leaving = false

    /// `.obb > *`: each block slides in (`obin` .38 s ease, 18 pt), the next one 50 ms later.
    private func block(_ index: Int) -> AppearMotion { AppearMotion(style: .fadeUp, delay: Double(index) * 0.07, duration: 0.34) }

    var body: some View {
        presentationBody
            .windowPopEntrance(leaving: leaving)
            .respectReducedMotion()
    }

    /// Set the direction before replacing the step, so Back never starts with a forward frame.
    private func move(to step: OnboardingModel.Step) {
        direction = step.rawValue >= model.step.rawValue ? 1 : -1
        changeStep(step)
    }

    private var presentationBody: some View {
        ComponentOnboardingFrame {
            Group {
                if model.step == .folder { ComponentOnboardingFolder().modifier(block(0)) }
                else { ComponentBrandTile().logoEntrance() }
            }.id(model.step)
            Text(title)
                .accessibilityAddTraits(.isHeader)
                .id(model.step)
                .modifier(block(1))
                .font(.system(size: OnboardingMetrics.title, weight: .bold))
                .tracking(OnboardingMetrics.titleTracking)
                .cssLineHeight(size: OnboardingMetrics.title)
                .offset(y: OnboardingMetrics.titleNudge)
            Text(message)
                .font(.system(size: OnboardingMetrics.paragraph))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .tracking(OnboardingMetrics.paragraphTracking)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .offset(y: OnboardingMetrics.paragraphNudge)
                .cssLineHeight(OnboardingMetrics.paragraphLineHeight, size: OnboardingMetrics.paragraph)
                .frame(maxWidth: OnboardingMetrics.paragraphWidth)
                .id(model.step)
                .modifier(block(2))
            VStack(spacing: OnboardingMetrics.chooserGap) {
                MotionCascade(kind: .rows, base: 0.21) {
                switch model.step {
                case .welcome: siteChoices
                case .folder: folderChoice
                case .account: accountChoices
                }
                }
            }
            .id(model.step)
        } footer: {
            HStack(spacing: OnboardingMetrics.chooserGap) {
                    Text(model.stepText).foregroundStyle(BeepbarStyle.Tokens.secondary.color).offset(y: -0.75)
                    Spacer(minLength: 0)
                    if let previous = model.step.previous {
                        ComponentButton(title: tr("Indietro", "Back")) { move(to: previous) }
                            .accessibilityIdentifier("onboarding-back")
                    }
                    if let next = model.step.next {
                        ComponentButton(title: tr("Continua", "Continue"), kind: .primary) { move(to: next) }
                            .disabled(!model.canGoNext)
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("onboarding-next")
                    } else {
                        // Return must not bypass the account's sign-in action. Explicit completion
                        // rechecks the model at the point of action, including a root disappearing.
                        ComponentButton(title: tr("Inizia a usare BeepBar", "Start using BeepBar"), kind: .primary) {
                            guard model.canComplete, !leaving else { return }
                            leaving = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(260))
                                if model.canComplete { complete() } else { leaving = false }
                            }
                        }.disabled(!model.canComplete).accessibilityIdentifier("onboarding-complete")
                    }
                }
        }
        // The mockup's footer is one row (`.obf`: step text, Back, Continue). The language switch and
        // the two notices BeepBar adds sit in the window's top strip instead, beside the traffic
        // lights' row, so the board's body and footer geometry stay exactly the board's.
        .overlay(alignment: .topTrailing) { topControls }
        .overlaySheet(isPresented: $showPrivacy, top: nil, glass: true) { privacyNotice }
        .overlaySheet(isPresented: $showGuide, top: nil, glass: true) { guide }
    }

    /// Notices and language switch, in the top strip right of the traffic lights (see `presentationBody`).
    private var topControls: some View {
        HStack(spacing: OnboardingMetrics.chooserGap) {
            if model.step == .account {
                ComponentLink(title: tr("Informativa privacy", "Privacy notice")) { showPrivacy = true }
            }
            ComponentLink(title: tr("Come funziona", "How it works")) { showGuide = true }
            ComponentSegment(items: [
                .init(id: AppLanguage.english.rawValue, title: tr("EN", "EN")),
                .init(id: AppLanguage.italian.rawValue, title: tr("IT", "IT"))
            ], selection: Binding(get: { language.rawValue }, set: {
                if let language = AppLanguage(rawValue: $0) { setLanguage(language) }
            }))
            .accessibilityLabel(tr("Lingua / Language", "Lingua / Language"))
        }
        .font(.system(size: OnboardingMetrics.footerFont))
        .padding(.top, 10).padding(.trailing, 14)
    }

    /// The privacy sheet resolves its own strings, so it must also receive language changes.
    var privacyNotice: PrivacyNoticeView { PrivacyNoticeView(language: language) }

    private var title: String {
        switch model.step {
        case .welcome: tr("Benvenuto in BeepBar", "Welcome to BeepBar")
        case .folder: tr("Dove metto i materiali?", "Where should materials go?")
        case .account: tr("Collega il tuo account", "Connect your account")
        }
    }

    private var message: String {
        switch model.step {
        case .welcome:
            tr("Tiene sul tuo Mac i materiali dei corsi e le lezioni registrate, sempre aggiornati. Da dove arrivano i tuoi corsi?", "Keeps course materials and recorded lectures on your Mac, always up to date. Where do your courses come from?")
        case .folder:
            tr("Una cartella per corso, aggiornata da sola. Usala come qualsiasi cartella, oppure dalla finestra di BeepBar, che la tiene in ordine per te.", "A folder for each course, updated automatically. Use it like any folder, or from the BeepBar window, which keeps it organised for you.")
        case .account:
            model.site.university == .polimi
                ? tr("Accedi una volta con le credenziali del Politecnico. Il token di accesso resta solo sul tuo Mac.", "Sign in once with your Polimi credentials. The sign-in token stays on your Mac only.")
                : tr("Accedi una volta con le credenziali del tuo ateneo. Il token di accesso resta solo sul tuo Mac.", "Sign in once with your university credentials. The sign-in token stays on your Mac only.")
        }
    }

    private var siteChoices: some View {
        Group {
            ComponentChoice(title: tr("Politecnico di Milano", "Politecnico di Milano"),
                            subtitle: tr("WeBeep, più le registrazioni delle lezioni", "WeBeep, plus recorded lectures"),
                            selected: model.site.university == .polimi) { chooseUniversity(.polimi) }
            ComponentChoice(title: tr("Un altro ateneo con Moodle", "Another university with Moodle"),
                            subtitle: otherUniversitySubtitle,
                            selected: model.site.university != .polimi) {
                if model.site.university == .polimi, let first = OnboardingModel.otherUniversities.first { chooseUniversity(first) }
            }
            if model.site.university != .polimi {
                OnboardingSiteMenu(label: tr("Università", "University"), title: model.site.university.displayName,
                                   options: OnboardingModel.otherUniversities, name: \.displayName,
                                   selection: Binding(get: { model.site.university }, set: chooseUniversity))
                let areas = model.site.university.sites
                if areas.count > 1 {
                    OnboardingSiteMenu(label: tr("Area Moodle", "Moodle area"), title: model.site.displayName,
                                       options: areas, name: \.displayName,
                                       selection: Binding(get: { model.site }, set: { chooseSite($0.id) }))
                }
            }
        }.disabled(!model.canChooseSite)
    }

    /// The Padova text is also the Windows app's, which takes its strings from this pair and offers
    /// only Padova so far: keep it until Windows lists the other universities.
    private var otherUniversitySubtitle: String {
        model.site.university == .unipd
            ? tr("Università di Padova · scegli la tua area Moodle", "Università di Padova · choose your Moodle area")
            : tr("Scegli la tua università dall'elenco", "Choose your university from the list")
    }

    private var folderChoice: some View {
        Group {
            ComponentOnboardingRow(
                title: folderDisplayPath ?? model.rootURL.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? tr("Scegli la cartella dei materiali", "Choose the materials folder"),
                subtitle: tr("Puoi cambiarla dopo in Impostazioni.", "You can change it later in Settings."),
                selected: model.rootURL != nil
            ) { ComponentFileIcon(folder: true, folderBase: OnboardingMetrics.rowFolderBase) } actions: {
                ComponentButton(title: model.rootURL == nil ? tr("Scegli…", "Choose…") : tr("Cambia…", "Change…"), action: chooseRoot)
            }
            if let folderError { errorText(folderError) }
        }
    }

    private var accountChoices: some View {
        Group {
            ComponentOnboardingRow(title: accountTitle, subtitle: accountSubtitle, selected: connected) {
                OnboardingStatusDisc(connected: connected)
            } actions: {
                if !connected {
                    ComponentButton(title: signingIn ? tr("Accesso in corso…", "Signing in…")
                                        : model.site.university == .polimi ? tr("Accedi a \(model.site.platformName)", "Sign in to \(model.site.platformName)") : tr("Accedi…", "Sign in…"),
                                    kind: .primary, action: signIn)
                        .disabled(signingIn)
                }
            }
            if let feedback { errorText(feedback.text) }
            if model.site.university == .polimi { recordings }
        }
    }

    /// AppOnboarding3 names the platform for Polimi («WeBeep»). Any other site keeps
    /// «Accedi a <area>», so the choice stays visible rather than a generic «Moodle».
    var accountTitle: String {
        model.site.university == .polimi
            ? model.site.platformName
            : tr("Accedi a \(model.site.displayName)", "Sign in to \(model.site.displayName)")
    }

    private var accountSubtitle: String {
        if connected {
            return accountName.map { tr("Collegato come \($0)", "Connected as \($0)") } ?? tr("Account collegato.", "Account connected.")
        }
        return tr("Serve per scaricare i materiali", "Needed to download your materials")
    }

    private func errorText(_ text: String) -> some View {
        Text(text).font(.system(size: OnboardingMetrics.footerFont))
            .foregroundStyle(BeepbarStyle.Tokens.warnInk.color)
            .fixedSize(horizontal: false, vertical: true)
            // Identifies the error row so the hosted test can prove it appears only on failure.
            .accessibilityIdentifier("onboarding-error")
    }

    /// Today's safety and configuration guidance stays reachable without displacing the boards.
    private var guide: some View {
        VStack(alignment: .leading, spacing: OnboardingMetrics.gap) {
            Text(tr("Come funziona BeepBar", "How BeepBar works")).font(.headline)
            Text(tr("Non sovrascrive mai il tuo lavoro: se modifichi un file in locale, quella copia resta intoccata.", "It never overwrites your work: if you edit a file locally, that copy stays untouched."))
            Text(tr("Controlla i nuovi materiali in background, con la frequenza che scegli tu.", "It checks for new materials in the background, as often as you choose."))
            Text(tr("Nativo e leggero: vive nella barra dei menu, senza appesantire il Mac.", "Native and lightweight: it lives in the menu bar without slowing down your Mac."))
            Text(tr("Frequenza del controllo automatico e aggiornamenti dell'app: sempre modificabili da Impostazioni.", "How often to check automatically and app updates: you can change both any time in Settings."))
            Text(tr("Se un file cambia sia sul tuo Mac sia su \(model.site.platformName), lo trovi in Novità, sotto Da risolvere: decidi tu quale versione tenere.", "If a file changes both on your Mac and on \(model.site.platformName), you'll find it under To Resolve in What’s New: you decide which version to keep."))
            ComponentButton(title: tr("Chiudi", "Close")) { showGuide = false }
        }.font(.system(size: OnboardingMetrics.paragraph))
            .padding(OnboardingMetrics.footerHorizontal).frame(width: OnboardingMetrics.paragraphWidth)
    }
}

/// Observes the optional Recordings flow; language is a separate input because switching it
/// does not publish a Recordings change. Keep it explicit to invalidate this row's tr() text.
struct OnboardingRecordingsRow: View {
    @ObservedObject var recordings: RecordingsController
    let language: AppLanguage
    private var ready: Bool { recordings.isEnabled && recordings.access == .ready }
    private var signingIn: Bool { recordings.access == .signingIn }
    private var subtitle: String {
        switch recordings.access {
        case .ready: tr("Account collegato.", "Account connected.")
        case .signingIn: tr("Accesso al Politecnico in corso…", "Signing in to Polimi…")
        case .needsSignIn(let problem): problem?.message.text ?? tr("Serve l'accesso al Politecnico", "Polimi sign-in needed")
        case .off: tr("Facoltativo: puoi farlo anche dopo, da Impostazioni › Account.", "Optional: you can do this later, from Settings › Account.")
        }
    }
    var body: some View {
        ComponentOnboardingRow(title: tr("Registrazioni delle lezioni", "Lecture recordings"), subtitle: subtitle, selected: ready) {
            OnboardingStatusDisc(connected: ready)
        } actions: {
            if !ready {
                ComponentButton(title: tr("Accedi con Polimi", "Sign in with Polimi")) {
                    if recordings.isEnabled { recordings.signIn() } else { recordings.setEnabled(true) }
                }.disabled(signingIn || (!recordings.isEnabled && !recordings.canTurnOn))
            }
        }
    }
}

/// The university and area choice of the first step. It wears the app's popup label but opens a
/// system menu, not `ComponentPopupMenu`: that one draws every row inside the window without
/// scrolling, and the universities are far more than fit. The system menu scrolls and jumps to
/// what is typed.
private struct OnboardingSiteMenu<Option: Hashable & Identifiable>: View {
    let label: String
    let title: String
    let options: [Option]
    let name: KeyPath<Option, String>
    @Binding var selection: Option
    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options) { Text($0[keyPath: name]).tag($0) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            ComponentPopupLabel(title: title)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .componentFocus(ComponentMetrics.popup.radius)
        .accessibilityLabel(label).accessibilityValue(title)
    }
}

/// Shared Settings picker: keep its original API and native names outside onboarding.
struct MoodleSitePicker: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    var body: some View {
        VStack(alignment: .leading, spacing: OnboardingMetrics.chooserGap) {
            Picker(tr("Università", "University"), selection: Binding(
                get: { authentication.selectedSite.university }, set: { authentication.selectUniversity($0) }
            )) {
                ForEach(MoodleUniversity.allCases) { Text($0.displayName).tag($0) }
            }
            let areas = authentication.selectedSite.university.sites
            if areas.count > 1 {
                Picker(tr("Area Moodle", "Moodle area"), selection: Binding(
                    get: { authentication.selectedSite }, set: { authentication.selectSite($0) }
                )) {
                    ForEach(areas) { Text($0.displayName).tag($0) }
                }
            }
        }
    }
}
