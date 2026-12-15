# Brief: wave 5 UI wiring of course materials actions (#348)

Level 1. Branch `feature/new-ui-sync-wiring` (local only), base `3adca38`: the head of PR #362 (`feature/sync-rules-engine`, Core by the repository owner's collaborator) with the 3c Materials slice (`feature/new-ui-course-materials`, #340) merged in. Coordination agreed on #348: the Core belongs to PR #362; this slice only wires the app layer to it.

## Goal
Make the 3c Materials page actions real, using the Core API from #362:
- `LocalFileActions` (actor, `Sources/BeepbarCore/Sync/LocalFileActions.swift`): `rename(_:to:expectedIdentity:) -> LocalMoveRecord`, `move(_:toFolder:expectedIdentity:)`, `undo(LocalMoveRecord)`, `moveToTrash(_:expectedIdentity:) -> LocalTrashRecord`, `undo(LocalTrashRecord)`, `downloadAgain(remoteID:)`, static `nameProblem(_:)` and `changesExtension(from:to:)`; `LocalFileActionError.errorDescription` is display-ready.
- `SyncDatabase.excludedItems(rootID:)`, `restoreExcluded(...)`, `forgetExclusions(rootID:)`; `SyncProgress.excludedUpdates`.

## What to wire
1. The app controller (`WeBeepAuthenticationController`) creates one `LocalFileActions(rootID:rootURL:database:fileStore:gate:)` per root, sharing the **same** `RootOperationGate` instance as `SyncCoordinator`, and recreates it when the root or account changes. All calls run off the main actor from a `Task`; results are published back on the main actor and rejected if the root, account or page generation changed meanwhile (principle 7, 8).
2. Rename: inline rename field from 3c; validate with `nameProblem` before calling; confirm an extension change (`changesExtension`) as the board shows; on failure show `errorDescription` in the page's problem area.
3. Move to Trash with an Undo toast; Undo calls `undo(LocalTrashRecord)`. Undo records live in memory only, scoped to root and account, and are dropped on root/account change.
4. Excluded list: populated from `excludedItems(rootID:)` read off the main actor (never in `body`); «Scarica di nuovo» calls `downloadAgain(remoteID:)` / `restoreExcluded` as the API requires; the list refreshes after each action and after each sync.
5. Excluded-update notice from `SyncProgress.excludedUpdates`, worded as on the board.
6. Sign-out and account change call `SyncDatabase.forgetExclusions(rootID:)` (off the main actor), and clear the undo records and the excluded list.
7. While a sync holds the gate, actions wait or show a busy state; they never bypass the gate.

## Allowed files
App layer only: `Sources/BeepbarApp/CourseMaterials*.swift`, `WeBeepAuthenticationController.swift`, `BeepbarShellView.swift` if needed, new app files (register each in `Beepbar.xcodeproj/project.pbxproj`), tests under `Tests/BeepbarAppTests/`, `docs/new-ui/screenshots/5-wiring/NOTES.md`. **Do not change `Sources/BeepbarCore`**: if the Core API lacks something, stop that item and list it in NOTES as a request for #362. Update `docs/sync-behavior.{it,en}.md` only if user-visible behaviour differs from what #362 already documents, identically in both, marked **[unreleased]**.

## Tests that prove it (each must fail without its behaviour)
Pure `nonisolated static` decision functions where possible. Cover: rename validation and extension confirmation; stale result rejected after a root/account change; Undo of Trash; undo records dropped on account change; `forgetExclusions` called on sign-out and account change; excluded list refresh after an action; gate shared with sync (an action waits while a sync holds it); errors shown through `tr()`/`BilingualText` so they follow a language switch. Use isolated temporary folders and synthetic data only.

## Fixed rules
Edit files only: no build, test, commit, push, app launch or CHANGELOG change (the orchestrator does those). No attribution trailers. Strings through `tr()`; never change `AppLanguage.current` in tests. AppKit callbacks stay `nonisolated` with a `Task { @MainActor in }` hop. Nothing added to the quit path. No disk or database work on the main actor. Local files are never overwritten without the user's choice. Report at most 200 words: files changed, tests and what each proves, gaps for #362.
