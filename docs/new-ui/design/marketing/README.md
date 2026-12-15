# BeepBar 4.0 — launch image set

Website-ready images and clips for the BeepBar 4.0 product page, requested in issue #402.
Every file shows **sample data** from the isolated `--ui-preview` harness or the design canvas. None shows a real WeBeep account.

The PNG and video files are stored with **Git LFS** (see `.gitattributes`). Run `git lfs pull` after a checkout.

## Folders

| Folder | What | Size and background |
|--------|------|---------------------|
| `app/<lang>/<theme>/` | The **real 4.0 app**, captured from the `--ui-preview` harness. `lang` is `it` or `en`; `theme` is `light` or `dark`. | PNG @2x (Retina). The window keeps its macOS chrome and shadow on a **transparent** background. Menu-bar panels are cut out with a popover shadow. |
| `canvas/` | The design canvas "BeepBar — Mac-native redesign" (15 Dec revision in `docs/new-ui/design`), rendered with `scripts/fidelity/render-reference.sh --scale 2`. | PNG @2x, 2880×1800, as **full desktop boards** (wallpaper and menu bar included). Useful as hero shots. `manifest.json` gives each board's title. |
| `clips/<lang>/<theme>/` | Motion clips recorded from the real app at 60 fps. | `.mp4` (H.264) and `.webm` (VP9). The window sits on a plain backdrop, `#ECECEF` in light and `#141416` in dark. |

## App stills (`app/`)

| File | Screen |
|------|--------|
| `01-home-week` · `02-home-mosaic` · `03-home-semester` · `04-home-course-cards` | Home in its four layouts: Week, Mosaic, The semester, One card per course |
| `05-course` · `06-course-quicklook` | Course page with files, and Quick Look |
| `07-lecture` · `08-player` | Lecture page and the full-screen player |
| `09-watchlist` · `10-watchlist-add` | Watchlist, and adding a lesson from a Webex link |
| `11-news` | News |
| `12…15-organize-1…4` | The Organize sheet, steps 1–4 |
| `16-shortcuts` | Keyboard shortcuts sheet |
| `20-menu-panel-list` · `21-menu-panel-expanded` · `22-menu-panel-grid` · `23-menu-panel-syncing` | Menu-bar panel |
| `30-settings-appearance` · `31-settings-appearance-carta` | Settings › Appearance (Politecnico; Carta with a custom palette) |
| `32-palette-editor` · `33-palette-editor-warning` | Custom palette editor, and its contrast warning |
| `34-settings-general` | Settings › General |
| `40…45-palette-*` | Home (Mosaic) in each palette: Politecnico, Classic, Carta, Nebbia, Nitido, Aurora |
| `50…58-tour-*` | The first-launch Tour: welcome, steps 1–7 and the end card |

BeepBar 4.0 has no command palette. The "Palette" screens are the Appearance palettes (`30`–`33`, `40`–`45`), and the keyboard sheet is `16-shortcuts`.

## Clips (`clips/`)

`tour-of-pages` (Watchlist → Home → Course → News → Watchlist → Home), `home-week-entrance`, `home-mosaic-entrance`, `home-semester-entrance`, `organize-flow` (steps 1–4), `shortcuts-sheet`, `watchlist-add-sheet`.

## Regenerating

```bash
docs/new-ui/design/marketing/capture.sh            # all stills and clips (it, en × light, dark)
docs/new-ui/design/marketing/capture.sh --stills --only 01-home-week --langs en --themes dark
```

`assets.json` lists every still and clip with its harness flags. `capture.sh` needs a Retina display, Screen Recording permission and `ffmpeg`. It only ever launches the isolated harness, never an installed app. It takes the shared capture lock (`CAPTURE_LOCK`) for each window, because other sessions also capture.

The video storyboard is in `launch-video-storyboard.md`.
