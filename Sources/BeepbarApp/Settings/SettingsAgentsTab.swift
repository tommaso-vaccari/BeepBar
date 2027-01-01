import AppKit
import SwiftUI
import BeepbarCore

/// The «AI agents» tab (#985): the one-click setup, the switch and the command's real state, the
/// text to paste into an assistant and the folder agents download into (#601). All are changed here
/// only, so the view keeps its own copy instead of observing the engine.
struct SettingsAgentsView: View {
    let host: EngineHost
    @StateObject private var model: AgentSetupModel
    @State private var folder: URL

    init(host: EngineHost) {
        self.host = host
        _model = StateObject(wrappedValue: AgentSetupModel(host: host))
        _folder = State(initialValue: host.agentDownloadFolder)
    }

    var body: some View {
        ComponentSettingsGroup(title: tr("Assistente AI", "AI assistant")) {
            ComponentFormRow(title: tr("Un assistente AI su questo computer può cercare nei tuoi corsi, leggere e scaricare i materiali e avviare la sincronizzazione. Le iscrizioni le confermi sempre tu. Quello che legge può arrivare al servizio AI che usi.",
                                       "An AI assistant on this computer can search your courses, read and download material and start a sync. You always confirm enrolments yourself. What it reads may reach the AI service you use."),
                             first: true) { EmptyView() }
            if model.needsSetup {
                actionRow {
                    ComponentButton(title: tr("Attiva per gli agenti", "Set up for agents"), kind: .primary) { Task { await model.setUp() } }
                        .tourTarget(.settingsAgentsSetup)
                }.accessibilityIdentifier(SettingsFeature.agentSetup.rawValue)
            }
            ComponentFormRow(title: tr("Consenti agli agenti", "Allow agents")) {
                ComponentToggle(label: tr("Consenti agli agenti", "Allow agents"),
                                isOn: Binding(get: { model.allowed }, set: { model.setAllowed($0) }))
            }.accessibilityIdentifier(SettingsFeature.agentAccess.rawValue)
            ComponentFormRow(title: tr("Comando «beepbar»", "“beepbar” command"), subtitle: commandState) {
                if case .otherCopy = model.link, !model.isTemporary {
                    ComponentButton(title: tr("Aggiorna il comando", "Update the command")) { Task { await model.updateCommand() } }
                }
            }.accessibilityIdentifier(SettingsFeature.terminalCommand.rawValue)
            // The manual route (copy the command) shows only when writing the link failed.
            if model.linkFailed {
                ComponentFormRow(title: tr("Impossibile installare ~/.local/bin/beepbar: controlla i permessi. Puoi copiare il comando per installarlo manualmente.",
                                           "Could not install ~/.local/bin/beepbar: check permissions. You can copy the command to install it manually.")) {
                    ComponentButton(title: tr("Copia il comando", "Copy command")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.manualCommand, forType: .string)
                    }.accessibilityIdentifier(SettingsFeature.copyCommand.rawValue)
                }
                ComponentFormRow(title: model.manualCommand) { EmptyView() }
                    .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
            actionRow {
                ComponentButton(title: model.copied ? tr("Copiate", "Copied") : tr("Copia istruzioni per l’assistente", "Copy instructions for your assistant"),
                                systemImage: model.copied ? "checkmark" : nil) { model.copyInstructions() }
                    .disabled(model.isTemporary)
                    .tourTarget(.settingsAgentsCopy)
            }.accessibilityIdentifier(SettingsFeature.agentInstructions.rawValue)
            ComponentFormRow(title: tr("Cartella dei download degli agenti", "Agent download folder"),
                             subtitle: (folder.path as NSString).abbreviatingWithTildeInPath) {
                ComponentButton(title: tr("Cambia…", "Change…"), kind: .regular, action: chooseFolder)
            }.accessibilityIdentifier(SettingsFeature.agentDownloads.rawValue)
        }
        .task { await model.appeared() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.appeared() }
        }
    }

    private func actionRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) {
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ComponentMetrics.formRow.horizontal).padding(.vertical, ComponentMetrics.formRow.vertical)
        .frame(minHeight: ComponentMetrics.formRow.height)
        .overlay(alignment: .top) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
    }

    private var commandState: String {
        if model.isTemporary {
            return tr("BeepBar sta girando da una posizione temporanea (immagine disco, Download o app non ancora spostata). Sposta BeepBar nella cartella Applicazioni, riaprilo e torna qui per il comando.",
                      "BeepBar is running from a temporary location (a disk image, Downloads, or an app not moved yet). Move BeepBar to the Applications folder, reopen it and come back here for the command.")
        }
        switch model.link {
        case nil:
            return tr("Controllo in corso…", "Checking…")
        case .missing:
            return tr("Non ancora installato.", "Not installed yet.")
        case .current:
            return tr("Pronto in ~/.local/bin/beepbar. Se il Terminale non lo trova, aggiungi ~/.local/bin al PATH.",
                      "Ready at ~/.local/bin/beepbar. If Terminal cannot find it, add ~/.local/bin to PATH.")
        case .otherCopy(let app, let broken):
            let path = (app as NSString).abbreviatingWithTildeInPath
            return broken
                ? tr("Punta a un’altra copia di BeepBar che non c’è più: \(path)", "It points to another BeepBar copy that is no longer there: \(path)")
                : tr("Punta a un’altra copia di BeepBar: \(path)", "It points to another BeepBar copy: \(path)")
        case .occupied:
            return tr("In ~/.local/bin/beepbar c’è già qualcos’altro e BeepBar non lo tocca. Spostalo o rinominalo, poi torna qui.",
                      "Something else is already at ~/.local/bin/beepbar and BeepBar leaves it alone. Move or rename it, then come back here.")
        }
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
