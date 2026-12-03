# Parity: today's features → new UI

Every feature of the app on `dev` (2f56c86) either has a place in the mockup or is a question for the owner. **No feature is removed without an answer.** When an answer arrives it is recorded here («Decision» column) and in the slice's brief.

Owner decision (3 Dec 2026): **every feature of today that the mockup does not show stays available**, where it is today or in the closest place in the new UI, and is settled at the end (wave 6), once everything is ready.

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
| Terminal command | Settings · Advanced «Terminale» | 3h |
| Onboarding | 3-step onboarding | 3i |
| Menu bar menu (compact) | SwiftUI panel | 4 |

## Open and decided questions (not shown in the mockup)

| # | Today's feature | Where today | Question | Decision |
|---|---|---|---|---|
| 1 | Background activity · «Apri Impostazioni di Sistema…» | Settings | Keep it (where)? | **Deferred:** stays as today; decided at the end with the new UI ready. |
| 2 | «Contatta per la privacy», «Dati salvati e collegamenti esterni…» | Settings | Under Advanced · Privacy next to «Informativa»? | **Deferred** (as above). |
| 3 | «Riprova la cancellazione della cronologia» | Settings | Appears only after an error: keep in Account · Dati di studio? | **Deferred** (as above). |
| 4 | «Copia il comando» and «Documentazione della CLI» | Settings | The mockup says «Installa il comando»: replace or add? | **Deferred** (as above). |
| 5 | Version / Development section | Settings | The mockup shows only «BeepBar 2.4» in Advanced: enough? | **Deferred** (as above). |
| 6 | «Controlla automaticamente gli aggiornamenti» | Settings | The mockup says «Installa gli aggiornamenti da solo», a different Sparkle setting. Which one? | **Deferred** (as above). |
| 7 | Remove the Politecnico email | Settings | Keep as a field action? | **Deferred** (as above). |
| 8 | Language choice in onboarding | Onboarding | Not in the mockup: keep it? | **Keep**, at the bottom of onboarding, EN / IT choice with **English as default**. Today a new user starts from the Mac's language (`AppLanguage.preferred`): the change applies only to users without a stored language; anyone who already chose keeps it. Slice 3i. |
| 9 | «Abbandona spostamento» of a module | Home | Move into the Organize flow? | **Deferred** (as above). |
| 10 | «Solo manuale» frequency | Home/Settings | Keep among the «Controlla le novità» choices? | **Deferred** (as above). |
| 11 | Delete an added Webex lecture | Recordings | Into the lecture's context menu? | **Deferred** (as above). |
| 12 | Filters of the last-sync summary | Activity | Does Novità replace or keep them? | **Deferred** (as above). |
| 13 | Privacy: «Nessuna statistica d'uso» | mockup copy | True given telemetry? | **True.** Telemetry was already removed in #239 (only `LegacyTelemetryCleanup` remains) and is not coming back: the mockup copy stays. |
| 14 | «Accesso Polimi scade tra 7 giorni» | new data | Do we have the expiry? | **Yes, real count.** A saved session lasts at most 10 days (`RecordingsSessionStore.maximumAge`), so days left = 10 − file age. It is an estimate: the server may end it earlier, and then the «expired» state applies. |
| 15 | «Materiali fermi a ieri 18:20», «riprovo alle 11:42» | new data | Last success per course and next attempt: in the Core? | **Partly. Approved.** Last success is stored per folder (`lastSuccessfulReconciliationKey`), not per course. The next-attempt time is not stored: derive it from the chosen interval. To complete in wave 4. |
| 16 | «Usa ffmpeg, già installato», 90% threshold | Settings · Lessons | Match today's behaviour? | **Yes. Approved.** The 90% threshold and the 10 s skip are today's (`RecordingsController`). ffmpeg is installed separately (`brew install ffmpeg`): the mockup line appears only when ffmpeg is present, otherwise today's hint. |
| 17 | Moodle site choice | Onboarding | The mockup has «Un altro ateneo con Moodle»: does it replace today's? | **Yes**, it replaces today's choice. |

Questions 13–16 were verified in code on 3 Dec 2026.
