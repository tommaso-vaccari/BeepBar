# New sync rules for the new UI (wave 5, #348)

**Status: approved by the owner on 4 Dec 2026. Sections 1–3 implemented in the Core (no UI yet).** This document specifies the three sync rules the mockup introduces ([plan](../new-ui-plan.md) §3–§4, boards `AppCourseRename`, `AppCourseCtx`, `AppCourseTrash`, `AppCourseExcluded`, `AppSheetOrganize`, `AppOrganize2–4`, `AppCourseOrganized`):

1. **Tracked rename and move**: a file you rename or move keeps being synced instead of being downloaded again.
2. **Trash = excluded**: a file you move to the Trash from BeepBar is never downloaded again, with Undo (⌘Z) and «Scarica di nuovo».
3. **Organize «per settimana»**: a course's folders can follow the weeks of the course instead of WeBeep's sections.

The Italian version is [`sync-rules.it.md`](sync-rules.it.md); the two have the same content. The owner's answers to the open questions are recorded in the [last section](#decisions). Until the code exists, [`sync-behavior.en.md`](../sync-behavior.en.md) stays the description of what BeepBar does: the PR that implements each rule moves its user-facing part there with the **[unreleased]** marker (see [What changes in sync-behavior](#what-changes-in-sync-behavior)).

## Why these rules are safe: the model they extend

Today a tracked file is a pair *(Moodle file, baseline)*. The baseline stores the place on disk (`items.relative_path`), the contents BeepBar last downloaded (`base_sha256`) and Moodle's revision (`remote_revision`). Every sync compares three things: **base** (the baseline), **local** (the file at the baseline's place) and **remote** (what Moodle shows). The contents rule never changes: the local file is replaced only when local = base; when both sides changed, it is a conflict.

What today makes a renamed file "deleted" is only that the place is part of the identity: nothing is at the baseline's place, so the file is missing and is downloaded again. The three rules change only *where* a file lives and *whether* it is wanted, never the contents rule:

| Rule | What changes in the model | What does not change |
|---|---|---|
| Tracked rename/move | The baseline's place changes together with the file, in one atomic step; the identity is the Moodle file, not the path | Base, local and remote contents; conflicts; never overwrite |
| Excluded | A new state: the Moodle file is known, nothing is on disk, and nothing is downloaded | Moodle is still read in full; nothing is deleted for good |
| Per week | The place of a *new* file is computed from a date instead of section and module | Files already on disk move only through Organize, with preview, as today |

## Guarantees

Guarantees 1–4 of [`sync-behavior.en.md`](../sync-behavior.en.md) stay as they are. Two are added:

5. **A tracked file you rename or move stays the same file.** Your edits, an open conflict and later updates from Moodle follow it to its new place and name.
6. **A file you move to the Trash from BeepBar does not come back on its own.** Only Undo, putting it back yourself, or «Scarica di nuovo» bring it back.

Guarantee 4 also covers these rules: the first launch after updating changes nothing; every course starts as «Come su WeBeep»; files renamed or deleted before the update keep today's behaviour until something new happens to them.

## Terms

- **Your name**: a tracked file you renamed. Its folder still follows the course's rules.
- **Your place**: a tracked file you moved to another folder.
- **Excluded file**: a Moodle file you moved to the Trash from BeepBar. BeepBar knows it, does not download it and lists it under «Esclusi».
- **Layout**: per course, «Come su WeBeep» (today's paths, including the module folders of «Organizza cartelle»), «Per modulo» (today's folders per Moodle module, from «Organizza cartelle») or «Per settimana».
- **File identity**: what the disk uses to tell one file from another across renames: device and inode on macOS, volume serial number and file ID on NTFS. A rename or a move within the same disk keeps it; a copy or a save that replaces the file does not.

---

## 1. Tracked rename and move

### 1.1 Inside BeepBar

Where: inline rename (⏎) in the course's Materials, in Quick Look, the context menu's «Rinomina» and «Sposta in» (other folders of the same course).

