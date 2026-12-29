import BeepbarCore
import Testing

@testable import BeepbarApp
@testable import BeepbarEngine

/// When the folder prompt (#621) shows and what its answers send. No window.
struct RootPromptPresenterTests {
    private var presenter = RootPromptPresenter()

    static func question(
        path: String = "/Users/test/Università", userID: Int64 = 7, generation: UInt64 = 1, name: String? = "Ada Prova"
    ) -> RootPrompt {
        var account = AccountSnapshot(state: .connected, feedback: nil, isAuthenticating: false, userID: Int(userID), accountEpoch: 1)
        account.displayName = name
        let confirmation = RootConfirmation(path: path, reason: .folderNotEmpty, userID: userID, siteID: "polimi", generation: generation)
        return RootPrompt(root: RootSnapshot(state: .needsConfirmation(.folderNotEmpty), path: path, confirmation: confirmation), account: account)!
    }

    static func notice(_ state: RootAuthorization = .differentOwner) -> RootPrompt {
        let account = AccountSnapshot(state: .connected, feedback: nil, isAuthenticating: false, userID: 7, accountEpoch: 1)
        return RootPrompt(root: RootSnapshot(state: state, path: "/Users/test/Vecchia"), account: account)!
    }

    @Test mutating func aQuestionOpensByItselfOverAVisibleWindowOnly() {
        presenter.refresh(Self.question(), windowVisible: false)
        #expect(presenter.dialog == nil)
        presenter.windowShown(Self.question())
        #expect(presenter.dialog?.prompt == Self.question())
        #expect(presenter.dialog?.askedFor == false)
    }

    @Test mutating func aNoticeWaitsToBeAskedFor() {
        presenter.refresh(Self.notice(), windowVisible: true)
        presenter.windowShown(Self.notice())
        #expect(presenter.dialog == nil)
        presenter.open(Self.notice())
        #expect(presenter.dialog?.prompt == Self.notice())
        #expect(presenter.dialog?.askedFor == true)
    }

    @Test mutating func cancelSendsNothingAndTheQuestionStaysAwayUntilAFolderIsPicked() throws {
        presenter.refresh(Self.question(), windowVisible: true)
        let id = try #require(presenter.dialog?.id)
        #expect(presenter.answer(id, nil, latest: Self.question(), windowVisible: true) == nil)
        #expect(presenter.dialog == nil)
        // Neither another snapshot, nor the window again, nor the same question asked anew.
        presenter.refresh(Self.question(), windowVisible: true)
        presenter.windowShown(Self.question())
        presenter.refresh(Self.question(generation: 2), windowVisible: true)
        #expect(presenter.dialog == nil)
        presenter.folderPicked()
        presenter.refresh(Self.question(generation: 3), windowVisible: true)
        #expect(presenter.dialog?.prompt == Self.question(generation: 3))
    }

    /// The host picks the folder before the engine has withdrawn the old question.
    @Test mutating func pickingAFolderDoesNotBringTheOldQuestionBack() throws {
        presenter.refresh(Self.question(), windowVisible: true)
        _ = presenter.answer(try #require(presenter.dialog?.id), nil, latest: Self.question(), windowVisible: true)
        presenter.folderPicked()
        presenter.refresh(Self.question(), windowVisible: true)
        #expect(presenter.dialog == nil)
    }

    @Test mutating func aDeclinedQuestionStillOpensWhenAskedForAndCanBeConfirmed() throws {
        presenter.refresh(Self.question(), windowVisible: true)
        _ = presenter.answer(try #require(presenter.dialog?.id), nil, latest: Self.question(), windowVisible: true)
        presenter.open(Self.question())
        let dialog = try #require(presenter.dialog)
        #expect(dialog.askedFor)
        let confirm = Self.question().actions[0]
        #expect(presenter.answer(dialog.id, confirm, latest: Self.question(), windowVisible: true) == confirm)
        #expect(presenter.dialog == nil)
    }

    /// A picker closed without picking leaves the question pending.
    @Test mutating func anyAnswerKeepsTheQuestionFromComingBack() throws {
        presenter.refresh(Self.question(), windowVisible: true)
        let id = try #require(presenter.dialog?.id)
        #expect(presenter.answer(id, .chooseAnotherFolder, latest: Self.question(), windowVisible: true) == .chooseAnotherFolder)
        presenter.windowShown(Self.question())
        #expect(presenter.dialog == nil)
    }

    @Test mutating func thereIsOneDialogAndItFollowsTheState() throws {
        presenter.open(Self.question())
        let first = try #require(presenter.dialog)
        presenter.open(Self.question())
        presenter.refresh(Self.question(), windowVisible: true)
        #expect(presenter.dialog == first)

        presenter.refresh(Self.question(userID: 8), windowVisible: false)
        let second = try #require(presenter.dialog)
        #expect(second.id != first.id && second.prompt == Self.question(userID: 8))
        #expect(!second.askedFor, "a replaced dialog must not take Return")

        presenter.refresh(Self.notice(), windowVisible: false)
        #expect(presenter.dialog?.prompt == Self.notice())
        presenter.refresh(nil, windowVisible: false)
        #expect(presenter.dialog == nil)
    }

    @Test mutating func openingOverAStaleDialogGivesNoDefaultButton() {
        presenter.open(Self.question())
        presenter.open(Self.question(generation: 2))
        #expect(presenter.dialog?.prompt == Self.question(generation: 2))
        #expect(presenter.dialog?.askedFor == false)
    }

    @Test mutating func anAnswerForAStateThatMovedOnSendsNothingAndShowsTheCurrentOne() throws {
        for action in [Self.question().actions[0], .chooseAnotherFolder] {
            presenter = RootPromptPresenter()
            presenter.open(Self.question())
            let id = try #require(presenter.dialog?.id)
            // The snapshot moved and the change has not been delivered yet.
            #expect(presenter.answer(id, action, latest: Self.question(generation: 2), windowVisible: true) == nil)
            #expect(presenter.dialog?.prompt == Self.question(generation: 2))
            #expect(presenter.dialog?.id != id)
        }
    }

    @Test mutating func aPressOnAReplacedDialogDoesNothing() throws {
        presenter.open(Self.question())
        let old = try #require(presenter.dialog?.id)
        presenter.refresh(Self.question(generation: 2), windowVisible: true)
        let current = presenter.dialog
        #expect(presenter.answer(old, Self.question(generation: 2).actions[0], latest: Self.question(generation: 2), windowVisible: true) == nil)
        #expect(presenter.answer(old, nil, latest: Self.question(generation: 2), windowVisible: true) == nil)
        #expect(presenter.dialog == current)
    }

    @Test mutating func aClosedWindowSendsAndRemembersNothing() throws {
        presenter.refresh(Self.question(), windowVisible: true)
        presenter.closed(try #require(presenter.dialog?.id))
        #expect(presenter.dialog == nil)
        presenter.windowShown(Self.question())
        #expect(presenter.dialog != nil)
    }
}
