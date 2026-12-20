import BeepbarCore
import Foundation

/// User-facing counts, with Italian singular and plural forms. A copy of the app's `SyncCopy` (#457,
/// the Mac switch #464 deletes the app's): the same `tr` pairs.
public enum SyncCopy {
    /// What happened after a choice about a file Moodle moved or removed.
    public static func remoteChangeStatus(_ outcome: RemoteChangeOutcome, action: RemoteChangeAction) -> String {
        remoteChangeFeedback(outcome, action: action).text
    }

    public static func remoteChangeFeedback(_ outcome: RemoteChangeOutcome, action: RemoteChangeAction) -> BilingualText {
        switch outcome {
        case .done:
            switch action {
            case .moveMine: BilingualText("File spostato nella nuova cartella.", "File moved to the new folder.")
            case .leaveHere: BilingualText("Il file resta dov’è e continua a essere sincronizzato lì.", "The file stays where it is and keeps syncing there.")
            case .keep, .keepBoth: BilingualText("Il file resta sul Mac ed esce dalla sincronizzazione.", "The file stays on your Mac and is no longer synced.")
            case .trash: BilingualText("File spostato nel Cestino.", "File moved to the Trash.")
            case .replaceNewCopy: BilingualText("La tua versione ha preso il posto della copia nuova, che è nel Cestino.", "Your version took the new copy’s place; the new copy is in the Trash.")
            }
        case .fileChanged:
            BilingualText("Il file è cambiato nel frattempo: non è stato toccato. Controlla e scegli di nuovo.", "The file changed in the meantime and was not touched. Check it and choose again.")
        case .gone:
            BilingualText("Il file non è più dove era: non c’è più niente da scegliere.", "The file is no longer where it was: there is nothing left to choose.")
        case .newCopyUnavailable:
            BilingualText("La copia nuova non è disponibile. Riprova la sincronizzazione prima di spostare la tua nel Cestino.", "The new copy is unavailable. Retry synchronization before moving yours to the Trash.")
        case .newCopyNotReplaceable:
            BilingualText("La copia nuova non è ancora scaricata o è stata modificata: non è stata sostituita.", "The new copy isn’t downloaded yet or was edited, so it wasn’t replaced.")
        }
    }

    public static func conflictsTitle(_ count: Int) -> String {
        count == 1 ? tr("1 conflitto da risolvere", "1 conflict to resolve") : tr("\(count) conflitti da risolvere", "\(count) conflicts to resolve")
    }

    public static func conflictNotificationBody(_ count: Int) -> String { conflictNotificationText(count).text }

    public static func conflictNotificationText(_ count: Int) -> BilingualText {
        count == 1
            ? BilingualText("BeepBar ha conservato separatamente 1 versione remota.", "BeepBar kept 1 remote version separately.")
            : BilingualText("BeepBar ha conservato separatamente \(count) versioni remote.", "BeepBar kept \(count) remote versions separately.")
    }

    public static func newMaterialsNotificationBody(_ count: Int) -> String { newMaterialsNotificationText(count).text }

    public static func newMaterialsNotificationText(_ count: Int) -> BilingualText {
        count == 1
            ? BilingualText("BeepBar ha aggiunto 1 materiale nella cartella scelta.", "BeepBar added 1 material to your chosen folder.")
            : BilingualText("BeepBar ha aggiunto \(count) materiali nella cartella scelta.", "BeepBar added \(count) materials to your chosen folder.")
    }

    public static func partialDetail(failedFiles: Int, failedCourses: Int) -> String {
        var parts: [String] = []
        if failedCourses > 0 { parts.append(failedCourses == 1 ? tr("1 corso non accessibile.", "1 course not accessible.") : tr("\(failedCourses) corsi non accessibili.", "\(failedCourses) courses not accessible.")) }
        if failedFiles > 0 || parts.isEmpty { parts.append(failedFiles == 1 ? tr("1 materiale non aggiornato.", "1 material not updated.") : tr("\(failedFiles) materiali non aggiornati.", "\(failedFiles) materials not updated.")) }
        return (parts + [tr("I file esistenti sono al sicuro.", "Your existing files are safe.")]).joined(separator: " ")
    }

    // MARK: Run messages (the same texts as the app's controller)

    /// A manual sync found the folder busy with a rename, a module move or a conflict being resolved.
    static let folderBusy = BilingualText("Un'altra operazione è in corso sulla cartella. Riprova tra poco.", "Another operation is running on the folder. Try again shortly.")

    /// The pending choices could not be read after the run.
    static let pendingChoicesUnreadable = BilingualText("Impossibile leggere le scelte in sospeso. Riprova.", "Couldn't read pending choices. Try again.")

    /// What the window says when an interrupted Moodle move cannot be read at `path` (relative to
    /// the sync folder): which path and what usually causes it, since the folder stays blocked until
    /// it is fixed.
    public static func unreadableMoveMessage(_ path: RelativePath) -> BilingualText {
        BilingualText(
            "BeepBar non riesce a leggere «\(path.value)», che fa parte di uno spostamento rimasto a metà, fatto per seguire Moodle. Controlla che al suo posto non ci sia un alias o una cartella e che il file sia accessibile, poi premi «Sincronizza ora».",
            "BeepBar can't read “\(path.value)”, part of an unfinished move to follow Moodle. Check that there's no alias or folder in its place and that the file is accessible, then choose “Sync now”.")
    }
}

extension CourseSyncCount {
    public var addedLabel: String { added == 1 ? tr("1 nuovo", "1 new") : tr("\(added) nuovi", "\(added) new") }
    public var updatedLabel: String { updated == 1 ? tr("1 aggiornato", "1 updated") : tr("\(updated) aggiornati", "\(updated) updated") }
    public var movedLabel: String { moved == 1 ? tr("1 spostato", "1 moved") : tr("\(moved) spostati", "\(moved) moved") }
    public var keptInPlace: Int { movedItems.count - moved }
    public var keptInPlaceLabel: String { keptInPlace == 1 ? tr("1 da scegliere in Novità", "1 to resolve in What’s New") : tr("\(keptInPlace) da scegliere in Novità", "\(keptInPlace) to resolve in What’s New") }
}

/// The app's `CourseMaterialsCleanupError`: retiring the previous account's exclusions (or saving the
/// new account) failed, so the run does not start. Materials (#460) raises it through
/// `SyncRunner.prepare()`; the app's own copy goes with the Mac switch (#464).
public struct CourseMaterialsCleanupError: Error, Sendable, Equatable {
    public init() {}

    public static var message: BilingualText {
        BilingualText("Impossibile rimuovere le esclusioni dell’account precedente o salvare il nuovo account. La prossima sincronizzazione riproverà. I tuoi file sono conservati.",
                      "Couldn’t remove the previous account’s exclusions or save the new account. The next sync will retry. Your files are preserved.")
    }
}