| Situation | What BeepBar does | What you see |
|---|---|---|
| You rename a tracked file and the name is free | Renames it on disk; it stays tracked under the new name | Toast «Rinominato in «…» · resta sincronizzato», with Annulla |
| You move it to another folder of the course («Sposta in») | Moves it; it stays tracked in the new place, which becomes *your place* | Toast «Spostato in «…» · resta sincronizzato», with Annulla |
| The file has your edits | Same; the edits stay and it is still "Modifiche tue" | As above |
| The name is already taken (a file or folder, tracked or not, including a tracked file now missing from disk) | Changes nothing | The field says the name is taken and stays open |
| The name is not valid (empty, `/`, `:` on the Mac; on Windows `< > : " / \ \| ? *`, a final dot or space, `CON`, `PRN`, `AUX`, `NUL`, `COM1–9`, `LPT1–9`) or too long | Changes nothing | The field explains why |
| Only the letter case changes (`slide.pdf` → `Slide.pdf`) | Renames it, also on disks that ignore case | As a rename |
| The extension changes | Asks for confirmation first, as the Finder does; the field selects only the name, without the extension | — |
| **[unreleased]** The file has an open conflict | Rename or «Sposta in» moves your copy; the conflict follows it, including with Undo. «Sposta nel Cestino» stays disabled | The new name or folder; the conflict remains open at the new path |
| An entry under Da risolvere | Rename, «Sposta in» and «Sposta nel Cestino» are disabled | «Risolvi prima la scelta in Novità» |
| The file changed or disappeared since the page showed it | Changes nothing (guarantee 3) | The reason, and the page refreshes |
| A file that BeepBar does not track (one of yours) | A plain rename or move, as in the Finder; no sync effect | — |
| A sync is running | The action waits for the file operation in progress and then runs; it never writes at the same time as the sync, and the sync checks the file again before touching it | The new name appears once it is on disk |

### 1.2 In the Finder or in Explorer

The issue asks for renames and moves made outside BeepBar to be tracked too. BeepBar notices them at the next sync, by file identity.

| Situation | What BeepBar does | What you see |
|---|---|---|
| You rename or move a tracked file within its course folder | At the next sync it finds it by identity and keeps tracking it there; nothing is downloaded | Nothing: it was your action |
| You rename it and edit it before the next sync | Recognized all the same: it is a tracked file with your edits | "Modifiche tue" |
| You rename a module or section folder | Every file in it is recognized. If all the tracked files of a Moodle module ended up in the same new folder, that folder becomes the module's folder, so its new files go there too | Nothing |
| You move it out of its course folder (another course, outside the BeepBar folder, the Desktop) | Not recognized: as today, it is downloaded again in the old place; the moved copy is yours | "Nuovi" |
| You move it to the Trash, or delete it, in the Finder or Explorer | As today: downloaded again | "Nuovi" |
| You duplicate it | The original stays tracked; the copy is yours | — |
| An app saved it under another name by writing a new file (new identity) | Not recognized: as today | "Nuovi" |
| A file tracked by an older version, whose identity BeepBar has not recorded yet | Recognized only by contents: one, and only one, untracked file of the course folder with the same size and exactly the downloaded contents. Otherwise as today | — |

Recognition reads the course folder only when a tracked file of that course is missing from its place; a sync with nothing missing reads nothing more than today. A file BeepBar cannot read (permissions, an evicted cloud file) is never taken as a match.

### 1.3 What follows the file afterwards

