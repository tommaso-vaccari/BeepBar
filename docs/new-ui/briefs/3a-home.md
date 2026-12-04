# Brief — 3a · Home

- **Issue:** #338 (epic #335). **Level:** 2. **Depends on:** wave 2 (#337), wave 1b components (#336).
- **Base:** branch `feature/new-ui-home` at `686dd74`, which is wave 2 at `0f18b55` with the wave 1b components merged in. Worktree: `/Users/tommasozanatta/Developer/Beepbar/.claude/worktrees/new-ui-home`. Commit locally; **do not push**.

## Read first (only these, with line ranges)

1. `AGENTS.md`: hard rules (AppKit isolation, quit path, `tr()`, pbxproj, comments).
2. `docs/new-ui/README.md`; `docs/new-ui/spec.md` §3 (row 3a), §6 (copy) and §7 (constraints); `docs/new-ui/parity.md` (no feature of today may disappear); `docs/new-ui-plan.md` §4 item 8 (course image on tiles).
3. `docs/new-ui/components.md`: the component inventory. Build the page **only** from `Sources/BeepbarApp/Components/` and `BeepbarStyle` tokens. If something is missing, add it as a component with a CSS-parity assertion in `ComponentCSSParityTests.swift`. Never use a literal colour or size in the page.
4. Design:
   - boards `docs/new-ui/design/boards/AppHome.webp`, `AppHomeDark.webp` and `AppMarked.webp`;
   - `app.css` (`.home`, `.hcards`, `.pcard`, `.hist`, `.row`, `.chk`, `.cab`, `.donechip`, `.toast`/undo…);
   - in `Prototipo.dc.html`, search by name only for the Home markup, «Da guardare», «Nuovi materiali», «In aula», «Annulla». Never read the whole file.
5. Existing code: `HomeScreen.swift` (the wave 2 skeleton that hosts today's `HomePage`), `HomePage.swift`, `RecordingsController` / `RecordingsStudyState` (lessons, watch state, done marks), `ActivityPage` / the activity model (new files, files to resolve), `ShellSidebar.swift` (navigation targets).

## Scope

Implement the mockup Home in `HomeScreen.swift`: 40/60 split, light and dark.
- **«I tuoi corsi»:** a card per synced course with the course tile, the to-watch count and hours, «N nuova», the progress histogram with its status word, the file count, and the next lesson row with play/progress and «In aula». The tile keeps colour + abbreviation as the fallback; it exposes the existing optional image slot but does **not** fetch images (separate task).
- **«Da guardare»:** the most recent lessons, with course chip, title, date and duration, checkbox, and «Da link Webex». «Altre N nei corsi» and «Watchlist ›» go to the Watchlist.
- **«Nuovi materiali»:** the «N file da risolvere» row, which goes to Novità / Da risolvere; then the recent files with their «Nuovo» badges and times; «Tutte le novità ›» goes to Novità.
- **«In aula» (AppMarked):** marks the lesson as done with the existing study-state store, shows the undo banner with «Annulla», and ⌘Z undoes it. Use the same store and scope (account and site) as today; no new persisted format.
- **Data:** only from the existing controllers, with known content first: show cached data immediately and never leave the window empty while refreshing. No new network or disk work.
- **Today's Home features:** today's Home has a course table with sync toggles, folders, the cadence menu, sign-in and «Abbandona spostamento». Check `parity.md`. Each feature whose new home (course menu 3g, Settings 3h) has not landed yet must stay reachable, for example behind a clearly named control or the existing `PageActionBar`. List where each one is. **Do not remove any of today's features**; if you think one must go, stop and ask in your report.

## Tests (proving, Swift Testing)

Each test says what it proves and which failure it guards against:
- the card and list models built from fixtures: counts, hours, status word, ordering, the «Altre N» overflow, and an empty state with no courses or no lessons;
- «In aula» marks the lesson done, undo restores it, and the account/site scope is respected;
- the navigation targets of «Watchlist ›», «Tutte le novità ›» and the to-resolve row;
- no literal colours, by extending the parity test.

## Proof

Use the isolated harness only (`--ui-preview --shell-preview --page=home`, `BeepbarGlass`, Italian, light and dark, as in `docs/new-ui/screenshots/wave2/NOTES.md`) with the prototype sample data. Produce side-by-side board | app WebP images for AppHome, AppHomeDark and AppMarked in `docs/new-ui/screenshots/3a/`, plus a per-element checklist in `NOTES.md`. Add one `#Preview` per board, light and dark, in `#if DEBUG`. The page must be identical to the mockup. Every remaining difference needs a reason in NOTES.

## Verification (owner decision)

Only `swift test --filter` on your new and directly affected suites, plus one Release build at the end: `xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO SDKROOT=macosx`. No full suite, no gate, no mutation checks. If the base fails to build because of the wave 1b merge, fix that first in a separate commit.

## Fixed rules

- Do not push. No attribution trailers. Never bare `git stash`.
- Never launch or install a Release app; no real account or WeBeep data.
- Never change `AppLanguage.current` in tests. Do not touch `ShellSidebar.swift` colours: another agent is changing them now.

## Report (≤ 200 words)

Final SHA, files changed, where each of today's Home features now lives, tests and results, Release build, screenshots path, remaining differences, open questions.
