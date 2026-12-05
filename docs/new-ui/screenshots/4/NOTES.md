# Wave 4 screenshots: the menu bar panel and the «Tocco» icon (issue #347)

These screenshots come from the isolated debug harness only, with synthetic data. No real account was used, and no Release app was launched.

```sh
swift build --product Beepbar
# For Liquid Glass, use the SDK-patched copy described in ../wave2/NOTES.md (BeepbarGlass).
.build/debug/Beepbar --ui-preview --panel=<state> [--gallery-scheme=dark] \
    [--panel-layout=list|grid] [--panel-progress=histogram|pie|hidden] [--panel-courses=N] -AppleLanguages "(it)"
.build/debug/Beepbar --ui-preview --panel=icons [--gallery-scheme=dark]
```

## How the harness works

- `<state>` is one of the 11 `ShellSyncState` values: ok, syncing, pending, polimi, webeep, offline, saver, incomplete, nofolder, norec, caughtup.
- `icons` draws every «Tocco» state twice: at 18 pt (menu bar size) and at 72 pt.
- The panel is drawn by the app's own path (`refreshMenuPanel` → `MenuPanelModel.make`), but in a plain borderless window rather than the real pop-up. A capture therefore never closes it. Clicks do nothing.
- Each window prints `shell-preview-window <n>` on stderr. Capture it with `screencapture -o -l<n>`. The window can take 3 to 4 s to become capturable.
- The sample reproduces the boards' data (`MenuPanelPreview.board`): five courses with the WeBeep short names, lessons done/total, minutes left, new lessons, next lesson and newest file. By default four are shown, as in MenuPanel; `--panel-courses=3` / `=5` take the first three or five (MenuPanel3/5). A value above 5 repeats the sample to check the scroll limit.
- The last sync is at 10:42 and counts only the shown courses' new files (5 with four courses, 6 with five). `--panel=syncing` feeds a 7-of-11 progress; `--panel=incomplete` marks NMPDE as unread.
- Course colours: the boards use colours the student picked per course (NAML purple, AMSC blue, PC teal, NMPDE magenta, QP orange). Production assigns hues by ascending course ID and keeps them stable (`CoursePalette`), and the app cannot store a chosen colour yet (slice 3g). The harness therefore recolours its own snapshot (`boardHues`); the production mapping is unchanged.
- The window shows the shell wall behind the panel, so the glass reads as on the board.

## Per-board checklist

Mark each row once the side-by-side capture has been compared with `docs/new-ui/design/boards/<Board>.webp`.

