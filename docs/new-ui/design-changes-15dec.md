# Design changes: 15 Dec revision vs 7 Dec revision

Source: artifact `70845f1a-5ffc-4f95-9091-46a6e23d4711` ("BeepBar — Mac-native redesign"), imported into `docs/new-ui/design/` (commit `0ed8e4a1`). Diffs were taken against the 7 Dec copy with `git diff HEAD~1 HEAD -- docs/new-ui/design/`.

Legend for **App** (checked by grep in `Sources/BeepbarApp` at this branch): yes / partial / no.
Source locations: `app.css` = `docs/new-ui/design/app.css`; `Proto` = `docs/new-ui/design/Prototipo.dc.html` (line numbers approximate, from the new file).

## 0. Summary (top items)

1. **Palette system.** Six app palettes plus a user-built custom palette; the default changes from graphite "Classica" to blue "Politecnico". Every token (text, fills, accent, status, surfaces, aura, wallpaper, menu bar) is per palette. App: **no**.
2. **Settings gets a sixth tab, Aspetto** (theme moves out of Generali; palette cards; course colours; custom palette editor sheet with live contrast checks). App: **no** (five tabs, theme is a row in Generali).
3. **Home v2 layouts**: Settimana, Mosaico (recommended), Semestre, via the `homeLayout` prop (the older values colonna, striscia, righe, griglia, ultime, colonne, dettaglio are unchanged). App: **no** (one Home layout).
4. **First-launch Tour** of 9 steps (0 to 7 plus Fine), spotlight overlay on the real UI, scripted cursor, reopenable from Aiuto > Tour di BeepBar. App: **no**.
5. **App icon proposals** (AppIcon, AppIconOptions) and a TourMappa / PaletteConfronto / AIMap documentation boards. App: **no**.
6. Menu panel board MenuPanel is shorter (440x516, was 440x716). Check against `MenuPanelController`.
7. New demo states: `nonew`, `loading`, `drag` (plus the `tour` prop 0..8 and `customSaved`/`customDraft` props).

## 1. Tokens and base CSS (`app.css`)

| Item | What changes | Source | App |
|---|---|---|---|
| Default palette | Base `.mac` / `.mac.dark` tokens now hold **Politecnico**: `--accent:#14295C` (dark `#E3ECFF`), `--new:#0D6FE0` (dark `#4AA0FF`), ink `rgba(12,24,54,.9)` (dark `rgba(238,244,255,.94)`), window `rgba(233,241,255,.76)` (dark `rgba(12,20,40,.78)`), ok `#1F9D6B`, warn `#E8A115`, bad `#DC3F56`. Before: graphite `#1d1d1f` accent, `#0a7aff` new. | app.css lines 16 to 60 | no (accent is graphite/system) |
| New tokens | `--a1..--a4` (aura colours) move into the palette tokens (the separate `.mac{--a1..}` block at old line 583 is removed); `--mbar` (menu bar tint) replaces two hard-coded `.mbar` backgrounds. | app.css 28 to 60, `.mbar` ~67 | no |
| Palette classes | `pal-classica` (the old graphite default), `pal-carta`, `pal-nebbia`, `pal-nitido`, `pal-aurora`, each with a `.dark` variant, applied on the root `.mac`. `pal-custom` has no CSS: JS writes the same tokens as one inline style. | app.css "Palette — proposte" (~1475 to 1700), `Proto` rootCls ~3105 | no |
| Header comment | Documents the one-colour-one-meaning rule: accent is the palette ink, blue is reserved for "Nuovo". | app.css 5 to 13 | n/a |

## 2. Settings > Aspetto and palettes

New tab key `look`, labelled **Aspetto**, placed between Generali and Sincronizzazione. Window class `setw look` (and `trs` during tour step 7). `Proto` ~1015 to 1100 (markup), `lookVals` ~2560, CSS "Aspetto" block in app.css (~1700 to 2000). App: **no** (Settings has the Aspetto row inside Generali at `SettingsScreen.swift:300`; no palette concept; `CoursePalette.swift` only holds the ten course hues).

Order inside the tab: Tema, Palette, Colori dei corsi, closing note.

