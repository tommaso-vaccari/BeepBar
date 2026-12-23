# Nuove regole di sincronizzazione per la nuova interfaccia (onda 5, #348)

**Stato: approvata dal proprietario il 4 dic 2026. Sezioni 1–3 implementate nel Core (ancora senza interfaccia).** Questo documento specifica le tre regole di sincronizzazione introdotte dal mockup ([piano](../new-ui-plan.md) §3–§4, tavole `AppCourseRename`, `AppCourseCtx`, `AppCourseTrash`, `AppCourseExcluded`, `AppSheetOrganize`, `AppOrganize2–4`, `AppCourseOrganized`):

1. **Rinomina e spostamento seguiti**: un file che rinomini o sposti continua a essere sincronizzato invece di essere riscaricato.
2. **Cestino = escluso**: un file che metti nel Cestino da BeepBar non viene più scaricato, con Annulla (⌘Z) e «Scarica di nuovo».
3. **Organizza «per settimana»**: le cartelle di un corso possono seguire le settimane del corso invece delle sezioni di WeBeep.

La versione inglese è [`sync-rules.en.md`](sync-rules.en.md); le due hanno lo stesso contenuto. Le risposte del proprietario alle domande aperte sono registrate nell'[ultima sezione](#decisioni). Finché il codice non esiste, [`sync-behavior.en.md`](../sync-behavior.en.md) resta la descrizione di ciò che BeepBar fa: la PR che implementa ogni regola sposta lì la parte visibile all'utente con il marcatore **[unreleased]** (vedi [Cosa cambia in sync-behavior](#cosa-cambia-in-sync-behavior)).

## Perché queste regole sono sicure: il modello che estendono

Oggi un file seguito è una coppia *(file su Moodle, baseline)*. La baseline registra il posto sul disco (`items.relative_path`), il contenuto che BeepBar ha scaricato l'ultima volta (`base_sha256`) e la revisione di Moodle (`remote_revision`). Ogni sincronizzazione confronta tre cose: **base** (la baseline), **locale** (il file nel posto della baseline) e **remoto** (ciò che mostra Moodle). La regola sui contenuti non cambia mai: il file locale viene sostituito solo quando locale = base; quando sono cambiati entrambi i lati, è un conflitto.

Ciò che oggi rende "cancellato" un file rinominato è solo che il posto fa parte dell'identità: nel posto della baseline non c'è niente, quindi il file manca e viene riscaricato. Le tre regole cambiano solo *dove* sta un file e *se* è voluto, mai la regola sui contenuti:

| Regola | Cosa cambia nel modello | Cosa non cambia |
|---|---|---|
| Rinomina/spostamento seguiti | Il posto della baseline cambia insieme al file, in un solo passo atomico; l'identità è il file su Moodle, non il percorso | Contenuti base, locale e remoto; conflitti; mai sovrascrivere |
| Escluso | Un nuovo stato: il file su Moodle è noto, sul disco non c'è niente e non si scarica niente | Moodle viene comunque letto per intero; niente viene cancellato per sempre |
| Per settimana | Il posto di un file *nuovo* si calcola da una data invece che da sezione e modulo | I file già sul disco si spostano solo con Organizza, con anteprima, come oggi |

## Garanzie

Le garanzie 1–4 di [`sync-behavior.en.md`](../sync-behavior.en.md) restano come sono. Se ne aggiungono due:

5. **Un file seguito che rinomini o sposti resta lo stesso file.** Le tue modifiche, un conflitto aperto e i successivi aggiornamenti da Moodle lo seguono nel nuovo posto e con il nuovo nome.
6. **Un file che metti nel Cestino da BeepBar non torna da solo.** Lo riportano solo Annulla, rimetterlo tu al suo posto, o «Scarica di nuovo».

La garanzia 4 copre anche queste regole: il primo avvio dopo l'aggiornamento non cambia niente; ogni corso parte come «Come su WeBeep»; i file rinominati o cancellati prima dell'aggiornamento mantengono il comportamento di oggi finché non succede loro qualcosa di nuovo.

## Termini

- **Nome tuo**: un file seguito che hai rinominato. La sua cartella segue ancora le regole del corso.
- **Posto tuo**: un file seguito che hai spostato in un'altra cartella.
- **File escluso**: un file di Moodle che hai messo nel Cestino da BeepBar. BeepBar lo conosce, non lo scarica e lo elenca sotto «Esclusi».
- **Disposizione**: per corso, «Come su WeBeep» (i percorsi di oggi, comprese le cartelle dei moduli di «Organizza cartelle»), «Per modulo» (le cartelle per modulo di Moodle di oggi, da «Organizza cartelle») o «Per settimana».
- **Identità del file**: ciò che il disco usa per distinguere un file da un altro attraverso le rinomine: dispositivo e inode su macOS, numero di serie del volume e file ID su NTFS. Una rinomina o uno spostamento sullo stesso disco la conservano; una copia o un salvataggio che sostituisce il file no.

---

## 1. Rinomina e spostamento seguiti

### 1.1 Dentro BeepBar

Dove: rinomina in linea (⏎) nei Materiali del corso, in Quick Look, «Rinomina» e «Sposta in» del menu contestuale (altre cartelle dello stesso corso).

| Situazione | Cosa fa BeepBar | Cosa vedi |
|---|---|---|
| Rinomini un file seguito e il nome è libero | Lo rinomina sul disco; resta seguito con il nuovo nome | Avviso «Rinominato in «…» · resta sincronizzato», con Annulla |
| Lo sposti in un'altra cartella del corso («Sposta in») | Lo sposta; resta seguito nel nuovo posto, che diventa *posto tuo* | Avviso «Spostato in «…» · resta sincronizzato», con Annulla |
| Il file ha modifiche tue | Lo stesso; le modifiche restano ed è ancora "Modifiche tue" | Come sopra |
| Il nome è già preso (un file o una cartella, seguiti o no, compreso un file seguito che ora manca dal disco) | Non cambia niente | Il campo dice che il nome è preso e resta aperto |
| Il nome non è valido (vuoto, `/`, `:` sul Mac; su Windows `< > : " / \ \| ? *`, punto o spazio finale, `CON`, `PRN`, `AUX`, `NUL`, `COM1–9`, `LPT1–9`) o è troppo lungo | Non cambia niente | Il campo spiega perché |
| Cambiano solo maiuscole e minuscole (`slide.pdf` → `Slide.pdf`) | Lo rinomina, anche sui dischi che non distinguono le maiuscole | Come una rinomina |
| Cambia l'estensione | Chiede prima conferma, come il Finder; il campo seleziona solo il nome, senza l'estensione | — |
| **[non rilasciato]** Il file ha un conflitto aperto | Rinomina o «Sposta in» sposta la tua copia; il conflitto la segue, anche con Annulla. «Sposta nel Cestino» resta disattivato | Il nuovo nome o la nuova cartella; il conflitto resta aperto al nuovo percorso |
| Una voce sotto Da risolvere | Rinomina, «Sposta in» e «Sposta nel Cestino» sono disattivati | «Risolvi prima la scelta in Novità» |
| Il file è cambiato o sparito da quando la pagina lo mostrava | Non cambia niente (garanzia 3) | Il motivo, e la pagina si aggiorna |
| Un file che BeepBar non segue (uno tuo) | Una normale rinomina o spostamento, come nel Finder; nessun effetto sulla sincronizzazione | — |
| È in corso una sincronizzazione | L'azione aspetta l'operazione sul file in corso e poi parte; non scrive mai insieme alla sincronizzazione, e la sincronizzazione ricontrolla il file prima di toccarlo | Il nuovo nome compare quando è sul disco |

### 1.2 Nel Finder o in Esplora risorse

L'issue chiede che siano seguite anche le rinomine e gli spostamenti fatti fuori da BeepBar. BeepBar se ne accorge alla sincronizzazione successiva, dall'identità del file.

| Situazione | Cosa fa BeepBar | Cosa vedi |
|---|---|---|
| Rinomini o sposti un file seguito dentro la cartella del suo corso | Alla sincronizzazione successiva lo trova dall'identità e continua a seguirlo lì; non scarica niente | Niente: è stata una tua azione |
| Lo rinomini e lo modifichi prima della sincronizzazione successiva | Riconosciuto lo stesso: è un file seguito con modifiche tue | "Modifiche tue" |
| Rinomini la cartella di un modulo o di una sezione | Ogni file al suo interno viene riconosciuto. Se tutti i file seguiti di un modulo di Moodle sono finiti nella stessa nuova cartella, quella diventa la cartella del modulo, così ci finiscono anche i suoi file nuovi | Niente |
| Lo sposti fuori dalla cartella del suo corso (un altro corso, fuori dalla cartella di BeepBar, la Scrivania) | Non riconosciuto: come oggi, viene riscaricato nel posto di prima; la copia spostata è tua | "Nuovi" |
| Lo metti nel Cestino, o lo cancelli, dal Finder o da Esplora risorse | Come oggi: riscaricato | "Nuovi" |
| Lo duplichi | L'originale resta seguito; la copia è tua | — |
| Un'app lo ha salvato con un altro nome scrivendo un file nuovo (identità nuova) | Non riconosciuto: come oggi | "Nuovi" |
| Un file seguito da una versione precedente, di cui BeepBar non ha ancora registrato l'identità | Riconosciuto solo dal contenuto: uno, e uno solo, file non seguito della cartella del corso con la stessa dimensione ed esattamente il contenuto scaricato. Altrimenti come oggi | — |

Il riconoscimento legge la cartella del corso solo quando un file seguito di quel corso manca dal suo posto; una sincronizzazione senza file mancanti non legge niente più di oggi. Un file che BeepBar non riesce a leggere (permessi, un file nel cloud non scaricato) non viene mai preso per buono.

### 1.3 Cosa segue il file dopo

| Evento | Nome tuo (stessa cartella) | Posto tuo (altra cartella) |
|---|---|---|
| Il professore lo aggiorna, non l'hai modificato | Sostituito al suo posto, mantiene il tuo nome | Lo stesso |
| Il professore lo aggiorna, l'hai modificato | Conflitto al suo posto; la copia di Moodle accanto, come oggi | Lo stesso |
| Moodle rinomina il file (risorsa con un solo file) | Il tuo nome resta | Il tuo nome resta |
| Moodle lo sposta (sezione, modulo rinominato) | Va nella nuova cartella con il tuo nome (la regola di oggi per una copia numerata, 4.1) | Resta dove l'hai messo |
| Moodle lo rimuove | Voce sotto Da risolvere nel suo posto attuale (4.3) | Lo stesso |
| «Usa la versione remota» in un conflitto | La versione di Moodle prende il suo posto e nome attuali | Lo stesso |
| Organizza (qualunque disposizione) | Si sposta con la disposizione, mantiene il tuo nome | Resta dove l'hai messo |
| Voci sotto Da risolvere che lo riguardano | Seguono il file: il percorso che mostrano è quello nuovo | Lo stesso |

**Annulla (⌘Z) di una rinomina o di uno spostamento**: rimette il nome e la cartella di prima se il file nel nuovo posto è ancora lo stesso (identità) e il posto di prima è libero; altrimenti non cambia niente e dice perché. Funziona anche dopo una sincronizzazione: il contenuto resta quello che è, aggiornamenti compresi. La cronologia di Annulla dura finché BeepBar è aperto, come nel Finder.

### 1.4 Dati

- `items.relative_path` segue il file: alla baseline non serve altro per continuare a seguirlo. Una versione precedente di BeepBar lo legge e continua a seguire il file nel nuovo posto.
- Nuove colonne in `items`: `local_device`, `local_inode` (identità; vuote per le baseline precedenti, riempite al prossimo download, adozione o controllo del file) e `user_placement` (`NULL`, `renamed` o `placed`).
- **[non rilasciato]** Nuovo giornale `pending_local_moves` (`root_id`, `remote_id`, `from_path`, `to_path`, identità, la collocazione da registrare, `origin` = `app` | `undo`): scritto prima di una rinomina fatta da BeepBar; poi rinomina e aggiornamento della baseline si confermano in una sola transazione, che aggiorna anche `remote_changes.relative_path` di quel file, così un conflitto aperto segue la sua copia locale (D5). Il giornale tiene l'identità, non il contenuto: una rinomina non cambia mai il contenuto e il file può essere modificato. Uno spostamento trovato nel Finder o in Esplora file non scrive nulla su disco, quindi non serve un giornale: si conferma in una sola transazione al sync successivo. Annulla di un file seguito controlla che al nuovo posto ci sia ancora quel file seguito, non la sua identità, così funziona anche dopo un aggiornamento da Moodle (che installa una copia nuova).
- Uno spostamento riconosciuto nel Finder non scrive niente sul disco: solo la transazione.

### 1.5 Interruzione

Come per gli spostamenti che seguono Moodle (4.1): al riavvio una voce del giornale si risolve guardando il disco. Se il file (stessa identità) è ancora in `from_path`, la rinomina non è avvenuta e la voce viene scartata. Se è in `to_path`, la baseline va lì, modificato o no. Se non è in nessuno dei due posti, la baseline resta com'è e valgono le regole normali (riconoscimento, poi nuovo download). Le modifiche restano in ogni caso.

---

## 2. Cestino = escluso

### 2.1 Mettere nel Cestino

| Situazione | Cosa fa BeepBar | Cosa vedi |
|---|---|---|
| «Sposta nel Cestino» (⌘⌫) su un file seguito | Lo manda nel Cestino di macOS o nel Cestino di Windows; il file di Moodle diventa escluso e non viene più scaricato | Avviso ««…» nel Cestino · non verrà più scaricato» con Annulla; la riga esce dai Materiali e compare sotto «Esclusi» |
| Il file ha modifiche tue | Lo stesso: la tua versione è nel Cestino, recuperabile | La riga sotto Esclusi dice che aveva modifiche tue |
| Il Cestino non può prenderlo (su Windows: un'unità senza Cestino, un file oltre la sua dimensione massima, un percorso oltre i 260 caratteri; sul Mac: un volume senza Cestino) | Il file resta dov'è, niente viene escluso; non viene mai cancellato per sempre | Il motivo |
| Il file è cambiato dopo il controllo, o è aperto in un programma che lo blocca (Windows) | Non cambia niente (garanzia 3) | Il motivo |
| Conflitto aperto o voce sotto Da risolvere | Disattivato | «Risolvi prima la scelta in Novità» |
| Un file che BeepBar non segue | Un normale spostamento nel Cestino; niente viene escluso | Avviso senza «non verrà più scaricato» |
| Più file selezionati | Ognuno per conto suo, con le regole sopra; un solo Annulla per tutti | I file che non è stato possibile spostare sono elencati |

### 2.2 Mentre un file è escluso

| Evento | Cosa fa BeepBar | Cosa vedi |
|---|---|---|
| Il professore lo aggiorna | Non scarica niente; manda una notifica per ogni nuova revisione, che apre gli Esclusi del corso. Come le altre notifiche, nessuna se sono spente nelle Impostazioni | Notifica ««…» (escluso) è stato aggiornato su WeBeep»; sotto Esclusi: «Aggiornato su WeBeep il …» con «Scarica di nuovo» |
| Moodle lo sposta | Niente | — |
| Moodle lo rimuove (corso letto per intero, come in 4.3) | Dimentica l'esclusione | La riga esce da Esclusi |
| Moodle lo carica di nuovo con lo stesso contenuto (riconosciuto come in 4.2) | L'esclusione passa alla nuova copia | Sempre sotto Esclusi |
| Arriva un altro file con lo stesso nome nello stesso posto | Lo scarica con il suo nome: un file escluso non occupa più il suo posto | "Nuovi" |
| Lo rimetti tu dal Cestino («Ripristina»), al suo posto, stessa identità | Alla sincronizzazione successiva torna seguito, come dopo Annulla, modifiche comprese | La riga esce da Esclusi |
| Al suo posto ora c'è un altro file | È tuo, non seguito; l'esclusione resta | — |
| Disattivi e riattivi il corso | Le esclusioni restano | — |
| Disconnessione, cambio di università o di account | Le esclusioni vengono cancellate con il resto dei dati di quell'account. **[non rilasciato, #464]** Nell'engine condiviso restano alla cartella e al suo proprietario: vedi «Folder ownership» in [`sync-behavior.en.md`](../sync-behavior.en.md#folder-ownership) | — |

### 2.3 Annulla (⌘Z, o Annulla nell'avviso)

- Riporta il file dal Cestino al suo posto e lo segue come prima, con la stessa baseline: un file modificato resta modificato.
- Solo se l'elemento è ancora dove l'ha messo il Cestino, con la stessa identità, e il suo posto è libero. Le cartelle mancanti vengono ricreate. Altrimenti non cambia niente: «Non è più nel Cestino: usa «Scarica di nuovo»» oppure «Al suo posto ora c'è un altro file».
- Dopo una sincronizzazione funziona allo stesso modo. Poiché la baseline è quella di prima, la sincronizzazione successiva applica un aggiornamento di Moodle arrivato nel frattempo con le regole di sempre: sostituito se non l'avevi modificato, un conflitto se sì.
- La cronologia dura finché BeepBar è aperto. Dopo un riavvio restano rimetterlo tu dal Cestino (2.2) o «Scarica di nuovo».

### 2.4 «Scarica di nuovo»

- Toglie l'esclusione; il file arriva alla sincronizzazione successiva, come dice il mockup («torna alla prossima sincronizzazione»).
- Va dove deve stare *adesso*: la posizione attuale su Moodle e la disposizione attuale del corso, con un numero se il nome è preso.
- Se nel frattempo hai rimesso la tua copia in quel posto (stessa identità, o esattamente il contenuto scaricato l'ultima volta), torna seguita e non si scarica niente.

### 2.5 Dati

- Nuova tabella `excluded_items`: `root_id`, `course_id`, `remote_id`, `module_id`, `relative_path` (posto al momento del Cestino), `base_sha256`, `remote_revision`, posizione su Moodle, `local_sha256` e `locally_modified` (ciò che è andato nel Cestino), `trash_location` e la sua identità (dove l'ha messo il Cestino; può essere ignota), `latest_remote_revision` (per «Aggiornato su WeBeep»), `notified_revision` (la revisione già notificata, così ogni aggiornamento è notificato una volta sola), `excluded_at`, `phase` (`trashing` | `excluded`). Chiave primaria `(root_id, remote_id)`.
- Ordine: (1) riga con `phase = trashing` (giornale); (2) Cestino; (3) una transazione cancella la riga di `items` e imposta `phase = excluded` con la posizione nel Cestino.
- Il pianificatore salta ogni file di Moodle con una riga `excluded`: nessun download, nessun nome riservato, niente in Novità.
- Una versione precedente ignora la tabella: vede un file di Moodle senza baseline e lo riscarica ("Nuovi"). Nessun dato va perso. Se poi la nuova versione trova sia una baseline sia un'esclusione per lo stesso file, vince la baseline (il file è sul disco ed è seguito) e l'esclusione viene scartata.

### 2.6 Interruzione

Una riga `trashing` trovata all'avvio: se il file (stessa identità) è ancora al suo posto, il Cestino non è avvenuto: la riga viene cancellata e la baseline resta. Se non c'è più, l'esclusione viene completata; senza una posizione nota nel Cestino, Annulla non è disponibile, ma rimetterlo tu (2.2) viene comunque riconosciuto dall'identità.

---

## 3. Organizza «per settimana»

### 3.1 A quale settimana appartiene un file

- **Data del file**: **[non rilasciato]** La data è il giorno in cui il professore ha pubblicato il file su Moodle (`timecreated`). Se è assente, zero, nel futuro o prima del 2000, BeepBar usa la data di ultima modifica che Moodle indica quando il file riceve la sua settimana (dal 2000 in poi, ammettendo fino a un giorno nel futuro rispetto a quel momento). Se anche quella data non è utilizzabile, usa il giorno in cui BeepBar ha visto il file per la prima volta, salvato in `remote_observations.first_seen_at`, anche se Organizza avviene più tardi. Le osservazioni vengono salvate con qualsiasi disposizione. Per i file senza un'osservazione salvata da una versione precedente, il primo elenco letto con questa versione stabilisce quel giorno; il giorno della prima osservazione precedente non può essere ricostruito. Le settimane salvate non vengono mai riscritte.
- **Settimana**: da lunedì a domenica, nel fuso orario del Mac (o del PC) al momento in cui il file riceve la sua settimana. Poi è fissata e salvata: un cambio di fuso orario, di lingua o un aggiornamento dell'app non sposta niente.
- **Nome della cartella**: prima la data del lunedì, poi il nome del mockup: «2025-10-06 · Settimana del 6 ott», così il Finder ed Esplora risorse, che ordinano per nome, mostrano le settimane in ordine (una differenza dal mockup approvata). La parte del nome è nella lingua dell'app quando la cartella viene creata; un cambio di lingua successivo non la rinomina. La cartella di una settimana si trova dalla settimana, non dal nome, quindi rinominarla nel Finder viene riconosciuto (1.2).
- **Dentro la settimana**: una risorsa con un solo file direttamente; i file di una cartella di Moodle in una sottocartella con il nome del modulo e i loro sotto-percorsi. I nomi già presi ricevono un numero.
- **Esami e sezioni generali**: ogni file va per settimana; la cartella «Esami» del mockup non viene ricreata indovinando dai nomi.
- **Date che non aiutano**: se l'anteprima trova tutti i file in una o due settimane (un corso caricato tutto insieme), lo dice prima di continuare: «Le date su WeBeep non distinguono le settimane di questo corso».

### 3.2 Applicare una disposizione (foglio Organizza, 4 passi)

| Situazione | Cosa fa BeepBar |
|---|---|
| Anteprima | Elenca ogni file seguito che cambia cartella («N di M file cambiano cartella»), raggruppati per destinazione, come nel mockup |
| File con nome tuo | Si spostano con la disposizione e mantengono il tuo nome |
| File nel posto tuo | Restano dove li hai messi |
| I tuoi file (non seguiti) e le cartelle che hai creato | Mai spostati |
| File modificati | Spostati solo con «Sposta anche i file con le tue note» attivo (attivo di default, come nel mockup); mai sovrascritti |
| Conflitto aperto, voce sotto Da risolvere, download non finito | Restano dove sono e sono elencati nell'anteprima; organizzare di nuovo più tardi li sposta |
| File esclusi | Niente da spostare; se riscaricati, vanno nel posto della nuova disposizione |
| Destinazione occupata da un file che BeepBar non segue | Come «Organizza cartelle» oggi: blocca l'operazione e dice quale percorso |
| Spostamento interrotto e destinazione ora occupata da una cartella o da altro | Al riavvio (o alla sincronizzazione) lo spostamento viene abbandonato: i file già spostati restano dove sono e sono seguiti lì, gli altri restano al posto di prima, il corso mantiene la disposizione precedente e niente di tuo viene toccato. La sincronizzazione prosegue |
| Spostamento (passo 3) | In background, anche con il foglio chiuso. Una sincronizzazione aspetta che finisca. Ogni spostamento è nel giornale: se BeepBar si interrompe, il riavvio lo completa, come per gli spostamenti di modulo oggi |
| Cartelle vecchie rimaste vuote | Rimosse; mai la cartella del corso, mai una cartella con qualcosa dentro |
| Annulla al passo 4, o ⌘Z | Applica la disposizione precedente con le stesse regole: è una nuova organizzazione, non una macchina del tempo. I file che hai modificato o spostato nel frattempo seguono le regole sopra |
| Moduli del corso con una cartella propria da «Organizza cartelle» | Ignorati mentre «Per settimana» è attiva; tornano con «Come su WeBeep» |

### 3.3 Dopo aver scelto la disposizione

| Evento | Cosa fa BeepBar |
|---|---|
| Materiale nuovo | Scaricato direttamente nella cartella della sua settimana; "Nuovi" |
| Aggiornamento | Al suo posto, con le regole di sempre |
| Moodle sposta la sezione o il modulo | Non si sposta niente: in «Per settimana» la cartella non dipende da questo. La nuova posizione viene registrata, così «Come su WeBeep» usa la struttura attuale di Moodle |
| Moodle rinomina una risorsa con un solo file | Il nome segue, a meno che sia un nome tuo (1.3) |
| Moodle rinomina un modulo cartella | **[non rilasciato]** I suoi file si spostano nella sottocartella con il nuovo nome del modulo dentro la settimana salvata di ciascun file, mantenendo i sotto-percorsi. I file nel *posto tuo* restano lì; i file con il *nome tuo* lo mantengono. Valgono le normali regole di spostamento e conflitto (4.1); nessuna settimana cambia |
| Caricato di nuovo con lo stesso contenuto (4.2) | Resta dov'è la tua copia, anche se la data della nuova copia cade in un'altra settimana |
| Rimosso da Moodle | Come in 4.3 |
| «Scarica di nuovo» di un file escluso | Nella cartella della sua settimana |
| Rinomini la cartella del corso | Come oggi: la disposizione è relativa alla cartella del corso |
| Aggiornamento dell'app, lingua, fuso orario | Non si sposta niente |

### 3.4 Dati

- `sync_scopes.layout` (`webeep` | `module` | `week`, default `webeep`).
- `items.week_start` (il lunedì, data ISO), fissato quando il file riceve la sua settimana per la prima volta.
- **[non rilasciato]** Il client API decodifica `timecreated` di Moodle in `RemoteFileCandidate.createdAt`; non viene salvato in `remote_observations`. L'elenco attuale fornisce le date di pubblicazione e ultima modifica al momento di assegnare la settimana.
- **[non rilasciato]** `remote_observations.first_seen_at`, per radice e id remoto: registrato al primo elenco letto con qualsiasi disposizione, comprese le anteprime di Organizza, e mai sostituito dalle osservazioni successive. Usato solo dopo le date di pubblicazione e ultima modifica descritte in 3.1.
- Nuova tabella `week_folders` (`root_id`, `course_id`, `week_start`, `folder_name`): il nome di ogni settimana si decide una volta sola.
- Spostamenti nel giornale come `pending_module_moves` / `pending_module_move_files` (con l'identità della sorgente), con lo stesso ripristino.
- **[non rilasciato]** `RemoteMovePolicy` e `LocalPathPolicy.destination` usano la cartella della settimana salvata. Con `week`, la posizione di sezione e modulo non influisce sulla destinazione, ma il nome di un modulo cartella sì: rinominarlo sposta i suoi file nella sottocartella rinominata dentro le settimane salvate, mantenendo sotto-percorsi e nomi scelti dall’utente; i file nel posto scelto dall’utente restano lì. Anche la rinomina di una risorsa con un solo file segue le normali regole. Nessuna settimana salvata viene riscritta (#369).
- Una versione precedente continua a seguire i file nei loro posti per settimana (percorsi delle baseline); i file nuovi che scarica vanno nella struttura di Moodle e restano lì quando torna la nuova versione (garanzia 4).

---

## 4. Windows

Il Core è condiviso, quindi ogni regola vale anche per Windows; le differenze sono solo nel file system.

- **Identità**: numero di serie del volume e file ID (il `FileIdentity` che il FileStore NTFS usa già). I file ID di NTFS contengono un numero di sequenza, quindi un record riusato non viene scambiato per il vecchio file.
- **Cestino**: tramite la shell, come per «Sposta nel Cestino» in 4.3. Se rifiuta (nessun Cestino su quell'unità, un file oltre la sua dimensione massima, un percorso oltre i 260 caratteri), il file resta e niente viene escluso. La posizione nel Cestino (`$Recycle.Bin\<SID>\$R…`) si legge dall'handle tenuto aperto durante lo spostamento. Annulla lo riporta indietro tramite l'handle, controllando il file ID, e rimuove anche la voce `$I…` corrispondente, così il Cestino non mostra un elemento che non c'è più. *Da verificare su Windows prima di implementare:* che rimuovere `$I…` lasci Esplora risorse coerente; altrimenti Annulla passa dal ripristino della shell.
- **Ripristina da Esplora risorse** riporta il file al percorso originale con lo stesso file ID: viene riconosciuto come in 2.2.
- **Nomi**: il campo di rinomina rifiuta i caratteri e i nomi vietati da Windows (1.1); i confronti ignorano le maiuscole, come il `comparisonKey` di oggi. Una rinomina o una cartella di settimana che porterebbe il percorso completo oltre i 259 caratteri viene rifiutata, perché il Cestino ed Esplora risorse non lo gestiscono.
- **File bloccati o di sola lettura**: un file aperto in un programma che lo blocca non viene né rinominato né messo nel Cestino (si mostra il motivo, come per gli aggiornamenti); un file di sola lettura mantiene l'attributo quando viene rinominato o spostato.
- **Oracolo di sincronizzazione (#256)**: nuovi scenari condivisi: rinomina in app; rinomina + aggiornamento remoto; rinomina + spostamento remoto (nome tuo / posto tuo); rinomina nel Finder riconosciuta; Cestino + Annulla; Cestino + aggiornamento remoto + Annulla; escluso + rimozione remota; rimesso dal Cestino; disposizione per settimana con date mancanti; cambio di disposizione con file modificati; interruzione in ogni fase del giornale. Differenze di piattaforma solo nel formato della posizione nel Cestino.

---

## 5. Cosa deve dimostrare chi implementa (livello 1)

Per ogni garanzia sopra, un test che fallisce senza di essa, e un controllo di mutazione (`scripts/mutate.sh`, in una copia usa e getta) su: il controllo dell'identità prima di adottare un file spostato; il salto dei file esclusi nel pianificatore; il ripristino di `trashing`; il controllo del posto libero in Annulla; il congelamento di `week_start`; l'opzione «Sposta anche i file con le tue note»; l'esclusione dei file non seguiti da Organizza. Revisione indipendente rispetto a questo documento e a [`sync-behavior.en.md`](../sync-behavior.en.md).

## Cosa cambia in sync-behavior

Quando il codice esiste, la PR che lo implementa aggiorna [`sync-behavior.en.md`](../sync-behavior.en.md) con **[unreleased]**:

- **Garanzie**: aggiungere la 5 e la 6.
- **§2 Cose che fai tu sul Mac**: la riga «Sposti o rinomini un file seguito dal Finder» e il paragrafo «Per spostare file…» sono sostituiti da 1.1–1.2; una nuova sottosezione per i file esclusi (2.1–2.4).
- **§4.1–4.3**: una nota che nome tuo e posto tuo seguono 1.3; i file esclusi vengono saltati.
- **§5 Cartelle e organizzazione**: le tre disposizioni e 3.2–3.3.
- **§7 Dove vedi cosa**: Esclusi nei Materiali, «File esclusi» nelle Impostazioni, Annulla, la notifica per un file escluso aggiornato; scritto nell'onda 6 insieme al resto del §7.

---

## Decisioni

Risposte del proprietario del 4 dic 2026; le regole sopra le applicano già.

| # | Domanda | Decisione |
|---|---|---|
| D1 | Fin dove BeepBar cerca un file rinominato o spostato nel Finder | Solo nella cartella del suo corso |
| D2 | Un file messo in un'altra cartella segue gli spostamenti di Moodle e le disposizioni? | No: resta dove l'hai messo (*posto tuo*) |
| D3 | La cartella di un modulo rinominata nel Finder | Diventa la cartella di quel modulo, quando dentro ci sono tutti i file seguiti del modulo |
| D4 | Un file cancellato nel Finder o in Esplora risorse | Riscaricato, come oggi; esclude solo «Sposta nel Cestino» in BeepBar |
| D5 | Rinomina, spostamento e Cestino su un file con un conflitto aperto o una voce sotto Da risolvere | **[non rilasciato]** Rinomina e spostamento sono consentiti per un conflitto aperto, che segue il file; il Cestino resta disattivato. Tutte e tre restano disattivate per una voce sotto Da risolvere |
| D6 | Un file escluso aggiornato su Moodle | Non scaricato; una notifica, una volta per ogni nuova revisione, e una nota sulla sua riga sotto Esclusi |
| D7 | Un file escluso caricato di nuovo con lo stesso contenuto | Resta escluso |
| D8 | Un file rimesso a mano dal Cestino | Torna seguito, come con Annulla |
| D9 | Nome delle cartelle di settimana | Prima la data: «2025-10-06 · Settimana del 6 ott» (differenza dal mockup approvata) |
| D10 | Sezioni d'esame o generali in «Per settimana» | Tutto per settimana, niente regole indovinate dai nomi |
| D11 | Data di un file | Data di pubblicazione su Moodle, poi la prima data vista, poi il primo avvistamento; mai gli aggiornamenti successivi |
| D12 | Significato di «Per modulo» | Come oggi: le cartelle per modulo di Moodle di «Organizza cartelle» |
| D13 | Cartelle di «Organizza cartelle» mentre «Per settimana» è attiva | Ignorate e conservate; tornano con «Come su WeBeep» |

La disposizione per settimana resta nel perimetro; il proprietario potrà riconsiderarla dopo l'implementazione.
