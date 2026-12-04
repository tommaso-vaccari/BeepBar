# Slice 3h: Settings (#345)

Images are the app rendered offscreen by the isolated debug harness
(`--ui-preview --shell-preview --page=settings --tab=<tab> [--gallery-scheme=dark] [--forget] --snapshot=<png>`,
sample controller, no account, no network, no Release build). They are the app only: no side-by-side
board composition was made, and the window backdrop/glass in an offscreen render is approximate.
Files: AppSettings (General, light), AppSettingsDark (General), AppSettingsSync, AppSettingsLessons
(dark), AppSettingsAccount (the forget-study-data alert), AppSettingsAdvanced. The Account tab
image shows only the alert because the scrim covers the window in the offscreen render.

## Where today's settings live (no setting removed, no new persisted format)
- General: language, open at login, materials folder (Show/Change), background-activity link.
- Sync: automatic sync, frequency, Data Saver, notifications and the system-settings link.
- Lessons: show recordings, Polimi sign-in link, audio enhancement (new popup over the player's two keys),
  default speed (player's `recordingPlayerSpeed`).
- Account: site, status, verify, sign in/out, Polimi sign-in and email, forget study data, retries.
- Advanced: automatic updates, version, check for updates, terminal command, CLI docs, privacy notice,
  saved data and connections, privacy contact.

## Differences from the boards, and why
- Read-only rows (shown, not bound, disabled): Appearance, menu-bar panel list/grid, progress style, the
  90% completion threshold, the 10 s skip, the Control Center toggle. Today they have no preference.
- Omitted: "File esclusi" and "Organizzazione delle cartelle" (no feature behind them), the course-list
  timestamp and the Polimi expiry countdown (no data source).
- Default speed applies from the next player, not a lecture already playing.
- Kept today's wording where it differs: Risparmio dati, Notifiche, the forget alert; "Controlla
  automaticamente gli aggiornamenti" (not "Installa gli aggiornamenti da solo"); "Copia il comando".
- Typo fixed: "Una sottocartella".
- Tab icons are SF Symbols, not the prototype's line icons.
- Window: 680 pt wide, not resizable, as tall as the tab; frame autosave renamed to `.v2`.
