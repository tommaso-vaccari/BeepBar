# Page component inventory — wave 1b (#336)

Source: `design/app.css`, the current app boards and the prototype classes used in their page content. Level 2; base `3b76676`, branch `feature/new-ui-components`. This is a presentation library: values, images, bindings and callbacks enter from the owning slice. No component reads controllers, accounts, preferences, files or the network. The existing shell and page views are not changed.

“Existing” means wave 1 already supplied a reusable SwiftUI primitive. Auxiliary selectors on the same row are parts/states of that component, rather than additional independent views. All implementations live in `Sources/BeepbarApp/Components/`; the existing `StyleComponents.swift` moved there with its Xcode reference updated.

| CSS class / reusable parts and states | Wave 1 | Component now |
|---|---|---|
| `.btn` (`prim`, `course`, `bad`, `ghost`, `lg2`, disabled) | Existing style | `BeepbarButtonStyle`, `ComponentButton`; explicit icon gap, focus, press, brightness, disabled and full-width dialog recipes |
| `.cta` / `.pl` / `.ct` / `.cp` (`alt`) | Missing | `ComponentPlayButton(.card)` |
| `.cbtn` / `.pl` (`gl`) | Missing | `ComponentPlayButton(.cover / .coverGlass)` |
| `.icb` (`on`, `bad`, `.vctl .icb`) | Existing | `IconButton`; focus/press and scoped white player paint |
| `.tile` | Missing | `ComponentTileButton` (32 pt, distinct from `.icb`) |
| `.tbb` (`lbl`, `on`, disabled) | Existing | `ToolbarButton`; implementation unchanged, owned by wave 2 |
| `.lnk` | Missing | `ComponentLink` |
| `.seg` / `.seg.sl` / selected button / segment `.bdg` | Missing | `ComponentSegment`; equal choices with moving surface |
| `.tabs` / `.tab` (`on`) | Missing | `ComponentTabs` |
| `.chk` / inner `i` (`on`) | Existing | `DoneCheckbox`; checked/hover/focus/press |
| `.radio` / `.choice.on .radio` | Missing | `ComponentRadio` |
| `.tg` / thumb (`on`, pressed) | Missing | `ComponentToggle` |
| `.pop` | Missing | `ComponentPopup`; this is the compact popup trigger, not a glass menu |
| `.fld` / `.ren` | Missing | `ComponentField` (normal/rename) |
| `.srch` (page-level capsule) | Missing | `ComponentSearch`; independent of the protected shell toolbar |
| `.pill` (`new`, `upd`, `mine`, `user`, `ex`, `warn`) | Existing | `Pill`; neutral states share the CSS neutral recipe |
| `.bdg` (`n`, `w`) | Existing | `CountBadge` |
| `.cab` | Existing | `CourseAbbreviationBadge`; exact .02em tracking, never truncated |
| `.nbg` | Existing | `CornerCountBadge` |
| `.vchip` / `.donechip` (`on`) | Missing | `ComponentVideoChip` |
| `.mk` (`undo`) | Missing | `ComponentMarkButton` |
| `.pdone` (`muted`) | Missing | `ComponentDoneSummary` |
| `.ppl` / `.rec` / `.fl` | Missing | `ComponentMaterialChips` |
| `.dot` (`w`, `r`, `n`, `g`) | Existing | `StatusDot` (caller supplies semantic token) |
| `.sw` / pseudo dot | Existing | `StatusIndicator` |
| `.hi` (`ok`, `warn`, `off`, `ring`) | Missing | `ComponentStatusIcon`; determinate progress has no idle animation |
| `.hist` / `.hb` / fill (`nw`) | Existing | `ProgressHistogram` |
| `.pie` | Existing | `ProgressPie` / `PieSlice` |
| `.prog` | Existing | `LessonProgressBar` |
| `.pbar` | Missing | `ComponentProgressTrack` |
| `.scrub` / track / fill / thumb | Missing | `ComponentScrubber`; drag, keyboard and accessibility adjustment |
| `.row` / `.ttl2` / `.m` (`sel`, new/done title) | Existing lesson/file specializations | `ComponentRow`, `LessonRow`, `FileRow` |
| `.row .acts` / hover / focus-within / selection | Existing | `LessonRow`; keeps the previously proved accessibility actions |
| `.frow` / `.cw` / `.cs` | Existing | `FileRow`; shared standalone glyph and fixed date/size columns |
| `.fi` / extension label | Inline only | `ComponentFileIcon`; PDF/NB/MD/ZIP/DOC labels and prototype document colours |
| `.fold` / tab pseudo-element | Inline only | `ComponentFileIcon(folder: true)` |
| `.disc` (`open`) | Missing | `ComponentDisclosure` |
| `.thead` / `.cname` / `.cw` / `.cs` | Missing | `ComponentTableHeader` |
| `.tfoot` | Missing | `ComponentTableFooter` |
| `.grp` / `.lh` | Missing | `ComponentGroupHeader` (normal/compact) |
| `.cc` / `.pcard` / `.pca` / `.nm` / `.rbw` / `.cnt` / `.chev` | Existing | `CourseTile` (list/grid), `CourseTileModel`; rendered grid consumes parity-tested metrics |
| `.ci` / `.th` in page cards | Existing | `CourseTileIcon`; optional caller-supplied image with colour/abbreviation fallback |
| `.cover` / `.cl` / `.cm` | Missing | `ComponentCourseCover`; artwork slot, fixed shade and action slot |
| `.resume` / `.rt` / `.rmeta` | Missing | `ComponentResumeCard` |
| `.pane` | Inline only | `ComponentSurface` |
| `.ph` / `.phs` | Missing | `ComponentPaneHeader` |
| `.grpbox` | Missing | `ComponentSurface(grouped: true)` |
| `.fr` / `.fl` | Missing | `ComponentFormRow`; first-row separator policy |
| `.choice` / `.ct` (`on`, disabled) | Missing | `ComponentChoice` |
| `.rc` / `.rh` / `.ra` | Missing | `ComponentResolutionCard` |
| `.opt` (`def`) | Missing | `ComponentOption` |
| `.calm` / `.t` / `.cl` / `.chev` | Missing | `ComponentCalmRow` |
| `.bn` / `.bt2` | Missing | `ComponentWarningBanner` |
| `.selbar` | Missing | `ComponentSelectionBar` |
| `.vtg` | Missing | `ComponentViewToggle` |
| `.swr` / selected swatch | Missing | `ComponentSwatches` |
| `.tree` / `.tr` | Missing | `ComponentTree` |
| `.otree` / `.oth` / `.ofo` / `.ofl` (`mv`) | Missing | `ComponentTree(organize: true)` |
| `.osteps` / step disc (`on`, `ok`) | Missing | `ComponentSteps` |
| `.scrim` | Existing | `SheetScrim` |
| `.sheet` / title / message / `.sa` | Existing | `SheetBase`; uses component glass |
| `.alert` / `.ai` / `.ab` | Missing | `ComponentAlert`; actions inherit full inner width |
| `.toast` | Existing | `UndoBanner`; uses component glass |
| `.dd` / `.lgm` | Missing | `ComponentMenu`; native tinted glass on 26+, material/tint/rim fallback on 14–15 |
| `.mi` / `.t` / `.ks` / `.ck` (`dis`, `bad`, checked, hover) | Missing | `ComponentMenu.Item` and private item renderer |
| `.mhd` / `.msep` | Missing | Menu heading and separators |
| `.vpop` / `.mi.au` / subtitle | Missing | `ComponentVideoMenu`; dark player menu, optional per-item subtitle |
| `.vctl` | Missing | `ComponentPlayerBar`; scoped video tint and icon environment |
| `.nxt` | Missing | `ComponentNextCard` |
| `.ql` / `.qlh` / `.qt` / `.qlb` / `.thumbs` / `.page` | Missing | `ComponentQuickLook`; document slot, page binding, Open and Close callbacks; no document I/O |
| `.kbs` / `.kh` / `.kcols` / `.kg` / `.kr` | Shell-specific sheet only | `ComponentKeySheet`; plain groups and shortcuts, no command registration |
| `.k` / `.kk` | Shell-specific only | `ComponentKeycaps` |
| `.av` | Shell-specific only | `ComponentAvatar` |
| `.logo` (`big`, `sm`) | Asset wrapper only | `ComponentBrandTile` |