| Event | Your name (same folder) | Your place (another folder) |
|---|---|---|
| The teacher updates it, you have not edited it | Replaced in its place, keeps your name | Same |
| The teacher updates it, you edited it | Conflict in its place; Moodle's copy beside it, as today | Same |
| Moodle renames the file (single-file resource) | Your name stays | Your name stays |
| Moodle moves it (section, module renamed) | Moves to the new folder with your name (today's rule for a numbered copy, 4.1) | Stays where you put it |
| Moodle removes it | Entry under Da risolvere in its current place (4.3) | Same |
| «Usa la versione remota» in a conflict | Moodle's version takes its current place and name | Same |
| Organize (any layout) | Moves with the layout, keeps your name | Stays where you put it |
| Entries under Da risolvere about it | Follow the file: the path they show is the new one | Same |

**Undo (⌘Z) of a rename or move**: puts back the previous name and folder if the file at the new place is still the same one (identity) and the old place is free; otherwise it changes nothing and says why. It works after a sync too: the contents stay what they are, updates included. The undo history lasts while BeepBar is open, as in the Finder.

### 1.4 Data

- `items.relative_path` follows the file: the baseline needs nothing else to keep tracking it. An older version of BeepBar reads it and keeps tracking the file in its new place.
- New columns in `items`: `local_device`, `local_inode` (identity; empty for older baselines, filled at the next download, adoption or check of the file) and `user_placement` (`NULL`, `renamed` or `placed`).
- **[unreleased]** New journal `pending_local_moves` (`root_id`, `remote_id`, `from_path`, `to_path`, identity, the placement to record, `origin` = `app` | `undo`): written before a rename made from BeepBar; the rename and the baseline update are then committed in one transaction, which also updates `remote_changes.relative_path` of that file, so an open conflict follows its local copy (D5). The journal holds the identity, not the contents: a rename never changes contents and the file may be edited. A move found in Finder or Explorer writes nothing on disk, so it needs no journal: it is committed in one transaction at the next sync. Undo of a tracked file checks that the file at the new place is still that tracked file, not its identity, so that it works after a Moodle update (which installs a new copy).
- A move recognized in the Finder writes nothing on disk: only the transaction.

### 1.5 Interruption

As for moves following Moodle (4.1): at the next start a journal entry is resolved by looking at the disk. If the file (same identity) is still at `from_path`, the rename did not happen and the entry is dropped. If it is at `to_path`, the baseline goes there, edited or not. If it is in neither place, the baseline stays as it is and the normal rules apply (recognition, then download again). Edits are kept in every case.

---

## 2. Trash = excluded

### 2.1 Moving to the Trash

| Situation | What BeepBar does | What you see |
|---|---|---|
| «Sposta nel Cestino» (⌘⌫) on a tracked file | Sends it to the macOS Trash or the Windows Recycle Bin; the Moodle file becomes excluded and is not downloaded again | Toast ««…» nel Cestino · non verrà più scaricato» with Annulla; the row leaves Materials and appears under «Esclusi» |
| The file has your edits | Same: your version is in the Trash, recoverable | The row under Esclusi says it had your edits |
| The Trash cannot take it (on Windows: a drive without Recycle Bin, a file over its maximum size, a path over 260 characters; on the Mac: a volume without Trash) | The file stays where it is, nothing is excluded; it is never deleted for good | The reason |
| The file changed since the check, or is open in a program that blocks it (Windows) | Changes nothing (guarantee 3) | The reason |
| Open conflict or entry under Da risolvere | Disabled | «Risolvi prima la scelta in Novità» |
| A file BeepBar does not track | A plain move to the Trash; nothing is excluded | Toast without «non verrà più scaricato» |
| Several selected files | Each one on its own, with the rules above; one Annulla for all | The files that could not be moved are listed |

### 2.2 While a file is excluded

| Event | What BeepBar does | What you see |
|---|---|---|
| The teacher updates it | Downloads nothing; sends one notification per new revision, which opens the course's Esclusi list. Like the other notifications, none while they are off in Settings | Notification ««…» (escluso) è stato aggiornato su WeBeep»; under Esclusi: «Aggiornato su WeBeep il …» with «Scarica di nuovo» |
| Moodle moves it | Nothing | — |
| Moodle removes it (course read in full, as in 4.3) | Forgets the exclusion | The row leaves Esclusi |
| Moodle uploads it again with the same contents (recognized as in 4.2) | The exclusion moves to the new copy | Still under Esclusi |
| Another file with the same name arrives in the same place | Downloads it with its own name: an excluded file no longer holds its place | "Nuovi" |
| You put it back yourself from the Trash or Recycle Bin («Ripristina» / «Put Back»), in its place, same identity | At the next sync it is tracked again, as after Annulla, edits included | The row leaves Esclusi |
| At its place there is now another file | It is yours, untracked; the exclusion stays | — |
| You turn the course off and on again | Exclusions stay | — |
| Sign-out, university or account change | Exclusions are deleted with the rest of that account's data. **[unreleased, #464]** On the shared engine they stay with the folder and its owner: see «Folder ownership» in [`sync-behavior.en.md`](../sync-behavior.en.md#folder-ownership) | — |

### 2.3 Undo (⌘Z, or Annulla in the toast)

- Brings the file back from the Trash to its place and tracks it as before, with the same baseline: an edited file is still edited.
- Only if the item is still where the Trash put it, with the same identity, and its place is free. Missing parent folders are created again. Otherwise it changes nothing: «Non è più nel Cestino: usa «Scarica di nuovo»» or «Al suo posto ora c'è un altro file».
- After a sync it works the same way. Since the baseline is the one from before, the next sync applies a Moodle update made in the meantime with the usual rules: replaced if you had not edited it, a conflict if you had.
- The history lasts while BeepBar is open. After a relaunch, putting it back from the Trash (2.2) or «Scarica di nuovo» remain.

### 2.4 «Scarica di nuovo»

- Removes the exclusion; the file arrives at the next sync, as the mockup says («torna alla prossima sincronizzazione»).
- It goes where it belongs *now*: Moodle's current placement and the course's current layout, with a number if the name is taken.
- If you have meanwhile put your copy back in that place (same identity, or exactly the contents downloaded last time), it is tracked again and nothing is downloaded.

### 2.5 Data

- New table `excluded_items`: `root_id`, `course_id`, `remote_id`, `module_id`, `relative_path` (place when trashed), `base_sha256`, `remote_revision`, Moodle placement, `local_sha256` and `locally_modified` (what went to the Trash), `trash_location` and its identity (where the Trash put it; may be unknown), `latest_remote_revision` (for «Aggiornato su WeBeep»), `notified_revision` (the revision already notified, so each update is notified once), `excluded_at`, `phase` (`trashing` | `excluded`). Primary key `(root_id, remote_id)`.
- Order: (1) row with `phase = trashing` (journal); (2) Trash; (3) one transaction deletes the `items` row and sets `phase = excluded` with the Trash location.
- The planner skips every Moodle file with an `excluded` row: no download, no reserved name, nothing in Novità.
- An older version ignores the table: it sees a Moodle file without baseline and downloads it again ("Nuovi"). No data is lost. If the new version then finds both a baseline and an exclusion for the same file, the baseline wins (the file is on disk and tracked) and the exclusion is dropped.

### 2.6 Interruption

A `trashing` row found at start: if the file (same identity) is still in its place, the Trash did not happen: the row is deleted and the baseline stays. If it is no longer there, the exclusion is completed; without a known Trash location, Annulla is not available, but putting it back yourself (2.2) is still recognized by identity.

---

## 3. Organize «per settimana»

### 3.1 Which week a file belongs to

- **Date of the file**: **[unreleased]** The date is the day the teacher published the file on Moodle (`timecreated`). If it is missing, zero, in the future or before 2000, BeepBar uses the last-modified date Moodle reports when the file gets its week (from 2000 onwards, allowing up to one day ahead of that moment). If that date is unusable too, it uses the day BeepBar first saw the file, saved in `remote_observations.first_seen_at`, even if Organize happens later. Sightings are saved in every layout. For files with no saved sighting from an older version, the first listing with this version establishes that day; their earlier first-seen day cannot be reconstructed. Stored weeks are never rewritten.
- **Week**: from Monday to Sunday, in the Mac's (or PC's) time zone at the moment the file gets its week. Then it is fixed and stored: a time zone change, a language change or an app update moves nothing.
- **Folder name**: the Monday's date first, then the mockup's name: «2025-10-06 · Settimana del 6 ott», so that the Finder and Explorer, which sort by name, list weeks in order (an approved difference from the mockup). The name part is in the app's language when the folder is created; a later language change does not rename it. A week's folder is found by its week, not by its name, so renaming it in the Finder is recognized (1.2).
- **Inside the week**: a single-file resource directly; the files of a Moodle folder in a subfolder with the module's name and their sub-paths. Names already taken get a number.
- **Exams and general sections**: every file goes by week; the mockup's «Esami» folder is not reproduced by guessing from names.
- **Dates that do not help**: if the preview finds every file in one or two weeks (a course uploaded all at once), it says «Le date su WeBeep non distinguono le settimane di questo corso» before you continue.

