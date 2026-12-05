# Slice 3h: Settings (#345)

Images are side by side, board on the left and the app on the right, in Italian, taken from the real
isolated harness window (`BeepbarGlass`, so Liquid Glass shows), never offscreen:

```sh
xcrun vtool -set-build-version macos 14.0 27.2 -replace -output .build/debug/BeepbarGlass .build/debug/Beepbar
codesign --force -s - .build/debug/BeepbarGlass
.build/debug/BeepbarGlass --ui-preview --shell-preview --page=settings --tab=general|sync|lessons|account|advanced \
    [--gallery-scheme=dark] [--forget] -AppleLanguages "(it)"
screencapture -o -l<windowid> app.png   # id printed as shell-preview-window <n>; then cwebp -q 92 -m 6
```

Files: AppSettings (Generali, light), AppSettingsDark (Generali), AppSettingsSync, AppSettingsLessons
(dark), AppSettingsAccount (with the «Dimenticare i dati di studio?» alert), AppSettingsAdvanced. The
harness window is not key, so its traffic lights and title look inactive, and the title sits left in
this macOS. The Advanced image shows a fixed sample path (`/Applications/BeepBar.app`) set by the preview harness only. The offscreen
`--snapshot` path stays in the harness but is no longer used as proof.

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
- Privacy group: the mockup's sentences «Le credenziali restano nel Portachiavi» and «BeepBar parla solo con
  WeBeep e Polimi. Nessuna statistica d'uso.» are not true (credentials are in the token file, recordings
  reach Webex, updates reach GitHub), so today's rows are shown instead: «Informativa privacy», «Dati salvati
  e collegamenti esterni», «Contatta per la privacy», with the link to the bundled notice.
- Speed and audio popups read the preferences at render and refresh when they change, so a choice made in the
  player shows in an open Settings window.
- The tab label «Sincronizzazione» shrinks slightly (min scale 0.8) instead of being cut.
- Typo fixed: "Una sottocartella".
- Tab icons are SF Symbols, not the prototype's line icons.
- Window: 680 pt wide, not resizable, as tall as the tab; the saved frame name is unchanged, so the window reopens where it was; only its size is recomputed.