## Composition boundaries

The selectors for whole windows/pages (`win`, `side`, `main`, `tbar`, `content`, `home`, `hright`, `split`, `lect`, `lcol`, `setw`, `seth`, `setb`, `obw`, `obb`, `obf`, `pfull`, `pnl`, `pft`), desktop/menu-bar scenery (`mac`, `wall`, `aura`, `mbar`, traffic lights and menu icon), and layout helpers (`grow`, `scroll`, `strip`, `pcards`, `hcards`, `rcards`, `chooser`, `frm`, `otrees`, `oarr`, `odone`, `selpad`) are composition rules for their owning slices, not new independent value components. Content such as the sample lecture slide, equations, video surface, thumbnails' document drawings and inline page-specific links belongs to those slices. The library supplies frames and slots; it does not invent documents or fetch artwork. Animation-only classes (`just`, `out`, `back`, `flash`, `nv0/1`, `ta/tb`, etc.) describe transitions owned by the action/page lifetime.

## Verification and handoff

`ComponentCSSParityTests.swift` reads the real stylesheet at test time, independently of the read-only shell parser. The checked dimensions are consumed by the component views. Colour checks resolve light/dark custom properties and class overrides. Additional checks cover press accessibility, prototype file glyphs, hosted alert widths, Quick Look dispatch and rendered grid-card height. It does not claim that metric parity proves complete visual fidelity.

`ComponentPreviews.swift` has one DEBUG `#Preview` per catalogued primitive, containing light and dark examples. The isolated style gallery keeps pages 1–2 and adds pages 3–8. Select a single example with `--gallery-component=<ComponentSample case>`, e.g. `alert`, `segment`, `quickLook`.

Fidelity/verification evidence and remaining runtime limits: [`screenshots/wave1b/NOTES.md`](screenshots/wave1b/NOTES.md). No existing semantic token was changed; no existing-token mismatch was identified. This local delivery is not integrated or released; the owner merges it into `feature/new-ui-wave2-shell` after review. No push or PR is part of this brief.
