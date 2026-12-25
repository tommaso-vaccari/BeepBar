# Baseline delle prestazioni dell'app

Numeri da confrontare prima e dopo un cambiamento (wave 6, #349). Misura l'app vera, con i dati veri: nessun permesso di Accessibilità o registrazione schermo.

## Condizioni

Stesso Mac, alimentatore collegato, nessuna build o test in corso (lo script rifiuta di partire), Mac lasciato fermo durante la misura. Non misurare subito dopo il risveglio.

## Comandi

Dalla radice del repository. Serve una build Release che contenga `--perf-cycle`, e BeepBar chiusa.

```bash
xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO
```

Poi ffmpeg e gli helper presi dall'app installata, e la firma ad-hoc:

```bash
app=build/Release/Beepbar.app
ditto /Applications/Beepbar.app/Contents/Helpers $app/Contents/Helpers
ditto /Applications/Beepbar.app/Contents/Resources/FFmpeg $app/Contents/Resources/FFmpeg
codesign --force --deep --sign - $app/Contents/Frameworks/Sparkle.framework
codesign --force --sign - --identifier io.github.tvaccari.beepbar.ffmpeg $app/Contents/Helpers/ffmpeg
codesign --force --sign - --identifier io.github.tvaccari.beepbar $app
```

```bash
scripts/perf/perf-baseline.sh --state all --app "$PWD/build/Release/Beepbar.app" --sha <sha>
```

Senza interventi, circa 9 minuti: backup di dati e preferenze in `~/Beepbar-backup-*-perf/`, poi 3 campioni, ognuno con un avvio con finestra (tempi di avvio, finestra aperta, ridotta a icona) e uno senza (solo barra dei menu). Alla fine riapre l'app installata. La build di prova usa i dati veri e parte senza aggiornamenti automatici. Non toccare il Mac durante la misura.

In questa UI chiudere la finestra la riduce nel Dock: lo stato "solo barra dei menu" (`closed`) è quello di un avvio senza finestra.

Per misurare a mano un solo stato dell'app installata: `scripts/perf/perf-baseline.sh --state open|minimized|closed --sha <sha>`.

Confronto fra due risultati (esce con 1 se qualcosa peggiora oltre il 15%):

```bash
scripts/perf/perf-compare.sh perf/baseline/<vecchio>.json perf/baseline/<nuovo>.json
```

## Cosa viene misurato

| Chiave | Significato |
|---|---|
| `launch_to_menu_bar_ms` | da `open` all'icona nella barra dei menu |
| `launch_to_window_requested_ms` | da `open` alla richiesta della finestra (serve `--open-window`, nella build); non è il primo fotogramma |
| `launch_to_saved_courses_ms` | elenco corsi salvato ripristinato |
| `launch_to_first_recordings_ms` | primo elenco registrazioni ricevuto |
| `launch_to_courses_ms` | elenco corsi confermato da Moodle |
| `launch_to_first_archive_request_ms` | inizio del primo ingresso nell'archivio RecMan |
| `first_archive_entry_ms` | durata di quell'ingresso (limite 30 s; l'esito è nelle `notes`) |
| `idle_<stato>_cpu_percent` | mediana su campioni di 5 s, percentuale di un core |
| `idle_<stato>_rss_mb`, `_footprint_mb` | mediane sugli stessi campioni |
| `idle_<stato>_wakeups_per_s` | media sulla finestra |

L'RSS è quello del solo processo BeepBar: i processi WebKit non sono inclusi.

I tempi di avvio sono mediane di 3 processi nuovi; "a freddo" qui vuol dire processo nuovo, con la cache del disco ancora calda. Una build senza i signpost più recenti lascia vuote le relative chiavi.

Ogni avvio salva in `PerformanceReports/` (ignorata da git) la traccia debug dell'ingresso in archivio, utile quando va in timeout.