| Item / board | What the user sees | Source | App |
|---|---|---|---|
| Tema (AppSettingsAspetto, +Dark) | Three window thumbnails Automatico / Chiaro / Scuro (auto is split diagonally light/dark), as in System Settings. Note under it: "Segue l'aspetto del Mac: chiaro di giorno, scuro di sera." / "Sempre chiaro…" / "Sempre scuro…". The theme row leaves Generali but stays in the Vista menu. | `lookVals` themeOpts/themeNote | partial (the three choices exist as a segmented row in Generali) |
| Palette cards | Seven cards: Politecnico (tag "Predefinita"), Classica, Carta, Nebbia, Nitido, Aurora, then Personalizzata. Each is a miniature window split light/dark drawn with the real tokens (background, window, sidebar, action, "Nuovo" chip, four course colours). Selected = action ring + check; hover lifts; click applies at once with the same cross-fade as a theme change. Captions: Politecnico "Blu d'ateneo, cielo lombardo"; Classica "Grafite neutro, cielo pastello"; Carta "Avorio caldo e terracotta"; Nebbia "Ardesia fredda, molto macOS"; Nitido "Contrasto alto, poco colore"; Aurora "Lilla, pesca e menta". | `PM().metas`, `scene()` | no |
| Per-palette boards PalAurora/PalCarta/PalNebbia/PalNitido/PalPolimi x Course, Home, HomeDark, Panel, PanelDark | Each palette applied to the course screen, Home (light/dark) and the menu panel (light/dark). Notes `palNote_*` describe the character (Carta warm hue ~70, sand/peach/sage background; Nebbia blue-grey, silver/aqua; Nitido high contrast, Lc up to 100; Aurora pink-lavender, indigo ink, violet-night dark; Politecnico navy action, azure selections). Dark Carta = brown-charcoal, never pure black. | canvas notes `palNote_*`, `palT` | no |
| PaletteConfronto | One board comparing Classica and the five proposals, light/dark, with measured contrasts. | PaletteConfronto.dc.html | n/a (reference) |
| Colori dei corsi | Row per synced course (abbr, name, colour dot). Click opens a popover (`swpop`, "Colore di XXX") with the ten swatches; a hand-picked colour survives palette changes. "Ripristina i colori della palette" (disabled when none; toast "Colori dei corsi ripristinati"). Course colours follow the palette (ten hues re-derived from Politecnico's, same luminosity). The course context menu swatches also use the active palette (`PALN`). | `lookVals` rows/swSw, `Proto` ~2817 swatches, `customPal` | partial (per-course colour store exists in `CourseColorStore.swift`, no palette link, no settings list) |
| Custom card | "Personalizzata" shows "Crea la tua" when empty, else the saved name and caption "Azione <colore> · neutri caldi/freddi/neutri · sfondo <nome>" with an edit button. Board AppSettingsAspettoCarta uses `customSaved: calda`. | `lookVals` cuCard | no |
| Custom palette editor (AppPaletteCustom, +Dark, +Warn) | Sheet "Crea la tua palette" / "Modifica la palette" opened from the card (grows from it, `--ox/--oy` origin). Left: controls; right: live preview (window and menu panel, light and dark). Buttons "Annulla", "Salva e usa" (new) / "Salva", "Ripristina". Controls: name; **Parti da** (pick one of the six palettes to fill all sliders); **Colore delle azioni** (ten curated swatches plus a colour well/hex field); **Tono dei neutri** (Freddo to Caldo, -100..100); **Sfondo** (six wallpapers; `Intensità` Tenue to Vivo); **Trasparenza** (Più solida to Più vetro; auto-clamped, note "Limitata al N% per tenere il testo leggibile."); **Saturazione** of course colours (Pastello to Intensi); **Leggibilità** badge Ottima/Buona/Attenzione with "Testo X:1 · secondario X:1 · terziario X:1". | `peVals` ~2680, `openEditor/closeEditor`, `customRead`, CSS "editor della palette personalizzata" | no |
| Accent validation (AppPaletteCustomWarn, `customDraft: avviso`) | White text on the button must reach 4.5:1 and the colour must stay >= 0.12 OKLab from "Nuovo" blue. Else a warning "Questo colore è troppo vicino al blu di «Nuovo» e il testo bianco sul pulsante ha contrasto X:1 (ne servono 4,5:1)." with a **Correggi** suggestion (nearest valid colour, its hex and contrast). OK line: "Testo sul pulsante X:1 · distinto da «Nuovo»". In dark the action becomes the same hue, very light. Secondary text must stay >= 4.5:1, tertiary >= 3:1 at the worst wallpaper point. | `accCheck`, `accFix`, `customTau` | no |
| Custom palette maths | Computed in OKLCH (`pk()`: toLch, hx, mix, cr contrast): neutrals tinted by tone (hue 262 cold / 68 warm), `customVars(cfg, dark)` writes the token style on the root; `customPal` derives the ten course colours (L 0.51 light / 0.80 dark, chroma 0.07..0.17 by saturation). Saved as `custom` state with `v:1`. | `Proto` ~2560 to 2700 | no (`CoursePalette.swift` has an OKLCH helper, not used for app palettes) |
| AppHomeCustom | Home with `palette: custom`, `customSaved: calda`. | boards.json | no |
| View menu | Vista > Aspetto lists Automatico/Chiaro/Scuro and Palette entries; "Palette e colori…" opens Settings > Aspetto. | `Proto` ~2747 | no |
| Cross-fade | `setTheme`/`setPalette` use a View Transition fade (`fade`). | `Proto` ~1601 | no |
| Motion | Cards and rows enter like the rest of Settings: blocks, then rows at 35 ms steps. | app.css "movimento" | no |

## 3. Home v2 layouts

`homeLayout` gains `settimana`, `mosaico`, `semestre` (`H2L`, `Proto` ~2824). Built by `h2build` (~2221 to 2620: `h2squarify`, `h2go`, `h2week`, `h2mosaic`, `h2sem`); markup ~368 to 479; CSS "Home v2 — I tuoi corsi" (app.css ~2200 to 2700). Shared: an action "Parti da qui" (the most-behind course). App: **no** for every item below (`HomeScreen.swift` has a single layout, no `homeLayout`).

| Board | What the user sees |
|---|---|
| AppHomeSettimana (+Dark, +7 courses, +Pari) | A: time. Two weeks of lectures in a Mon to Fri grid with done/to-do/today states; below it a "Parti da qui" strip; the right column becomes "Da recuperare" (no duplicates). |
| AppHomeMosaico (+Dark, +7, +Pari), PrototipoMosaico | B (recommended): quantity. One big number (hours behind) and a squarified treemap whose area is proportional to hours left per course; each tile has cover, state and play. 2 to 7 courses. |
| AppHomeSemestre (+Dark, +7, +Pari) | C: history. Columns per week with segments per course, showing backlog growing or shrinking, plus the "Parti da qui" row. |
| Old layouts | AppHomeColonne, Dettaglio, Griglia, Righe, Striscia (+Dark), Ultime unchanged in values; boards re-rendered with new tokens. |
| State boards | **Pari** (`sync: caughtup`, `demo: nonew`): equal tiles / chip / empty right column with a message. **AppHomeNoNew**: no recordings, files and Novità empty. **Polimi login state**: "Accedi" button opening Settings > Account. 7-course variants test density. |

## 4. Tour (first launch)

Boards AppTour0..7, AppTourFine (`tour: '8'`), AppTourDark (dark + aurora, step 7), TourPrototipo (`tour: '0'`), TourMappa (standalone map of steps, timings, what the user learns, Windows equivalents). Code: `tourSteps` (~3217), `tourStart/tourGo/tourInit/tourScene/tourFocus/tourRefocus`, `tourDemoPal`, `track` (events `tour_started`, `tour_step_viewed`); markup overlay ~1333; CSS "Tour al primo avvio". Behaviours: spotlight cut-out via box-shadow with `dim` 0.24 to 0.46; labelled callouts with a thread to the target; scripted demo cursor, ripple, system notification (step 6); keys left/right/Esc, focus on the card (`.tr-card`); dots as progress; no auto-advance; "reduce motion" jumps to the final frame of each step (`calm()`); opened from Aiuto > **Tour di BeepBar** (highlighted at step 8). App: **no** (no tour code; only an onboarding component).

| Step | Title and body | Scene |
|---|---|---|
| 0 | "Benvenuto in BeepBar": "Ti mostro dove sta tutto e come farlo tuo. Dura un minuto e puoi uscire quando vuoi." | Home, centred card |
| 1 | "Parti dalla barra dei menu": icon, next lecture, "Fatta", courses; tags "Stato e sincronizza", "La prossima lezione", "«Fatta»: l'hai vista", "I tuoi corsi, un clic e vai" | menu panel opens |
| 2 | "Tutto in una colonna": Home, Watchlist, Novità, courses, "Non sincronizzati" | sidebar |
| 3 | "Le lezioni, una per una": progress bar, "Da fare · Tutte", circle marks "Fatta" | course NAML |
| 4 | "I materiali, in ordine": Space = Quick Look, right click menu, drag into a folder (demo drag) | course with context menu then drag |
| 5 | "Guarda, poi segna": speed and levelled voice in the player | lecture |
| 6 | "Novità e sincronizzazione": "Sincronizza ora · ⌘R", notification | Novità |
| 7 | "Rendila tua": palettes, tags "Automatico segue il Mac", "Provale: l'app cambia subito", right click a course for its colour; demo switches palette (carta/nitido) and restores | Settings > Aspetto |
| 8 | "Sei pronto": "Tre cose da ricordare:" ⌘R Sincronizza ora, ⌘/ Tutte le scorciatoie, Aiuto > Tour di BeepBar "Rivedi questo giro" | Help menu |

Research notes (canvas `tourRules`): max 5 to 7 steps (~1 min), always skippable and reopenable, spotlight the real UI, learn by doing, one thing per step, same curves as the app.

## 5. Menu panel, app icon and other boards

| Item | Change | App |
|---|---|---|
| MenuPanel and variants (3/5/7/7Grid, Grid, GridDark, GridOpen, Expanded, ExpandedDark, Pie, Hidden, Syncing, Pending, Polimi, Webeep, Offline, Saver, Incomplete, NoFolder, NoRec, CaughtUp, Dark) | MenuPanel default frame is now 440x516 (was 440x716). `expand` values come from boards.json (amsc, nmpde, amsc), the old states.json overrides were removed. Palette applies to the panel (PalXxx_Panel/PanelDark). | partial (panel exists, `MenuPanelController`; heights and palette not applied) |
| AppIcon, AppIconOptions | App icon proposals: tocco, course colours, glass; five options in light and dark. | no (no app-icon options in source) |
| MenuIcon, MenuHistogram, CoursePalette, AppMap | Overwritten with the new versions. | partial |
| AIMap, Account, Activity, Courses, Main, MenuBar, Settings | New reference files copied from the project (AI use cases map; account menu and gear; activity; courses; course; menu bar extra; Settings with a way back). | n/a |
| Demo states | `nonew` (nothing new), `loading` (AppLoading), `drag` (AppCourseDrag; also reused in tour step 4). | partial (drag/loading likely exist in app, `nonew` unverified) |
| Course, Lecture, News, Watchlist, Organize, QuickLook, Onboarding | Re-rendered with palette tokens; no structural change identified in the diff beyond tokens, `PALN`-based colours and the Help menu entry. | partial |
| Help menu | New first item "Tour di BeepBar". | no |
| canvas notes | `appDecisions` now says the ink of the palette is action/selection and the palette is user-choosable; `protoHow` mentions Aspetto and the custom palette; settings window has 6 tabs. | n/a |

## 6. Harness impact

- `docs/new-ui/design/boards.json` regenerated (149 boards, new `prototypeDefaults`/`propOptions`, props per board). The 130 per-board `.dc.html` files and all `Win*` boards were not stored; each is the prototype plus a changed title, root size and `data-props`, all recorded in `boards.json`/`canvas.json`.
- `scripts/fidelity/reference/states.json`: removed `MenuPanelExpanded`, `MenuPanelExpandedDark`, `MenuPanelGridOpen` (their old `expand: naml` conflicted with the new values).
- `scripts/fidelity/boards-app.json`: unchanged (board names are the same).
- `docs/new-ui/design/boards/*.webp` are stale (7 Dec renders); the artifact has no board PNGs.
