# Slice 3a, Home (issue #338): screenshots and checklist

Isolated debug harness, synthetic data (the prototype's sample, `HomeSample`), Italian. No real account, no Release app launched.

```sh
swift build --product Beepbar
xcrun vtool -set-build-version macos 14.0 27.2 -replace -output .build/debug/BeepbarGlass .build/debug/Beepbar
codesign --force -s - .build/debug/BeepbarGlass
.build/debug/BeepbarGlass --ui-preview --shell-preview --page=home [--home-marked] [--gallery-scheme=dark] -AppleLanguages "(it)"
```

`AppHome.webp`, `AppHomeDark.webp`, `AppMarked.webp`: board on the left, app on the right (`screencapture -o -l<n>`, `cwebp -q 90`). `--home-marked` marks NAML's lesson in progress once the page shows, which is the AppMarked state (NAML 9 left, ~14 h, L16 next, banner «Lezione 15 segnata come fatta»). The app's capture is 1280 × 820 pt without the menu bar and desktop the boards include; the header totals match the board once marked (26 da guardare, ~42 h). The `#Preview`s `AppHome`, `AppHomeDark`, `AppMarked`, `AppMarkedDark` are in `ShellPreview.swift` (DEBUG).

## Per-element checklist

| Element | Result |
|---|---|
| 40 / 60 split, 12 pt gaps, right column 1.2fr / 1fr | Same (`homeLayoutFollowsCSS` reads app.css) |
| «I tuoi corsi» header with «N da guardare · ~H h» | Same, plus «Tutti i corsi ›» (see below) |
| Card: tile, name, «N da guardare · ~H h», «N nuova», chevron | Same |
| Card: histogram, new outline, status dot and word, «N file» chip | Same |
| Card: play row with «L16 · title» and 62 % or length, «In aula» | Same. The card keeps «In aula» after a mark, as the board does (the prototype's card undo shows only for marks made in the course panel); «Annulla» is in the banner and on ⌘Z |
| Card of a course with everything done, or without lessons | «Tutte le N lezioni fatte»; no lessons shows the file line or «Niente di nuovo» |
| «Da guardare»: chip, title (bold when new), date, length or «rimasti», checkbox, hover actions | Same (existing `LessonRow`) |
| «Altre N nei corsi» and «Watchlist ›» | Same, go to the Watchlist |
| «Da link Webex» | Opens the existing sheet; shown only when Recordings can add a lesson; the harness sample states that capability itself (`HomeSample`), so it is enabled in the captures |
| «Nuovi materiali»: «N file da risolvere» row, files with «Nuovo» and time, «Tutte le novità ›» | Same; the row goes to Novità / Da risolvere |
| «In aula» banner with «Annulla» and ⌘Z | Same |
| Light and dark | Both captured |

## Remaining differences, with reasons

1. **Course picture.** The tile shows colour and abbreviation (the board has pictures). The slot exists (`CourseTileIcon.image`), nothing is fetched in this slice (plan §4 item 8).
2. **Colours of the tiles.** The sidebar's automatic hue assignment differs from the board's chosen colours. Choosing colours is slice 3g.
3. **Card title.** The board shows a short name per course («NAML», «Parallel Computing»). Moodle has none, so the card shows the full name when it is up to 24 characters, else the abbreviation.
4. **Header date and sidebar counts.** The harness uses today's date, not the board's 2 December, and the sidebar's «6» comes from `ShellPreview.lastSync` (the board says 9 and 5). Both belong to the shell, not to Home.
5. **File times.** Padded «09:58» where the board writes «9:58».
6. **Files beyond the new ones.** The board's list can fill with older files. The sync summary names new files only, so Home lists those, with the sync's completion time and, in live data, no folder name.
7. **Lessons in the live app.** Home reads the lesson lists already loaded by Recordings (a course page or a sync's follow-up). It starts no request, so a course whose list is not loaded yet shows its files, not lessons. «Nessuna lezione da guardare» appears while Recordings is off.
8. **Search.** The toolbar search does not filter Home yet (the prototype's does).
9. **Banner position.** The undo banner is centred over the whole page, as the board shows it.

## Where today's Home features went

| Feature | Now |
|---|---|
| Course table with sync switches, folders, «Organizza» | «Tutti i corsi ›» in the header of «I tuoi corsi», and the sidebar's «Non sincronizzati» rows: `ShellPage.unsynced`, hosting `HomePage`, until 3g |
| Automatic-sync cadence menu, refresh | Same page |
| Sign-in | A quiet row at the top of «I tuoi corsi» when signed out, leading to the same page (sign-in lives there) |
| Data-saver pause | A quiet row above the cards |
| «Abbandona spostamento…» | A quiet row «Spostamento interrotto» above the cards, leading to the page that holds the confirmation |
| Conflicts and remote changes | The «N file da risolvere» row, to Novità / Da risolvere |

## Review changes (Codex, 686dd74..f65a765)

- The Home sample shows four cards (NAML, AMSC, PC, NMPDE) as the boards do. The sidebar still lists a fifth synced course (QP): it is slice 2's shared preview data, not Home's.
- «Annulla» restores the exact entry from before «In aula» (including the automatic-completion block), waits for the tick's own save, and on failure keeps the banner and says so.
- The card's «Accedi con Polimi per riprodurre» starts the Polimi sign-in. Checkboxes are hidden while a lesson's state is unknown and disabled while a save is pending. Lessons added from a Webex link count in cards, next lesson and «Da guardare».

## Fidelity pass on the merged base (wave 2 tip, f6bd981)

- «I tuoi corsi» has no «Tutti i corsi ›» link: no board shows one. The course table stays reachable from the sidebar's «Non sincronizzati» rows and the quiet rows above the cards.
- Cards share the pane height like `.hcards .pcard{flex:1 1 0; max-height:176px; justify-content:space-between}` (`HomeCardLayout`): about 160 pt with four cards, the header, histogram row and next-lesson row spread over it. Parity tests cover `.pcard` padding, gap and radius, `.pca`, `.hist` and `.mk` heights, the 176 cap, the flex and `justify-content`.
- «3 file da risolvere» has the amber 6 pt dot (`.dot.w`).
- Recaptured on f7649f3: the pale band is gone (wave 2's backdrop size fix).
- Course colours in the sample follow the boards (NAML violet, AMSC blue, PC teal, NMPDE magenta) through `HomeSample.boardHues`; the live palette and the colour store are untouched.
- Remaining: the sidebar's course chips still use the live palette's ID-order colours (blue, violet, magenta, raspberry), so they differ from the cards in the captures; the sidebar and the store belong to slice 3g. QP still appears in the sidebar (shared preview data).
