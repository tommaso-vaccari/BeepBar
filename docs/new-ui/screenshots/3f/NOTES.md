# Slice 3f — Novità / Da risolvere (#343)

Level 2. Branch `feature/new-ui-news`; base `5247473093191e1b3fcdb840a667589f07bfcb17`
(the brief commit on wave-3 base `d54b7b4`). Dependencies #336/#337 are in this checkout.
Only presentation, new components/tests, and Xcode registration changed. ActivityPage and all
controllers/resolvers are untouched. The only ActivityPage edit extracts its unchanged pure
`MovedSyncItem.explanation` helper into NewsModel so both pages share it. No builds, tests, harness, screenshots, app launches,
account access, commits or git writes were performed, per the sandbox brief.
GitHub issue inspection was attempted but api.github.com is unreachable; live issue state and
shared handoff update remain for the orchestrator.

## Side-by-side screenshot checklist

Use the existing isolated harness with `--ui-preview --shell-preview --page=news` and
`--gallery-scheme=dark` for AppNewsDark. New AppNews/AppNewsDark previews use the same content.
Sample actions are inert (including opening, Finder, refresh and resolution). Never run the
normal app or a Release app to capture these boards.

- [ ] Outer content: `.content` insets top 8, right 16, bottom 16, left 8 pt; 12 pt vertical gap.
- [ ] Segment: ComponentSegment default content width; Tutte / Lezioni 3 / File 6 /
      Da risolvere 3. All / Lessons / Files / To resolve in English. Existing filters remain in
      the page-actions menu, labelled Last sync; they do not filter the pending choices.
- [ ] Last-sync note: sample 10:42. Live date/time is the existing completion date, not a
      fabricated per-file arrival timestamp. No timer is installed.
- [ ] Pending cards first: `.rc` radius 14, padding 14, gap 10; `.rcards` gap 12.
      At the board width three columns; adaptive 240 pt minimum wraps narrower windows so choices
      stay usable. Pending entries remain virtualized and reachable by scrolling.
- [ ] Homework 3.ipynb, NAML / I tuoi file; Exam rules 2025.pdf, NAML / Esami;
      Lecture 08 - Stencils.pdf, AMSC / Slide, destination Archivio.
- [ ] Choice buttons: `.opt` 8×12 padding, radius 10, gap 1; first graphite, second neutral;
      actual existing callbacks for keepLocal/useRemote, keep/trash and moveMine/leaveHere.
      Reuploaded files additionally retain replaceNewCopy/keepBoth/trash, not shown on this board.
      Choices lock globally during resolution, with a spinner on the resolving card.
- [ ] Choice copy intentionally describes actual behavior: “The copy on your Mac stays as it is” /
      “Replaces the local copy”, rather than claiming the incoming version was not downloaded
      or the old local version goes to Trash. These two board subtitles do not describe the
      current conflict resolver. Other remote-action explanations preserve today's safeguards,
      destination path and download prerequisite. No unavailable board choice was found.
- [ ] Pending Finder action: card context menu. Standing protection note and refused/failed-choice
      feedback remain visible in production. Empty to-resolve routes show “Nothing to resolve.”
- [ ] Surface: ComponentSurface `.pane` radius 14; `.scroll` horizontal/bottom inset 8, top 4.
      Groups use ComponentGroupHeader: Oggi 4, Ieri 6, 12 pt group title / 11 pt count.
- [ ] Rows: ComponentRow `.row` height 40, radius 8, gap 10, horizontal inset 8.
      File glyph 22×26; course chip min-width 50, height 18, radius 5, font 10.5.
      Sample hues match Home: NAML 1 violet, AMSC 0 blue, PC 8 lagoon, NMPDE 2 magenta.
- [ ] Oggi source order: Lecture 24 (09:58), Problem set 9 (10:41), Lab 08 (09:30),
      Lecture 16 (08:12). Stable source order within a day, newest day first.
- [ ] Ieri source order: lesson 24, kept Lecture 15, Lab 07, updated Exam 2025-06-16,
      lesson 20, lesson 16. REC glyph uses the course colour, 6 pt corner radius.
- [ ] Badges: Nuovo blue / Aggiornato neutral / Tua copia tenuta neutral; failures amber.
      Time 12 pt, tabular. Live failures, course failures and moved files remain listed.
- [ ] Open action, double click, Return and context menu use the existing safe Activity opening
      path; Finder fallback for non-documents and missing/unreadable errors remain intact.
      Single click selects, arrows move selection without opening; File menu shortcuts use it.
- [ ] Show in course uses the existing course route. Refresh retains already-known content while
      the existing pending refresh runs. Home and resolution routes land on News.
- [ ] Light and dark paints come from existing components / BeepbarStyle tokens.

## Intentional visual differences / limits

- Retain the old SyncSummaryLabel inside the materials surface, protection note, refresh control,
  file problems and filters: these are existing features omitted from the board.
- Actions remain visible (rather than hover-only) for discoverability and keyboard access.
- Pending card course dot is absent in the existing ComponentResolutionCard; the directory
  remains visible. Live directories use real stored paths rather than invented module metadata.
- Live materials have only the last sync's completion date and course folder; the board's
  separate per-file times and yesterday history exist only in the synthetic sample. No new
  persistence was added. Existing loaded new recordings are included without requesting listings;
  their dates are their known recording dates.
- The synthetic conflict card has inert presentation actions because ConflictRecord has no public
  initializer. Actual production cards and all action-mapping tests use complete original records.
- The shell's subtitle/sidebar counts are owned by wave 2; they still use its shell sample rather
  than this page's distinct board fixture. No shell file was changed.
- No screenshot comparison or execution verification has been performed here.

## Verification handoff

Suggested focused command (orchestrator only):

`swift test --filter 'NewsModelTests|ComponentCSSParityTests'`

Tests cover full Activity-row/filter parity; day grouping/order; badge counts; empty states;
original record/action dispatch; independent visible label→action mappings; actual rendered
button dispatch; bounded keyboard selection; Home/news and repeated resolution routes; CSS
layout/glyph metrics. Pure route tests cover the router contract, not the parallel Home slice's
actual button closure. Independent review requested per AGENTS.md; results recorded below after
fixes. Full gate remains at the authorized push, on the orchestrator's final commit.

Independent senior source review completed: no P0/P1 remains in the reviewed mapping, visible
choice labels, cached projections, Xcode registration, localization, CSS layout and helper
extraction. No execution result is implied. A final static layout check additionally caught and
fixed an uncapped adaptive grid reserving a fourth empty column at board width; the added
`pendingGridCapsAtThreeAndWrapsNarrowWindows` test covers the cap and narrow layouts.

The same reviewer checked the final grid-cap fix and Open/Finder labels alone: passed, no new P0/P1.
