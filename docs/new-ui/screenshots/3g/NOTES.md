# Slice 3g: course menu and «Organizza cartelle» (#344)

Each image puts the board on the left and the app on the right. The app side comes from the isolated debug harness (`--ui-preview --shell-preview --page=course`, Italian, synthetic data only), not from a Release build or the installed app.

| Image | Board | Harness flags |
|---|---|---|
| `AppSheetOrganize.webp` | AppSheetOrganize (step 1, Scegli) | `--organize=1` |
| `AppOrganize2.webp` | AppOrganize2 (step 2, Anteprima) | `--organize=2` |
| `AppOrganize3.webp` | AppOrganize3 (step 3, Sposto, dark) | `--organize=3 --gallery-scheme=dark` |
| `AppOrganize4.webp` | AppOrganize4 (step 4, Fatto) | `--organize=4` |
| `AppUnsync.webp` | AppUnsync | `--unsync` |
| `AppCourseMenu.webp` | AppCourseMenu (light) | `--page=home --context-menu-at=75,280 --menu-snapshot=<file>.png` |
| `AppCourseMenuDark.webp` | AppCourseMenu (board is light only; dark app capture for reference) | same, plus `--gallery-scheme=dark` |

All captures since 5 December 2026 pass `--language=it`: the preview controller resolves English when it starts in onboarding, so the flag sets the Italian boards' language in the isolated preview defaults.

The sheet uses the synthetic NAML plan from board 2: 10 of 14 files move and progress stands at 6 of 10.

## Known differences

- **Page behind the sheet.** The harness has no synthetic course page with lessons and materials, so the page behind each sheet is the plain course page. For the same reason, «Non sincronizzare più» shows the harness's temporary path instead of `~/Documents/Polimi/NMPDE`.
- **Boards not captured.**
  - AppMenuView is not part of this slice. AppCourseMenu is now captured in-process (see the fidelity pass below).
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


## Fidelity pass — 5 December 2026 (epic #335)

Branch `feature/new-ui-integration-merge`, base `794440d`. Captures from the isolated debug harness only; synthetic data.

**Capturing the native menu.** `screencapture -l` cannot read the `NSPopupMenuWindow` (level 101). `--context-menu-at=x,y` sends a right-click to that point inside the harness window; `--menu-snapshot=<file>.png` then draws only the popup menu window into a PNG in-process with `cacheDisplay`. Nothing outside the harness process is clicked or captured. The app side of `AppCourseMenu*.webp` is that snapshot, not the full window.

**AppCourseMenu.**

- Matches: item order (Apri; Mostra nel Finder ⌥⌘R; Sincronizza solo questo corso; Apri su WeBeep; separator; Rinomina la cartella…; Colore; swatches; separator; Non sincronizzare più…), the ⌥⌘R shortcut, the hue order and the ten hex values. Those values match the prototype's `PAL` exactly in both light and dark.
- Fixed: the «Colore» section header (`.mhd`) was missing. The picker now sits in `Section(tr("Colore", "Colour"))`, which renders as a native menu section header.
- Left as is (native control): SwiftUI always puts a separator before a menu `Section`, so the app shows a separator between «Rinomina la cartella…» and «Colore» that the board does not have.
- Left as is (native control): the `.palette` picker sets its own spacing. Swatches sit about 32 pt apart instead of 16 pt circles with 6 pt gaps, which makes the menu about 344 pt wide instead of about 240 pt.
- Left as is (native control): the selection ring is the system accent ring, not the board's 2 pt surface gap plus 1.5 pt label-colour ring.
- Reaching any of the board's last three points would mean replacing the native palette picker with a custom view. That drops native menu keyboard and VoiceOver behaviour, so it is left to the owner.
- Sample difference: the harness gives NMPDE the raspberry hue, so raspberry is the selected swatch. The board's sample uses magenta. This is sample data, not menu logic.

**AppSheetOrganize, AppOrganize2–4, AppUnsync.** Recaptured after the shared `ComponentChoice` line-height change (`cssLineHeight`, `.mac` 1.35). The choice cards keep the board's heights and spacing, and nothing new deviates. The known differences listed above still apply.

**AppCourseOrganized / AppCourseOrganizedDark.** Still not captured: the harness has no course whose files were really moved into week folders.

## Owner decision implementation — 5 December 2026 (edit-only, epic #335)

Branch `feature/new-ui-integration-merge`, base `014b888158398c5345632465a51703d84afa66db`.
The owner requested a custom palette instead of the native SwiftUI palette. This supersedes
those native-control exceptions in the fidelity pass above. Level 1 because AppKit callback
isolation is affected; executable verification and independent review belong to the orchestrator.

`CourseOrganizeScreen.courseMenu` now builds an `NSMenu`, with a custom hosted palette item.
Only synced sidebar course rows use `CourseContextMenu` (an `NSHostingView` wrapper around the
existing row); SwiftUI contextMenu cannot insert NSMenuItem.view. The native menu preserves the
existing actions, admission checks and Finder shortcut. There is no separator between Rename
and the Colour header. The palette uses `CoursePalette.hues` in order, preserving all ten A/B
hex pairs from `Prototipo.dc.html` PAL, 16 pt circles, 6 pt gaps, 9 pt horizontal inset, and a
2 pt surface gap plus 1.5 pt label-colour ring. The custom item is 240 pt wide; AppKit's outer
menu margins still need measurement. A weak menu reference prevents a menu/view retain cycle.

Arrow keys explore with wraparound; Return/Space chooses the focused hue and Escape cancels.
A keyboard focus outline appears only after arrow navigation. Missing courseColorScope dims
and disables the palette. The AX representation uses native NSButton radios with hue names,
checked values and enabled states, inside the labelled Colour group. Objective-C actions are
nonisolated and dispatch app work through Task { @MainActor in … }; the sidebar right-click
callback reads only the prebuilt native-menu snapshot, as the status item's secondary menu does.
Neither the status item nor quit code was changed. The in-process right-click and popup-window
snapshot harness remains in ShellPreview.

Tests added in `CourseContextMenuTests.swift` (not executed):

- `arrowsExploreAndCommitFocusedHue`: both wrap boundaries, internal movement, commit and Escape.
- `disabledPaletteCannotChoose`: no disabled navigation/commit; Escape still closes; empty palette.
- `choiceDispatchPreservesCourseAndRejectsInvalidInput`: exact hue/course dispatch, disabled scope,
  negative and out-of-range rejection.
- `paletteExposesNamedRadioGroupAndSelectedHue`: actual hosted AX group, ten named radio roles,
  selected value, and native AX press dispatch through the target's main-actor hop.
- `missingScopeDisablesEverySwatch`: every hosted radio disabled and no AX choice dispatched.

Visual/runtime verification still required: use `--context-menu-at=x,y --menu-snapshot=path.png`
for AppCourseMenu and Dark, measure width/insets/ring, check the absence of the extra separator,
primary sidebar clicks/hover/selection, Ctrl-click/right-click, keyboard focus during the actual
native tracking loop, Return/Space/Escape, VoiceOver group/radio announcements, and nil-scope
appearance/admission on macOS 14 and 26. The AX tests host the palette in a regular window;
they do not establish native menu tracking-loop behavior. No screenshot was updated.

New app file `CourseContextMenu.swift` has all four pbxproj registrations. No build, test,
mutation check, screenshot capture, commit or push was run. GitHub API access failed; no issue
or PR was edited. All changes remain uncommitted for the orchestrator.
