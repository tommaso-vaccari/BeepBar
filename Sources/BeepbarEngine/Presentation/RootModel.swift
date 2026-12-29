import Foundation

// ROOT (#670): what the sync folder needs from the user. The words and the ways out are `RootPrompt`'s.
extension ReadModels {
    static func root(_ s: EngineSnapshot) -> ReadModelJSON {
        let state: String = switch s.root.state {
        case .noRoot: "noRoot"
        case .unverified: "unverified"
        case .authorized: "authorized"
        case .needsConfirmation: "needsConfirmation"
        case .differentOwner: "differentOwner"
        case .conflictingEvidence: "conflictingEvidence"
        case .unusable: "unusable"
        case .unavailable: "unavailable"
        }
        return .document(generation: s.generation, [
            ("state", .string(state)),
            ("prompt", RootPrompt(s).map { prompt in
                .object([
                    ("title", .string(prompt.title.text(for: s.language))), ("message", .string(prompt.message.text(for: s.language))),
                    ("menuLine", .string(prompt.menuLine?.text(for: s.language))),
                    ("actions", .array(prompt.actions.map { action in
                        .object([("kind", .string(rootAction(action))), ("title", .string(action.title.text(for: s.language)))])
                    })),
                    ("confirmationId", .int(prompt.confirmation.map { Int64($0.generation) })),
                    ("question", .string(prompt.confirmation.map(rootQuestion))),
                ])
            } ?? .null),
        ])
    }

    private static func rootAction(_ action: RootPrompt.Action) -> String {
        switch action {
        case .confirm: "confirm"
        case .chooseAnotherFolder: "chooseAnotherFolder"
        case .chooseFolder: "chooseFolder"
        case .signInWithOriginalAccount: "signInWithOriginalAccount"
        case .retry: "retry"
        }
    }

    /// The same for the same question asked again, whose `confirmationId` is new: what `RootPrompt.opensByItself` compares.
    private static func rootQuestion(_ confirmation: RootConfirmation) -> String {
        let reason = switch confirmation.reason {
        case .folderNotEmpty: "folderNotEmpty"
        case .unownedRecords: "unownedRecords"
        }
        return "\(reason)|\(confirmation.siteID)|\(confirmation.userID)|\(confirmation.path)"
    }
}
