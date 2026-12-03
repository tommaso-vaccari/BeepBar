# New UI — implementation spec

Single reference: the mockup in [`design/`](design/). Rule: **implement exactly like the mockup** ([plan](../new-ui-plan.md) §4). This page is the index; when a detail is missing here, the mockup wins.

## 1. How to read the mockup

- [`design/Prototipo.dc.html`](design/Prototipo.dc.html): **the whole app in one file**. The markup (top) is the screen structure; the script `class Component extends DCLogic` (bottom, ~90 KB) holds sample data, states, copy, menus, shortcuts and the behaviour of every action. The state is selected with the `data-props` properties (`screen`, `overlay`, `sync`, `demo`, `dark`, …).
- [`design/boards.json`](design/boards.json): the 63 app boards are not separate files, they are **prototype states**. For each board: title, size and the properties that produce it (e.g. `AppCourseTrash` = `screen: course, overlay: menu-edit, demo: trash`). A slice implements its boards' states and reproduces them in the harness with the same values.
- [`design/app.css`](design/app.css): every token and the 175 CSS components (`.row`, `.chk`, `.cab`, `.prog`, …). Exact values for colours, sizes, radii, shadows, blurs and curves.
- Standalone boards: [`MenuIcon`](design/MenuIcon.dc.html) («Tocco» logo and icon states), [`CoursePalette`](design/CoursePalette.dc.html), [`MenuHistogram`](design/MenuHistogram.dc.html) (progress thresholds), [`AppMap`](design/AppMap.dc.html) (where each feature lives).
- **Never** the archived boards (Main, Courses, Activity, Settings, MenuBar, Account) or the AI board: they are not in the repo and are not a reference.
- Reference images: `design/boards/<Board>.webp` (exported from the canvas, 2880×1800; exact values remain those of `app.css` and the prototype, the image is for visual comparison). CoursePalette, MenuHistogram and MenuIcon have no image: read their `.dc.html`.

## 2. Tokens

Source: `.mac` and `.mac.dark` in `app.css`. In Swift they become `BeepbarStyle` (semantic colours with light/dark variants), never literal values in views.

| Token | Light | Dark | Use |
|---|---|---|---|
| `label` / `sec` / `ter` | black 88% / 60% / 40% | white 93% / 66% / 40% | primary, secondary, tertiary text |
| `hair` | black 9% | white 10% | 0.5 px separators |
| `fill` / `fill-2` | black 4.5% / 8% | white 6% / 10% | fills, tracks |
| `sel` / `sel-strong` | black 7.5% / 11% | white 10% / 15% | selection (graphite, never the course colour) |
| `accent` / `on-accent` | `#1d1d1f` / white | `#f2f2f7` / `#141416` | primary buttons |
| `focus` | `rgba(10,122,255,.55)` | `rgba(59,155,255,.7)` | focus ring |
| `new` / `new-ink` / `new-bg` | `#0a7aff` / `#0059c7` / 11% | `#3b9bff` / `#8cc4ff` / 20% | new items |
| `ok` / `ok-ink` / `ok-bg` | `#30a46c` / `#12703c` / 14% | `#3dd68c` / `#5ad49a` / 16% | good state |
| `warn` / `warn-ink` / `warn-bg` | `#f2a10d` / `#8a4b00` / 17% | `#ffb224` / `#ffc252` / 16% | attention |
| `bad` / `bad-ink` / `bad-bg` | `#e5484d` / `#b3261e` / 11% | `#ff6369` / `#ff8a8f` / 16% | error |
| `win` | `rgba(246,246,250,.72)` | `rgba(22,22,30,.74)` | translucent window |
| `surface` / `surface-2` / `field` | white 62% / opaque / 90% | white 5% / 8% / 8% | content, fields |
| `glass`, `glass-menu`, `spec`, `rim` | see `app.css` | see `app.css` | simulated Liquid Glass: `glassEffect` on macOS 26, closest system material on 14–15 |
| `drop`, `drop-big`, `scrim` | see `app.css` | see `app.css` | shadows, sheet scrim |