### 3.2 Applying a layout (Organize sheet, 4 steps)

| Situation | What BeepBar does |
|---|---|
| Preview | Lists every tracked file that changes folder («N di M file cambiano cartella»), grouped by destination, as in the mockup |
| Files with your name | They move with the layout and keep your name |
| Files in your place | They stay where you put them |
| Your files (untracked) and folders you created | Never moved |
| Edited files | Moved only with «Sposta anche i file con le tue note» on (on by default, as in the mockup); never overwritten |
| Open conflict, entry under Da risolvere, unfinished download | They stay where they are and are listed in the preview; organizing again later moves them |
| Excluded files | Nothing to move; if downloaded again, they go to the new layout's place |
| Destination taken by a file BeepBar does not track | As «Organizza cartelle» today: it blocks the operation and says which path |
| Interrupted move, and a destination now taken by a folder or any other item | The next start (or sync) gives that move up: files already moved stay where they are and are tracked there, the others stay at their old place, the course keeps its previous layout, and nothing of yours is touched. Sync then goes on |
| Moving (step 3) | In the background, even with the sheet closed. A sync waits for it to finish. Every move is journaled: if BeepBar is interrupted, the next start completes it, as for module moves today |
| Old folders left empty | Removed; never the course folder, never a folder with something in it |
| Annulla in step 4, or ⌘Z | Applies the previous layout with the same rules: it is a new organization, not a time machine. Files you edited or moved meanwhile follow the rules above |
| Course modules with their own folder from «Organizza cartelle» | Ignored while «Per settimana» is active; they return with «Come su WeBeep» |

