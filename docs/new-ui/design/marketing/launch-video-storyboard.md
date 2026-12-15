# BeepBar 4.0 — launch video storyboard

**Status:** approved by the owner on 15 Dec 2026. Production waits for the Higgsfield connector.

**Length:** 48 s. **Format:** 16:9, 3840×2160, 30 fps; a 9:16 cut-down for social can follow.
**Tone:** clean, minimal and product-first. Large type on white (light half) and near-black (dark half), real UI only, slow camera moves, soft shadows and no clutter. It borrows only the visual tone of premium Mac app reveals: no Apple logos, product names, hardware, trademarks or footage.
**Type:** Inter (or the site's own typeface), semibold headlines with short lines. No SF Pro, whose licence does not cover marketing video.
**Music:** minimal and warm. Felt piano over a soft electronic pulse, 92–100 BPM. It builds gently at shot 4, lifts at the palette montage (shot 8) and resolves on the end card. Royalty-free or licensed, with no vocals.
**Footage rule:** every UI frame comes from the real 4.0 captures in this folder (`app/`, `clips/`, `canvas/`). Generated video (Higgsfield) is used only for camera moves over those frames, transitions and abstract backgrounds. The model never redraws the UI, because generative models warp text and numbers.

| # | Time | Picture (source asset) | Copy IT | Copy EN |
|---|------|------------------------|---------|---------|
| 1 | 0–3 s | Empty, softly lit desktop. The BeepBar menu-bar icon fades in at the top right, and the camera eases toward it. (`canvas/AppPanelOpen` menu bar, cropped) | — | — |
| 2 | 3–7 s | The menu-bar panel drops open and its rows cascade in. (`app/*/light/20-menu-panel-list`, `21-menu-panel-expanded`) | Le tue lezioni, a un clic. | Your lectures, one click away. |
| 3 | 7–13 s | The main window rises into frame on Home › Week, with a slow push toward today's column. (`clips/*/light/home-week-entrance`, `01-home-week`) | Tutta la settimana, a colpo d'occhio. | Your whole week at a glance. |
| 4 | 13–19 s | The layout changes in place: Week → Mosaic → Semester. (`clips/*/light/home-mosaic-entrance`, `home-semester-entrance`) | Il semestre, come preferisci tu. | Your semester, your way. |
| 5 | 19–24 s | Lecture page, then a cut to the full-screen player with the scrubber moving. (`07-lecture`, `08-player`) | Riprendi da dove eri rimasto. | Pick up right where you left off. |
| 6 | 24–29 s | Watchlist with a lesson being added, then News with fresh files. (`clips/*/light/watchlist-add-sheet`, `11-news`) | Niente ti sfugge. Nemmeno un PDF. | Nothing slips past you. Not even a PDF. |
| 7 | 29–35 s | The Organize sheet steps through its four stages. (`clips/*/light/organize-flow`) | I tuoi file, finalmente in ordine. | Your files, finally in order. |
| 8 | 35–41 s | Palette montage on the beat: Politecnico → Classic → Carta → Nebbia → Nitido → Aurora, then the whole frame flips to dark. (`40–45-palette-*`, `30-settings-appearance`, `dark/02-home-mosaic`) | Sei palette. Chiaro o scuro. O la tua. | Six palettes. Light or dark. Or your own. |
| 9 | 41–45 s | Tour card over the app, stepping on. (`50-tour-0-welcome`, `52-tour-2`) | Un breve tour ti mostra tutto. | A short tour shows you around. |
| 10 | 45–48 s | End card: app icon, "BeepBar 4.0", subline and call to action. (`canvas/AppIcon`) | BeepBar 4.0 — per i tuoi corsi WeBeep. Disponibile ora per macOS. | BeepBar 4.0 — for your WeBeep courses. Available now for macOS. |

**Language versions:** two cuts, IT (with the IT captures) and EN (with the EN captures), with identical timing.

**Open points for the owner:**
- The end-card URL or call to action: the site, the GitHub releases or the Sparkle update.
- Whether to add a small "Not affiliated with Politecnico di Milano" line on the end card.
- Whether the voice is music-only (proposed) or adds a voice-over.