**Course palette** (`CoursePalette`): 10 equidistant OKLCH hues; `A` for light mode (white on top ≥ 4.4:1), `B` for dark mode. Assigned in order, changeable from the course's context menu.

| Name | A | B |
|---|---|---|
| Blu | `#426DD7` | `#95B6FE` |
| Viola | `#8756C7` | `#C6A3FD` |
| Magenta | `#AF4498` | `#EC96D6` |
| Lampone | `#C33D57` | `#FF93A0` |
| Arancio | `#B75301` | `#FA9D69` |
| Senape | `#936E03` | `#DDB049` |
| Oliva | `#697F01` | `#ABC460` |
| Smeraldo | `#058B54` | `#67D096` |
| Laguna | `#0B8584` | `#1DD1CE` |
| Cielo | `#0280A8` | `#49C7F9` |

**Typography:** SF (system), scale 11 / 12 / 13 (body) / 15 / 17 / 22; isolated cases 10, 10.5 (course badge), 26 (onboarding title). **Grid** 4 pt. **Most used radii** 6, 8, 10, 12, 14, 16, 18. **Motion:** `spring` `cubic-bezier(.34,1.56,.64,1)`, `spring-soft` `(.3,1.3,.5,1)`, `ease` `(.2,.8,.2,1)`, `ease-in` `(.4,0,1,1)`; in SwiftUI use the closest system spring, documented in `BeepbarStyle`.

**Colour rules:** course colour = identity (tile, bars, play); status = dot **+ word**; blue = new; graphite = action and selection. Progress (`MenuHistogram`): up to 20% left to watch «Quasi in pari», 21–50% «Un po' indietro», over 50% «Indietro»; half bar = started; blue outline = new.

## 3. Screens and states