### 3.3 After the layout is set

| Event | What BeepBar does |
|---|---|
| New material | Downloaded directly into its week's folder; "Nuovi" |
| Update | In its place, with the usual rules |
| Moodle moves the section or module | Nothing moves: in «Per settimana» the folder does not depend on it. The new placement is recorded, so «Come su WeBeep» uses Moodle's current structure |
| Moodle renames a single-file resource | The name follows, unless it has your name (1.3) |
| Moodle renames a folder module | **[unreleased]** Its files move into the subfolder with the new module name inside each file's stored week, keeping their sub-paths. Files in *your place* stay there; files with *your name* keep it. The usual move and conflict rules apply (4.1); no week changes |
| Uploaded again with the same contents (4.2) | It stays where your copy is, even if the new copy's date falls in another week |
| Removed from Moodle | As in 4.3 |
| «Scarica di nuovo» of an excluded file | Into its week's folder |
| You rename the course folder | As today: the layout is relative to the course folder |
| App update, language, time zone | Nothing moves |

### 3.4 Data

- `sync_scopes.layout` (`webeep` | `module` | `week`, default `webeep`).
- `items.week_start` (the Monday, ISO date), fixed when the file first gets a week.
- **[unreleased]** The API client decodes Moodle's `timecreated` into `RemoteFileCandidate.createdAt`; it is not stored in `remote_observations`. The current listing supplies publication and last-modified dates at week assignment.
- **[unreleased]** `remote_observations.first_seen_at`, keyed by root and remote id: recorded on the first listing in any layout, including Organize previews, and never replaced by later sightings. Used only after the publication and last-modified fallbacks described in 3.1.
- New table `week_folders` (`root_id`, `course_id`, `week_start`, `folder_name`): every week's name is decided once.
- Moves journaled like `pending_module_moves` / `pending_module_move_files` (with the source's identity), with the same recovery.
- **[unreleased]** `RemoteMovePolicy` and `LocalPathPolicy.destination` use the stored week folder. Under `week`, section and module position do not affect the destination, but a folder module's name still does: renaming it moves its files into the renamed subfolder inside their stored weeks, preserving sub-paths and user names; user-placed files stay put. Renaming a single-file resource also follows the usual rules. No stored week is rewritten (#369).
- An older version keeps tracking the files at their week places (baseline paths); the new files it downloads go to Moodle's structure and stay there when the new version returns (guarantee 4).

---

## 4. Windows

The Core is shared, so every rule applies to Windows as well; the differences are only in the file system.

- **Identity**: volume serial number and file ID (the `FileIdentity` the NTFS FileStore already uses). NTFS file IDs carry a sequence number, so a reused record is not mistaken for the old file.
- **Recycle Bin**: through the shell, as for «Sposta nel Cestino» in 4.3. If it refuses (no Recycle Bin on that drive, a file over its maximum size, a path beyond 260 characters), the file stays and nothing is excluded. The location in the bin (`$Recycle.Bin\<SID>\$R…`) is read from the handle kept open during the move. Undo moves it back through the handle, checking the file ID, and also removes the matching `$I…` entry, so the bin does not show an item that is no longer there. *To verify on Windows before implementing:* that removing `$I…` leaves Explorer consistent; otherwise Undo goes through the shell's restore.
- **Restore from Explorer** brings the file back to its original path with the same file ID: it is recognized as in 2.2.
- **Names**: the rename field refuses Windows's forbidden characters and names (1.1); comparisons ignore case, as today's `comparisonKey`. A rename or week folder that would take the full path beyond 259 characters is refused, because the Recycle Bin and Explorer cannot handle it.
- **Locked or read-only files**: a file open in a program that blocks it is neither renamed nor trashed (the reason is shown, as for updates); a read-only file keeps the attribute when renamed or moved.
- **Sync oracle (#256)**: new shared scenarios: rename in app; rename + remote update; rename + remote move (your name / your place); recognized Finder rename; trash + undo; trash + remote update + undo; excluded + remote removal; put back from the Trash; per-week layout with missing dates; layout switch with edited files; interruption in every journal phase. Platform differences only in the Trash location format.

---

## 5. What implementers must prove (level 1)

For every guarantee above, a test that fails without it, and a mutation check (`scripts/mutate.sh`, in a disposable copy) on: the identity check before adopting a moved file; the skip of excluded files in the planner; the `trashing` recovery; the free-place check of Undo; the freezing of `week_start`; the «Sposta anche i file con le tue note» toggle; the exclusion of untracked files from Organize. Independent review against this document and [`sync-behavior.en.md`](../sync-behavior.en.md).

## What changes in sync-behavior

When the code exists, the implementing PR updates [`sync-behavior.en.md`](../sync-behavior.en.md) with **[unreleased]**:

- **Guarantees**: add 5 and 6.
- **§2 Things you do on the Mac**: the rows «You move or rename a tracked file in Finder» and the paragraph «To move files…» are replaced by 1.1–1.2; a new subsection for excluded files (2.1–2.4).
- **§4.1–4.3**: a note that your name and your place follow 1.3; excluded files are skipped.
- **§5 Folders and organization**: the three layouts and 3.2–3.3.
- **§7 Where you see what**: Esclusi in Materials, «File esclusi» in Settings, Undo, the notification for an updated excluded file; written by wave 6 together with the rest of §7.

---

## Decisions

Answered by the owner on 4 Dec 2026; the rules above already apply them.

| # | Question | Decision |
|---|---|---|
| D1 | How far BeepBar looks for a file renamed or moved in the Finder | Its course folder only |
| D2 | A file put in another folder: does it follow Moodle's moves and the layouts? | No: it stays where you put it (*your place*) |
| D3 | A module folder renamed in the Finder | It becomes that module's folder, when all the module's tracked files are in it |
| D4 | A file deleted in the Finder or Explorer | Downloaded again, as today; only «Sposta nel Cestino» in BeepBar excludes |
| D5 | Rename, move and Trash on a file with an open conflict or an entry under Da risolvere | **[unreleased]** Rename and move are allowed for an open conflict, which follows the file; Trash remains disabled. All three stay disabled for an entry under Da risolvere |
| D6 | An excluded file updated on Moodle | Not downloaded; a notification, once per new revision, and a note on its row under Esclusi |
| D7 | An excluded file uploaded again with the same contents | Still excluded |
| D8 | A file put back from the Trash by hand | Tracked again, like Annulla |
| D9 | Name of week folders | Date first: «2025-10-06 · Settimana del 6 ott» (approved difference from the mockup) |
| D10 | Exam or general sections in «Per settimana» | Everything by week, no guessing from names |
| D11 | Date of a file | Moodle's publication date, then the first date seen, then the first sighting; never later updates |
| D12 | Meaning of «Per modulo» | As today: the folders per Moodle module of «Organizza cartelle» |
| D13 | Folders from «Organizza cartelle» while «Per settimana» is active | Ignored and kept; they return with «Come su WeBeep» |

The per-week layout stays in scope; the owner may reconsider it after it is implemented.
