# 02 · Screens

Board names refer to `design/boards/<name>.png` (and the same board on the canvas). Every screen exists in light and dark. Sample data: 4 synced courses (NAML, AMSC, PC, NMPDE) + 2 not synced.

## Shared rules

- **Lesson «da guardare» (to watch)** = not done. «Fatta» (done) = marked done by the user (checkbox, «In aula», ⇧F) or watched past the threshold set in Settings › Lezioni (default 90%).
- **Course status** (`cv()`): share of lessons still to watch → 0 = «In pari» (green), ≤ 20% = «Quasi in pari» (green), ≤ 50% = «Un po' indietro» (amber), > 50% = «Indietro» (red). Always dot + word.
- **«N nuova/e»** = lessons published since the last time the user looked, not yet done (blue).
- **File status pills**: «Nuovo» (blue), «Modificato da te», «Aggiornato», «Tua copia tenuta», «Lezione nuova» (quiet). Conflicts/removed/moved files go to «Da risolvere», never silently.
- Durations: «1 h 36», «36 min rimasti». Dates: «oggi 9:58», «ieri 18:20», «lun 30 nov», «gio 29 ott».
- Search (toolbar, ⌘F) filters the current screen live: lessons by title + course, files by name + course.

## Menu bar icon and panel — `MenuPanel*`, `AppPanelOpen`

**Icon** (graduation cap, template image, spec 08) — states: idle; dot = needs you (choice to make, login expired); ring = incomplete, retries by itself; **syncing = fills bottom→top 0→100%, spring pop at 100%**; dimmed = offline or paused for Data Saver. Accessibility label carries the state, e.g. «BeepBar · sincronizzazione in corso, 64%».

**Panel** (380 pt wide, glass, anchored under the icon):

1. **Header**: status icon + title + secondary line + sync/stop button.
   - OK: «Tutto aggiornato · alle 10:42 · 5 file nuovi»
   - Syncing: «Sincronizzazione in corso… · 7 di 11 file · NAML» + stop button (⌘.)
   - Caught up: «Tutto aggiornato · alle 10:42 · nessuna novità»
   - Offline: «Nessuna connessione · riprovo appena torna la rete» (dimmed)
   - Data Saver: «In pausa · Risparmio dati · aspetto il Wi-Fi» (dimmed)
   - Incomplete: «Sincronizzazione incompleta · WeBeep non risponde per NMPDE · riprovo alle 11:42» (amber)
   - WeBeep expired: «Accesso a WeBeep scaduto · materiali fermi a ieri 18:20» (amber)
   - No folder: «Sincronizzazione ferma · manca la cartella» (amber)
2. **Attention row** (only when needed, the quiet `calm` row — never a colored banner): «3 file da risolvere · scegli cosa tenere › Risolvi» (`MenuPanelPending`), «Accesso Polimi scaduto · le lezioni restano qui › Accedi» (`MenuPanelPolimi`), «Accedi di nuovo · i materiali sono fermi › Accedi», «Non trovo ~/Documents/Polimi · spostata nel Finder? › Scegli…». The button is never disabled: it leads to the fix.
3. **«I tuoi corsi»** label + right note («27 da guardare · ~43 h», «Tutto fatto», or with no recordings «5 file nuovi»/«Nessuna novità») + list/grid toggle.
4. **One card per course** (3–5, same order as the sidebar):
   - Course artwork, short name, «10 da guardare · ~15 h», «1 nuova» badge, chevron (opens the course).
   - Progress row: histogram (default) / pie / hidden (Settings › Generali › Avanzamento) + status dot+word + «3 file» button (opens the course on its new files).
   - Action row: **Riprendi** capsule («L15 · Gradient descent and mo… 62%», resumes the started lesson, else the oldest to do) + **«In aula»** (marks the most recent not-done lesson as done; after tapping, «Annulla» appears next to it).
   - Grid layout (`MenuPanelGrid`): 2 columns, compact cards; labels collapse to icons.
   - No recordings (`MenuPanelNoRec`): cards show files only («Mostra i 3 file nuovi»).
5. **Footer**: «Apri BeepBar» + Finder folder (⇧⌘O), Settings (⌘,), Quit (⌘Q).

## Main window

**Sidebar** (glass, 232 pt): Home, Watchlist (count), Novità (amber «to resolve» badge + count); «Corsi» section: one row per synced course (artwork, name, blue count of new items); «Non sincronizzati» section (dimmed, cloud-slash icon; click for options); footer: avatar + name + «● Aggiornato alle 10:42» + gear. Right-click a course: color swatches (10), «Non sincronizzare più…» (`AppCourseMenu`, confirm `AppUnsync`).

