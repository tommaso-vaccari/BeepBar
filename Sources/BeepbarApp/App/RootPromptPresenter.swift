import BeepbarEngine

/// Decides when the folder prompt (#621) is on screen and which answers go out. No AppKit and no
/// words: `RootPromptDialog` makes the screen match `dialog` after every call.
///
/// `latest` is always the prompt of the newest snapshot, read at the moment of the call.
nonisolated struct RootPromptPresenter {
    struct Dialog: Equatable {
        /// New for every dialog, so a press on one that was replaced is ignored.
        let id: UInt64
        let prompt: RootPrompt
        /// Whether the student asked for it. One that appears unasked has no default button.
        let askedFor: Bool
    }

    /// At most one.
    private(set) var dialog: Dialog?
    /// The question answered or cancelled last, for this launch only: never stored.
    private var declined: RootConfirmation?
    /// The prompt of the last change seen. Only a change opens a dialog, so a snapshot published for
    /// an unrelated reason never brings one back.
    private var seen: RootPrompt?
    /// A sheet was taken down unanswered because its window went out of sight.
    private var postponed = false
    private var lastID: UInt64 = 0

    /// The snapshot changed. An open dialog follows it; otherwise a new question opens by itself,
    /// but only over a visible main window: with the menu bar alone, the menu line asks.
    mutating func refresh(_ latest: RootPrompt?, windowVisible: Bool) {
        let changed = latest != seen
        seen = latest
        if latest == nil { postponed = false }
        if let dialog {
            if latest != dialog.prompt { self.dialog = latest.map { make($0, askedFor: false) } }
        } else if changed, windowVisible {
            openByItself(latest)
        }
    }

    /// The main window came on screen.
    mutating func windowShown(_ latest: RootPrompt?) {
        refresh(latest, windowVisible: true)
        guard dialog == nil else { return }
        // A postponed notice was on screen already, so it comes back although none opens by itself.
        if postponed, let latest, latest.confirmation == nil {
            dialog = make(latest, askedFor: false)
        } else {
            openByItself(latest)
        }
    }

    /// The dialog cannot stay where it was. Not an answer: the next `windowShown` offers it again.
    mutating func postpone() {
        dialog = nil
        postponed = true
    }

    /// The student asked, from the menu or the folder page. A declined question opens too.
    mutating func open(_ latest: RootPrompt?) {
        seen = latest
        guard dialog?.prompt != latest else { return }
        // A dialog replaced under the student's hands has no default button, even though they asked.
        dialog = latest.map { make($0, askedFor: dialog == nil) }
    }

    /// `action` is `nil` for Cancel. Returns what to send: nothing for Cancel, for a dialog that is
    /// gone, or when the state is no longer the one on screen (the current one is shown instead).
    mutating func answer(
        _ id: UInt64, _ action: RootPrompt.Action?, latest: RootPrompt?, windowVisible: Bool
    ) -> RootPrompt.Action? {
        guard let answered = dialog, answered.id == id else { return nil }
        if action != nil, latest != answered.prompt {
            refresh(latest, windowVisible: windowVisible)
            return nil
        }
        // Any answer counts, not only Cancel: a folder picker closed without picking leaves the
        // question pending, and it must not come back by itself.
        if let confirmation = answered.prompt.confirmation { declined = confirmation }
        dialog = nil
        refresh(latest, windowVisible: windowVisible)
        return action
    }

    /// The dialog went away without an answer (its window closed). Sends and remembers nothing.
    mutating func closed(_ id: UInt64) {
        if dialog?.id == id { dialog = nil }
    }

    /// The student picked a folder, here or on the folder page: the next question is asked again.
    mutating func folderPicked() {
        declined = nil
    }

    private mutating func openByItself(_ latest: RootPrompt?) {
        guard let latest, latest.opensByItself(declined: declined) else { return }
        dialog = make(latest, askedFor: false)
    }

    private mutating func make(_ prompt: RootPrompt, askedFor: Bool) -> Dialog {
        lastID += 1
        postponed = false
        return Dialog(id: lastID, prompt: prompt, askedFor: askedFor)
    }
}
