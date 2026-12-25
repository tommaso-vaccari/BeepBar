# New macOS interface — analysis and plan

Status: **approved in principle (implementation identical to the mockup), 3 Dec 2026**. Base: `dev` @ `2f56c86` (3 Dec 2026). Integration branch: `feature/new-ui`. Epic: #335.

Issues: wave 1 #336 · wave 2 #337 · 3a #338 · 3b #339 · 3c #340 · 3d #341 · 3e #342 · 3f #343 · 3g #344 · 3h #345 · 3i #346 · wave 4 #347 · wave 5 #348 · wave 6 #349. Agent material: [`docs/new-ui/`](new-ui/README.md) (spec, parity, mockup source).
Design source: Claude Design canvas «BeepBar — Mac-native redesign» (75 boards, interactive prototype `Prototipo.dc.html`, shared stylesheet `app.css`).

This document is the shared source for agents (Claude and Codex): every task starts here and from its child issue, never from a chat. All agent-facing material (briefs, docs, issues, PRs, comments) is written in English; Italian appears only as quoted UI copy.

---

## 1. What the design says

**Visual system** (canvas note «appDecisions»)
- Layers as in macOS 26: background → translucent window → content on almost-opaque surfaces → Liquid Glass only on sidebar, toolbar, action bars, player, menus and panel.
- One colour, one meaning: course colour = identity; green/amber/red = status (always dot **+ word**); blue = new; graphite = action and selection.
- Course palette: 10 equidistant OKLCH hues (Blu `#426DD7`, Viola `#8756C7`, Magenta `#AF4498`, Lampone `#C33D57`, Arancio `#B75301`, Senape `#936E03`, Oliva `#697F01`, Smeraldo `#058B54`, Laguna `#0B8584`, Cielo `#0280A8`), each with a lighter variant for dark mode. Assigned in order, changeable from the context menu.
- Typography SF 11/12/13/15/17/22, 4 pt grid, text contrast ≥ 4.5:1.
- «Tocco» logo (graduation cap) for app and menu bar; monochrome menu bar icon: dot = needs you, ring = syncing, dimmed = offline/paused.

**Screens** (all light + dark)

| Area | Boards | Content |
|---|---|---|
| Window · sidebar | all App* | Home, Watchlist, Novità, Courses (with colour), Not synced; footer with name, sync status, gear |
| Home | AppHome(Dark), AppMarked | 40% course tiles (same as the panel), 60% «Da guardare» + «Nuovi materiali»; «In aula» with Undo |
| Course | AppCourse*, AppQuickLook* | Lessons + Materials (built-in Finder: Name, Modified, Size), ⌘-click selection, «Segna come fatte», inline rename, context menu, Trash with Undo, Excluded «Scarica di nuovo», floating Quick Look |
| Organize folders | AppSheetOrganize, AppOrganize2–4, AppCourseOrganized* | 4 steps: choose (module / week / as on WeBeep) → preview → move (in background) → done |
| Lecture and player | AppLecture*, AppPlayer | video, lecture materials, upcoming lectures, enhanced audio (Off / Leveled voice / Isolated voice), full screen with «Prossima» |
| Watchlist | AppWatchlist*, AppSheetAdd | list + «Aggiungi da link Webex» (⌘N) |
| Novità | AppNews* | what's new + «Da risolvere» (one card per file, recommended choice highlighted) |
| Courses | AppCourseMenu, AppUnsync | context menu: colour, stop syncing (with confirmation), rename folder |
| App menus | AppMenuFile/View/Lesson | Archivio, Modifica (Undo ⌘Z), Vista, Lezione, Aiuto |
| Shortcuts | AppShortcuts* | ⌘/ sheet |
| Settings | AppSettings* (5) | **separate window** (⌘,): General, Sync, Lessons, Account, Advanced |
| Onboarding | AppOnboarding1–3, Dark | university → folder → account (optional) |
| Menu bar panel | MenuPanel* (17) | one tile per course (3–5), list or grid, progress histogram/pie/hidden; states: syncing, choice pending, Polimi or WeBeep expired, offline, Data Saver, incomplete, missing folder, no recordings, all caught up |
| AI | AIMap | 45 ideas in 4 areas, «first wave» of 5: **out of this plan** (separate epic) |
| Archive | Main, Courses, Activity, Settings, MenuBar, Account | earlier, **superseded** proposal: not to be implemented |

## 2. Current state (`dev` @ `2f56c86`)

