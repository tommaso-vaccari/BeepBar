# New sync rules for the new UI (wave 5, #348)

**Status: proposal, not implemented.** This document specifies the three sync rules the mockup introduces ([plan](../new-ui-plan.md) §3–§4, boards `AppCourseRename`, `AppCourseCtx`, `AppCourseTrash`, `AppCourseExcluded`, `AppSheetOrganize`, `AppOrganize2–4`, `AppCourseOrganized`):

1. **Tracked rename and move**: a file you rename or move keeps being synced instead of being downloaded again.
2. **Trash = excluded**: a file you move to the Trash from BeepBar is never downloaded again, with Undo (⌘Z) and «Scarica di nuovo».
3. **Organize «per settimana»**: a course's folders can follow the weeks of the course instead of WeBeep's sections.

The Italian version is [`sync-rules.it.md`](sync-rules.it.md); the two have the same content. Choices that need the owner are marked **[D1]**…**[D13]** and collected in the [last section](#open-decisions) with a recommendation. Until those are settled and the code exists, [`sync-behavior.en.md`](../sync-behavior.en.md) stays the description of what BeepBar does: the PR that implements each rule moves its user-facing part there with the **[unreleased]** marker (see [What changes in sync-behavior](#what-changes-in-sync-behavior)).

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
- **Your place**: a tracked file you moved to another folder. **[D2]**
- **Excluded file**: a Moodle file you moved to the Trash from BeepBar. BeepBar knows it, does not download it and lists it under «Esclusi».
- **Layout**: per course, «Come su WeBeep» (today's paths, including the module folders of «Organizza cartelle»), «Per modulo» **[D12]** or «Per settimana».
- **File identity**: what the disk uses to tell one file from another across renames: device and inode on macOS, volume serial number and file ID on NTFS. A rename or a move within the same disk keeps it; a copy or a save that replaces the file does not.

---

## 1. Tracked rename and move

### 1.1 Inside BeepBar

Where: inline rename (⏎) in the course's Materials, in Quick Look, the context menu's «Rinomina» and «Sposta in» (other folders of the same course).

| Situation | What BeepBar does | What you see |
|---|---|---|
| You rename a tracked file and the name is free | Renames it on disk; it stays tracked under the new name | Toast «Rinominato in «…» · resta sincronizzato», with Annulla |
| You move it to another folder of the course («Sposta in») | Moves it; it stays tracked in the new place, which becomes *your place* **[D2]** | Toast «Spostato in «…» · resta sincronizzato», with Annulla |
| The file has your edits | Same; the edits stay and it is still "Modifiche tue" | As above |
| The name is already taken (a file or folder, tracked or not, including a tracked file now missing from disk) | Changes nothing | The field says the name is taken and stays open |
| The name is not valid (empty, `/`, `:` on the Mac; on Windows `< > : " / \ \| ? *`, a final dot or space, `CON`, `PRN`, `AUX`, `NUL`, `COM1–9`, `LPT1–9`) or too long | Changes nothing | The field explains why |
| Only the letter case changes (`slide.pdf` → `Slide.pdf`) | Renames it, also on disks that ignore case | As a rename |
| The extension changes | Asks for confirmation first, as the Finder does; the field selects only the name, without the extension | — |
| The file has an open conflict or an entry under Da risolvere | Rename, «Sposta in» and «Sposta nel Cestino» are disabled **[D5]** | «Risolvi prima la scelta in Novità» |
| The file changed or disappeared since the page showed it | Changes nothing (guarantee 3) | The reason, and the page refreshes |
| A file that BeepBar does not track (one of yours) | A plain rename or move, as in the Finder; no sync effect | — |
| A sync is running | The action waits for the file operation in progress and then runs; it never writes at the same time as the sync, and the sync checks the file again before touching it | The new name appears once it is on disk |

### 1.2 In the Finder or in Explorer

The issue asks for renames and moves made outside BeepBar to be tracked too. BeepBar notices them at the next sync, by file identity.

| Situation | What BeepBar does | What you see |
|---|---|---|
| You rename or move a tracked file within its course folder | At the next sync it finds it by identity and keeps tracking it there; nothing is downloaded | Nothing: it was your action |
| You rename it and edit it before the next sync | Recognized all the same: it is a tracked file with your edits | "Modifiche tue" |
| You rename a module or section folder | Every file in it is recognized. If all the tracked files of a Moodle module ended up in the same new folder, that folder becomes the module's folder, so its new files go there too **[D3]** | Nothing |
| You move it out of its course folder (another course, outside the BeepBar folder, the Desktop) | Not recognized **[D1]**: as today, it is downloaded again in the old place; the moved copy is yours | "Nuovi" |
| You move it to the Trash, or delete it, in the Finder or Explorer | As today: downloaded again **[D4]** | "Nuovi" |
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
| Moodle moves it (section, module renamed) | Moves to the new folder with your name (today's rule for a numbered copy, 4.1) | Stays where you put it **[D2]** |
| Moodle removes it | Entry under Da risolvere in its current place (4.3) | Same |
| «Usa la versione remota» in a conflict | Moodle's version takes its current place and name | Same |
| Organize (any layout) | Moves with the layout, keeps your name | Stays where you put it **[D2]** |
| Entries under Da risolvere about it | Follow the file: the path they show is the new one | Same |

**Undo (⌘Z) of a rename or move**: puts back the previous name and folder if the file at the new place is still the same one (identity) and the old place is free; otherwise it changes nothing and says why. It works after a sync too: the contents stay what they are, updates included. The undo history lasts while BeepBar is open, as in the Finder.

### 1.4 Data

- `items.relative_path` follows the file: the baseline needs nothing else to keep tracking it. An older version of BeepBar reads it and keeps tracking the file in its new place.
- New columns in `items`: `local_device`, `local_inode` (identity; empty for older baselines, filled at the next download, adoption or check of the file) and `user_placement` (`NULL`, `renamed` or `placed`).
- New journal `pending_local_moves` (`root_id`, `remote_id`, `from_path`, `to_path`, `sha256`, identity, `origin` = `app` | `detected`): written before the rename; the rename and the baseline update are then committed in one transaction, which also updates `conflicts.relative_path` and `remote_changes.relative_path` of that file.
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
| Open conflict or entry under Da risolvere | Disabled **[D5]** | «Risolvi prima la scelta in Novità» |
| A file BeepBar does not track | A plain move to the Trash; nothing is excluded | Toast without «non verrà più scaricato» |
| Several selected files | Each one on its own, with the rules above; one Annulla for all | The files that could not be moved are listed |

### 2.2 While a file is excluded

| Event | What BeepBar does | What you see |
|---|---|---|
| The teacher updates it | Downloads nothing, notifies nothing **[D6]** | Under Esclusi: «Aggiornato su WeBeep il …» |
| Moodle moves it | Nothing | — |
| Moodle removes it (course read in full, as in 4.3) | Forgets the exclusion | The row leaves Esclusi |
| Moodle uploads it again with the same contents (recognized as in 4.2) | The exclusion moves to the new copy **[D7]** | Still under Esclusi |
| Another file with the same name arrives in the same place | Downloads it with its own name: an excluded file no longer holds its place | "Nuovi" |
| You put it back yourself from the Trash or Recycle Bin («Ripristina» / «Put Back»), in its place, same identity | At the next sync it is tracked again, as after Annulla, edits included **[D8]** | The row leaves Esclusi |
| At its place there is now another file | It is yours, untracked; the exclusion stays | — |
| You turn the course off and on again | Exclusions stay | — |
| Sign-out, university or account change | Exclusions are deleted with the rest of that account's data | — |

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

- New table `excluded_items`: `root_id`, `course_id`, `remote_id`, `module_id`, `relative_path` (place when trashed), `base_sha256`, `remote_revision`, Moodle placement, `local_sha256` and `locally_modified` (what went to the Trash), `trash_location` and its identity (where the Trash put it; may be unknown), `latest_remote_revision` (for «Aggiornato su WeBeep»), `excluded_at`, `phase` (`trashing` | `excluded`). Primary key `(root_id, remote_id)`.
- Order: (1) row with `phase = trashing` (journal); (2) Trash; (3) one transaction deletes the `items` row and sets `phase = excluded` with the Trash location.
- The planner skips every Moodle file with an `excluded` row: no download, no reserved name, nothing in Novità.
- An older version ignores the table: it sees a Moodle file without baseline and downloads it again ("Nuovi"). No data is lost. If the new version then finds both a baseline and an exclusion for the same file, the baseline wins (the file is on disk and tracked) and the exclusion is dropped.

### 2.6 Interruption

A `trashing` row found at start: if the file (same identity) is still in its place, the Trash did not happen: the row is deleted and the baseline stays. If it is no longer there, the exclusion is completed; without a known Trash location, Annulla is not available, but putting it back yourself (2.2) is still recognized by identity.

---

## 3. Organize «per settimana»

### 3.1 Which week a file belongs to

- **Date of the file** **[D11]**: the day the teacher published it on Moodle (Moodle's `timecreated`). If Moodle does not give it (missing, zero, in the future, or before the year 2000), the last-modified date as BeepBar first saw it; if that is missing too, the day BeepBar first saw the file. A later update never counts: an updated file stays in its week.
- **Week**: from Monday to Sunday, in the Mac's (or PC's) time zone at the moment the file gets its week. Then it is fixed and stored: a time zone change, a language change or an app update moves nothing.
- **Folder name** **[D9]**: as in the mockup «Settimana del 6 ott», in the app's language when the folder is created; a later language change does not rename it. A week's folder is found by its week, not by its name, so renaming it in the Finder is recognized (1.2).
- **Inside the week**: a single-file resource directly; the files of a Moodle folder in a subfolder with the module's name and their sub-paths. Names already taken get a number.
- **Exams and general sections**: every file goes by week **[D10]**; the mockup's «Esami» folder is not reproduced by guessing from names.
- **Dates that do not help**: if the preview finds every file in one or two weeks (a course uploaded all at once), it says «Le date su WeBeep non distinguono le settimane di questo corso» before you continue.

### 3.2 Applying a layout (Organize sheet, 4 steps)

| Situation | What BeepBar does |
|---|---|
| Preview | Lists every tracked file that changes folder («N di M file cambiano cartella»), grouped by destination, as in the mockup |
| Files with your name | They move with the layout and keep your name |
| Files in your place **[D2]** | They stay where you put them |
| Your files (untracked) and folders you created | Never moved |
| Edited files | Moved only with «Sposta anche i file con le tue note» on (on by default, as in the mockup); never overwritten |
| Open conflict, entry under Da risolvere, unfinished download | They stay where they are and are listed in the preview; organizing again later moves them |
| Excluded files | Nothing to move; if downloaded again, they go to the new layout's place |
| Destination taken by a file BeepBar does not track | As «Organizza cartelle» today: it blocks the operation and says which path |
| Moving (step 3) | In the background, even with the sheet closed. A sync waits for it to finish. Every move is journaled: if BeepBar is interrupted, the next start completes it, as for module moves today |
| Old folders left empty | Removed; never the course folder, never a folder with something in it |
| Annulla in step 4, or ⌘Z | Applies the previous layout with the same rules: it is a new organization, not a time machine. Files you edited or moved meanwhile follow the rules above |
| Course modules with their own folder from «Organizza cartelle» | Ignored while «Per settimana» is active; they return with «Come su WeBeep» **[D13]** |

### 3.3 After the layout is set

| Event | What BeepBar does |
|---|---|
| New material | Downloaded directly into its week's folder; "Nuovi" |
| Update | In its place, with the usual rules |
| Moodle moves the section or module | Nothing moves: in «Per settimana» the folder does not depend on it. The new placement is recorded, so «Come su WeBeep» uses Moodle's current structure |
| Moodle renames a single-file resource | The name follows, unless it has your name (1.3) |
| Uploaded again with the same contents (4.2) | It stays where your copy is, even if the new copy's date falls in another week |
| Removed from Moodle | As in 4.3 |
| «Scarica di nuovo» of an excluded file | Into its week's folder |
| You rename the course folder | As today: the layout is relative to the course folder |
| App update, language, time zone | Nothing moves |

### 3.4 Data

- `sync_scopes.layout` (`webeep` | `module` | `week`, default `webeep`).
- `items.week_start` (the Monday, ISO date), fixed when the file first gets a week.
- `remote_observations.created_at` (Moodle's `timecreated`): today the API client reads only `timemodified`, so it must also decode `timecreated`.
- New table `week_folders` (`root_id`, `course_id`, `week_start`, `folder_name`): every week's name is decided once.
- Moves journaled like `pending_module_moves` / `pending_module_move_files` (with the source's identity), with the same recovery.
- `RemoteMovePolicy` and `LocalPathPolicy.destination` take the course's layout as input; under `week` the folder does not depend on section or module, so a move is possible only for a renamed single-file resource.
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

When the code exists, the implementing PR updates both [`sync-behavior.it.md`](../sync-behavior.it.md) and [`sync-behavior.en.md`](../sync-behavior.en.md), with **[non rilasciato]** / **[unreleased]**:

- **Guarantees**: add 5 and 6.
- **§2 Things you do on the Mac**: the rows «You move or rename a tracked file in Finder» and the paragraph «To move files…» are replaced by 1.1–1.2; a new subsection for excluded files (2.1–2.4).
- **§4.1–4.3**: a note that your name and your place follow 1.3; excluded files are skipped.
- **§5 Folders and organization**: the three layouts and 3.2–3.3.
- **§7 Where you see what**: Esclusi in Materials, «File esclusi» in Settings, Undo; written by wave 6 together with the rest of §7.

---

## Open decisions

Each needs the owner's answer before implementation. The recommendation comes first.

| # | Question | Recommendation | Alternative |
|---|---|---|---|
| D1 | How far does BeepBar look for a file renamed or moved in the Finder? | **Its course folder only.** It is what the course page shows; a file moved to another course would appear under the wrong course, and searching the whole folder costs more on every sync with a missing file | The whole BeepBar folder |
| D2 | A file you put in another folder: does it still follow Moodle's moves and the layouts? | **No, it stays where you put it** (*your place*). Moving it was an explicit choice; only a rename in the same folder keeps following | It follows like every other file |
| D3 | Renaming a module folder in the Finder | **It becomes that module's folder** (as «Organizza cartelle»), so new files go there too, when all the module's tracked files are in it | Each file on its own: new files recreate the old folder |
| D4 | Deleting a file in the Finder or Explorer (not from BeepBar) | **Downloaded again, as today.** A missing file is ambiguous (accidental deletion, a cloud file, a disk problem); the explicit «Sposta nel Cestino» is what excludes | Excluded as well |
| D5 | Rename, move and Trash on a file with an open conflict or an entry under Da risolvere | **Disabled until resolved.** Fewer intermediate states and no change while a choice is pending | Allowed, with the entry following the file |
| D6 | An excluded file updated on Moodle | **Silent**, shown only on its row under Esclusi | A notification or a line in Novità |
| D7 | An excluded file uploaded again with the same contents | **Still excluded** (the same recognition as 4.2) | Downloaded as new |
| D8 | A file you put back from the Trash yourself | **Tracked again, like Annulla**, if it is in its place with the same identity | It stays yours, untracked, and the exclusion stays |
| D9 | Name of week folders | **Date first: «2025-10-06 · Settimana del 6 ott»**: Finder and Explorer sort by name, and «Settimana del 13 ott» comes before «Settimana del 6 ott». A difference from the mockup, to approve | Exactly the mockup («Settimana del 6 ott»); or a number «01 · Settimana del 6 ott», which may need renumbering |
| D10 | Exam or general sections in «Per settimana» | **Everything by week**, predictable | Some sections (Esami, Generale…) keep their own folder, recognized by name |
| D11 | Date of a file | **Moodle's publication date, then the first date seen, then the first sighting**, never later updates | Last-modified date (it changes with every update and would move files) |
| D12 | «Per modulo» in the mockup means the course programme's modules («1 · Algebra lineare e SVD»), which WeBeep does not give as such; today «Organizza cartelle» works per Moodle module | **Outside this spec**: define it before slice 3g; until then «Per modulo» = today's per-module folders | Infer the programme's modules from section names |
| D13 | Folders from «Organizza cartelle» while «Per settimana» is active | **Ignored and kept**: they return with «Come su WeBeep» | Deleted when the week layout is applied |
