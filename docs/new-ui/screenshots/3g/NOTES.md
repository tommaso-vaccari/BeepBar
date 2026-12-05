# Slice 3g: course menu and «Organizza cartelle» (#344)

Each image puts the board on the left and the app on the right. The app side comes from the isolated debug harness (`--ui-preview --shell-preview --page=course`, Italian, synthetic data only), not from a Release build or the installed app.

| Image | Board | Harness flags |
|---|---|---|
| `AppSheetOrganize.webp` | AppSheetOrganize (step 1, Scegli) | `--organize=1` |
| `AppOrganize2.webp` | AppOrganize2 (step 2, Anteprima) | `--organize=2` |
| `AppOrganize3.webp` | AppOrganize3 (step 3, Sposto, dark) | `--organize=3 --gallery-scheme=dark` |
| `AppOrganize4.webp` | AppOrganize4 (step 4, Fatto) | `--organize=4` |
| `AppUnsync.webp` | AppUnsync | `--unsync` |

The sheet uses the synthetic NAML plan from board 2: 10 of 14 files move and progress stands at 6 of 10.

## Known differences

- **Page behind the sheet.** The harness has no synthetic course page with lessons and materials, so the page behind each sheet is the plain course page. For the same reason, «Non sincronizzare più» shows the harness's temporary path instead of `~/Documents/Polimi/NMPDE`.
- **Boards not captured.**
  - AppCourseMenu and AppMenuView are native `NSMenu`s, which `screencapture -l` cannot capture on their own.
  - AppCourseOrganized needs a course whose files were really moved into week folders, and the harness has no such course.
- **Colour picker.** «Colore» now uses the native SwiftUI palette picker. Compare its swatch spacing and selected ring on macOS 14 and 26; see the reference dimensions below.
- **«Sincronizza solo questo corso».** Enabled under the same conditions as «Sincronizza ora». Until #365 implements single-course sync, the owner decision of 5 December 2026 is to run the normal full sync.
- **«Cartelle dei moduli…».** This ghost link in step 1, shown when «per modulo» is chosen, is not on the board. It keeps the existing per-module folder editor reachable.
- **Step 4 «Annulla».** It opens a new preview of returning to the previous layout. It never moves files back without that preview.
- **Folder order.** «Adesso» lists folders alphabetically, not in WeBeep's section order.
- **Unsync alert icon.** The icon is the course's abbreviation tile, not the board's artwork.
- **Text wrapping.** Line breaks differ slightly from board 4 at the default window width.

## Review fixes and owner decisions — 5 December 2026

Edits based on `7c43a977b33287ff60a056b9270ea7865194f28d`, branch `feature/new-ui-organize`, issue #344, level 1. No build, test, mutation check, independent review, commit, push or new screenshot was performed in this edit-only pass. The tests below are added/updated assertions, not claimed passing results; the orchestrator must demonstrate failure without each fix and run verification. GitHub issue reads were unavailable (`api.github.com` connection failure).

1. **Identity before mutation.** Each real preview carries its root/site/account/course/folder and identity generation. The flow rejects stale confirmation before calling apply; the controller checks after bootstrap, credential loading and detached construction. Core checks again after gate admission, recovery, remote fetch and plan recomputation, and immediately before journal creation. After journaling, the existing atomic recovery contract remains in force. `stalePreviewMakesZeroApplyCalls` counts service calls and checks real file bytes/paths for an account change and a generation change with the same account. Its fake moves the file immediately if apply is admitted. `staleReadyPreviewLeavesDiskUntouched` checks real paths and bytes. `identityChangeDuringCredentialLoadLeavesDiskUntouched` checks unchanged paths/bytes, no new remote requests and no journal. `identityChangeDuringGateWaitLeavesDiskUntouched` checks unchanged paths/bytes, layout and journal after invalidation while the sync gate is held. `staleResultsAreRejected` still covers late result rejection after apply has started.
2. **Fresh preview after a remote change.** `planChanged` clears the old plan and refetches Moodle contents with identity/ticket checks before computing another preview. Confirmation is required again. `remoteChangeRefreshesPreviewAndRequiresConfirmation` removes one remote file between preview and apply, checks the refreshed one-file plan and unchanged disk before confirmation, then confirms and checks the move. `toggleAndChangedPlanRecomputeThePreview` also checks the refreshed context and explicit second confirmation with the fake service.
3. **Construction off the main actor.** Both preview and apply use `makeCourseOrganizer`, whose detached task opens the FileStore and constructs the organizer from captured inputs. Identity is rechecked on return. `organizerStoreConstructionIsOffMainThread` records both real preview/apply calls and their execution thread at the store factory. Main-thread responsiveness still needs visual/profiling verification; no timing claim is made.
4. **Colour swatches.** Replaced ten toggle menu entries with `Picker` and `.pickerStyle(.palette)`, tinted circle images, hue accessibility names, current selection binding and the existing disabled scope condition. The board source is `app.css` `.swr`: 16 × 16 px circles, 6 px gaps, padding 4/9/6 px, 0.5 px inset edge; selection uses a 2 px surface gap followed by a 1.5 px label ring. The native picker controls spacing/ring rendering; exact visual agreement remains unverified. `chosenColourReachesTheSidebarForThisAccountOnly` remains the persistence/scope assertion. Verify all ten hue labels, selection, light/dark appearance and keyboard/VoiceOver behavior in the native context menu on macOS 14 and 26. No updated AppCourseMenu capture is included.
5. **Course sync action enabled.** Calls `synchronizeNow()` and reads `canSynchronize`, exactly like the existing Sync now action. The code cites #365 for the temporary full-sync behavior. `manualSyncAdmissionCoversEveryDisabledCondition` covers connected account, credential, root, selection, active sync, loading and recovery through the shared pure admission decision. Visually verify that the course item enables with Sync now, disables during sync, and starts the normal full run once.

