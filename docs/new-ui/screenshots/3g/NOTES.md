# Slice 3g: course menu and «Organizza cartelle» (#344)

Each image puts the board on the left and the app on the right. The app side comes from the isolated debug harness (`--ui-preview --shell-preview --page=course`, Italian, synthetic data only), not from a Release build or the installed app.

| Image | Board | Harness flags |
|---|---|---|
| `AppSheetOrganize.webp` | AppSheetOrganize (step 1, Scegli) | `--organize=1` |
| `AppOrganize2.webp` | AppOrganize2 (step 2, Anteprima) | `--organize=2` |
| `AppOrganize3.webp` | AppOrganize3 (step 3, Sposto, dark) | `--organize=3 --gallery-scheme=dark` |
| `AppOrganize4.webp` | AppOrganize4 (step 4, Fatto) | `--organize=4` |
| `AppUnsync.webp` | AppUnsync | `--unsync` |

The sheet uses the synthetic NAML plan from board 2: 10 of 14 files move and progress stands at 6 of 10.

## Known differences

- **Page behind the sheet.** The harness has no synthetic course page with lessons and materials, so the page behind each sheet is the plain course page. For the same reason, «Non sincronizzare più» shows the harness's temporary path instead of `~/Documents/Polimi/NMPDE`.
- **Boards not captured.**
  - AppCourseMenu and AppMenuView are native `NSMenu`s, which `screencapture -l` cannot capture on their own.
  - AppCourseOrganized needs a course whose files were really moved into week folders, and the harness has no such course.
- **Colour picker.** «Colore» is a native submenu of checkable colour names, not the board's row of swatches, because SwiftUI menus cannot hold custom views.
- **«Sincronizza solo questo corso».** The item is present but disabled, because the app cannot sync a single course yet.
- **«Cartelle dei moduli…».** This ghost link in step 1, shown when «per modulo» is chosen, is not on the board. It keeps the existing per-module folder editor reachable.
- **Step 4 «Annulla».** It opens a new preview of returning to the previous layout. It never moves files back without that preview.
- **Folder order.** «Adesso» lists folders alphabetically, not in WeBeep's section order.
- **Unsync alert icon.** The icon is the course's abbreviation tile, not the board's artwork.
- **Text wrapping.** Line breaks differ slightly from board 4 at the default window width.
