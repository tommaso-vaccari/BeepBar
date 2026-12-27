# BeepBar — Prodotto e prestazioni

BeepBar tiene pronti i materiali dei corsi, protegge le modifiche locali e rende accessibili le registrazioni. L’app mostra subito i contenuti che conosce, aggiorna in background alla frequenza scelta ed evita lavoro a riposo. Durante la sync limita memoria, richieste e concorrenza. Stato, errori e annullamento riflettono il lavoro effettivo.

La [specifica di sync](sync-behavior.en.md) definisce le garanzie sui dati e le politiche di energia e rete. Conservare SQLite FULL, journal, installazione atomica e recupero. L’ultimo hash prima di eliminare il vecchio inode protegge dalle scritture concorrenti tramite descrittori già aperti o mmap. I test di processo non dimostrano la resistenza alla perdita di alimentazione.

## Budget indicativi

| Momento | Criterio |
|---|---|
| Riposo per 30 minuti | CPU prossima a zero, nessun risveglio/lavoro attribuibile senza scopo, zero rete e scritture fuori dai controlli/operazioni dovuti |
| Dopo 10 sync o chiusura finestra | Memoria vicina al livello stabilizzato precedente (obiettivo ±2 MB), nessun task o timer residuo non necessario |
| Avvio e menu | Icona entro 200 ms; `menuNeedsUpdate` entro 1 ms; icona coerente nello stesso turno main-actor dello stato |
| UI | Nessun blocco del main thread oltre 16 ms; misurare anche scorrimento e azioni durante la sync |
| Finestra | Key entro 250 ms a freddo / 100 ms a caldo; primo contenuto utile misurato separatamente e disponibile senza attendere rete quando già conosciuto |
| Sync invariata | ≤50 ms di lavoro locale/1.000 file; zero hash, modifiche DB e scritture non necessarie; minimo numero di richieste compatibile con la correttezza |
| File nuovi/aggiornati | Memoria indipendente dalla dimensione del file; misurare throughput, CPU e letture prima di attribuire il limite alla rete |
| Annullamento | p95 <1 s nelle fasi interrompibili, compresi file grandi; sicurezza del completamento/recupero nelle fasi atomiche |

## Budget Windows

