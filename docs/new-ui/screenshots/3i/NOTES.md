# Onboarding — slice 3i / #346

Level 2. Working branch `feature/new-ui-onboarding`; inspected HEAD
`8c6fbdcd59f127abd05c57a3f623e63a436debd6` (brief-only descendant of wave-3 base `d54b7b4`).
Dependencies #336 and #337 are present in this checkout. No commit, push, build,
test, harness, screenshot, app launch or installation was performed by this slice.
The orchestrator owns executable verification and screenshot insertion.

## Side-by-side screenshot checklist

Capture `AppOnboarding1`, `AppOnboarding2`, `AppOnboarding3` and `AppOnboardingDark`.
The four corresponding `#Preview`s call `OnboardingSample.board(_:)` with synthetic
values only. Add each image beside its board below after verification.

- [ ] Frame: `.obw` 640 × 560 pt, radius 18; content is centred in the existing
  onboarding host. The body scrolls when content no longer fits; actions stay visible.
- [ ] Body: `.obb` top inset 48, horizontal inset 56, element gap 14.
- [ ] Headings: 22 pt bold, tracking −0.22 (`-.01em`). Board Italian copy preserved.
- [ ] Description: 13 pt, secondary ink, 420 pt maximum width, centred; SwiftUI line
  spacing approximates CSS 1.5 line-height (6.5 pt extra between baselines).
- [ ] Brand tile: existing `ComponentBrandTile` 72 × 72, radius 18, existing gradient.
  The existing component uses a filled SF graduation cap rather than the board's
  outlined SVG and does not reproduce the moving specular streak.
- [ ] Choices: existing `ComponentChoice`; padding 12 × 14, gap 12, radius 12,
  selected accent ring 2 pt; chooser gap 8. Every current Padova area remains available.
- [ ] Folder hero: 72 × 56, top inset 12; blue semantic token; separate top tab.
  The row uses the existing small folder component and accepted controller path.
- [ ] Folder row: chosen path truncates in the middle; Choose/Change calls today's
  `chooseRoot()`. A cancelled initial picker leaves Next disabled; validation errors
  are shown without a new filesystem check. An existing accepted folder is retained.
- [ ] Account: connected state/name uses the existing controller; disconnected state
  keeps optional sign-in; authenticating/verifying disables repeated login actions.
- [ ] Recordings: Polimi-only row uses existing `setEnabled(true)` / `signIn()` actions;
  account prerequisite, in-flight and error states come from `RecordingsController`.
- [ ] Footer: `.obf` padding 16 × 20, gap 8, 12 pt step label, hairline 0.5 pt.
  Next and Back preserve welcome → folder → account. Finish requires an accepted root,
  with no sign-in prerequisite and no Return shortcut that bypasses sign-in.
- [ ] Footer additions required for parity: content-sized EN/IT segment, Privacy notice,
  and How it works. They add one row versus the boards (no feature removed).
- [ ] How it works preserves today's safety explanation, background-check frequency,
  lightweight menu-bar guidance, app-update settings and conflict-resolution guidance.
- [ ] Aura: four CSS light/dark colour pairs, 420 × 380 blobs, 70 pt blur, opacity
  .78/.55; `.obw` positioning overrides retained. Static rather than animated: no new
  timer or task. Background/translucency and line-height need visual confirmation.
- [ ] Sample account is synthetic (“Studente di esempio”), replacing the board's name.
  Sample folder display is `~/Documents/Polimi`; no actual folder is created or read.

## Open integration decisions

