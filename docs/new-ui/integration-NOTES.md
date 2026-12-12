# Wave 3 integration: outdated hosted tests (#335)

Branch `feature/new-ui-integration`, starting HEAD
`50e67d898c9c3372d3165558fe0c4a7551c7f563`. Level 3: tests and this document only.
Local `origin/dev` reference: `7435f281796fbe36c16711c29f6121a9c2d582a7`;
not fetched or asserted current. Checkout was initially clean. No commit, push, build,
test execution, app launch, or change to `AppLanguage.current` was performed.
GitHub issue inspection failed because api.github.com was unreachable. Context comes from
current source, the checked-in briefs and slice screenshot NOTES for #338/#339/#342/#343.
Live issue discussions/status could not be verified; no ownership or external handoff was posted.

## ShellGeometryTests

These tests navigated to `.watchlist` after selecting a course on the old Recordings controller.
That no longer opens a course: the shell's `.course(id)` route owns it. Changes use the actual
new page rather than restoring old destination-dependent navigation.

- `courseTableKeepsItsRowsAndColumnsAtTheMinimumWidth`: guarded row height, readable title,
  column fit and full-window split geometry. Rewritten as `courseLessonRowsFitAtBothWindowSizes`:
  the rendered course row has the new exact 40 pt height, stays within the detail pane and
  below the toolbar, and the split fills the window at default and minimum sizes. Five-column
  layout, 32 pt table rows and a 220 pt Title column were intentionally replaced by the two-pane
  course and 40 pt lesson rows (#339; `CourseLessonsScreen`, `CourseLessonRow`).
- `courseTableUsesTheBoardWidthsAtTheDefaultSize`: retired. Its specific fixed Type/Date/Length/
  Progress column widths and seven-to-five-column transition no longer exist by design (#339).
  Responsive row containment is covered by the successor above, not relaxed column assertions.
- `watchlistTableUsesTheSameRowsWithACourseColumn`: rewritten as
  `watchlistKeepsTheLessonAndCourseAtBothWindowSizes`. A saved lesson and its originating course
  chip remain in the detail at default/minimum size, with the shared search. The old Course
  column, seven/five-column transition and 32 pt rows are retired intentionally: #342 replaces
  the table with grouped lesson rows and course chips (`WatchlistPane`, `LessonRow`).
- `searchWithoutResultsShowsTheEmptyState`: rewritten against the real course page (#339).
  Requires real lessons before typing, an explicit “Nessun risultato” afterward, absence of the
  lesson, and its restoration after clearing. Merely finding no NSTableView is no longer proof.
- `bannerSitsAboveTheTableWithoutBreakingTheChrome`: rewritten as
  `bannerSitsAboveLessonsWithoutBreakingTheChrome` (#339). The refused synthetic playback must
  render its actual error, move the same lesson down by a positive amount no greater than
  60 pt, and leave the banner and lesson visible below the toolbar.
- `courseHasWindowTitleAndLiveSubtitle`: rewritten as `courseHasWindowTitleAndLiveCoverCounts`.
  The title uses the course abbreviation, and still identifies the course. #339 intentionally uses its full name as subtitle;
  done/total progress now lives in the cover. The test requires 0/1000 rendered, commits a
  completion through the controller, then requires 1/1000 rendered and the old count absent.
  The old academic-year/duration subtitle and absence of an in-page cover are retired (#339).

Also corrected `navigationKeepsContentBelowTitlebarAndSearchInsideWindow` and
`toolbarKeepsEveryControlAtTheMinimum` to use the course route and abbreviation title.
Their chrome containment assertions remain. The toolbar test now pins the exact agreed search
widths (120 pt for a compact course, 200 pt elsewhere), rather than the obsolete ≥150 pt floor:
`BeepbarStyle.CourseLayout` documents this explicit 4 December #339 decision. This is a new exact
layout assertion, not a smaller arbitrary lower bound. Exact old column assertions were removed because the columns were
removed, not because the new layout happened to fail them.

## PagesSnapshotTests (#343)

- `choicesInsertedWhileActivityIsOpenStayBelowToolbar`: rewritten to find the two real conflict
  choice buttons after insertion, check their visible geometry, and retain the known summary
  file. The “Da risolvere” heading and NSTableView identity check were intentionally retired:
  pending choices are now cards, without that heading, per the slice notes.
- `tablesFitTheMinimumWindow`: rewritten as `pagesFitTheMinimumWindow`. Checks the surviving
  course-management table on `.unsynced` (#338), plus both real News conflict actions at the
  minimum width. News intentionally has rows/cards instead of table columns (#343).
- `activityFilterSegmentsKeepTheirLabels`: rewritten as
  `activityFilterMenuKeepsItsLabelsAndFiltersOnlyLastSync`. The four original last-sync filters
  now live in a menu, not the new All/Lessons/Files/Resolve segment. The test invokes the real
  menu actions, requires the added file under All/New and its absence under Updated/Problems,
  retains pending choices throughout, and switches back to All to prove restoration.
- `reopeningResolutionScrollsAndKeepsLastSync`: rewritten for the scroll view and pending cards.
  Requires a scroll away from the top, then two resolution requests returning to the first card,
  all 24 reloaded choices, consumed requests and an unchanged saved summary. Returning to File
  must show the saved file again. The old test preserved summary **data**, not simultaneous
  visibility of the old last-sync table: #343's dedicated Resolve tab is intentional.

Removed an impossible `toggle != nil` readiness wait from the existing News lifecycle test:
#337 deliberately removed that toolbar toggle. It now waits for the shared search.
The opt-in legacy `renderPages` screenshot exporter still uses the old native filter/table
shape; it is outside these four failing tests and was not executed or modernized here.

## SearchFieldFocusTests / toolbar search

- `clickingASwitchLetsGoOfTheFieldAndStillToggles`: rewritten on `.unsynced`, where #338 moved
  the course switches. Locates the on switch (course 1), uses that same control for the focus
  click and its action, and requires the enabled-course set to become empty. The action remains
  separate from the invisible-window synthetic click, matching the original test's limitation.
- `theWatchlistRegistersAToolbarSearch`: retains field registration, absence of duplicate page
  search, focus and query assertions. Waits for the actual field editor before inserting text,
  and requires the editor instead of optional-chaining an insertion that might never happen.
- `escapeClearsTheQueryThenLetsGo`: retains text-clear, router-query-clear and one-Escape focus
  release assertions. Async conditions permit the main-actor callbacks to finish. The whole
  search-focus suite now joins `ProbeHostedUI`'s serialized scope: serializing a separate suite
  did not stop its awaited query checks overlapping other key-window tests. AppKit focus and
  DEBUG probes are process-global. This is a concrete concurrency hazard, not a measured claim
  that every historical flake had this cause.

## Handoff and limits

No confirmed lost product behavior was found in the inspected paths. No product file changed.
Source review and `git diff --check` only; no compilation, passing test result, mutation result
or independent review is claimed. In particular, actual AX publishing/frames and native menu
hosting must be verified by the orchestrator on macOS; conditions time out into assertions
rather than silently skipping missing controls. The uncommitted changes are the four test files
and this document. Next step: orchestrator reviews and runs the focused hosted suites when
execution is authorized. The full gate remains at an authorized push, on its final commit.

## Execution pass (hosted suites run on macOS)

The focused suites were built and run (`swift build --build-tests && swift test --skip-build
--filter 'ShellGeometryTests|PagesSnapshotTests|SearchFieldFocusTests|ShellSnapshotTests'`).
At `5e30de9` they failed deterministically with 13 issues. Causes and what each test proves now:

- **Shared AX helper (`MeasuredShell.element(containing:)`, `strings(of:)`).** SwiftUI `Text` is an
  `AccessibilityNode` that answers only the NSAccessibility protocol getters
  (`accessibilityValue()`), not the legacy `accessibilityAttributeValue(_:)` the helper read.
  Every static text was invisible to the tests, so «0 di 1000 fatte», «Nessun risultato», the
  Watchlist lesson title, the opening-failure banner and the first pending card were "missing"
  although rendered. The helper now reads label, value and title through KVC (a node may return
  an attributed string where Swift expects `String`; direct bridging traps) plus the legacy
  attributes. `PagesSnapshotTests.text(_:in:)` uses the same reader.
- `choicesInsertedWhileActivityIsOpenStayBelowToolbar`: entering News reloads pending choices
  from the (empty) fixture database (`activityScrollRequest` → `refreshConflicts`). The test
  injected choices before that reload finished, so the reload wiped them. It now counts the
  reload with `setBeforePendingChoicesForTesting` and injects only after it, while the page is
  open. Choice buttons publish «title, subtitle» as one AX label (`ComponentOption`), so
  `buttons(titled:)` matches the exact title or the title followed by «, ».
- `pagesFitTheMinimumWindow`: same reload race; the conflict is now stored in the fixture
  database with the fixture root, so News's own entry reload shows it, as in the app.
- `activityFilterMenuKeepsItsLabelsAndFiltersOnlyLastSync`: the filter is a SwiftUI `Menu`
  whose `NSMenu` exists only while open; no `NSPopUpButton`/`view.menu` carries it. The test
  presses the real AX menu button (titled «Ultima sincronizzazione · <filtro>»), captures the
  menu on `NSMenu.didBeginTrackingNotification`, ends tracking at once, checks the four labels
  and drives each item's own action. After each choice the button title must name the chosen
  filter, the added file must be visible only under Tutto/Nuovi, and pending choices stay.
  A second AX press does not reopen a SwiftUI menu in this never-key transparent window, so the
  menu is opened once and its items driven in turn.
- `reopeningResolutionScrollsAndKeepsLastSync`: besides the helper, the first card is the first
  choice *as reloaded* (database order: `detected_at DESC`, ties arbitrary), not the insertion
  order of the test's array. The test also requires the reloaded set to equal the stored one.
- `toolbarKeepsEveryControlAtTheMinimum`: the search width is measured on the toolbar item
  hosting the field (the glass capsule the board sizes): exactly 200 pt, 120 pt on a compact
  course. The borderless `NSSearchField` itself is 204/124 pt (2 pt alignment inset per side), so
  its own frame was the wrong element. The keyboard button is found by its help text
  («Scorciatoie da tastiera…», the item's tool tip) and must be visible in the window, after
  the search, instead of "whichever item is rightmost".
- `searchWithoutResultsShowsTheEmptyState`: sets the shared `router.searchQuery` (the field must
  show it), requires «Nessun risultato» and «Nessuna corrispondenza per “zzzz”», the lessons
  gone, then restored when cleared. Typing is covered elsewhere; synthetic keystrokes into a
  never-key hosted window were intermittently dropped.
- `bannerSitsAboveLessonsWithoutBreakingTheChrome`, `courseHasWindowTitleAndLiveCoverCounts`:
  unchanged assertions, now passing through the helper. The banner test also requires the
  matched element to be the labelled lesson row (an empty label would match anything).
- `clickingASwitchLetsGoOfTheFieldAndStillToggles` (flaky): when an earlier hosted test leaves
  a key window, the synthetic click reaches the switch and turns syncing off by itself; the
  unconditional `performClick` then turned it back on. It now presses only if the click did not
  already commit the change, and still requires syncing to end up off.

### Product findings (not fixed here; reported for a decision)

1. **Course page at the 960 pt minimum pushes the keyboard-shortcuts button into the toolbar
   overflow.** Items on a course page: back, forward, «Organizza» (94.5 pt), sync line, 120 pt
   search; the keyboard item has `isVisible == false` and no view in the window. This breaks the
   #337 guarantee the test documents (every shell toolbar control stays in the window at the
   minimum) and the `CourseLayout` intent. `toolbarKeepsEveryControlAtTheMinimum` keeps failing
   on that page by design until the product is fixed (e.g. a smaller compact layout or minimum).
2. **Watchlist rows do not expose their course to VoiceOver.** `CourseAbbreviationBadge` is
   `accessibilityHidden(true)` and `LessonRow` has no other course text, so the course chip the
   board shows is not in the AX tree; the old table's Course column was readable.
   `watchlistKeepsTheLessonAndCourseAtBothWindowSizes` keeps failing on that assertion by
   design until a decision (e.g. a row accessibility label including the course).

### Known flake outside the 13 failures

`WatchlistToolbarSearchTests.theWatchlistRegistersAToolbarSearch` fails intermittently (also at
`5e30de9`, 1 run in 4, before any change here): the field editor is first responder and its
delegate is the field, yet `insertText("lez")` leaves it empty; the window is not key. Not
changed in this pass.
