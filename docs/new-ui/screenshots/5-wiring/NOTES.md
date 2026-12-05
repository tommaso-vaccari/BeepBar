# Wave 5 Materials wiring — #348

Level 1, app-only, local edits on `feature/new-ui-sync-wiring`. Started from
`5a97c9cd07bd7aa5f038425a11d16c1812cea73d` (brief-only commit on the supplied
`3adca38` integration base). No commits, pushes, builds, tests, app launches,
CHANGELOG edits or Core edits were performed. No screenshots were captured.

Coordination read: #348 discussion, #340 discussion, #362 description, comments
and reviews. Ownership remains with the existing assignees. #362 owns Core;
this slice uses its APIs. At inspection, remote #362 was open at
`1bfee89ada5e7aea6c316e9ec0d43425471caa2a`; remote dev was
`7435f281796fbe36c16711c29f6121a9c2d582a7`. This checkout was intentionally
not updated: the orchestrator owns integration and validation.

## Implementation

- `CourseMaterialsActions.swift`: an actor owns the root/account's single
  `LocalFileActions`, creates FileStore away from the main actor, and shares the
  controller's existing operation gate with sync. It lists only the requested
  course using no-follow FileStore enumeration, baselines and excludedItems.
  No contents are hashed for the listing. Typed Core errors are retained until
  rendering, so errorDescription is resolved again after a language switch;
  unknown failures use BilingualText. Rename decisions guard both the field and
  the dispatch boundary, including explicit extension confirmation.
- `WeBeepAuthenticationController.swift`: publishes snapshots and scopes workers,
  undo history and closures to an identity epoch. Root URL/id, database, validated
  account, login and sign-out changes invalidate old work. Cancellation reaches
  workers; publication checks epoch/read generation and caller cancellation.
  Exclusion cleanup waits behind atomic work on the same gate; subsequent
  repositories and both sync entry paths await cleanup. Replacement credentials
  are saved only after cleanup succeeds, so a failed account transition cannot
  lose its barrier at restart while keeping the new credential. A same-account
  token renewal keeps exclusions/Undo; retiring the token's course-list cache is
  separate from retiring the account. The next launch can retry failed cleanup.
  Sync ending refreshes a known page only after the existing isTerminating guard;
  draining a sync during quit starts no new listing work. Accepted reconciliation
  also publishes excludedUpdates. Undo history is memory only. Excluded rows
  retain and show whether the trashed copy contains the user's edits.
  A private, versioned `materials-accepted-account-v1.json` record next to the
  database remembers the accepted site/user id across restart (no credential or
  course data). It is bounded to 2 KiB on read and written off-main with Core's
  existing PrivateFile atomic replacement. Missing/invalid ownership is unknown:
  exclusion cleanup must succeed before accepting it; an unchanged owner writes
  nothing. Test/preview controllers always use isolated storage. This lets a
  same-account expired-token renewal preserve exclusions even without siteInfo.
- `CourseMaterialsModel.swift` and `CourseMaterialsScreen.swift`: live-only
  action policy, captured identities, inline rename/Return, extension prompt,
  Move to, Trash, floating Undo toast/Command-Z, Excluded/Download again and
  update notices. Page/course/filter/listing invalidation cancels pending page
  work. The initial folder view remains useful while the first listing loads.
  Preview fixtures retain their read-only behavior. Live hover targets wrap the
  existing shared board component, whose placeholders cannot be edited in this
  slice. No new app files were added, so Xcode registration is unchanged.

## Added proving tests (not executed)

`Tests/BeepbarAppTests/CourseMaterialsWiringTests.swift` uses a temporary SQLite
root, synthetic file and a synthetic locating Trash injected into FileStore;
it never calls the system Trash or changes AppLanguage.current.