Follow-up at `1a3b1e4ddd02d4213df8170ee8518d74631fe61a`, level 2: the orchestrator
authorized items 3 and 4 only. The owner resolved items 1 and 2 on 4 Dec 2026
([decision](https://github.com/tommaso-vaccari/BeepBar/issues/346#issuecomment-7422738378));
the follow-up below is based on `88b5856952e760a4e2470f492f636d5900465305`.
This slice still needs executable and visual verification before marking #346 complete.

1. **Production English fallback — resolved, implemented:** owner decision of
   4 Dec 2026: a fresh install with no valid stored language starts in English.
   `WeBeepAuthenticationController.resolveLanguage` retains its valid stored-language
   early return and uses
   `needsOnboarding ? OnboardingModel.initialLanguage(stored: stored) : .italian`.
   An install past onboarding without a valid stored language keeps Italian.
   Launch-language tests cover nil, invalid values and stored `it`/`en` on both paths;
   system preferences do not override this policy. No test changes `AppLanguage.current`.
2. **Custom Moodle URL — resolved, no code change:** owner decision of 4 Dec 2026:
   keep “Un altro ateneo con Moodle” mapped to the existing Padova flow, with the
   subtitle “Università di Padova · scegli la tua area Moodle”. Arbitrary Moodle URL
   input is a separate feature outside this slice. All seven Padova sites remain available.
3. **Harness routing — done:** immediately after its `--shell-preview` guard,
   `ShellPreview.start` calls `OnboardingSample.start(arguments:)` and returns true
   when handled. The isolated onboarding sample uses synthetic values and no
   authentication controller, network, or folder work; it returns before shell setup.
4. **Language-switch navigation reset (review P1) — fixed, verification pending:**
   `BeepbarShellView.pageIdentity(needsOnboarding:language:)` is a pure nonisolated
   decision: onboarding always selects the same branch, while the completed shell
   carries its language identity. `.id(language)` is scoped to the non-onboarding
   branch, with `.environment(\.locale, …)` shared by both branches. The existing
   transient step state is retained; no persisted step state was added.
   `languageSwitchPreservesOnboardingIdentity` guards EN/IT identity stability;
   `languageSwitchRebuildsOnlyCompletedShell` preserves the shell's rebuild policy.
   These are policy tests; hosted switching on steps 2/3 still needs orchestrator
   verification. Tests never change `AppLanguage.current`.

## Verification handoff

Suggested focused command (not run):

```sh
swift test --filter 'OnboardingModelTests|OnboardingPresentationTests|OnboardingGatingTests|ComponentCSSParityTests|Language'
```

- `languageSwitchPreservesOnboardingIdentity`: onboarding identity stays stable for EN/IT.
- `languageSwitchRebuildsOnlyCompletedShell`: language identity applies to the completed shell.
- `stepOrderAndNavigation`: order, endpoints, Back policy.
- `languageDefaultPreservesStoredChoice`: first-run fallback and stored choices, without
  changing `AppLanguage.current`. Production integration is implemented in item 1 above.
- `storedChoiceAlwaysWins`: stored EN/IT survive both launch paths.
- `existingInstallWithoutAChoiceStaysItalian`: preserves the existing-install fallback.
- `freshInstallWithoutAChoiceStartsInEnglish`: English despite Italian/other/empty system preferences.
- `unknownStoredValueFallsBackLikeNoChoice`: invalid and nil values agree on both paths.
- `moodleChoicePreservesAllAreasAndRejectsUnknownSites`: current site mapping and invalid IDs.
- `folderRequiresAnAcceptedRoot`: nil/accepted-folder Next policy.
- `completionMatchesExistingReadinessPolicy`: Finish agrees with `resolveNeedsOnboarding`.
- `busyFlowLocksSiteChoice`: no switching during a locked flow.
- `folderFailureAndNextDispatch`: hosted error display, disabled Next, accepted-root action.
- `optionalSignInAndCompletionDispatch`: hosted optional sign-in and guarded Finish.
- `onboardingRecipesFollowCSS`: new component metrics, folder recipe and light/dark aura.

Every new app file has PBXBuildFile, PBXFileReference, group-child and Sources entries.
`git diff --check` and `plutil -lint Beepbar.xcodeproj/project.pbxproj` pass.
Independent read-only review found no P0; its hosted-test API finding was fixed and
rechecked by the same reviewer. All four integration decisions above are resolved.
The language follow-up inspected all callers and tests of `resolveLanguage` and
`resolveNeedsOnboarding`: only launch-language expectations needed changes; gating,
completion and `AppLanguage.preferred` remain unchanged.
Independent read-only review of this language follow-up found no P0, P1 or P2 findings.
The follow-up has not been built or tested; broader slice review and executable/visual
verification remain pending. No runtime or screenshot fidelity result is claimed. Full gate remains the orchestrator's
pre-push responsibility on the eventual final commit.


## Fidelity pass — 5 December 2026 (epic #335)

Branch `feature/new-ui-integration-merge`, base `794440d`. Board on the left, app on the right. The app side comes from the isolated harness, with synthetic values only.

| Image | Board | Harness flags |
|---|---|---|
| `AppOnboarding1.webp` | AppOnboarding1 | `--ui-preview --shell-preview --page=onboarding1` |
| `AppOnboarding2.webp` | AppOnboarding2 | `--page=onboarding2` |
| `AppOnboarding3.webp` | AppOnboarding3 | `--page=onboarding3` |
| `AppOnboardingDark.webp` | AppOnboardingDark | `--page=onboardingDark` |
| `HostStep2SwitchToIT.webp` | AppOnboarding2 | `--page=onboarding-host --onboarding-step=2 --switch-language=it` |
| `HostStep3SwitchToEN.webp` | AppOnboarding3 | `--page=onboarding-host --onboarding-step=3 --switch-language=en` |

`--page=onboarding-host` opens the real onboarding in the real `ConfigurationWindowController` window, on the isolated preview controller. `--switch-language` changes the language 3 s after opening, as the EN/IT segment does.

**Language switch.** In the real host, step 2 stays on step 2 after the switch to Italian, and step 3 stays on step 3 after the switch to English (#346 review P1).

**Fixed in this pass:**

- **Window height.** The sample window is now exactly 640 × 560 pt (`safeAreaRegions = []`). Before, a title-bar inset made it 592 pt, with an empty strip under the footer.
- **Line heights.** Titles, card titles and subtitles follow the CSS `.mac` 1.35 line height, and the description follows `.obb p` 1.5 (19.5 pt pitch), through the shared `cssLineHeight`. Cards and text now sit at the board's offsets, within 2 pt.
- **Brand tile.** It draws the prototype's outlined graduation-cap SVG (24-unit box, 1.8 stroke) instead of the filled SF Symbol. The menu-bar panel's small tile uses the same SVG on its board, so it shares the shape.
- **Status discs.** The connected and not-yet-connected rows use the board's 24 pt disc with the check or ring glyph. The recordings row's play disc does the same.
- **Folders.** The step 2 hero folder uses the `.fold` colour-mix of #0a7aff (70% with white in light, 75% with black in dark) and has a 2 pt-radius tab. The folder row icon is grey, as on the board.
- **Account row title.** It reads «WeBeep» for Polimi, as on the board; Padova areas keep «Accedi a <area>». This is a text change, so it needs owner confirmation.

**Remaining differences (not changed, would alter behaviour or remove a feature):**

- **Footer.** «Informativa privacy» / “Privacy notice” appears only on the final onboarding step; «Come funziona» and EN/IT remain on every step.
- **Window shape.** In production, onboarding is a 640 × 560 card centred inside the large configuration window, with a «BeepBar» title and the traffic lights outside the card. The board shows a dedicated 640 × 560 window. Changing that changes window behaviour, so it is the owner's decision. The host images show this.
- **Typeface.** The boards were rendered in Inter and the app uses SF, so some lines wrap differently (for example the recordings subtitle).
- **Brand tile streak.** The tile's specular streak is one frame of an animation on the board and is not reproduced, so no timer is added.
- **Second university choice.** Its subtitle is the Padova one, by the owner's decision of 4 December 2026.
- **Traffic lights.** The native traffic lights sit at the system position, about 4 pt from where the board draws them.
- **Sample account.** It is «Studente di esempio»; the board shows a real-looking name.

## Owner decision implementation — 5 December 2026 (edit-only, epic #335)

Branch `feature/new-ui-integration-merge`, base `014b888158398c5345632465a51703d84afa66db`.
The owner approved a dedicated onboarding window. This supersedes the production window-shape
exception above. This combined delivery is level 1 due to its course-menu AppKit callbacks;
this window change preserves the existing nonisolated window delegate hops and quit path.

`ConfigurationWindowController` now selects a dedicated titled, closable, miniaturizable,
non-resizable 640 × 560 full-size-content window whenever the existing needsOnboarding flag
is true. Native traffic lights sit above the existing static aura, with a transparent title
bar, hidden title and no additional hosting safe area. It is centred and never reads or writes
the main shell's saved frame. `OnboardingSample` shares the same window factory and size.
The real `--page=onboarding-host` harness still uses this controller and supports its initial
step and delayed language-switch options. `BeepbarShellView`'s fallback onboarding branch also
uses the dedicated size. OnboardingScreen updates its locale as language changes without
rebuilding OnboardingView's step state.

One controller continues to own the visible main/onboarding window, so menu-bar opening and
activation routes share the same admission path. A nonisolated Dock/Finder reopen callback
hops to the main actor and reopens unfinished setup; existing minimized windows are restored. While incomplete, even a Settings
route opens onboarding. A subscription to the existing completion flag replaces visible
onboarding with the normal shell after Finish. It does not subscribe to language changes.
Closing still drops the view graph, resets navigation and returns to menu-bar operation;
closing never changes completion, and reopening constructs onboarding again. The observer
is released on close, and completion cannot reopen a closed window by itself. Window replacement
keeps the existing activation role without an intermediate demotion. No quit work was added.

Tests added in `OnboardingWindowTests.swift` (not executed):

- `windowSelectionPreservesExistingGating`: pure window policy over fresh/completed/existing-root
  cases, including a completed setup with a missing root.
- `dedicatedWindowHasFixedBoardGeometry`: real window's title/close/resizable masks, actual
  640 × 560 content, equal minimum/maximum, hidden title, transparent title bar and no toolbar.
- `incompleteOnboardingReopensAfterClose`: real local controller disposes its closed window,
  keeps the flag incomplete and opens a new visible fixed-size onboarding window.
- `finishFlagTransitionsToMainWindow`: changing the same flag written by Finish automatically
  closes onboarding and opens the resizable normal shell. The test-only setter avoids writing
  production completion defaults. The existing `optionalSignInAndCompletionDispatch` separately
  proves the visible Finish button's dispatch; existing identity tests prove the language policy.

Lifecycle fixtures use disconnected synthetic controllers and disable frame persistence; no
test changes AppLanguage.current. New tests are Swift-package-discovered; no new window app
source was added. The new menu app source is registered in all four pbxproj locations.

Orchestrator checks still needed: compile and execute focused/hosted tests, review, native
traffic-light placement and aura in all four boards, live language switches on steps 2/3,
Finish into the main window, close/reopen from menu bar and Dock/app activation, and normal
menu-bar operation while onboarding is visible or closed. Native traffic-light positions
remain system-controlled. No runtime, fidelity or passing-test result is claimed. No build,
test, screenshot capture, commit or push was performed. GitHub API access failed, so shared
GitHub coordination was not updated; all changes remain uncommitted here.