I limiti sono quelli della [decisione #440](https://github.com/tommaso-vaccari/BeepBar/issues/440) (B1–B8). Si misurano con un comando, senza passi manuali, su un computer senza altre build o test in corso:

```powershell
./scripts/windows/measure.ps1 -Engine
```

Lo script compila l’app ottimizzata con il Core Release, la avvia su dati usa e getta e scrive `report.md` e `results.json`. È una configurazione Debug con l’ottimizzazione accesa, la sola che accetta una cartella di dati diversa da quella dell’utente. Mediana di 7 avvii (3 per pagine e pannello); la CPU a riposo viene dai cicli del processo, perché il tempo di CPU di Windows avanza a passi di 15,6 ms. Il riposo dura 60 s (la #440 chiede 10 minuti: `-IdleSeconds 600`), senza account e quindi senza sync dovute. Colonna PC: AMD Ryzen AI 7 350, 31 GB, Windows 11, alimentato, 23 dicembre 2026. Il workflow `Windows measurements` ripete tutto su un runner GitHub: più lento e rumoroso, serve a confrontarlo con sé stesso.

| | Misura | Limite Windows | PC | Riferimento macOS |
|---|---|---|---|---|
| B1 | Avvio in background fino all’icona | 300 ms | 270 ms | 200 ms |
| B1 | Avvio fino alla prima finestra | 600 ms | 559 ms | 250 ms |
| B2 | Riposo senza finestra: CPU / memoria privata | 0,05 % / 60 MB | 0,02 % / 34 MB | prossima a zero |
| B3 | Riposo con finestra: CPU / memoria privata | 0,1 % / 200 MB | 0,02 % / 80 MB | – |
| B3 | Memoria residente 30 s dopo la chiusura della finestra | 60 MB | 2,5 MB (117 MB privati) | come prima, ±2 MB |
| B4 | Modello più grande (corso con 500 file), costruzione e codifica | 2 ms | 1,78 ms | – |
| B5 | 20 corsi senza novità, CPU | 500 ms | 172 ms | – |
| B5 | Prima sync di 500 file da 64 KiB | 1/1,5 del Mac | 34,8 file/s | da misurare |
| B6 | Prima visita: corso / Impostazioni | 100 ms | 76 / 59 ms | – |
| B6 | Prima visita: Novità | 100 ms | 113 ms, prima di #847 | – |
| B6 | Visite successive: Home / Novità / corso / Impostazioni | 100 ms | 78 / 65 / 46 / 43 ms | – |
| B6 | Pannello, prima apertura con il puntatore / successive | 100 ms | 39 / 23 ms | – |
| B6 | Pannello, prima apertura da tastiera | 100 ms; fino a 120 ms accettati per la 4.1.0 (#820) | 169 ms, prima di #847 | – |
| B7 | `BeepbarCore.dll` / Core con le 18 DLL che carica | +5 % senza il sì di un maintainer | 35,6 / 92,3 MB | – |
| B8 | Uscita a riposo | 1 s | 64 ms | – |

Sul runner, misura finale prima della 4.1.0 (`dev` ffd6aab8, AMD EPYC 7763, Windows Server 2022, 27 dicembre 2026, due misure): superano il limite le prime visite di Novità (108 e 117 ms), di un corso (133 e 138 ms) e delle Impostazioni (102 e 112 ms), Home alle visite successive (119 e 124 ms: da #828 una raccolta completa del garbage collector, circa 22 ms, cade sul ritorno alla Home invece che sull’apertura del corso) e il modello più grande (2,04 e 2,09 ms). Il pannello da tastiera (106 e 112 ms) rientra nei 120 ms accettati. Il resto rientra: icona 248 e 255 ms, finestra 443 e 458 ms, visite successive di Novità, corso e Impostazioni fra 57 e 82 ms, CPU a riposo 0,01 %, memoria 16 MB senza finestra e 39 MB con la finestra, 20 corsi senza novità 188 e 172 ms, uscita 45 ms. Prima sync: 41,0 e 35,0 file/s. `BeepbarCore.dll` 42,1 MB, con le 18 DLL 98,7 MB. Il processore del runner cambia da una misura all’altra e con lui i numeri, fino al 40 %: due build si confrontano solo sulla stessa macchina. Uno sforamento è una riga `MISSED` del rapporto e un avviso del job; il job fallisce solo se una misura manca o si interrompe.

Il pannello si prepara quando il puntatore arriva sull’icona; dalla tastiera Windows non avvisa prima, e la prima apertura paga la costruzione. Prepararlo sempre all’avvio costerebbe memoria a riposo a chi non lo usa. Alla chiusura della finestra l’app restituisce a Windows le pagine residenti: 2,5 MB è ciò che resta in RAM subito dopo, 117 MB ciò che il processo tiene riservato (5 e 60 MB sul runner il 27 dicembre). Lo script non misura ancora il ritardo fra evento e schermo (B4), i fotogrammi durante lo scorrimento (B6), l’uscita durante una sync (B8) e la dimensione dell’MSI, che riporta la build dell’installer.

## Come verificare

Riprodurre lo spreco sul percorso reale. Misurare il budget interessato su fixture sintetiche e registrare nella PR scenario, hardware, commit, delta e limiti. Per valutare una release, aggiungere il confronto cumulativo con `main` quando cambia la decisione. Usare i [comandi di benchmark](benchmarks.md#reproducible-ref-comparisons-single-agent-command) e le relative verifiche di comparabilità.

Sui percorsi per file, blocco o riga, contare passaggi, chiamate, allocazioni o copie quando la riduzione è direttamente verificabile. Usare lo strato piattaforma per le primitive filesystem del Core. Mantenere le garanzie di durata e le librerie di rete di piattaforma.

## Decisioni e rapporti

- **Metadati Moodle.** La scansione completa per corso copre rimozioni, spostamenti, rinomine e visibilità. Le API incrementali valutate non coprono questi casi e non riducono le richieste. [Indagine #113](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/moodle-incremental-metadata.md).
- **Directory (R03) e migrazioni (R02).** Riutilizzare la risoluzione delle directory entro una singola chiamata, con contenimento e no-follow. Le aperture dopo migrazione sono risultate economiche e senza scritture. [Misure e condizioni per riaprire](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/performance-plan.md#indagini-con-una-condizione-precisa-per-procedere).
- **Risposte di rete.** Limitare la ricezione mentre i byte arrivano, anche quando il payload è compresso. [Validazione #102](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/metadata-response-validation.md).
- **Play fino al primo fotogramma.** Il link del player Webex di una lezione già avviata resta in memoria (per account e lezione, scade dopo due ore) e il Play successivo salta archivio e pagina di anteprima di Recman; il punto di ripresa viene richiesto insieme all'item, prima che sia pronto. Fasi e limiti in [Native recordings playback](recordings-native-playback.md#play-to-first-frame), misure con `scripts/probes/playback-synthetic.sh`. Il browser nascosto di Recman viene scaldato da segnali d'uso (app in primo piano, pannello della barra dei menu, pagina Registrazioni, risveglio con l'app in uso) per 12 minuti, mai all'avvio né con Risparmio energetico o rete a consumo.
- **Registrazioni.** [Flusso Webex e fallback](recordings-native-playback.md), [validazione storica](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/recordings-validation.md) e [indagine sullo stato delle registrazioni #114](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/recordings-acknowledgement-investigation.md).

Lo stato del lavoro vive nelle [issue](https://github.com/tommaso-vaccari/BeepBar/issues). I risultati, le schede e le decisioni precedenti sono nel [piano storico](https://github.com/tommaso-vaccari/BeepBar/blob/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/performance-plan.md) e nei [rapporti archiviati](https://github.com/tommaso-vaccari/BeepBar/tree/b032996ef9d64093920b4a70de995f27f8cbbd4c/docs/reports).
