import BeepbarCore
import Testing

@testable import BeepbarEngine

/// The words and ways out for a folder that needs an answer (#621).
struct RootPromptTests {
    private static let states: [RootAuthorization] = [
        .noRoot, .unverified, .authorized, .needsConfirmation(.folderNotEmpty), .needsConfirmation(.unownedRecords),
        .differentOwner, .conflictingEvidence, .unusable, .unavailable(.folderNotReachable), .unavailable(.recoveryFailed),
        .unavailable(.databaseUnavailable),
    ]

    private func question(
        _ reason: RootConfirmationReason = .folderNotEmpty, path: String = "/Users/test/Università", userID: Int64 = 7, siteID: String = "polimi",
        generation: UInt64 = 1
    ) -> RootConfirmation {
        RootConfirmation(path: path, reason: reason, userID: userID, siteID: siteID, generation: generation)
    }

    private func account(_ userID: Int? = 7, name: String? = "Ada Prova") -> AccountSnapshot {
        var account = AccountSnapshot(state: .connected, feedback: nil, isAuthenticating: false, userID: userID, accountEpoch: 1)
        account.displayName = name
        return account
    }

    private func makePrompt(_ state: RootAuthorization, _ confirmation: RootConfirmation? = nil, account: AccountSnapshot? = nil) -> RootPrompt? {
        RootPrompt(root: RootSnapshot(state: state, path: "/Users/test/Vecchia", confirmation: confirmation), account: account ?? self.account())
    }

    @Test func theQuestionNamesTheAccountAndTheFolderAndKeepsTheFiles() throws {
        for reason in [RootConfirmationReason.folderNotEmpty, .unownedRecords] {
            let asked = question(reason)
            let prompt = try #require(makePrompt(.needsConfirmation(reason), asked))
            for text in [prompt.message.italian, prompt.message.english] {
                #expect(text.contains("Università"))
                #expect(text.contains("Ada Prova"))
                #expect(!text.contains("/Users"))
            }
            #expect(prompt.message.italian.hasSuffix("I file già presenti restano."))
            #expect(prompt.message.english.hasSuffix("The files already there stay."))
            #expect(prompt.actions == [.confirm(asked), .chooseAnotherFolder])
            #expect(prompt.confirmation == asked)
        }
    }

