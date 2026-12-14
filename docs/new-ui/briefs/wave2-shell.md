# Brief — wave 2 · window shell, navigation, app menus, shortcuts, Settings scene

- **Issue:** #337 (epic #335). **Level:** 2 (structural: every wave 3 slice builds on it). **Depends on:** wave 1 (#336).
- **Base (stacked):** branch `feature/new-ui-wave2-shell` created from `feature/new-ui-wave1-style` @ `74659c7`, then merge local `feature/new-ui` (brief and plan commits) into it. Commit locally; **do not push**.
- **PR (opened later by the orchestrator):** into `feature/new-ui`, after wave 1.

## Read first (only these)

1. `AGENTS.md` — especially the AppKit hard rules, quit rules, `tr()`, pbxproj registration, comments.
2. `docs/new-ui/README.md`, `docs/new-ui/spec.md` §3 (screens and sync states), §4 (app menus), §5 (shortcuts), §6 (copy), §7 (constraints); `docs/new-ui/parity.md` (no feature of today may disappear).
3. `docs/new-ui-plan.md` §2 (current state), §5 "Wave 2" and the wave 3 slice table.
4. Wave 1 components you must reuse: `BeepbarStyleTokens.swift`, `StyleComponents.swift`, `CoursePalette.swift`, `CourseColorStore.swift`, `ProgressStatus.swift`, `GlassChrome` in `ShellSidebar.swift`.
5. Design: in `docs/new-ui/design/Prototipo.dc.html` search by name only: the sidebar markup, the toolbar markup, `menuDefs`, `keyGroups`, the sync state table (`// stato della sincronizzazione`), the search field behaviour. In `app.css` the sidebar, toolbar, menu and sheet classes. Board images: `AppHome(Dark).webp` (sidebar + toolbar), `AppMenuLesson`, `AppMenuView`, `AppMenuFile`, `AppShortcuts(Dark)`, `AppMap.dc.html` (where each feature lives). Do not read the whole prototype.
6. Existing code you replace or adapt: `BeepbarShellView.swift`, `ShellSidebar.swift`, `ShellNavigation.swift` (`ShellPage`), `BeepbarApp.swift` (scenes, commands), `SettingsPage.swift` (moves into its own scene unchanged in content).

## Scope

1. **Sidebar** as in the mockup: Home, Watchlist, Novità, the course list (course colour from wave 1, «Non sincronizzati» group), sidebar footer with the sync state. Liquid Glass on 26, fallback on 14–15.
2. **`ShellPage`**: `home`, `watchlist`, `news`, `course(id)`, `unsynced` (+ whatever today's pages need until wave 3 replaces them). Back navigation ⌘[. Selection restored on reopen as today.
3. **Toolbar** with the sync state (title/line/action per state from the prototype table) and the ⌘F search field. ⌘F focuses search; in this wave search filters courses by name. Expose a clear hook (a search scope / query in the shell model) that 3b/3c will use to add lessons and files results.
4. **Sync state mapping:** a pure `nonisolated static` function from the app's existing sync/auth state to the 11 mockup states (`ok`, `syncing`, `pending`, `polimi`, `webeep`, `offline`, `saver`, `incomplete`, `nofolder`, `norec`, `caughtup`), tested. Wave 4 reuses it for the panel; menu bar text still goes through `MenuBarSnapshot` (do not change the status item in this wave).
5. **App menus** with SwiftUI `CommandMenu`/`CommandGroup`: BeepBar, Archivio, Modifica, Vista, Lezione, Finestra, Aiuto, items and shortcuts exactly as `menuDefs` (spec §4). Enabling conditions in pure tested functions (e.g. a `MenuCommandPolicy` given selection/page/sync state). Items whose action belongs to a wave 3 slice are present, correctly enabled/disabled, and route to a clearly named shell action that the slice will implement; anything that exists today (Sincronizza ora, Ferma, Apri la cartella, open/show file, Aggiungi lezione da link Webex, player controls) must keep working.
6. **Shortcuts:** ⌘1 Home, ⌘2 Watchlist, ⌘3 Novità, ⌘4+ courses (spec §5 change from today). ⌘/ opens the shortcuts sheet (`AppShortcuts`, light and dark) built from one shortcut table that the menus also use, so they cannot disagree.
7. **Settings** as a separate scene (⌘,), hosting today's `SettingsPage` content unchanged (the 5 tabs are slice 3h). Nothing of today's settings disappears.
8. **Page skeletons for wave 3:** create and register in `Beepbar.xcodeproj/project.pbxproj` (app target) one file per wave 3 page, so later parallel slices never edit the Xcode project: Home (3a), Course · Lessons (3b), Course · Materials (3c), Lecture/player page (3d), Watchlist (3e), Novità + Da risolvere (3f), Course menu + Organize sheet (3g), Settings tabs (3h), Onboarding (3i). Choose clear names and list them in the report. **No empty window:** each skeleton shows the known content of today until its slice lands (e.g. the Home skeleton hosts today's `HomePage`, Novità hosts `ActivityPage` + `PendingChoicesView`, Watchlist and course lessons host today's recordings views filtered as today). Every feature of today stays reachable (parity.md).
9. **Harness:** the isolated `--ui-preview` path shows the shell (sidebar, toolbar in a few sync states, the menus' content, the ⌘/ sheet) with the prototype's sample data (NAML, AMSC, PC, NMPDE, QP), light and dark; screenshots as WebP q92 (`cwebp -q 92 -m 6`) in `docs/new-ui/screenshots/wave2/` with a `NOTES.md` of deviations.

**Out of scope:** the content of the wave 3 pages, the menu bar panel and status item (wave 4), Core/sync changes (wave 5), fetching course images.

## Tests that must prove the behaviour

Swift Testing, each says what it proves and which failure it guards against, each fails if the behaviour is removed:
- sync state mapping for all 11 states and precedence when several conditions hold;
- menu enabling policy (selection, page, sync running/stopped);
- shortcut table: ⌘1–⌘3 and ⌘4+ mapping, no duplicate shortcuts, menus and ⌘/ sheet built from the same table;
- navigation: back stack, course(id) for a removed course falls back safely, restore on reopen;
- first launch after updating: stored selection from today's `ShellPage` values (e.g. the old activity/recordings pages) maps to a valid new page, no crash, no onboarding repeat.
Mutation check (temporary commit or `scripts/mutate.sh`, never bare `git stash`) on the state mapping and the menu policy.

## Verification (owner decision for this phase, 3 Dec 2026)

The full `swift test` and the full gate run once at the end of the wave set, not per slice. For this slice run: `swift test --filter` on your new and directly affected test suites, and the Release build `xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO` (it is the check of the pbxproj registration; `SDKROOT=macosx` if `build-ffmpeg.sh` fails on the SDK version).

## Fixed rules

- Do not push. No attribution trailers. Branch names never contain `claude` or `codex`.
- AppKit callbacks: `nonisolated`, snapshot only, `Task { @MainActor in … }`; never point a menu item at a `@MainActor` method or `NSApp`; never add work to the quit path (if you touch quit, run `scripts/quit-probe.sh`).
- All user-facing text through `tr("italiano", "English")`, Italian copied word for word from the prototype, English from the spec §6 glossary. Never change `AppLanguage.current` in tests.
- Never launch or install a locally built Release app; screenshots only from the isolated harness. No real account or WeBeep data.
- Keep your context small: read files with line ranges.

## Report (≤ 200 words)

Branch and final SHA, skeleton file names, files changed, tests added and results (focused tests, Release build), mutation results, screenshots path, deviations from the mockup, features of today that moved and where, open questions.
