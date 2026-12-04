# Brief — wave 1 · `BeepbarStyle` tokens, components and course colour

- **Issue:** #336 (epic #335). **Level:** 2. **Depends on:** nothing.
- **Base:** `feature/new-ui` @ `45264b6` (contains `dev` @ `2f56c86`).
- **Branch / worktree:** `feature/new-ui-wave1-style`, its own worktree from `feature/new-ui`. Commit locally; **do not push**.
- **PR (opened later by the orchestrator):** into `feature/new-ui`.

## Read first (only these)

1. `AGENTS.md` — hard rules, comments, tests, "Code structure and green checks".
2. `docs/new-ui/README.md` (rules) and `docs/new-ui/spec.md` §2 (tokens), §6 (copy glossary), §7 (constraints).
3. `docs/new-ui-plan.md` §5 "Wave 1".
4. Design sources, **only these parts**:
   - `docs/new-ui/design/app.css`: the `.mac` and `.mac.dark` custom properties, and the component classes listed below.
   - `docs/new-ui/design/CoursePalette.dc.html` (palette, A/B variants, assignment order).
   - `docs/new-ui/design/MenuHistogram.dc.html` (progress thresholds and bar states).
   - In `docs/new-ui/design/Prototipo.dc.html`, search by name only: the course colour data on the sample courses (NAML, AMSC, PC, NMPDE, QP), the status-word helper for progress, the undo banner markup/copy. Do not read the whole file.
   - Board images for visual comparison: `docs/new-ui/design/boards/AppHome.webp`, `AppHomeDark.webp`, `AppCourse.webp`, `AppCourseDark.webp` (components appear there; you do not implement those pages).
5. Existing code you extend, not duplicate: `Sources/BeepbarApp/DesignSystem.swift` (already has an `enum BeepbarStyle`, `CardBackground`, `SymbolTile`, `NoticeBanner`), `GlassChrome` in `Sources/BeepbarApp/ShellSidebar.swift` (Liquid Glass with fallback), `Sources/BeepbarApp/RecordingsStudyState.swift` (how per-account study choices are stored), `Sources/BeepbarApp/UIPerformanceHarness.swift` and the `--ui-preview` entry (isolated fixture; never touches real stores).

## Scope

1. **Tokens** in `BeepbarStyle`: every semantic colour of spec §2 with light/dark variants (`label/sec/ter`, `hair`, `fill/fill-2`, `sel/sel-strong`, `accent/on-accent`, `focus`, `new*`, `ok*`, `warn*`, `bad*`, `win`, `surface/surface-2/field`), type scale (11/12/13/15/17/22, plus 10, 10.5, 26), radii, 4 pt grid, motion (closest SwiftUI springs, mapping documented in `///`). Values exactly as `app.css`. No literal colours in views afterwards.
2. **Materials:** glass / glass-menu / scrim. `glassEffect` under `#available(macOS 26, *)`, closest system material on 14–15. Reuse or generalise `GlassChrome`; do not create a second parallel mechanism.
3. **Course palette:** 10 hues (spec §2 table), A for light, B for dark; assignment in order; pure `nonisolated static` functions for assignment (given existing assignments → next colour, wrap-around, stable for an existing course).
4. **Course colour preference:** persisted per course, **scoped to account and site** (follow how `RecordingsStudyState` scopes per account). Missing/unknown stored values fall back to the deterministic assignment. A compatibility test proves that a user with no stored preference (upgrading from today, or skipping releases) gets stable colours, and that an unknown stored value (from a future version) does not crash or reset others. Logout/account change must not show another account's colours.
5. **Progress status:** pure function from (to watch, total) → «Quasi in pari» ≤ 20% left, «Un po' indietro» 21–50%, «Indietro» > 50%; boundary tests at 20/21/50/51 % and total = 0. Strings via `tr()` with the spec §6 English.
6. **Components** (SwiftUI, in new files or `DesignSystem.swift`): `StatusDot` + word; `CourseTile` (list and grid variants); `ProgressHistogram` and `ProgressPie` (half bar = started, blue outline = new); lesson row and file row (structure only, fed by plain values, no controller access); toolbar button; sheet base; `UndoBanner`. Match the corresponding `app.css` classes (`.row`, `.chk`, `.cab`, `.prog`, …) in size, radius, colour.
7. **Gallery:** a light and dark preview gallery of every component and the palette, reachable through the existing isolated `--ui-preview` path (no real account, no real stores, no network). Same sample data as the prototype.

**Out of scope:** any page, sidebar, toolbar layout, menus, menu bar panel, sync/Core changes, replacing existing pages' look (later waves adopt the components).

## Files

- New Swift files are allowed under `Sources/BeepbarApp/` (for example `BeepbarStyle.swift`, `CoursePalette.swift`, `Components/…`). **Every new app file must be registered by hand in `Beepbar.xcodeproj/project.pbxproj`** (app target) — the Release build is the check. Tests go in `Tests/BeepbarAppTests/`.
- Edit existing files only where needed (`DesignSystem.swift`, `ShellSidebar.swift` for `GlassChrome`, the harness entry). No Core changes.

## Tests that must prove the behaviour

Swift Testing, each test says what it proves and which failure it guards against; each must fail if the behaviour is removed:
- palette assignment order, wrap-around after 10, stability for existing courses, A/B variant per appearance;
- colour preference: round-trip, account/site isolation, missing value fallback, unknown future value, account change;
- progress thresholds at the boundaries and with total = 0;
- token sanity: light and dark values differ where the spec says they do (pick a few, do not mirror the implementation).
Show a mutation check for the palette assignment and the thresholds with `scripts/mutate.sh` (or a temporary commit / `git apply -R`), never bare `git stash`.

## Completion criteria

- Everything in Scope; `swift test` green; `xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO` green.
- Gallery screenshots, light and dark, saved under `docs/new-ui/screenshots/wave1/` (taken from the isolated harness only), plus a short note of any intentional deviation from `app.css` with reason.
- `///` comments on role and invariants; the motion mapping and the macOS 14–15 fallback explained.

## Fixed rules

- Do not push. No `Co-Authored-By` or any attribution trailer. Branch names never contain `claude` or `codex`.
- Every user-facing string through `tr("italiano", "English")`; Italian copied word for word from the prototype. Never change `AppLanguage.current` in tests.
- AppKit hard rules from `AGENTS.md` apply unchanged (you should not need to touch the menu bar).
- Never launch or install a locally built Release app; use the isolated harness only. No real WeBeep data or account.
- Keep your context small: read files with line ranges.

## Report (≤ 200 words)

Branch and final SHA, files added/changed, tests added and their results (`swift test`, Release build), mutation results, screenshots path, deviations from the mockup, open questions.