    @Test func theApprovedItalianWords() throws {
        #expect(try #require(makePrompt(.noRoot, question())).message.italian
            == "«Università» contiene già dei file. BeepBar la userà per i corsi di Ada Prova. I file già presenti restano.")
        #expect(try #require(makePrompt(.noRoot, question(.unownedRecords))).message.italian
            == "BeepBar usava già «Università», ma non sa con quale account. La userà per i corsi di Ada Prova. I file già presenti restano.")
    }

    @Test func withoutANameItSaysYourAccount() throws {
        for reason in [RootConfirmationReason.folderNotEmpty, .unownedRecords] {
            let message = try #require(makePrompt(.noRoot, question(reason), account: account(name: nil))).message
            #expect(message.italian.contains("per i corsi del tuo account."))
            #expect(message.english.contains("for your account's courses."))
        }
    }

    /// The token was replaced behind the engine: the question stays, without a name that is not its own.
    @Test func aQuestionForAnotherAccountDoesNotUseTheNameOnScreen() throws {
        let asked = question(userID: 8)
        let prompt = try #require(makePrompt(.noRoot, asked))
        #expect(prompt.confirmation == asked)
        #expect(prompt.message.italian.contains("del tuo account") && !prompt.message.italian.contains("Ada Prova"))
    }

    @Test func aRelaunchThatDoesNotKnowTheIdYetStillAsks() {
        #expect(makePrompt(.needsConfirmation(.unownedRecords), question(.unownedRecords), account: account(nil))?.confirmation != nil)
    }

    @Test func anotherAccountsFolderIsNeverOfferedNorNamed() throws {
        for state in [RootAuthorization.differentOwner, .conflictingEvidence] {
            let prompt = try #require(makePrompt(state))
            #expect(prompt.confirmation == nil)
            #expect(prompt.actions == [.chooseAnotherFolder, .signInWithOriginalAccount])
            #expect(prompt.message.italian.hasSuffix("I file già presenti restano."))
            #expect(prompt.message.english.hasSuffix("The files already there stay."))
            #expect(!prompt.message.italian.contains("Ada Prova") && !prompt.message.english.contains("Ada Prova"))
        }
        #expect(makePrompt(.differentOwner) == makePrompt(.conflictingEvidence))
    }

    @Test func everyBlockedStateHasAWayOutAndAMenuLine() throws {
        for state in Self.states {
            switch state {
            case .noRoot, .unverified, .authorized: #expect(makePrompt(state) == nil)
            default:
                let prompt = try #require(makePrompt(state))
                if case .unavailable(let reason) = state {
                    #expect(prompt.actions.first == .retry(reason))
                } else {
                    #expect(prompt.actions.contains(.chooseAnotherFolder) || prompt.actions == [.chooseFolder])
                }
                #expect(prompt.menuLine != nil)
            }
        }
    }

    /// A folder just picked can wait for an answer while the one in use goes on syncing.
    @Test func theMenuAsksOnlyWhenTheFolderInUseDoesNotWork() throws {
        for state in Self.states {
            let line = try #require(makePrompt(state, question())).menuLine
            #expect((line == nil) == (state == .authorized || state == .unverified))
        }
    }

    @Test func aDeclinedQuestionDoesNotComeBackByItself() throws {
        let asked = question()
        let prompt = try #require(makePrompt(.noRoot, asked))
        #expect(prompt.opensByItself(declined: nil))
        #expect(!prompt.opensByItself(declined: asked))
        #expect(!prompt.opensByItself(declined: question(generation: 9)))
        #expect(prompt.opensByItself(declined: question(path: "/Users/test/Altra")))
        #expect(prompt.opensByItself(declined: question(.unownedRecords)))
        #expect(prompt.opensByItself(declined: question(userID: 8)))
        #expect(prompt.opensByItself(declined: question(siteID: "unimi")))
        #expect(try #require(makePrompt(.unusable)).opensByItself(declined: nil) == false)
    }

    /// Only picking it again brings a withdrawn question back.
    @Test func aWithdrawnQuestionSaysToPickTheFolderAgain() throws {
        let prompt = try #require(makePrompt(.needsConfirmation(.unownedRecords)))
        #expect(prompt.confirmation == nil && prompt.actions == [.chooseFolder])
        #expect(prompt.message.italian == "Scegli di nuovo «Vecchia» per confermarla, oppure usa un'altra cartella.")
        #expect(prompt.message.english == "Choose “Vecchia” again to confirm it, or use another folder.")
    }

    /// Retry comes first, and another folder is offered only for one that cannot be reached.
    @Test func aFolderThatCannotBeOpenedIsRetried() throws {
        let away = try #require(makePrompt(.unavailable(.folderNotReachable)))
        #expect(away.actions == [.retry(.folderNotReachable), .chooseAnotherFolder])
        #expect(away.actions[0].title == BilingualText("Riprova", "Retry"))
        #expect(away.message.italian.contains("Ricollega il disco"))
        let unrecovered = try #require(makePrompt(.unavailable(.recoveryFailed)))
        #expect(unrecovered.actions == [.retry(.recoveryFailed)])
        // The button the message names.
        #expect(unrecovered.message.italian.contains("«\(unrecovered.actions[0].title.italian)»"))
        #expect(unrecovered.message.english.contains("“\(unrecovered.actions[0].title.english)”"))
        let closed = try #require(makePrompt(.unavailable(.databaseUnavailable)))
        #expect(closed.actions == [.retry(.databaseUnavailable)])
        for prompt in [away, unrecovered, closed] {
            #expect(prompt.confirmation == nil && !prompt.opensByItself(declined: nil))
            #expect(!prompt.message.italian.contains("Ada Prova"))
        }
    }

    @Test func theApprovedButtons() {
        #expect(RootPrompt.Action.confirm(question()).title == BilingualText("Usa questa cartella", "Use this folder"))
        #expect(RootPrompt.Action.chooseAnotherFolder.title.italian == "Scegli un'altra cartella…")
    }

    @Test func aVolumeRootIsNamedByItsPath() throws {
        #expect(try #require(makePrompt(.noRoot, question(path: "/"))).message.italian.contains("«/»"))
    }
}
