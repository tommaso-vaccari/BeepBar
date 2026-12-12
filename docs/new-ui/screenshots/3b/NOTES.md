# Slice 3b: Course cover and Lessons pane (issue #339)

Left: board (`AppCourse`, `AppCourseDark`). Right: the app, real window, 1280 x 820, NAML sample,
lessons 16-18 selected (`--course-selection=16-18`). Files: `course-light.webp`, `course-dark.webp`.

Command: `BeepbarGlass --ui-preview --shell-preview --page=course --course-selection=16-18 -AppleLanguages "(it)"`
(add `--gallery-scheme=dark`).

## Checklist
- [x] Cover: name, status dot + word, counts, folder path, «Riprendi la lezione 15», «In aula»
- [x] Pane header: «Lezioni», «24 lezioni · 14 fatte», Da fare / Tutte, «+»
- [x] Week groups with «N da fare»
- [x] Row: checkbox, number and title, date, progress bar, «36 min rimasti», length
- [x] Hover/selected row: play and bookmark; selected background
- [x] Selection bar: «3 lezioni selezionate», Segna come fatte, Watchlist, close
- [x] Light and dark
- [x] Materials pane: slice 3c, hosted unchanged

## Remaining differences
- Cover artwork: no course image exists yet, so the hue gradient is used (slice 3g).
- Materials pane: still the 3b skeleton (3c).
- At the 960 pt minimum the toolbar (title, Organizza, folder, «…», sync, search) overflows: search and keyboard land in the `>>` menu and the cover text truncates. Owner decision needed (collapse the «Organizza» label?).
- Lessons sort: default Da fare oldest first, Tutte newest first; reversible from the week-header menu «Ordina per data».
- Rows 16-17 show the hover buttons selected as on the board; 15 «36 min rimasti» matches.
- Sidebar tiles and badges, and the user name: sample data of the shell, not this slice.
