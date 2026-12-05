# Workflow di sviluppo condiviso

Le modifiche ordinarie partono da `dev` aggiornata e aprono PR con base esplicita `dev`. `main` contiene le release: non aprire né integrare una PR verso `main` senza una decisione esplicita di rilascio.

## Prendere e riprendere un task

1. Leggere [Performance Plan](performance-plan.md), issue e specifiche [IT](sync-behavior.it.md)/[EN](sync-behavior.en.md). Ricontrollare il finding sul codice corrente: le righe dell’audit storico non sono riferimenti immutabili.
2. Assegnarsi la issue prima di iniziare. Nella issue indicare branch, base/SHA, dipendenze ancora aperte e criterio di completamento. Un task non assegnato resta disponibile; non assegnare colleghi senza accordo.
3. Una PR per consegna coerente. Usare branch `fix/`, `perf/`, `feature/` o `docs/` descrittivi, commit brevi in inglese con prefisso appropriato e PR in inglese con problema, modifica, verifiche e limiti. Niente attribuzione a strumenti o agenti.
4. Aggiornare la issue quando cambia lo stato. Alla pausa riportare HEAD remoto, PR, modifiche non committate, test eseguiti sullo SHA esatto, rilievi aperti, blocco e prossimo comando/passo. Non affidare informazioni indispensabili alla chat locale.
5. Prima di modificare un percorso già occupato da un’altra issue, concordare sequenza o stack. PR indipendenti verso dev; PR dipendenti non integrate verso il predecessore, con dipendenza e ordine di merge dichiarati. Dopo il merge del predecessore aggiornare e retargettare il successore verso dev, ripetendo i gate.

## Gate di consegna