Remaining visual checks include refreshed-preview loading/error presentation, second confirmation after a remote change, account/root invalidation with the sheet open, and the original board comparisons listed above. No new app source file was added, so no Xcode project registration is required. AppKit callbacks and the quit path were not edited.


## Re-review follow-up — 5 December 2026, edit-only

Base `912530849f81cab02158765bd999af45fe516a63`, branch `feature/new-ui-organize`, issue #344, level 1. This pass addresses the remaining P1 identity-admission race and P2 translation/marker finding. All changes remain uncommitted. GitHub issue reads failed again (`api.github.com` connection failure); no ownership or shared GitHub status was changed.

**P1 implementation.** `CourseLayoutOrganizer.apply` now delegates journal creation to the controller when called by the app. In that callback the controller validates the captured identity and reserves admission in one main-actor turn, with no suspension between those steps. The reservation spans the database journal write and the entire Core recovery call, and is released on success or error only by the apply that acquired it. Sign-out, login (including its callback), connection verification, site/university selection and root adoption refuse while reserved. An authentication/verification already in flight prevents organize admission. The root adoption check repeats after recovery and immediately before assignment, covering an open folder panel and an in-flight folder change. Background credential cleanup, bootstrap/recovery publication and account information replacement wait asynchronously rather than interrupt the move. No SQLite or filesystem work was moved onto the main actor. Existing journal recovery and file-preservation rules remain intact, including a recoverable journal after an error.

**Regression tests added, not run:**

- `signOutAfterLastValidationCreatesNoJournal`: a deterministic hook signs out after Core's last validation and before controller journal admission. It requires the identity error, unchanged file paths/bytes and baseline paths/hashes, the previous layout, and no journal. Removing the admission callback/revalidation defeats these assertions.
- `signOutDuringJournaledMovePreservesAtomicRecovery`: attempts sign-out and login after reservation but before the journal write, then sign-out again with a durable journal before any file has moved. Identity must stay unchanged, every file must reach its planned destination with its original bytes and committed baseline, the journal must clear, and sign-out must succeed after completion. This covers the database-await window as well as uninterrupted journaled recovery.
- `credentialCleanupWaitsForJournaledMove`: starts real background credential cleanup while a journal exists, observes its asynchronous waiter and unchanged identity, then requires cleanup to resume after all moves commit with their bytes preserved and no pending journal. Removing the wait loses the protected identity assertion.

**P2 documentation.** Translated the organize paragraph in `docs/sync-behavior.it.md` into Italian, kept the English and Italian behavior equivalent, documented admission/refusal and background cleanup, and replaced the new `**[PR #344]**` markers with `**[non rilasciato]**` / `**[unreleased]**` as this worktree's `AGENTS.md` requires.

Changed files: `WeBeepAuthenticationController.swift`, `CourseLayoutOrganizer.swift`, `CourseOrganizeTests.swift`, both behavior specifications and this notes file. No new app source file was added; no pbxproj registration is needed. No user-facing string was added, no process-global language was changed, and AppKit/quit paths were not edited.

Per the owner's edit-only instruction, no build, test execution (including failure demonstrations), mutation check, new independent review, screenshot, app launch, commit or push was performed. These edits are not verified passing results. The original reviewer still needs to check this P1 fix; the orchestrator must run the focused regressions and level-1 verification, with the full gate reserved for the final authorized push.