| Test | Behavior guarded |
| --- | --- |
| `renameDecision` | Invalid names precede confirmation; suffix change/removal requires confirmation; case-only suffix does not |
| `extensionChangeNeedsConfirmationAtDispatch` | Unconfirmed extension change leaves bytes/path unchanged; confirmed request reaches Core |
| `trashUndoAndRefresh` | Trash excludes; actual Core Trash record restores edited bytes and baseline; both actions refresh the list |
| `downloadAgainRefreshesExcludedList` | Removes exclusion and obsolete Trash Undo immediately; no immediate download or Trash restoration |
| `accountAndSignOutForgetExclusions` | Both actual account observer and sign-out clear records/list and remove persisted exclusion rows |
| `staleActionRejected` | A completed rename held before publication cannot publish Undo/list/errors after root or account change |
| `cancelledPageRejectsCompletedAction` | Page cancellation rejects an already completed action's publication |
| `staleReadRejected` | A completed read held before publication cannot repopulate a retired root |
| `actionWaitsForSyncGate` | Controller's sync lease blocks rename and leaves disk unchanged until released |
| `failuresRemainLocalizableAndDoNotMutate` | Invalid input cannot mutate; typed Core errors remain resolvable through tr; generic errors retain bilingual text |
| `replacedRowIsNotRenamed` | Captured file identity is forwarded; a new occupant at the old path is protected |
| `occupiedNamePreservesBothFiles` | Core nameTaken is shown and neither source nor destination is overwritten |
| `cancelledGateWaitDoesNotRename` | Page cancellation stops a gate wait before it can mutate |
| `sameAccountReauthenticationKeepsExclusionsAndUndo` | Token renewal/course-cache retirement preserve the same account's choices and Undo |
| `cleanupFailureCannotPersistReplacementAccount` | Failed cleanup leaves the old durable credential; reconstructed controller can retry before saving the replacement |
| `syncWaitsForAccountCleanup` | Both real manual/automatic sync entry paths stay pending behind account cleanup under a held gate |
| `successfulRefreshClearsReadFailure` | A recovered read clears its old problem without erasing action errors |
| `reconstructedSameAccountRenewalKeepsExclusions` | Same-account renewal after reconstruction with no siteInfo preserves persisted exclusions |
| `durableAcceptedOwnerIsSiteScoped` | Matching numeric user ids from different sites cannot share exclusion ownership |
| `moveAndUndo` | Full root-relative destination and original placement are used and refreshed |
| `syncRefreshesExcludedNoticeAndListing` | Sync publishes excludedUpdates and refreshes the excluded row's revision/date |

Tests were written but not run, so no failure-before-fix, passing result or
mutation result is claimed. Independent source review found four P1s (same-account
reauth retirement, sync/cleanup ordering, excluded edits visibility, and credential
persistence before cleanup) and one P2 (read failure not cleared). Fixes and
regressions were added. Fix review accepted the gate/edits/credential/read-error
changes and required durable ownership for same-account renewal after restart;
the same reviewer checked that fix and its reconstruction/site tests by inspection.
All original P1 findings are closed, with no additional P0/P1 in the fixes. The
independent source review is closed; this does not establish passing tests or builds. Focused
tests, mutation checks, Release verification, screenshots and manual
interaction/language-switch checks remain for the orchestrator. Full delivery gate remains at the authorized push
on its exact final commit, per repository workflow.

## Core requests / integration limits for #362

1. `LocalFileEntry` has identity and size but no modification date. Live rows
   display `—` rather than inventing a date. Request a no-follow metadata date
   if the board's date sort is required for live rows. Also request a safe
   cached edited/new state if those badges are needed without hashing files
   during every page refresh. Tracked rows currently show the neutral state.
2. Cancellation is forwarded by the app. Core's `withLeaseWhenFree` checks it
   while sleeping, but not after acquiring an immediately free lease.
   `undoTrashWithinLease` and `downloadAgainWithinLease` do not explicitly check
   at entry. Please check cancellation at the lease boundary before starting
   interruptible work; the app must not replace Core's atomicity rules. This is
   a source finding, not an exercised race. No Core workaround was added.
3. FileStore's bounded enumeration returns at most 50,000 entries without a
   truncation indicator; a complete listing above that size needs a public
   bounded/paged listing or truncation signal. No unbounded app scan was added.

Standalone “Exclude” has no separate Core action in this contract and remains
unavailable; its live tooltip directs users to Move to Trash. Restore after a
restart is through Finder or Download again; live Undo uses only in-memory
records. Download again delegates put-back recognition/restoreExcluded to Core,
without an ungated direct database mutation.

The excluded-update notice implemented here is the Materials page notice.
System notification delivery/routing to a course's Excluded section belongs to
the broader UI notification integration; the current notification destination
API has no course/Excluded target and is outside this slice's allowed files.
No change to the IT/EN behavior contract is proposed; these remaining integration
items must not be presented as complete wave-5 delivery.

Next step: orchestrator inspects this uncommitted diff, reconciles #362's latest
Core tip, runs focused tests and level-1 verification/review, then captures live
light/dark interactions. No PR exists for these local edits.
