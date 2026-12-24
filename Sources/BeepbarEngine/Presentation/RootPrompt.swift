import BeepbarCore
import Foundation

/// What to tell the student about a folder that needs an answer or cannot be used (#621). One copy of
/// the words and of the ways out for every host; how they look belongs to each host.
///
/// Built from a snapshot, so it is never older than the state it describes. The texts can contain the
/// account name and the folder name: never log them.
///
/// It does not cover `courses.rootError`: a folder just picked that could not be used, or a confirmation
/// that failed. A host must show that next to its folder control, because the folder in use (and so this
/// prompt) can be unchanged.
public struct RootPrompt: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Send `.confirmRootOwnership` with this value, unchanged. The engine refuses it when the account
        /// or the folder changed meanwhile; the host then shows the prompt of the new snapshot.
        case confirm(RootConfirmation)
        case chooseAnotherFolder
        /// The same folder picker, where picking the same folder again is one of the answers.
        case chooseFolder
        case signInWithOriginalAccount
        /// Send `.retryRecovery`: the folder in use could not be opened or recovered, for this reason.
        case retry(RootUnavailableReason)

        public var title: BilingualText {
            switch self {
            case .confirm: BilingualText("Usa questa cartella", "Use this folder")
            case .chooseAnotherFolder: BilingualText("Scegli un'altra cartella…", "Choose another folder…")
            case .chooseFolder: BilingualText("Scegli la cartella…", "Choose the folder…")
            case .signInWithOriginalAccount: BilingualText("Accedi con l'account originale", "Sign in with the original account")
            case .retry(.recoveryFailed): BilingualText("Riprova recupero", "Retry recovery")
            case .retry: BilingualText("Riprova", "Retry")
            }
        }
    }

    public let title: BilingualText
    public let message: BilingualText
    /// In the order to show them. A host adds its own Cancel, which sends nothing.
    public let actions: [Action]
    /// For the menu, where it opens this prompt; `nil` while the folder in use works.
    public let menuLine: BilingualText?

    /// The question of this prompt; `nil` for a notice.
    public var confirmation: RootConfirmation? {
        for case .confirm(let confirmation) in actions { return confirmation }
        return nil
    }

    /// `nil` when there is nothing to answer: no folder, a folder in use, or one not checked yet
    /// (`RootSnapshot.message` covers that).
    public init?(_ snapshot: EngineSnapshot) {
        self.init(root: snapshot.root, account: snapshot.account)
    }

    init?(root: RootSnapshot, account: AccountSnapshot) {
        let blocked = switch root.state {
        case .noRoot, .needsConfirmation, .differentOwner, .conflictingEvidence, .unusable, .unavailable: true
        case .authorized, .unverified: false
        }
        if let confirmation = root.confirmation {
            // Name only the account that would become the owner. The id is unknown (`nil`) after a relaunch
            // with a stored sign-in; the engine publishes no name it does not know to be current.
            let isOther = account.userID.map { Int64($0) != confirmation.userID } ?? false
            title = BilingualText("Vuoi usare questa cartella con il tuo account?", "Use this folder with your account?")
            message = Self.question(confirmation, name: isOther ? nil : account.displayName)
            actions = [.confirm(confirmation), .chooseAnotherFolder]
            menuLine = blocked ? BilingualText("Conferma la cartella per sincronizzare", "Confirm the folder to sync") : nil
            return
        }
        switch root.state {
        case .noRoot, .unverified, .authorized: return nil
        case .needsConfirmation:
            let name = root.path.map(Self.folderName)
            // The question was withdrawn when another folder was picked. A refresh does not bring it back;
            // picking this folder again does.
            title = BilingualText("Questa cartella va confermata", "This folder needs to be confirmed")
            message = BilingualText(
                "\(name.map { "Scegli di nuovo «\($0)»" } ?? "Sceglila di nuovo") per confermarla, oppure usa un'altra cartella.",
                "Choose \(name.map { "“\($0)”" } ?? "it") again to confirm it, or use another folder.")
            actions = [.chooseFolder]
        case .differentOwner, .conflictingEvidence:
            // Never says whose it is.
            title = BilingualText("Questa cartella è collegata a un altro account", "This folder is linked to another account")
            message = BilingualText(
                "Accedi con l'account originale oppure scegli un'altra cartella. I file già presenti restano.",
                "Sign in with the original account or choose another folder. The files already there stay.")
            actions = [.chooseAnotherFolder, .signInWithOriginalAccount]
        case .unusable:
            title = BilingualText("BeepBar non può usare questa cartella", "BeepBar can't use this folder")
            message = CourseMessages.rootUnusable
            actions = [.chooseAnotherFolder]
        case .unavailable(let reason):
            // The owner of the folder is not in question: try the same one first. Another folder is offered
            // only when this one cannot be reached; an unfinished operation or the database stay with it.
            switch reason {
            case .folderNotReachable:
                title = BilingualText("BeepBar non riesce a raggiungere la cartella", "BeepBar can't reach the folder")
                actions = [.retry(reason), .chooseAnotherFolder]
            case .recoveryFailed:
                title = BilingualText("BeepBar non è riuscito a recuperare la cartella", "BeepBar couldn't recover the folder")
                actions = [.retry(reason)]
            case .databaseUnavailable:
                title = BilingualText("BeepBar non riesce ad aprire i suoi dati", "BeepBar can't open its data")
                actions = [.retry(reason)]
            }
            message = RootOwnershipMessages.unavailable(reason)
        }
        menuLine = BilingualText("La cartella richiede attenzione", "The folder needs attention")
    }

    /// Whether a host may show the question without being asked. `declined` is the question the student
    /// cancelled last in this launch; the host forgets it when the student picks a folder. The folder page
    /// opens the prompt in any case, and so does the menu when there is a `menuLine`.
    public func opensByItself(declined: RootConfirmation?) -> Bool {
        guard let confirmation else { return false }
        guard let declined else { return true }
        // Not `generation`: asking the same thing again is still the same question.
        return confirmation.path != declined.path || confirmation.reason != declined.reason
            || confirmation.userID != declined.userID || confirmation.siteID != declined.siteID
    }

    private static func question(_ confirmation: RootConfirmation, name: String?) -> BilingualText {
        let folder = folderName(confirmation.path)
        let italian = "per i corsi \(name.map { "di \($0)" } ?? "del tuo account")"
        let english = "for \(name.map { "\($0)'s" } ?? "your account's") courses"
        return switch confirmation.reason {
        case .folderNotEmpty:
            BilingualText(
                "«\(folder)» contiene già dei file. BeepBar la userà \(italian). I file già presenti restano.",
                "“\(folder)” already contains files. BeepBar will use it \(english). The files already there stay.")
        case .unownedRecords:
            BilingualText(
                "BeepBar usava già «\(folder)», ma non sa con quale account. La userà \(italian). I file già presenti restano.",
                "BeepBar already used “\(folder)”, but doesn't know with which account. It will use it \(english). The files already there stay.")
        }
    }

    /// macOS decomposes the name of a file URL («à» as two scalars): composed again, every platform sends the same bytes.
    private static func folderName(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent.precomposedStringWithCanonicalMapping }
}
