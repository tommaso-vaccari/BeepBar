# Parity: today's features → new UI

Every feature of the app on `dev` (2f56c86) either has a place in the mockup or is a question for the owner. **No feature is removed without an answer.** When an answer arrives it is recorded here («Decision» column) and in the slice's brief.

Owner decision (3 Dec 2026): **every feature of today that the mockup does not show stays available**, where it is today or in the closest place in the new UI, with its placement recorded below.

## With a place in the mockup

| Today | Goes to | Slice |
|---|---|---|
| Home: course list, course search | Home + ⌘F (search courses, lessons and files) | 3a, 2 |
| Activity: last sync | Novità (⌘3) | 3f |
| Da risolvere (pending choices) | Novità · Da risolvere, panel banner «Risolvi» | 3f, 4 |
| Recordings: table, player, controls | Course · Lessons, Lecture, Player | 3b, 3d |
| Add Webex lecture | Watchlist · «Aggiungi» sheet (⌘N) | 3e |
| Module destinations | Organize folders (4 steps) | 3g |
| Check frequency | Settings · Sync «Controlla le novità» | 3h |
| Language, appearance, open at login, folder | Settings · General | 3h |
| WeBeep account, Polimi sign-in, email | Settings · Account | 3h |
| Updates (Sparkle) | Settings · Advanced | 3h |
| Terminal command | Settings · AI agents (#985) | 3h |
| Onboarding | 3-step onboarding | 3i |
| Menu bar menu (compact) | SwiftUI panel | 4 |

## Decisions for features outside the mockup

| # | Today's feature | Where today | Question | Decision |
|---|---|---|---|---|
| 1 | Background activity · «Apri Impostazioni di Sistema…» | Settings | Keep it (where)? | **Keep** in Settings · General, when macOS requires approval for opening at login. |
| 2 | «Contatta per la privacy», «Dati salvati e collegamenti esterni…» | Settings | Under Advanced · Privacy next to «Informativa»? | **Remove.** Keep only the bundled notice link at the bottom of Advanced and on the final onboarding step. |
| 3 | «Riprova la cancellazione della cronologia» | Settings | Appears only after an error: keep in Account · Dati di studio? | **Keep** in Settings · Account · Study data, when deleting the history failed. |
| 4 | «Copia il comando» and «Documentazione della CLI» | Settings | The mockup says «Installa il comando»: replace or add? | **Keep** the Copy command and CLI documentation in Settings · AI agents (#985; first in Advanced · Terminal), alongside Install command where available. |
| 5 | Version / Development section | Settings | The mockup shows only «BeepBar 2.4» in Advanced: enough? | **Keep** the version and build in Settings · Advanced · Updates. A development build without a bundle version shows Development. |
| 6 | «Controlla automaticamente gli aggiornamenti» | Settings | The mockup says «Installa gli aggiornamenti da solo», a different Sparkle setting. Which one? | **Keep both** controls in Settings · Advanced · Updates. Turning on automatic installation enables automatic checks as well. |
| 7 | Remove the Politecnico email | Settings | Keep as a field action? | **Keep** Remove beside the Polimi email in Settings · Account, when there is an address to remove. |
| 8 | Language choice in onboarding | Onboarding | Not in the mockup: keep it? | **Keep**, at the bottom of onboarding, EN / IT choice with **English as default**. Today a new user starts from the Mac's language (`AppLanguage.preferred`): the change applies only to users without a stored language; anyone who already chose keeps it. Slice 3i. |
| 9 | «Abbandona spostamento» of a module | Home | Move into the Organize flow? | **Keep on Home.** An interrupted pending module move offers Manage and then a confirmation to abandon it. |
| 10 | «Solo manuale» frequency | Home/Settings | Keep among the «Controlla le novità» choices? | **Keep** in Settings · Sync. Turn off automatic syncing to sync only on request. |
| 11 | Delete an added Webex lecture | Recordings | Into the lecture's context menu? | **Keep** Delete lesson in the context menu of a lesson added by link, in the course or Watchlist, with confirmation. |
| 12 | Filters of the last-sync summary | Activity | Does Novità replace or keep them? | **Keep** All, New, Updated and Problems in the last-sync section of What’s New. These filters leave pending choices alone. |
| 13 | Privacy: «Nessuna statistica d'uso» | mockup copy | True given telemetry? | **True.** Telemetry was already removed in #239 (only `LegacyTelemetryCleanup` remains) and is not coming back: the mockup copy stays. |
| 14 | «Accesso Polimi scade tra 7 giorni» | new data | Do we have the expiry? | **Yes, real count.** A saved session lasts at most 10 days (`RecordingsSessionStore.maximumAge`), so days left = 10 − file age. It is an estimate: the server may end it earlier, and then the «expired» state applies. |
| 15 | «Materiali fermi a ieri 18:20», «riprovo alle 11:42» | new data | Last success per course and next attempt: in the Core? | **Partly. Approved.** Last success is stored per folder (`lastSuccessfulReconciliationKey`), not per course. The next-attempt time is not stored: derive it from the chosen interval. To complete in wave 4. |
| 16 | «Usa ffmpeg, già installato», 90% threshold | Settings · Lessons | Match today's behaviour? | **Yes. Approved.** The 90% threshold and the 10 s skip are today's (`RecordingsController`). ffmpeg is installed separately (`brew install ffmpeg`): the mockup line appears only when ffmpeg is present, otherwise today's hint. |
| 17 | Moodle site choice | Onboarding | The mockup has «Un altro ateneo con Moodle»: does it replace today's? | **Yes**, it replaces today's choice. |

Questions 13–16 were verified in code on 3 Dec 2026.

## Legacy interface removal (#335, working tree)

The legacy Home/Activity/Recordings tables and pending-choice list are removed, together with their Xcode entries. Shared file-opening, summary, lesson presentation and settings support remain outside the deleted screens. Unsynced-course clicks use the existing in-window alert: “Vuoi sincronizzare questo corso?” / “Sync this course?”. Cancel preserves selection; confirmation rechecks course admission and account/root identity, enables the course and invokes the existing sync action (the current full-sync fallback, as decided in #365).

Retained parity outside the boards: Home offers course refresh, saved-list provenance, sign-in/error feedback and interrupted-module-move abandonment with confirmation. Per-module destinations remain inside Organize with their existing preview/apply/remove/abandon operations. Course and Watchlist use the same new Add sheet, preserving the fixed destination for a course. Privacy uses the new sheet; its bundled notice and terminal settings support remain. Both icon mouse buttons open the new panel. The standalone player uses the new shared player chrome; its playback service, recovery, shortcuts, zoom and progress remain, with system volume/AirPlay/Picture in Picture controls available on request.

Local delivery: branch `feature/new-ui-legacy`, base `12e28a26d375dcb468e5ac670b30c691a4058f74`, uncommitted. No tests or independent review were written/run, per owner decision. Debug product compilation uses a workspace module cache and `swift build --disable-sandbox --product Beepbar` because this environment blocks the default cache and nested SwiftPM sandbox. Xcode project syntax and source registrations were checked. The isolated BeepbarGlass harness was built and attempted with `--shell-preview --page=home --sync-course=106`, but LaunchServices returned an invalid connection and no capturable window; it was interrupted. Visual/runtime confirmation, real playback, and the final owner-run tests remain unverified. Core, migrations, telemetry cleanup and the three files owned by the panel work are untouched. No real app launch, commit, push or GitHub mutation.
