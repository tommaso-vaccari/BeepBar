import SwiftUI
import BeepbarCore
import BeepbarEngine

struct ModuleDestinationsSheet: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    let course: RemoteCourseSummary
    private let dismiss = SheetDismiss()
    @State private var editingModuleID: Int64?
    @State private var folder = ""
    /// The plan «Scarta» or a new edit put aside; the engine keeps it until the next one.
    @State private var dismissedPlanID: UUID?
    /// Set when the engine refuses a request; everything else it reports in its snapshot.
    @State private var refusal: String?
    @State private var showApplyConfirmation = false
    @State private var ruleToDelete: ModulePathRuleRow?
    @State private var showDeleteConfirmation = false
    @FocusState private var fieldFocused: Bool

    private var state: ModuleFoldersSnapshot? { authentication.moduleFolders.flatMap { $0.courseID == course.id ? $0 : nil } }
    private var rows: [ModulePathRuleRow] { state?.rows ?? [] }
    private var isLoading: Bool { state?.isLoading ?? (refusal == nil) }
    private var isWorking: Bool { state?.isWorking ?? false }
    private var errorMessage: String? { refusal ?? state?.problem?.text }
    private var preview: ModuleMovePreview? { state?.plan.flatMap { $0.id == dismissedPlanID ? nil : $0 } }
    private var availableRows: [ModulePathRuleRow] { rows.filter(\.isAvailable) }
    private var unavailableRows: [ModulePathRuleRow] { rows.filter { !$0.isAvailable } }
    private var actionsDisabled: Bool { isWorking || authentication.recoveryBlocked }

    var body: some View {
        SheetBase(title: tr("Organizza le cartelle", "Organize folders"), message: course.displayName, width: 640) {
            Group {
                if isLoading {
                    HStack(spacing: 6) { ComponentSpinner(); Text(tr("Caricamento moduli Moodle…", "Loading Moodle modules…")) }
                } else { content }
            }
            .frame(height: 400)
        } actions: {
            ComponentButton(title: tr("Chiudi", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .task { send(.openModuleFolders(courseID: course.id)) }
        .onDisappear { authentication.submitFolders(.closeModuleFolders) }
        .onChange(of: state?.plan?.id) { _, plan in if plan != nil { editingModuleID = nil } }
        .motionAnimation(BeepbarStyle.snappy, value: preview?.moduleID)
        .motionAnimation(BeepbarStyle.snappy, value: editingModuleID)
        .overlayAlert(isPresented: $showApplyConfirmation,
                      title: tr("Spostare i file del modulo?", "Move the module's files?"),
                      message: tr("I file modificati localmente vengono spostati senza essere sovrascritti. Le destinazioni occupate bloccano l’operazione.", "Locally modified files are moved without being overwritten. Occupied destinations block the operation."),
                      confirmTitle: tr("Conferma spostamento", "Confirm move")) { applyPreview() }
        .overlayAlert(isPresented: $showDeleteConfirmation,
                      title: tr("Eliminare questa regola?", "Remove this rule?"),
                      message: tr("I file locali non verranno spostati né eliminati.", "Local files won't be moved or deleted."),
                      symbol: "trash", confirmTitle: tr("Elimina regola", "Remove rule"), destructive: true) { deleteRule() } cancel: { ruleToDelete = nil }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let errorMessage {
                    NoticeBanner(text: errorMessage, tint: .red)
                }
                Text(tr("Scegli una cartella relativa alla cartella del corso. Senza una regola, i file seguono l’organizzazione di Moodle.", "Choose a folder relative to the course folder. Without a rule, files follow Moodle's layout."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let preview { previewPanel(preview) }

                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("Moduli disponibili", "Available modules")).font(.headline)
                    if availableRows.isEmpty {
                        Text(tr("Nessun modulo disponibile.", "No modules available."))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.calm.radius))
                    } else {
                        rowGroup(availableRows) { moduleRow($0) }
                    }
                }

                if !unavailableRows.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("Regole per moduli non più presenti", "Rules for modules no longer present")).font(.headline)
                        rowGroup(unavailableRows) { unavailableRow($0) }
                    }
                }
            }
            .padding(20)
        }
    }

    private func rowGroup<Row: View>(_ items: [ModulePathRuleRow], @ViewBuilder row: @escaping (ModulePathRuleRow) -> Row) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                row(item)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                if item.id != items.last?.id {
                    Divider().padding(.leading, 54)
                }
            }
        }
        .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.calm.radius))
    }

    @ViewBuilder private func moduleRow(_ row: ModulePathRuleRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SymbolTile(systemImage: Self.symbol(for: row.moduleType), tint: row.localFolder == nil ? .gray : .accentColor, size: 28, filled: row.localFolder != nil)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.name).lineLimit(2)
                    HStack(spacing: 6) {
                        Text(tr("\(row.exposedFileCount) file esposti · \(row.trackedFileCount) tracciati", "\(englishCount(row.exposedFileCount, "file", "files")) exposed · \(row.trackedFileCount) tracked"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let localFolder = row.localFolder {
                            Label(localFolder, systemImage: "arrow.turn.down.right")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.tint)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                Spacer(minLength: 8)
                if let localFolder = row.localFolder {
                    ComponentMenuButton.pill(title: tr("Modifica", "Edit"), items: {
                        [ComponentMenu.Item(id: "change", title: tr("Cambia destinazione…", "Change destination…"), symbol: "pencil", action: { beginEditing(row, folder: localFolder) }),
                         ComponentMenu.Item(id: "restore", title: tr("Ripristina layout Moodle", "Restore Moodle layout"), symbol: "arrow.uturn.backward", action: {
                            send(.previewModuleFolder(moduleID: row.moduleID, folder: nil))
                        })]
                    })
                    .fixedSize()
                    .disabled(actionsDisabled)
                } else if editingModuleID != row.moduleID {
                    Button(tr("Personalizza", "Customize")) { beginEditing(row, folder: "") }.buttonStyle(BeepbarButtonStyle())
                        .disabled(actionsDisabled)
                }
            }
            if editingModuleID == row.moduleID {
                HStack(spacing: 8) {
                    TextField(tr("Cartella, ad esempio materiali/slide", "Folder, for example materials/slides"), text: $folder)
                        .componentFieldStyle()
                        .focused($fieldFocused)
                        .onSubmit { submitPreview(for: row) }
                    Button(tr("Annulla", "Cancel")) { editingModuleID = nil; dismissedPlanID = state?.plan?.id }.buttonStyle(BeepbarButtonStyle())
                        .disabled(isWorking)
                    Button(tr("Anteprima", "Preview")) { submitPreview(for: row) }
                        .buttonStyle(BeepbarButtonStyle(kind: .primary))
                        .disabled(isWorking || folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.leading, 40)
                .transition(.opacity)
            }
        }
    }

    private func unavailableRow(_ row: ModulePathRuleRow) -> some View {
        HStack(spacing: 12) {
            SymbolTile(systemImage: "questionmark.folder", tint: .gray, size: 28, filled: false)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).foregroundStyle(.secondary)
                Text(tr("\(row.trackedFileCount) file tracciati · \(row.localFolder ?? "")", "\(englishCount(row.trackedFileCount, "tracked file", "tracked files")) · \(row.localFolder ?? "")"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(tr("Elimina regola", "Remove rule"), role: .destructive) {
                ruleToDelete = row
                showDeleteConfirmation = true
            }
            .disabled(actionsDisabled)
        }
    }

    private func previewPanel(_ preview: ModuleMovePreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.right.doc.on.clipboard")
                    .font(.title3)
                    .foregroundStyle(.tint)
                Text(tr("Anteprima · \(previewName(preview))", "Preview · \(previewName(preview))")).font(.headline)
            }
            VStack(alignment: .leading, spacing: 4) {
                Label(tr("\(preview.changedFileCount) file da spostare; \(preview.localModifiedCount) con modifiche locali preservate.", "\(englishCount(preview.changedFileCount, "file", "files")) to move; \(preview.localModifiedCount) with local changes preserved."), systemImage: "doc.on.doc")
                if !preview.excludedRemoteIDs.isEmpty {
                    Label(tr("\(preview.excludedRemoteIDs.count) file tracciati ma non esposti da Moodle restano nella posizione attuale.", "Left where they are: \(englishCount(preview.excludedRemoteIDs.count, "tracked file", "tracked files")) not exposed by Moodle."), systemImage: "pin")
                }
                if preview.ownerlessBaselineCount > 0 {
                    Label(tr("\(preview.ownerlessBaselineCount) file storici senza modulo attribuibile non vengono spostati.", "Not moved: \(englishCount(preview.ownerlessBaselineCount, "older file", "older files")) with no attributable module."), systemImage: "clock.arrow.circlepath")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(tr("Scarta", "Discard")) { dismissedPlanID = preview.id }.buttonStyle(BeepbarButtonStyle())
                    .disabled(isWorking)
                Button(isWorking ? tr("Applicazione…", "Applying…") : tr("Conferma anteprima", "Confirm preview")) { showApplyConfirmation = true }
                    .buttonStyle(BeepbarButtonStyle(kind: .primary))
                    .disabled(actionsDisabled)
            }
        }
        .padding(14)
        .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.calm.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ComponentMetrics.calm.radius, style: .continuous).strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // The name is stored as Moodle gave it, possibly empty, so the placeholder follows the language.
    private func previewName(_ preview: ModuleMovePreview) -> String {
        preview.lastKnownName.isEmpty ? tr("Modulo senza nome · ID \(preview.moduleID)", "Untitled module · ID \(preview.moduleID)") : preview.lastKnownName
    }

    private static func symbol(for moduleType: String) -> String {
        switch moduleType {
        case "resource": "doc.fill"
        case "folder": "folder.fill"
        case "url": "link"
        case "page": "doc.richtext.fill"
        case "assign": "tray.and.arrow.up.fill"
        default: "square.stack.fill"
        }
    }

    private func beginEditing(_ row: ModulePathRuleRow, folder: String) {
        editingModuleID = row.moduleID
        self.folder = folder
        dismissedPlanID = state?.plan?.id
        fieldFocused = true
    }

    private func submitPreview(for row: ModulePathRuleRow) {
        guard !isWorking, !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        send(.previewModuleFolder(moduleID: row.moduleID, folder: folder))
    }

    private func applyPreview() {
        guard let preview else { return }
        send(.applyModuleFolder(planID: preview.id))
    }

    private func deleteRule() {
        guard let row = ruleToDelete else { return }
        send(.deleteModuleRule(moduleID: row.moduleID))
        ruleToDelete = nil
    }

    private func send(_ command: EngineCommand) {
        refusal = switch authentication.submitFolders(command) {
        case .ok: nil
        case .busy: tr("Un'altra operazione è in corso sulla cartella. Riprova tra poco.", "Another operation is running on the folder. Try again shortly.")
        case .state where authentication.recoveryBlocked: ModulePathMigrationError.pendingRecovery.errorDescription
        default: tr("Operazione non riuscita. Riprova.", "Operation failed. Try again.")
        }
    }
}
