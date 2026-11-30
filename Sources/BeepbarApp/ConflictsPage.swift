import SwiftUI
import BeepbarCore

/// The single conflict resolver: both the shell tab and the menu bar's "Apri conflitti"
/// action land here. One native list with two sections; the resolution calls are the ones the
/// cards made, untouched. The title and the "N to resolve" subtitle live in the window's
/// toolbar (set by the shell), the refresh button too.
///
/// Observation: the page observes the controller (conflict lists, which one is resolving) and
/// nothing finer. Rows are plain values with closures for the actions; a sync progress tick never
/// reaches this page, since it observes no progress store.
struct ConflictsPage: View {
    @ObservedObject var authentication: WeBeepAuthenticationController

    private var pendingCount: Int { authentication.conflicts.count + authentication.remoteChanges.count }
    private var isBusy: Bool { authentication.resolvingConflictID != nil || authentication.resolvingRemoteChangeID != nil }

    var body: some View {
        VStack(spacing: 0) {
            // Above both states: the feedback of the last choice (a resolution that left nothing
            // pending, or failed) must stay readable when the list has just become empty.
            notes
            if pendingCount == 0 {
                ContentUnavailableView {
                    Label(tr("Nessun conflitto aperto", "No open conflicts"), systemImage: "checkmark.seal")
                } description: {
                    Text(tr("Se lo stesso file cambia sia sul Mac sia su \(authentication.selectedSite.platformName), potrai scegliere qui quale versione tenere.", "If the same file changes both on your Mac and on \(authentication.selectedSite.platformName), you can choose here which version to keep."))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                conflictList
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { authentication.refreshConflicts() } label: {
                    Label(tr("Aggiorna conflitti", "Refresh conflicts"), systemImage: "arrow.clockwise")
                }
                .help(tr("Aggiorna l’elenco dei conflitti", "Refresh the conflict list"))
            }
        }
    }

    /// The standing guarantee and the feedback of the last choice, as slim lines above the list.
    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(tr("La versione remota è conservata separatamente: nessun file locale viene mai sovrascritto senza una tua scelta.", "The remote version is kept separately: no local file is ever overwritten without your choice."), systemImage: "lock.shield")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let feedback = authentication.conflictChoiceFeedback {
                Label(feedback.text, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var conflictList: some View {
        let platform = authentication.selectedSite.platformName
        let busy = isBusy
        return List {
            if !authentication.conflicts.isEmpty {
                Section(tr("Modificati su entrambi i lati", "Changed on both sides")) {
                    ForEach(authentication.conflicts) { conflict in
                        ConflictRow(
                            conflict: conflict,
                            localURL: authentication.rootURL?.appending(path: conflict.relativePath.value),
                            isResolving: authentication.resolvingConflictID == conflict.id,
                            isLocked: busy,
                            resolve: { authentication.resolve(conflict, with: $0) }
                        )
                    }
                }
            }
            if !authentication.remoteChanges.isEmpty {
                Section {
                    ForEach(authentication.remoteChanges) { change in
                        RemoteChangeRow(
                            change: change,
                            platformName: platform,
                            localURL: authentication.rootURL?.appending(path: change.relativePath.value),
                            isResolving: authentication.resolvingRemoteChangeID == change.id,
                            isLocked: busy,
                            resolve: { authentication.resolve(change, with: $0) }
                        )
                    }
                } header: {
                    Text(tr("Spostati o rimossi su \(platform)", "Moved or removed on \(platform)"))
                } footer: {
                    Text(tr("BeepBar non sposta né cancella un file che hai modificato, e non cancella mai niente da solo: scegli tu.", "BeepBar never moves a file you edited or deletes anything by itself: you choose."))
                }
            }
        }
        .listStyle(.inset)
    }
}

/// The trailing spinner shown over a row's buttons while its choice is being applied.
private struct ResolvingOverlay: ViewModifier {
    let isResolving: Bool
    func body(content: Content) -> some View {
        content.overlay { if isResolving { ProgressView().controlSize(.small) } }
    }
}

private struct RevealButton: View {
    let url: URL?
    let help: String
    let label: String

    var body: some View {
        if let url {
            Button { Finder.reveal(url) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help(help)
                .accessibilityLabel(label)
        }
    }
}

/// Internal, not private, so a test can host one row with a recording `resolve` and see which
/// resolution each button asks for.
struct ConflictRow: View {
    let conflict: ConflictRecord
    let localURL: URL?
    let isResolving: Bool
    let isLocked: Bool
    let resolve: (ConflictResolution) -> Void

    private var fileName: String { (conflict.relativePath.value as NSString).lastPathComponent }
    private var directory: String { (conflict.relativePath.value as NSString).deletingLastPathComponent }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.doc").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(fileName).lineLimit(1)
                HStack(spacing: 6) {
                    if !directory.isEmpty {
                        Label(directory, systemImage: "folder").labelStyle(.titleAndIcon).lineLimit(1).truncationMode(.middle)
                    }
                    Text(tr("Rilevato \(conflict.detectedAt.relativeText)", "Detected \(conflict.detectedAt.relativeText)"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button(tr("Mantieni la mia", "Keep Mine")) { resolve(.keepLocal) }
                    .help(tr("La copia sul Mac resta com’è", "The copy on your Mac stays as it is"))
                Button(tr("Usa la versione remota", "Use Remote")) { resolve(.useRemote) }
                    .help(tr("Sostituisce la copia locale", "Replaces the local copy"))
            }
            .disabled(isLocked)
            .modifier(ResolvingOverlay(isResolving: isResolving))
            RevealButton(url: localURL, help: tr("Mostra la copia locale nel Finder", "Show the local copy in Finder"), label: tr("Mostra \(fileName) nel Finder", "Show \(fileName) in Finder"))
        }
        .padding(.vertical, 2)
    }
}

/// A file Moodle moved, removed or uploaded again, with the choices the sync behavior document
/// gives for it (section 4).
private struct RemoteChangeRow: View {
    let change: RemoteChange
    let platformName: String
    let localURL: URL?
    let isResolving: Bool
    let isLocked: Bool
    let resolve: (RemoteChangeAction) -> Void

    private var fileName: String { change.relativePath.components.last ?? change.relativePath.value }
    private var directory: String { change.relativePath.components.dropLast().joined(separator: "/") }
    private var targetFolder: String { change.targetPath.map { $0.components.dropLast().joined(separator: "/") } ?? "" }

    private var explanation: String {
        switch change.kind {
        case .moved:
            tr("Su \(platformName) ora è in “\(targetFolder)”. L’hai modificato, quindi è rimasto qui.", "On \(platformName) it is now in “\(targetFolder)”. You edited it, so it stayed here.")
        case .removed:
            change.isLocallyModified
                ? tr("Non è più su \(platformName). L’hai modificato.", "It is no longer on \(platformName). You edited it.")
                : tr("Non è più su \(platformName).", "It is no longer on \(platformName).")
        case .reuploaded:
            tr("Su \(platformName) è stato ricaricato in “\(targetFolder)”. La tua copia è modificata. Prima di spostarla nel Cestino o sostituire quella nuova, BeepBar verifica che il download sia disponibile.", "On \(platformName) it was uploaded again to “\(targetFolder)”. Your copy is edited. Before moving it to the Trash or replacing the new copy, BeepBar checks that the download is available.")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: change.kind == .removed ? "trash.circle" : "arrow.right.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(fileName).lineLimit(1)
                    if !directory.isEmpty {
                        Label(directory, systemImage: "folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // The choices wrap under the text when the window is narrow. A horizontal-only
                // ViewThatFits reports no extra height of its own.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { choices }
                    VStack(alignment: .leading, spacing: 6) { choices }
                }
                .controlSize(.small)
                .disabled(isLocked)
                .modifier(ResolvingOverlay(isResolving: isResolving))
            }
            Spacer(minLength: 8)
            RevealButton(url: localURL, help: tr("Mostra il file nel Finder", "Show the file in Finder"), label: tr("Mostra \(fileName) nel Finder", "Show \(fileName) in Finder"))
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var choices: some View {
        ForEach(RemoteChangeAction.available(for: change.kind), id: \.self) { action in
            let copy = Self.copy(for: action, kind: change.kind)
            Button { resolve(action) } label: {
                Label(copy.title, systemImage: copy.symbol)
            }
            .help(copy.subtitle)
        }
    }

    private static func copy(for action: RemoteChangeAction, kind: RemoteChange.Kind) -> (title: String, subtitle: String, symbol: String) {
        switch action {
        case .moveMine:
            (tr("Sposta la mia versione nella nuova cartella", "Move my version to the new folder"), tr("Con le tue modifiche; se il nome è preso, con un numero", "With your edits; numbered if the name is taken"), "folder.badge.plus")
        case .leaveHere:
            (tr("Lascia qui", "Leave it here"), tr("Gli aggiornamenti arriveranno qui", "Updates will arrive here"), "pin")
        case .keep:
            (tr("Tieni", "Keep"), tr("Resta sul Mac come file tuo", "Stays on your Mac as your own file"), "tray.and.arrow.down")
        case .trash:
            kind == .reuploaded
                ? (tr("Sposta la mia nel Cestino", "Move mine to the Trash"), tr("Resta la copia nuova", "The new copy stays"), "trash")
                : (tr("Sposta nel Cestino", "Move to the Trash"), tr("Si può recuperare dal Cestino", "You can recover it from the Trash"), "trash")
        case .replaceNewCopy:
            (tr("Sostituisci la copia nuova con la mia versione", "Replace the new copy with my version"), tr("La copia nuova va nel Cestino", "The new copy goes to the Trash"), "arrow.triangle.swap")
        case .keepBoth:
            (tr("Tieni entrambe", "Keep both"), tr("La tua resta com’è, fuori dalla sincronizzazione", "Yours stays as it is, no longer synced"), "square.on.square")
        }
    }
}
