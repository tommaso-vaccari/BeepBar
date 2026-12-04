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
authorized items 3 and 4 only. Items 1 and 2 remain untouched for the owner to decide.
This slice is not ready to mark #346 complete.

1. **Production English fallback:** `OnboardingModel.initialLanguage(stored:)` implements
   and tests nil → English, stored `it` → Italian. It has no production caller yet.
   The controller eagerly persists its resolved language before the view appears, so
   the view cannot recover whether a language was previously stored. Required integration:
   in `WeBeepAuthenticationController.resolveLanguage`, retain the valid stored-language
   early return; replace only the onboarding fallback with
   `needsOnboarding ? OnboardingModel.initialLanguage(stored: stored) : .italian`.
   Keep the existing-install Italian fallback and update the affected launch-language tests.
2. **Custom Moodle URL:** current Core supports only Polimi and seven Padova sites.
   There is no custom URL controller flow or URL-validation API to bind. The requested
   “Un altro ateneo con Moodle” title currently reaches the Padova flow, with truthful
   “Università di Padova · scegli la tua area Moodle” subtitle instead of promising
   URL input. `validatedSite(id:)` rejects unknown site IDs, not arbitrary Moodle URLs.
   Confirm this mapping or supply/authorize the missing feature separately.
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
  changing `AppLanguage.current` (production integration remains open above).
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
rechecked by the same reviewer. Only owner decisions 1 and 2 remain open above; integrations 3 and 4 are implemented.
The follow-up has not been built, tested, or independently reviewed; the review is not closed. No runtime or screenshot fidelity result is claimed. Full gate remains the orchestrator's
pre-push responsibility on the eventual final commit.
