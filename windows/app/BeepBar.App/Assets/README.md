# BeepBar.App assets: tray and app icons

Vector masters are the source; ICO and PNG files are generated and committed (#470, #487).

## Files

- `Tray/<state>.<theme>.svg`: masters on a 24-unit canvas, one per state and taskbar theme (`light`, `dark`).
  The tile fills the canvas and carries the solid cap of the app icon. The cap is drawn three times on a pixel
  grid (16, 20 and 24 px, one-pixel tassel) and once from the app icon's shapes (32 px and up); `data-at` says which
  one a size shows. State colours come from the Windows boards (`WinTrayIcons`, `win.css`): tile gradient `#42434c`
  to `#17181d`, amber `#E8A115` (light) / `#F2B43C` (dark), badge halo in the taskbar colour (`#EFF4FC` / `#141C30`).
  While syncing, the part already filled is blue and the cap's base turns pale there.
- `Tray/Icons/<state>.<theme>.ico`: 32-bit BMP entries at 16, 20, 24, 32, 40 and 48 px
  (100, 125, 150, 200 % DPI, plus 250 / 300 %). Pick the theme from the taskbar theme (`SystemUsesLightTheme`).
- `AppIcon/BeepBar.svg`: master. The Mac app icon (`docs/new-ui/design/icons/app-icon-default.svg`: solid cap,
  tassel, teal to pink base), full-bleed instead of inside the macOS margin. It overrides the outlined cap of the
  `WinAppIcon` board. Change the two together.
- `AppIcon/BeepBar.ico`: 16, 20, 24, 32, 40, 48 (BMP), 64 and 256 px (PNG).
- `AppIcon/Tiles/*.png`: packaged-app logos: `Square44x44Logo` (`scale-100..400`, `targetsize-16/24/32/48/256`),
  `Square150x150Logo` (`scale-100..400`, icon at 88/150 of the tile on a transparent plate) and `StoreLogo`.
- `contact-sheet.png`: every state and the app icon on light and dark taskbars, actual pixels and enlarged.

## Tray state to engine status (#470)

| File | Shown when |
| --- | --- |
| `idle` | everything up to date, nothing to show |
| `syncing-000` ... `syncing-100` | a sync is running; pick the frame nearest the progress (0, 4, 25, 50, 75, 100 %) |
| `needs-choice` | the engine needs a user decision (conflict, confirmation): amber dot |
| `retrying` | a failed operation will retry on its own: amber ring |
| `offline` | no connection or account unreachable: dimmed icon plus grey dot |

Update the tray icon only when the state or frame changes.

## Regenerating

```sh
bash scripts/windows/render-icons.sh                      # write all ICO/PNG files
bash scripts/windows/render-icons.sh --check              # fail if committed files are stale
bash scripts/windows/render-icons.sh --contact-sheet      # also rebuild contact-sheet.png
```

macOS only (AppKit renders the SVG). `--check` compares pixels with a tolerance of 2/255, not bytes.

## Pixel hinting

Before rasterising, the generator rewrites each master for the target size (see the header of
`scripts/windows/render-icons.swift`): `data-at` elements show only at their sizes, the 1 px tile border sits on
pixel centres, and the syncing fill edge lands on a whole pixel. In the app icon, `data-small-X="v"` replaces
attribute `X` at 16 to 24 px: the cap is larger and the tassel wider, and the blurred shadows and hairlines are
left out.

## Known differences from the boards

- The `WinAppIcon` and `WinTrayIcons` boards draw an outlined cap; the icons use the Mac app's solid cap.
- The tray tile is full-bleed (the board's leaves a margin), so badges sit in its corners instead of overhanging.
  The amber dot and ring are top right and the offline dot bottom right.
- Drop shadows are omitted (they would be clipped by the icon canvas).
