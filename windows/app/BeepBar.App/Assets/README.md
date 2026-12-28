# BeepBar.App assets: app icon

Vector masters are the source; ICO and PNG files are generated and committed (#470, #487).

## Files

- `AppIcon/BeepBar.svg`: master. The Mac app icon (`docs/new-ui/design/icons/app-icon-default.svg`: solid cap,
  tassel, teal to pink base), full-bleed instead of inside the macOS margin. It overrides the outlined cap of the
  `WinAppIcon` board. Change the two together.
- `AppIcon/BeepBar.ico`: 16, 20, 24, 32, 40, 48 (BMP), 64 and 256 px (PNG).
- `AppIcon/Tiles/*.png`: packaged-app logos: `Square44x44Logo` (`scale-100..400`, `targetsize-16/24/32/48/256`),
  `Square150x150Logo` (`scale-100..400`, icon at 88/150 of the tile on a transparent plate) and `StoreLogo`.
- `contact-sheet.png`: the app icon on light and dark taskbars, actual pixels and enlarged.

## Notification area icon (#470)

It has no files: `Tray/TrayIconDrawing.cs` draws the outlined cap of the Mac's menu bar
(`Sources/BeepbarApp/MenuBar/MenuPanelIcon.swift`, the same numbers) at the exact size of the taskbar, white on a dark
one and dark on a light one (`SystemUsesLightTheme`). The cap is as wide as the icon.

| Engine status | Shown as |
| --- | --- |
| up to date | the cap |
| syncing | the cap at 30%, filled from the bottom with the progress; a 4% sliver before the total is known |
| stopping | the fill empties |
| needs you | a dot above the cap |
| retrying on its own | a ring above the cap |
| paused or offline | the cap at 40% |

`TrayIconMotion` moves it as on the Mac (fill 0.32 s, jump 0.5 s after a sync that succeeded) and only then: at rest
there is no timer. Two differences, because a Windows icon is a square that the cap fills: the badge is above the cap and
not beside its corner, and at the end the cap shrinks by 18% and springs back where the Mac's grows by as much.

## Regenerating

```sh
bash scripts/windows/render-icons.sh                      # write all ICO/PNG files
bash scripts/windows/render-icons.sh --check              # fail if committed files are stale
bash scripts/windows/render-icons.sh --contact-sheet      # also rebuild contact-sheet.png
```

macOS only (AppKit renders the SVG). `--check` compares pixels with a tolerance of 2/255, not bytes.

## Pixel hinting

Before rasterising, the generator rewrites each master for the target size (see the header of
`scripts/windows/render-icons.swift`): `data-small-X="v"` replaces
attribute `X` at 16 to 24 px: the cap is larger and the tassel wider, and the blurred shadows and hairlines are
left out.

## Known differences from the boards

- The `WinAppIcon` board draws an outlined cap; the app icon uses the Mac app's solid cap.
- The `WinTrayIcons` board draws the tray cap on a dark tile with coloured badges; the icon is the Mac's, in one colour
  and without a tile (the owner's decision).
- Drop shadows are omitted (they would be clipped by the icon canvas).