| Board | Harness | Check | Known difference |
|---|---|---|---|
| MenuPanel | `--panel=ok` | Header: «Tutto aggiornato alle 10:42 · N file nuovi» with sync. Label row: «N da guardare · ~H h». Cards: tile, name, meta and «N nuove» chip; histogram, status word and «N file» chip; «Riprendi» CTA and «In aula» | Abbreviation tiles instead of course pictures (separate task). CTA detail is the lesson length, not «62%» (summaries keep no partial position). The histogram has no partial or skipped bars. «Apri BeepBar» uses the real app icon |
| MenuPanelDark | `--panel=ok --gallery-scheme=dark` | Same as MenuPanel in dark | As above |
| MenuPanelGrid / GridDark | `--panel-layout=grid` | Two columns. Corner count on the tile. No chips. Icon-only CTA and «In aula» | — |
| MenuPanelPie | `--panel-progress=pie` | Pie and «N di M fatte» | Started lessons count as not done |
| MenuPanelHidden | `--panel-progress=hidden` | No progress row and no files chip (as the prototype) | Style comes from the `menu-panel-progress.v1` default until the Settings control (slice 3h) exists |
| MenuPanelSyncing | `--panel=syncing` | Ring icon with progress. «Ferma» button | No per-course progress line on the cards. Subtitle lacks «· NAML»: `SyncProgress` carries no current course |
| MenuPanelPending | `--panel=pending` | Amber banner «3 file da risolvere · Risolvi» opens To resolve. Remote changes are counted | — |
| MenuPanelIncomplete | `--panel=incomplete` | Banner with the failed course and «riprovo alle». Header keeps sync | Last success and the scheduler’s next-attempt estimate survive failures within the same root (parity #15); disabled schedules and macOS-chosen deferred retries have no known attempt time |
| MenuPanelOffline | `--panel=offline` | Grey offline icon. Subtitle with the last sync | No dim on the status item |
| MenuPanelNoFolder | `--panel=nofolder` | Banner «Scegli» opens Settings › General. Folder tile disabled without a root | — |
| MenuPanelNoRec | `--panel=norec` | Cards show new files only: «Ultimo: …» line, «Mostra i N file nuovi» CTA, «Nessuna novità» / «Niente di nuovo» | — |
| MenuPanelCaughtUp | `--panel=caughtup` | «Tutto fatto» in the label row. No files chips | — |
| MenuPanelSaver | `--panel=saver` | Muted icon and pause subtitle | — |
| MenuPanelPolimi | `--panel=polimi` | Banner «Accedi» starts the Polimi sign-in. Cards show «Accedi con Polimi per riprodurre» | «Accesso Polimi scade tra N giorni» (parity #14) appears only after the saved session is adopted for the current owner, rounded up from the lifecycle expiry; hidden once expired. A live saved session alone does not make it appear after launch (see limitation below) |
| MenuPanelWebeep | `--panel=webeep` | Banner «Accedi» runs today's sign-in action | Last-success time and next-attempt estimate survive failed states |
| MenuPanel3 / MenuPanel5 | `--panel-courses=3` / `=5` | Card count and scroll | — |
| MenuIcon | `--panel=icons` | idle, syncing (dot with the ring knocked out), attention (dot), offline (slash), paused (bars) | No dimming or spin animation on the status item |
| AppPanelOpen | (real status item only) | Panel 6 pt under the icon, which sits 150 pt from the panel's right edge. Esc, an outside click and a click on the icon close it | Not capturable by the harness |

## Where today's menu actions are

The classic menu is unchanged. It now opens on a right click or a Control-click.

| Action | Where it is |
|---|---|
| Status, detail | Panel header |
| Primary action (Sincronizza ora, Annulla, Accedi, Riprova…) | Header button. When it duplicates the banner, the banner button |
| Apri BeepBar | Footer |
| Esci | Footer power tile, via `performMenuQuit` |
| Recording Play | «Riprendi» CTA on the card |

## Review corrections (4b9dff3, issue #347)

- The borderless window's key/main getters are nonisolated, covered by the compile-time isolation guard.
- Undo remains available after the final unfinished lecture is marked. A reversal waits for an in-flight save and retains its undo record until accepted; an identity reset refuses a suspended reversal.
- Last-success/next-attempt estimates and Polimi expiry are held in memory and cleared with identity. Root changes also clear last-success/next-attempt estimates; Polimi expiry remains account-scoped. A failed manual run does not postpone the registered automatic estimate; a disabled schedule or macOS-chosen deferred retry shows no invented time. Opening the panel does no session-file read. The countdown is an estimate: the server can expire access earlier.
- Regression tests were added for these corrections, but were not compiled or executed, per the edit-only review request. Existing captures have not been regenerated or visually revalidated.
- Independent static review completed; its findings about identity capture before Undo starts, scheduler lifecycle, and a saved session loaded before the owner is known were corrected and reviewed again. No builds, tests, app launches, commits or pushes were performed during these corrections.

## Review follow-up (base f290df5, issue #347)

- Root-scoped timing: changing folders clears the previous folder's last-success time and next-attempt estimate. A never-synced folder shows «Non ancora sincronizzato»; failed/offline states cannot append another folder's last-update time. The scheduler may then publish a fresh estimate for the new folder.
- Offline subtitles retain «riprovo appena torna la rete» and, when known for this root, the last-update time, without also promising a scheduled retry time.
- Polimi countdown limitation (P2, documentation only): after a normal launch, a still-valid saved session can have its expiry loaded while `sessionOwner` is still nil. `RecordingsController.publishSessionExpiration()` requires Recordings enabled, access ready, and an adopted session whose `sessionOwner` matches the current WeBeep owner. Until the session file is adopted through the existing Recordings lifecycle, `sessionExpiration` stays nil and the panel hides the countdown, even though the saved session is live. Merely opening the panel does not adopt or read the session file. No Recordings code was changed for this finding.
- Accepted P2, decision deferred to integration: runs with `failures > 0` do not advance the panel's last-success time. A partial run therefore keeps the preceding fully successful run's time, or no time if none is known. This behavior is unchanged.
- Added regression coverage for folder A success → never-synced folder B (including subsequent failures) and for the offline retry subtitle; updated the existing failed-state timing expectation for offline. Tests were not compiled or executed, per the edit-only request. Existing captures have not been regenerated or visually revalidated.

## Visual fidelity pass (issue #347)

Side-by-side captures (board left, harness right) are saved as `<Board>.webp` in this folder.

- Panel glass: Liquid Glass alone was much greyer than the board's `.lgm`; the panel now lays `--glass-menu` over the glass.
- Cards: the course wash is drawn on top of the card fill, as CSS paints `background-image` over `background-color` (SwiftUI's later `.background` was behind).
- Card heading: the full name for one- or two-word names, the abbreviation otherwise (`MenuPanelModel.cardTitle`, the prototype's `short`).
- «1 nuova» / «N nuove» on the new-lesson chip; the files chip uses the page glyph; the list toggle uses three lines; a muted «Niente di nuovo» has no icon.
- Five-letter tiles (NMPDE) fit the 34 pt tile.
- Grid CTA: the detail sits beside the disc. NoRec list cards show the files chip, grid cards the corner count.
- Header icon per state as in the prototype: green for ok, norec, caughtup, pending and polimi; amber for webeep, incomplete and nofolder; grey for offline and saver.
- Polimi CTA uses the person glyph.