**Toolbar** (glass capsules): back/forward (⌘[ ⌘]) · title + subtitle · screen actions (course: «Organizza», Finder, «…») · sync status capsule («● Aggiornato alle 10:42» + sync/stop) · search field (⌘F) · keyboard shortcuts button (⌘/).

### Home — `AppHome`, `AppHomeDark`, `AppHomeNoNew`

Grid **40% / 60%**:

- **Left · «I tuoi corsi»** («27 da guardare · ~43 h»): the same course cards as the panel, stacked.
- **Right top · «Da guardare»** («dalla più recente», button «Da link Webex» ⌘N): up to 8 not-done lessons from all courses, newest first. Row = checkbox · course chip · title + «Nuova · mar 1 dic» · progress (if started) · duration / «36 min rimasti» · hover actions (play, watchlist). Footer «Altre 19 nei corsi · Watchlist ›». Double-click opens the lesson. **Checking a lesson: strike-through + row closes (spec 04) and the next one slides in.**
- **Right bottom · «Nuovi materiali»** («5 da ieri», «Tutte le novità ›»): optional attention row «3 file da risolvere · scegli cosa tenere ›», then new files newest first (icon, name, course dot + «NAML · Problem set», «Nuovo», time), then «Altri file recenti» to fill the pane. Hover actions: preview, rename, move to Trash. Click selects, double-click / Space = Quick Look.
- **No new files** (`AppHomeNoNew`): the pane becomes **«Materiali recenti · niente di nuovo dalle 10:42»** with the latest synced files (no «Nuovo» pills), link «Tutti i file ›». With a search query and no match: «nessun risultato».

### Course — `AppCourse*`

