# Contrast measurements: course, lecture and player

WCAG contrast ratios computed from the tokens in `CoursePalette.swift` and `BeepbarStyleTokens.swift`.
Assumed surfaces: white (light) and #1c1c1e (dark). Targets: 4.5:1 text, 3:1 glyphs and UI.
No colour was changed; these are measurements for the redesign owner.

## Course hues (`CoursePalette.hues`)

| Hue | Light solid on white | White on light solid (`onSolid`) | Badge ink, light | Badge ink, dark | Dark solid on #1c1c1e |
|---|---|---|---|---|---|
| blue | 4.77 | 4.77 | 5.91 | 4.37 | 8.43 |
| violet | 5.02 | 5.02 | 6.14 | 4.29 | 8.15 |
| magenta | 5.12 | 5.12 | 6.20 | 4.27 | 8.02 |
| raspberry | 5.09 | 5.09 | 6.15 | 4.30 | 8.05 |
| orange | 4.94 | 4.94 | 6.03 | 4.33 | 8.18 |
| mustard | 4.70 | 4.70 | 5.84 | 4.39 | 8.41 |
| olive | 4.53 | 4.53 | 5.68 | 4.47 | 8.75 |
| emerald | 4.35 | 4.35 | 5.47 | 4.55 | 8.94 |
| lagoon | 4.47 | 4.47 | 5.59 | 4.63 | 8.96 |
| sky | 4.51 | 4.51 | 5.62 | 4.53 | 8.77 |

Badge ink in light is approximated as the hue darkened by 22%, on its 13% fill over white; in dark it is the dark hue on its 30% fill over #1c1c1e.
Dark `onSolid` (#141416 on the dark hue) is 8.6 to 9.7 for every hue.

Below 4.5 as text: badge ink in dark for blue, violet, magenta, raspberry, orange, mustard (4.27 to 4.39); white on emerald and lagoon solids (4.35, 4.47). All glyph uses are above 3:1.

## Text tokens

- `secondary` on white 5.74; on `rowSelected` (#e3e3e9) 4.49. Dark: 8.01 and 5.74 (on #3d3d46).
- `okInk` on white 6.16, dark 9.17.

## Player bar (`videoBar`, 52.5% tint of rgb 42,42,52)

White text over the bar by video brightness: white video 3.21, mid grey 7.66, black 18.02.
The 90% white time labels: 2.92, 6.59, 14.67. The glass blur is not modelled, so check on a bright slide by eye.