- **Stack:** SwiftUI + AppKit, macOS 14 minimum, Xcode 27.2 (SDK with Liquid Glass). `BeepbarCore` (SPM, portable to Linux; Windows in progress in #317 and the #318–#334 stack, which do not touch `Sources/BeepbarApp`) and `BeepbarApp` (40 files, also registered by hand in `Beepbar.xcodeproj`).
- **Window:** `BeepbarShellView` + `ShellSidebar` (Library: Courses, Activity; Recordings) + `ShellNavigation` (`ShellPage`: home, activity, resolveActivity, recordings, settings). Settings live **inside** the window (`SettingsPage`). Liquid Glass already used in `GlassChrome` with a fallback.
- **Pages:** `HomePage` (course table), `ActivityPage` + `PendingChoicesView`, `RecordingsPage` + `RecordingsTable`, `RecordingPlayerController` (AppKit window player) + `RecordingPlayerControls`, `OnboardingView`, `ModuleDestinationsSheet`, `DesignSystem.swift` (minimal components).
- **Menu bar:** `StatusItemController` with a compact `NSMenu`, reading only `menuBarSnapshot` (SIGBUS hard rule #30/#31). The rich menu of #314 was **reverted** by #316.
- **Giant controllers:** `WeBeepAuthenticationController` (~305 KB) and `RecordingsController` (~241 KB). The new UI does not rewrite them: it reads narrow presentation models.
- **Existing UI harnesses:** `UIPerformanceHarness`, `UIContentReadiness`, `scripts/perf/ui-benchmark.py`, `docs/ui-benchmarks.md`, `docs/reports/isolated-ui-harness.md`.

## 3. What changes: feature → work map

Legend: **Today** = exists, only the UI changes · **New** = new UI-only feature · **Sync** = needs a new engine rule (level 1, spec first).

| Feature | Type | Where in today's code | Level |
|---|---|---|---|
| Sidebar, toolbar, ⌘F search, app menus, ⌘/ | New | `ShellSidebar`, `ShellNavigation` | 2 |
| Home 40/60 with course tiles and «In aula» | New/Today | `HomePage`, `RecordingsStudyState` (done, watchlist, positions) | 2 |
| Course colour (10 colours, persisted) | New | new per-course preference, scoped to account and site | 2 |
| Course page: lessons + materials (browse, open, show in Finder, copy path) | New | sync DB + read-only filesystem | 2 |
| Quick Look (Space, ← →) | New | `QLPreviewPanel` (absent today) | 2 |
| Multi-selection, «Segna come fatte», ⇧F, ⌘D watchlist | Today/New | `RecordingsController` | 2 |
| Lecture + player + «Prossima» + enhanced audio | Today | `RecordingPlayerController`, `AudioEnhancer`, `VoiceIsolator` | 2 |
| Add from Webex link | Today | `WebexStreamResolver` | 2 |
| Novità + Da risolvere | Today | `ActivityPage`, `PendingChoicesView` | 2 |
| Organize folders (module, **week**, as on WeBeep) | Today (+ «per settimana» is new) | `ModuleDestinationsSheet` + Core | 2; «per settimana» is **Sync** → 1 |
| Stop syncing, rename course folder | Today | existing Core | 2 (UI) |
| Settings in a separate window, 5 tabs | New (move) | `SettingsPage` | 2 |
| 3-step onboarding | Today | `OnboardingView` | 2 |
| Menu bar panel | New | replaces `StatusItemController`'s `NSMenu` | **1** (AppKit isolation, quit) |
| «Tocco» icon and states | New | `Assets.xcassets`, menu bar symbol | 2 |
| Rename/move **inside BeepBar** that stay tracked | **Sync** | today from Finder = file deleted and redownloaded (spec §2) | **1** |
| Trash = excluded file, «Scarica di nuovo», Undo | **Sync** | new «excluded by user» state | **1** |

Rules that always apply: text through `tr("…","…")` (every new string also in English), new menu bar text in `MenuBarSnapshot`, every new app file registered in `project.pbxproj`, no synchronous read of `@MainActor` state from AppKit callbacks.

## 4. Decisions

**Main rule (decided 3 Dec 2026): the new UI is implemented exactly like the mockup.** Every non-archived board, in every state, light and dark, is the reference: layout, measurements, colours, copy, icons, behaviour. A deviation is allowed only where macOS imposes it (a system control that draws differently) and is written in the PR with a screenshot.

Consequences:
1. **Menu bar panel** as designed, replacing the compact menu restored by #316: NSPanel/popover with SwiftUI fed by a `Sendable` snapshot, quit on the current path. Level 1.
2. **New sync rules included** (tracked rename and move, Trash = excluded with «Scarica di nuovo» and Undo, Organize «per settimana»): they are part of the final UI, not hidden. They stay level 1: IT/EN spec written and approved before code. The final PR to `dev` waits for this wave.
3. **Settings** in a separate window (⌘,) with 5 tabs.
4. **«Tocco» icon** for app, Dock, DMG and menu bar, with its states.
5. **Out of scope:** the AI board (an idea map, not a screen: separate epic) and the «Archive» group (superseded first proposal: `Main`, `Courses`, `Activity`, `Settings`, `MenuBar`, `Account`). Archived boards are not exported to the repo and no agent uses them.
6. **Today's features missing from the mockup** (decided 3 Dec 2026): they all stay available, where they are today or in the closest place in the new UI, and are settled at the end (wave 6) once everything is ready. See [`parity.md`](new-ui/parity.md).
7. **Integration:** `feature/new-ui` is the integration branch; each slice is a PR into `feature/new-ui`; `dev` is merged into `feature/new-ui` at every wave; one final PR `feature/new-ui` → `dev`.
8. **Course image on tiles** (decided 3 Dec 2026): course tiles (Home, panel, grid) show the course's own image from WeBeep in place of the abbreviation (NAML, AMSC, …); the course colour and abbreviation remain the fallback while the image is not yet cached, when the course has none, or offline. Wave 1 gives `CourseTile` an optional image slot; fetching the image is a separate task (proposed with 3a Home): read from the Moodle course data, cached on disk scoped to account and site, cleared on logout, fetched only when the image changes, never blocking the tile (known content first). It adds network and disk work, so it follows the performance budgets and the privacy review.

### Mockup fidelity check
- Wave 0 exported one image per board (light and dark) to `docs/new-ui/design/boards/`: the reference every agent compares against.
- Each slice adds the same board states to the isolated UI harness (same sample data as the prototype: courses NAML, AMSC, PC, NMPDE, QP; same sync states) and attaches side-by-side mockup ↔ app screenshots to the PR.
- The independent review also checks fidelity: measurements, token colours, IT/EN copy identical to the mockup.

## 5. Phases (waves)

Each slice = one child issue of the epic, one worktree, one `feature/new-ui-<slice>` branch, one PR into `feature/new-ui`.

### Wave 0 — Groundwork (main session, no product code)
- 0.1 Export to the repo a design source every agent can read (Codex cannot open claude.ai): `docs/new-ui/` with `Prototipo.dc.html`, `app.css`, canvas notes, this map, and the board images exported from Claude Design.
- 0.2 `docs/new-ui/spec.md`: tokens (light/dark colours, course palette, typography, spacing, radii, springs), screens × states inventory, IT/EN copy, shortcuts.
- 0.3 GitHub epic + child issues with dependencies and criteria (see §6). Linked to #233 (the graphics shared with Windows/Linux).
- Exit: §4 decisions recorded, issues created. **Done 3 Dec 2026**, boards exported to `docs/new-ui/design/boards/`. Today's features missing from the mockup stay and are decided in wave 6 ([`parity.md`](new-ui/parity.md)).

### Wave 1 — Visual system in code (1 agent, level 2)
- `BeepbarStyle`: semantic light/dark tokens, course palette (A/B), type scale, materials (Liquid Glass on 26, fallback on 14–15).
- Components: `StatusDot` + word, `CourseTile` (list/grid), `ProgressHistogram`/`Pie`, lesson and file rows, toolbar buttons, sheet base, `UndoBanner`.
- Course colour preference (persisted, scoped to account/site, compatibility test for users who skip releases).
- Preview gallery in the isolated UI harness, light and dark.
- Exit: components with tests of the pure decisions («Quasi in pari / Un po' indietro / Indietro» thresholds, colour assignment).

### Wave 2 — Window shell (1 agent, level 2; depends on 1)
- New sidebar and `ShellPage` (home, watchlist, news, course(id), unsynced), toolbar, ⌘F, app menus (`CommandMenu`), ⌘/ sheet, Settings as a separate scene.
- **Creates and registers in `project.pbxproj` every wave 3 page file as a skeleton**, so parallel agents later edit only already-registered files and never fight over the Xcode project.
- Exit: navigation works everywhere; every page shows at least the known content (no empty window).

### Wave 3 — Pages (2 agents at a time; depends on 2)
| Slice | Content | Notes |
|---|---|---|
| 3a Home | 40/60, tiles, Da guardare, Nuovi materiali, «In aula» + Undo | |
| 3b Course · Lessons | list, done checkbox, ⌘-click, «Segna come fatte · Watchlist» bar | |
| 3c Course · Materials | built-in Finder as in the mockup, Quick Look, open / show / copy path, Excluded | rename, move and Trash are drawn here; their engine wiring arrives with wave 5 |
| 3d Lecture and player | page, upcoming, enhanced audio, full screen, «Prossima» | recheck player energy |
| 3e Watchlist + Webex | list, ⌘N sheet | |
| 3f Novità + Da risolvere | replaces Activity | spec §7 to update (IT+EN) |
| 3g Courses: menu and Organize | colour, stop syncing, rename folder, 4-step Organize sheet | module and WeBeep on the existing engine; «per settimana» with wave 5 |
| 3h Settings | 5 tabs, parity with every option of today | |
| 3i Onboarding | 3 steps + EN/IT language choice (default English) | first launch after updating: no repeated onboarding |

Recommended order, in pairs: (3a, 3h) → (3b, 3e) → (3c, 3f) → (3d, 3i) → 3g.

### Wave 4 — Menu bar panel (1 strong agent, level 1; depends on 3a)
- «Tocco» icon with its states; SwiftUI panel from a snapshot; all 11 states; list/grid; actions «In aula», Riprendi, «3 file», Sync.
- Mandatory: hard rules on AppKit callbacks, `scripts/probes/quit-probe.sh`, menu budget (content immediately from the snapshot), tests of every state from a pure function.

### Wave 5 — New sync rules (level 1; mandatory before the final PR)
- IT/EN spec first (it can be written during wave 1); then tracked rename and move, Trash = excluded + «Scarica di nuovo», Undo, Organize «per settimana»; mutation checks in a disposable copy. The engine work starts in parallel with waves 3–4 (it touches the Core, not page files); wiring the 3c and 3g buttons closes the wave.

### Wave 6 — Polish and delivery
- Light/dark and accessibility audit (VoiceOver, contrast, keyboard), English copy pass, performance budgets (window ready ≤ 250 ms cold, no hitch with 100 courses, idle unchanged) with `scripts/perf/benchmark.sh` and the UI harness, `docs/sync-behavior.{it,en}.md` §7 update, CHANGELOG `## Unreleased`, decisions on the open parity items, final review, PR `feature/new-ui` → `dev`.

## 6. Agent and token coordination

**Principle:** few slices in flight, each small and closed. No more than **2 implementers at once**; a wave starts only when the previous one is integrated into `feature/new-ui`.

| Role | Who | When |
|---|---|---|
| Orchestration, decisions, integration, issues | main session (Claude) | always; writes no product code |
| Level 1 implementation (waves 4, 5) | Claude (strongest model) | one slice at a time |
| Level 2 implementation (waves 1–3, 6) | Claude / Codex alternating | 2 slices in parallel |
| Independent review | **the other tool**: Codex reviews Claude's code and vice versa | every PR, levels 1–2 |

**Codex from the terminal** (reads `AGENTS.md` by itself):
```bash
git worktree add ../beepbar-new-ui-3a -b feature/new-ui-home feature/new-ui
codex exec --cd ../beepbar-new-ui-3a --sandbox workspace-write "$(cat docs/new-ui/briefs/3a-home.md)"
```
Every brief (in English) contains: issue, base SHA, allowed files, reference boards in `docs/new-ui/`, completion criteria, risk level, «do not push, no attribution, no `codex` or `claude` in the branch name».

**Token savings**
- Agents read `docs/new-ui/spec.md` and only their slice's boards, not the whole canvas.
- Mechanical work (styles, skeletons, EN copy) → cheaper models or Codex; architecture, level 1 and review → strong model.
- Focused tests during development; the full suite and Release build once, at push (`verify.sh` hook).
- Each slice ends with a comment on its issue (SHA, checks, open items), so a new session resumes without rereading the chat.

**Conflicts**
- `project.pbxproj`: only wave 2 adds files; afterwards a slice that must add a file declares it in its brief and the integrator resolves it.
- `Localizable`/`tr`: strings live in the slice's file, no shared strings file.
- `dev` merged into `feature/new-ui` at the start of each wave; the Windows stack does not touch the app, so few conflicts are expected.

## 7. Rough estimate

| Wave | Slices | Agent sessions (order of magnitude) |
|---|---|---|
| 0 | 3 | 1 |
| 1 | 1–2 | 2 |
| 2 | 1 | 2 |
| 3 | 9 | 9–12 |
| 4 | 1 | 2–3 |
| 5 | 2–3 | 4–6 |
| 6 | 2 | 2–3 |

## 8. Completion criteria for the new UI

- Every non-archived board is implemented exactly like the mockup, in every state, light and dark, on macOS 26 (Liquid Glass) and 14–15 (classic look), with the screenshot comparison in the PR.
- Tracked rename/move, Trash = excluded and Organize «per settimana» work as in the mockup.
- No feature of today lost (parity checklist in `docs/new-ui/parity.md`).
- `AGENTS.md` budgets met and measured; idle unchanged.
- IT/EN specs updated; every string bilingual; quit-probe green; full gate green on `feature/new-ui` updated with `dev`.