- **Cover** (124 pt): course artwork, full name, status dot+word, «10 da guardare · ~15 h», «14 di 24 fatte», folder path; buttons «Riprendi la lezione 15» and «In aula».
- **Left · «Lezioni»** («24 lezioni · 14 fatte», segmented «Da fare | Tutte», +): grouped by week («Settimana del 2 nov · 2 da fare»). Checkbox = done (only that). ⌘-click rows = multi-select → floating selection bar «3 selezionate · Segna come fatte (⇧F) · Watchlist (⌘D) · ✕» (`AppCourse`). Done lessons stay visible here (they don't disappear in the course).
- **Right · «Materiali»** («14 file», segmented «Tutti | Nuovi | Tuoi»): integrated Finder. Columns Nome / Modificato / Dimensione; folders collapsible. Pills on files. Footer «14 file · sincronizzati alle 10:42 · 2 esclusi» + «2 esclusi» link → excluded list with «Scarica di nuovo» (`AppCourseExcluded`).
  - Rename inline with ⏎ (`AppCourseRename`): the file stays synced.
  - Right-click (`AppCourseCtx`): Apri, Mostra nel Finder, Anteprima, Rinomina, Sposta in › (folders), Copia il percorso, Sposta nel Cestino.
  - Trash (`AppCourseTrash`): row leaves, toast «… nel Cestino · non verrà più scaricato · Annulla».
- After organizing (`AppCourseOrganized`): folders by module («1 · Algebra lineare e SVD»…), still synced.

### Lesson — `AppLecture`, `AppLectureDark`, `AppPlayer`, `AppMenuLesson`

- Toolbar title «NAML › Lezione 15», actions open on Webex, copy link.
- **Player** (left, large): slides/video, floating glass control bar: play/pause, −10/+10 s, time, scrubber, duration, speed («1,5×», click cycles, < > keys), «Voce livellata» audio menu (Spento / Voce livellata / Voce isolata — `AppLectureDark` shows it open), picture-in-picture, full screen (F).
- Under the player: title, chip + date + duration + «36 min rimasti», buttons «Segna come fatta» (⇧F) and «In watchlist» (⌘D).
- **«Materiali di questa lezione»**: the files matched to this lesson (slides, lab, the user's own notes), double-click = Quick Look.
- **Right · «Prossime lezioni»** («NAML · 10 da guardare»): the next lessons of the course, with checkboxes.
- **Full screen** (`AppPlayer`): dark, controls bar + «Segna come fatta», shortcuts button.

### Watchlist — `AppWatchlist`, `AppWatchlistDark`

Lessons the user wants to watch, from all courses. Groups: «Da continuare» (started, with «36 min rimasti» bar), «In coda», «Aggiunte da link» (lessons added from a Webex link, ⌘N, sheet `AppSheetAdd`). Hover actions: play, open in browser, remove (✕). **Checking a lesson removes it from the watchlist** with the same strike-and-close animation as Home; Undo brings it back.

### News (Novità) — `AppNews`, `AppNewsDark`

Tabs «Tutte | Lezioni (3) | File (6) | Da risolvere (3)». **«Da risolvere» cards** on top: each explains what happened in one sentence and offers two choices, the recommended one in graphite (e.g. «Homework 3.ipynb — L'hai modificato sul Mac e su WeBeep è arrivata una nuova versione» → «Mantieni la mia · La versione di WeBeep non viene scaricata» / «Usa la versione remota · La tua copia va nel Cestino»). Choosing makes the card leave (with Undo). Below: a feed grouped by day («Oggi», «Ieri») of new lessons and files with pills.

### Quick Look — `AppQuickLook*`

Floating panel (no scrim) over the window: close, ← → through the files of the same folder, file name + «NAML · Slide · 3,1 MB · 2 di 14», rename/trash/Finder, «Apri». Page thumbnails on the left for PDFs. Use `QLPreviewPanel` where possible; the custom header is the target look.

### Sheets and alerts

- **Add from Webex link** (`AppSheetAdd`, ⌘N): «Aggiungi una lezione da un link Webex» — for recordings of courses not on WeBeep, or a seminar. Fields: Link Webex, Titolo (optional), Corso (optional: taken from the recording if empty). Primary «Aggiungi alla watchlist».
- **Organize folders** (`AppSheetOrganize`, `AppOrganize2–4`), 4 steps with a stepper «1 Scegli · 2 Anteprima · 3 Sposto · 4 Fatto»:
  1. «Come vuoi organizzare le cartelle di NAML?» — «Per modulo» (Consigliato), «Per settimana», «Come su WeBeep» (Adesso).
  2. Preview before/after: «10 di 14 file cambiano cartella. Nessun file viene riscaricato e restano tutti sincronizzati.» + toggle «Sposta anche i file con le tue note».
  3. Progress «Sposto i file… Sposto 10 file di NAML nelle nuove cartelle.» + «Continua in background».
  4. «10 file organizzati per modulo» + «Mostra nel Finder» / «Fine». Revert from «…» › «Ripristina il layout di WeBeep».
- **Stop syncing a course** (`AppUnsync`): «Non sincronizzare più NMPDE?» — files stay in the folder but stop updating; its lessons leave BeepBar except those in the watchlist; re-enable from the sidebar. Buttons «Non sincronizzare» (destructive) / «Annulla».
- **Forget study data** (`AppSettingsAccount`): «Dimenticare i dati di studio?» — destructive confirm.
- **Toast** (bottom center): result + «Annulla» for every reversible action.

## Settings window — `AppSettings*` (⌘,)

Separate window, toolbar tabs with icons: **Generali · Sincronizzazione · Lezioni · Account · Avanzate**. Grouped form rows (title + secondary explanation + control on the right).

- **Generali**: «Apri BeepBar al login» (switch); Lingua; Aspetto (Automatico / Chiaro / Scuro, switches live); materials folder (path, «Mostra», «Cambia…»); panel: Corsi (Elenco / Griglia), Avanzamento (Istogramma / Torta / Nascosto).
- **Sincronizzazione**: «Controlla le novità» (Ogni ora…); «Risparmio dati»; «Notifiche»; Corsi list (refresh); «File esclusi» (Mostra…); «Organizzazione delle cartelle» (Organizza…).
- **Lezioni**: «Mostra le lezioni registrate» (needs Polimi login); «Segna come fatta oltre il» 90%; player: default speed 1,5×, «Audio migliorato», «Salti con ← →» 10 s, «Mostra nel Centro di controllo».
- **Account**: WeBeep (avatar, name, email, «Verifica», «Esci»); Polimi recordings access («Scade tra 7 giorni…», «Accedi di nuovo»), email; study data «Dimentica…».
- **Avanzate**: updates («BeepBar 2.4 — sei aggiornato», «Cerca aggiornamenti…», auto-install); Terminal command («beepbar sync, beepbar status», «Installa il comando»); Privacy («Le credenziali restano nel Portachiavi…», «Informativa sulla privacy»).

## Keyboard shortcuts sheet — `AppShortcuts` (⌘/)

Three columns «Ovunque», «File», «Lezioni» — full list in spec 03.

## Onboarding — `AppOnboarding1–3`, `AppOnboardingDark`

Small centered window, «Passo N di 3», Back / Continue.

1. «Benvenuto in BeepBar» — «Da dove arrivano i tuoi corsi?»: «Politecnico di Milano» (WeBeep + recordings) or «Un altro ateneo con Moodle» (enter platform URL).
2. «Dove metto i materiali?» — one folder per course; default `~/Documents/Polimi`, «Cambia…».
3. «Collega il tuo account» — WeBeep login (credentials in Keychain); recordings login optional («puoi farlo anche dopo, da Impostazioni › Account»).