- Il ciclo di consegna è definito in [AGENTS.md](../AGENTS.md#delivery-loop-rigor-proportional-to-risk): prima di iniziare si sceglie il livello di rischio della modifica (1 dati dell’utente, 2 comportamento del prodotto, 3 niente di distribuito), che decide quali verifiche servono. Qui restano le regole operative che lo completano.
- Prima del fix riprodurre il bug o misurare lo spreco. Per un bug il test si scrive prima e si vede fallire sul codice non corretto; fixture sintetiche. Le mutazioni sono richieste solo al livello 1; quelle su codice che cancella o sposta file si eseguono in una copia usa e getta. Niente stash indiscriminati o mutazioni distruttive nel checkout di lavoro.
- Misure Release confrontabili: macchina, alimentazione, termica, dataset, warm-up/campioni, comando e SHA. Distinguere latenza, CPU, main occupancy, picco memoria, statement tentati, righe e commit. Conservare risultati negativi e limiti; una misura Core non dimostra fluidità UI.
- Usare il [comando unico di confronto](benchmarks.md#reproducible-ref-comparisons-single-agent-command), che fissa SHA, isola le build e conserva prove e adattamenti espliciti del solo harness.
- Ogni PR di performance riporta il beneficio base dev → HEAD e il confronto cumulativo main → HEAD, con SHA, report, delta assoluti/percentuali e regressioni; seguire la sezione risultati obbligatori del [Performance Plan](performance-plan.md). Confronti mancanti sono dichiarati non misurati; PR documentali non applicabili.
- Review indipendente ai livelli 1 e 2: una passata sul diff finale. Dopo un P0 corretto serve una passata completa di un altro reviewer; un P1 corretto lo verifica lo stesso reviewer guardando solo la correzione; un P2 non riapre la review: si corregge, si accetta nella PR con il motivo o diventa una issue. Nuove modifiche invalidano le verifiche non più riferite all’HEAD finale.
- Installare l’hook in ogni clone con `git config --local core.hooksPath .githooks`. Test mirati durante lo sviluppo; la suite completa e la build Release girano una volta sola, al push: l’hook esegue `bash scripts/verify.sh`, unico gate condiviso con GitHub, su HEAD e checkout pulito. Se il gate fallisce solo in un test che da solo passa ed è elencato in una issue aperta sui test instabili, si riprova una volta e si annota il fallimento nella issue; se fallisce ancora, o se nessuna issue del genere è aperta, decide l’utente. Conservare `.build/` e `build/` per riusare le compilazioni incrementali. Non aggirare l’hook per consegnare. Le PR verso dev richiedono il gate sul commit inviato e il branch aggiornato con dev prima del merge; se dev cambia, aggiornare e riverificare. L’hook non impone vincoli alla creazione delle PR o ai merge dalla UI GitHub.
- I gate GitHub macOS e Linux girano sulle PR dev → main. Le PR verso dev che attivano il job Windows x64 attendono il suo esito prima del merge, per verificare DLL e chiamante C sul sistema di destinazione. I push a main conservano la costruzione/pubblicazione della release, senza ripetere i test; nessun avvio manuale. Le release attendono il verde online della PR. Per cambi al quit eseguire inoltre `scripts/quit-probe.sh`. Ogni nuovo sorgente app va registrato nel progetto Xcode.
- Verifiche Core su Linux (`scripts/linux-core-tests.sh`): feedback parziale dove manca un Mac; non sostituisce il gate macOS completo. Le suite di rete usano un trasporto sintetico in memoria e verificano anche il trasporto reale su loopback.

- Il wrapper Linux ripristina i byte originali o l'assenza di `Package.resolved`, anche dopo errori o segnali HUP/INT/TERM, senza modificare l'indice Git. I test delle immagini dei corsi girano anche su Linux. `bash scripts/test-linux-core-tests.sh` verifica queste garanzie con Swift simulato, senza eseguire la suite Linux; CI lo esegue nel job `Test`, mentre la suite Linux vera viene eseguita nel job `Linux Core` soltanto sulle PR dev → main. Il gate include anche la fixture temporanea `recordings-seen-isolated-tests.py`; le opzioni di mutazione sono controlli negativi espliciti, non test che devono passare nel gate.
- Aggiornare entrambe le specifiche se cambia il comportamento, marcando ciò che non è ancora rilasciato con **[non rilasciato]** / **[unreleased]**; CHANGELOG solo per benefici percepibili. Documentare verifiche manuali non eseguite e perché. Una indagine può chiudersi senza fix se l’esito e la decisione sono motivati.
- PR con `Closes #<issue>` solo quando copre tutti i criteri. Verificare localmente il commit aggiornato con dev, poi integrare con merge commit dopo autorizzazione. Per main attendere anche CI online verde. Non chiudere task incompleti solo perché la PR è aperta.

## CI del 19 ottobre 2026

I fallimenti esaminati erano su push di dev e sulla PR dev → main; le PR verso dev di quella giornata risultavano verdi. Non emerge dai log una prova di esaurimento RAM.

- [Run 39291313847](https://github.com/tommaso-vaccari/BeepBar/actions/runs/39291313847): asserzioni sulle preferenze nei test del menu registrazioni. Il follow-up `1dd85c8` sostituisce le fixture su disco con il double in memoria; la riproduzione locale intermittente resta non ottenuta, come descritto nel [report](reports/release-fixes-2026-10-19.md#ci-preference-fixture-follow-up).
- [Run 39310567193](https://github.com/tommaso-vaccari/BeepBar/actions/runs/39310567193) e [39310559965](https://github.com/tommaso-vaccari/BeepBar/actions/runs/39310559965): errore di compilazione Sendable nelle fixture delle notifiche, corretto in `a0c311b`. Il locale usava Xcode 27.1; il runner un toolchain differente. La verifica locale non garantisce compatibilità con ogni toolchain.
- [Run 39311241935](https://github.com/tommaso-vaccari/BeepBar/actions/runs/39311241935): timeout della foto del corso simulata. `91bf52b` rimuove il semaforo bloccante dalla fixture login sul thread condiviso URLProtocol; il commit documenta riproduzione controllata e regressione. Non era un problema del codice di produzione, ma un difetto reale del test.

## Garanzie e isolamento

- Nessuna riduzione di freschezza per migliorare i benchmark; nessuna perdita o sovrascrittura di modifiche locali, garanzie three-way, containment/no-follow, SQLite FULL, atomicità, journal e recovery conservate. Compatibilità per utenti che saltano release e rollback da valutare prima di migrazioni.
- I callback AppKit restano `nonisolated`, leggono snapshot e passano al main actor con `Task { @MainActor in … }`. Non introdurre accesso sincrono al main actor o scorciatoie di isolamento. Per il quit dal menu il lavoro asincrono finisce prima di chiamare terminate; non attendere main-actor work dentro il loop di `applicationShouldTerminate`.
- Test di UI/sessioni usano preferenze, account, DB/root e rete sintetici; niente lancio della normale build con identità/dati dell’app installata. Una prova live con account reale è un’attività manuale esplicita, non una side effect dei test.
- Test multilingua: stringhe tramite `tr`, dati bilingui persistiti compatibili; non cambiare `AppLanguage.current` globale durante test paralleli. Snapshot/cache e risultati asincroni rispettano account, sito, root e generazione.
- Rimuovere solo temporanei propri verificati. Conservare prove utili e rollback finché necessari; nessuna cancellazione di file sconosciuti, dati utente o cache utili.

## Documenti condivisi

- [Direzione e Performance Plan](performance-plan.md): obiettivi, vincoli, consegne e issue.
- [Specifica IT](sync-behavior.it.md) e [EN](sync-behavior.en.md): contratto del comportamento e criteri di conformità funzionale.
- [Benchmark](benchmarks.md): comandi e significato delle misure.
- [Verifica registrazioni](recordings-validation.md): evidenze datate e limiti; non sostituisce una validazione live corrente.