| Slice | Boards (`boards.json`) |
|---|---|
| 2 Shell, app menus | all (sidebar, toolbar), `AppMenuLesson`, `AppMenuView`, `AppMenuFile`, `AppShortcuts(Dark)` |
| 3a Home | `AppHome(Dark)`, `AppMarked` |
| 3b Course · Lessons | `AppCourse(Dark)` |
| 3c Course · Materials | `AppCourseRename`, `AppCourseCtx`, `AppCourseTrash`, `AppCourseExcluded`, `AppQuickLook(Dark)` |
| 3d Lecture and player | `AppLecture(Dark)`, `AppPlayer` |
| 3e Watchlist | `AppWatchlist(Dark)`, `AppSheetAdd` |
| 3f Novità | `AppNews(Dark)` |
| 3g Courses and Organize | `AppCourseMenu`, `AppUnsync`, `AppSheetOrganize`, `AppOrganize2–4`, `AppCourseOrganized(Dark)` |
| 3h Settings | `AppSettings(Dark)`, `AppSettingsSync`, `AppSettingsLessons`, `AppSettingsAccount`, `AppSettingsAdvanced` |
| 3i Onboarding | `AppOnboarding1–3`, `AppOnboardingDark` (+ EN/IT language choice at the bottom, default English: see `parity.md` #8) |
| 4 Panel and icon | `AppPanelOpen`, `MenuPanel*` (17), `MenuIcon` |

Sync states (`sync`): `ok`, `syncing`, `pending`, `polimi`, `webeep`, `offline`, `saver`, `incomplete`, `nofolder`, `norec`, `caughtup`. Each has a title, line and action in the prototype (`// stato della sincronizzazione`); they apply to the panel, toolbar and sidebar footer.

## 4. App menus

Menu bar: BeepBar, Archivio, Modifica, Vista, Lezione, Finestra, Aiuto. Exact items, shortcuts and enabling conditions: `menuDefs` in the prototype. Summary:

- **Archivio:** Sincronizza ora ⌘R / Ferma ⌘. · Aggiungi lezione da link Webex… ⌘N · [file selected] Anteprima (Space), Apri con l'app predefinita ⌘↓, Mostra nel Finder ⌥⌘R, Rinomina… ⏎, Sposta nel Cestino ⌘⌫ · Apri la cartella (of the course / of the courses) ⇧⌘O · Organizza le cartelle… · Chiudi la finestra ⌘W.
- **Modifica:** Annulla «action» ⌘Z · Seleziona tutte le lezioni da fare ⌘A · Deseleziona (esc) · Cerca in corsi, lezioni e file ⌘F.
- **Vista:** Home ⌘1, Watchlist ⌘2, Novità ⌘3, courses ⌘4… · in a course: Lezioni (Da fare, Tutte), Materiali (Tutti, Nuovi, Tuoi), Mostra/Nascondi i file esclusi · Aspetto (Automatico, Chiaro, Scuro).
- **Lezione:** Riproduci/Pausa (Space), ← → 10 s, Più veloce `>`, Più lenta `<`, Audio migliorato (Spento, Voce livellata, Voce isolata), Segna come fatta ⇧F, Watchlist ⌘D, …
- **Aiuto:** Scorciatoie da tastiera ⌘/, Cosa può fare BeepBar, Novità di questa versione, Informativa sulla privacy, Segnala un problema….

## 5. Shortcuts (⌘/ sheet)

| Group | Shortcuts |
|---|---|
| Everywhere | Sync ⌘R · Stop ⌘. · Search ⌘F · Home/Watchlist/Novità ⌘1–3 · Back ⌘[ · Undo ⌘Z · Settings ⌘, · Courses folder ⇧⌘O · Shortcuts ⌘/ |
| Files | Preview Space · Previous/next ← → · Open ⌘↓ · Rename ⏎ · Trash ⌘⌫ · Show in Finder ⌥⌘R · Multi-select ⌘-click · Menu ⌃-click |
| Lessons | Play/pause Space · ±10 s ← → · Speed < > · Done ⇧F · Watchlist ⌘D · Full screen F · Zoom ⌘+ ⌘− · Multi-select ⌘-click · From Webex link ⌘N |

Change from today: ⌘2 was Activity and ⌘3 Watchlist; now ⌘2 Watchlist, ⌘3 Novità, ⌘4+ courses.

## 6. Copy

- Italian copy is the prototype's, word for word (copy it from the script, do not rewrite it).
- Every string goes through `tr("italiano", "English")`. The slice that introduces a string writes its English using the glossary; the review checks it.
- Menu bar and panel text lives in `MenuBarSnapshot`.

| Italiano | English |
|---|---|
| In aula | In class |
| Segna come fatta / fatte | Mark as done |
| Da guardare | To watch |
| Riprendi | Resume |
| Watchlist | Watchlist |
| Novità | What's New |
| Da risolvere | To resolve |
| Nuovi materiali | New materials |
| Esclusi · Scarica di nuovo | Excluded · Download again |
| Organizza le cartelle | Organize folders |
| Non sincronizzare più | Stop syncing |
| Non sincronizzati | Not synced |
| Risparmio dati | Data Saver |
| Audio migliorato · Voce livellata · Voce isolata | Enhanced audio · Leveled voice · Isolated voice |
| Quasi in pari · Un po' indietro · Indietro | Almost caught up · A bit behind · Behind |
| Accesso Polimi scaduto | Polimi sign-in expired |
| Tutto aggiornato | Up to date |

## 7. Technical constraints for every slice

- macOS 14 minimum: `#available(macOS 26, *)` for Liquid Glass, classic look otherwise; both verified.
- Views read narrow presentation models; `RecordingsController` and `WeBeepAuthenticationController` are not rewritten.
- Decisions in pure `nonisolated static` functions (thresholds, states, menu enabling) covered by Swift Testing.
- Known content immediately, refresh in the background; no work proportional to every element on each event.
- AppKit callbacks: `nonisolated`, snapshot only, `Task { @MainActor in … }`.
- Never change `AppLanguage.current` in tests.
- **Window size** (owner decision, 3 Dec 2026): default = mockup `.win` 1280×820 pt; minimum = the smallest size where the full mockup chrome fits with no control dropped (value chosen and documented in wave 2); responsive between the minimum and full screen (`.win.fs`) following the `app.css` flex rules; saved frames below the minimum are raised to it.
