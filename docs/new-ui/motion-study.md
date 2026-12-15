# Mockup CSS → SwiftUI motion map

The authority is the final cascade in [app.css](design/app.css), with interaction lifetimes from [Prototipo.dc.html](design/Prototipo.dc.html). The older prose in [04-motion.md](spec/04-motion.md) contains approximations (notably sheets, alerts, toast distances and physical springs); it does not override CSS. Resting layout, sizes and colours are outside this change.

All curve definitions, sampled percentage tracks and shared animation tokens live in [`BeepbarStyle.Motion`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift). The names `spring` and `springSoft` mean the CSS cubic Béziers, **not** SwiftUI physical springs. `Curve.animation` uses `Animation.timingCurve`; `Curve.value` solves the same Bézier for drawing and percentage tracks. A linear keyframe clock feeds `Motion.keyframes`, which applies CSS easing **between** percentage stops, rather than approximating the stops with SwiftUI cubic/spring keyframes.

| Curve/token | Exact CSS |
|---|---|
| `ease` / `Curve.ease` | `cubic-bezier(.2,.8,.2,1)` |
| `easeIn` / `Curve.exit` | `cubic-bezier(.4,0,1,1)` |
| `spring` / `Curve.spring` | `cubic-bezier(.34,1.56,.64,1)` |
| `springSoft` / `Curve.soft` | `cubic-bezier(.3,1.3,.5,1)` |
| `selection` / `Curve.slide` | `.35s cubic-bezier(.3,1.25,.5,1)` |
| `toggle` / `Curve.toggle` | `.32s cubic-bezier(.3,1.35,.5,1)` |
| `Curve.css` (omitted timing function) | CSS `ease` = `cubic-bezier(.25,.1,.25,1)` |
| `Curve.easeIn`, `easeOut`, `easeInOut` | CSS keywords = `(.42,0,1,1)`, `(0,0,.58,1)`, `(.42,0,.58,1)` |
| `organizeFill` / `Curve.organize` | `1.6s cubic-bezier(.45,0,.2,1)` |
| `rowOut` / `Curve.rowExit` | `.24s cubic-bezier(.4,0,.2,1)` |

Times below are milliseconds. E = `Curve.ease`; X = `Curve.exit`; S = `Curve.spring`; SS = `Curve.soft`; C = CSS keyword `ease`. “From” values end at opacity/scale 1 and translation 0 unless stated otherwise. Paths are relative to `Sources/BeepbarApp`.

## Audit status (15 Dec)

Re-audited against import `0ed8e4a1`, using `git log -p -- docs/new-ui/design/app.css docs/new-ui/design/Prototipo.dc.html` and the parent (7 Dec) revision. The earlier “15 Dec” audit actually covered the 7 Dec design. The import retains the existing shared motion rules; it adds Aspetto, Tour and Home v2 rules. `setTheme` now delegates to `fade`, shared with `setPalette`, and its commit wait changes from two animation frames to 45 ms. Settings, style tokens and Tour are excluded from edits by task ownership.

This is a **source audit**, not a frame-match certification. “Mapped” means the existing app token/track was located; “Fixed/Added” describes this change. All rendered equivalence, pointer hit targets and Swift type checking remain pending with the orchestrator. E/X/S/SS/C and selection/toggle curves are defined above; all durations/delays are ms, origins centre unless specified. Every shared function uses `Animation.timingCurve` rather than a physical spring.

| Animation | 15 Dec design value | App value (previous mismatch where applicable) | Status | App file and line |
|---|---|---|---|---|
| `.sheet`, `.kbs`: `sheet-in` | 340 E; translateY −100% of own height; clip inset top 100%→0 with other insets −60; opacity 0→1 at 25%; origin 0 0 | Same track; `sheetIn`, `Frames.sheetInOpacity` → `OverlayMotion.swift`: `OverlayHost`, `OverlayPanelPose` | Mapped (source); playback pending | [`OverlayMotion.swift:8`](../../Sources/BeepbarApp/OverlayMotion.swift#L8) |
| `.sh-out .sheet,.sh-out .kbs`: `sheet-out` | 220 X; reverse full-height translation/clip; opacity 1 through 75%, then 0; JS `shut()` removes at 180 | Same track; `sheetOut`, `overlayRemoval`, `Frames.sheetOutOpacity` → same host/pose | Mapped (source); playback pending | [`OverlayMotion.swift:151`](../../Sources/BeepbarApp/OverlayMotion.swift#L151) |
| `.alert`: `alert-in` | 340 E; opacity 0; Y −240; in `.setw`, Y −170; no scale | Same track; `sheetIn`, `motionAlertTravel` → `OverlayPanelPose`; `SettingsScreen.swift` sets 170 | Mapped (source); playback pending | [`OverlayMotion.swift:151`](../../Sources/BeepbarApp/OverlayMotion.swift#L151) |
| `.sh-out .alert`: `alert-out` | 200 X; Y −240/−170, opacity 0; host removed at 180 | Same track; `alertOut`, `overlayRemoval` → `OverlayHost` | Mapped (source); playback pending | [`OverlayMotion.swift:151`](../../Sources/BeepbarApp/OverlayMotion.swift#L151) |
| `.scrim` / `.sh-out .scrim` | 220 `ease-out` fade in; 180 `ease-in` fade out | Same track; `scrimIn`, `scrimOut` → `OverlayHost` | Mapped (source); playback pending | [`OverlayMotion.swift:85`](../../Sources/BeepbarApp/OverlayMotion.swift#L85) |
| `.toast.ta/.tb`: `toast-a/b`, `.toast.out` | In 380 S; out 200 X; Y +64 both ends; **no scale** | Same track; `toastIn`, `toastOut` → `OverlayMotion.swift`: `ToastMotion`, `HeldPresence` | Mapped (source); playback pending | [`OverlayMotion.swift:280`](../../Sources/BeepbarApp/OverlayMotion.swift#L280) |
| `.dd`: `menu-in/out` | In 180 E from .96 scale/0 opacity; out 120 X to .96/0; origin is trigger or secondary-click location; no translation | Same track; `menuIn`, `menuOut` → `MenuEntrance`, `DropdownHost`, `ContextDropdown`; exit retained with `HeldPresence` | Mapped (source); playback pending | [`OverlayMotion.swift:253`](../../Sources/BeepbarApp/OverlayMotion.swift#L253) |
| `.vpop`: `vpopin/menu-out` | 180 E from .96/0 at chip origin (default 75% 100%); out 120 X | Same track; `menuIn`, `menuOut` → `LecturePlayer.swift`: `menuView`; `MenuEntrance` | Mapped (source); playback pending | [`OverlayMotion.swift:253`](../../Sources/BeepbarApp/OverlayMotion.swift#L253) |
| `.ql`: `ql-in/out` | In 320 E scale .3→1, opacity 1 at 35%; out 160 X scale→.4; origin at clicked row (default 50% 30%) | 320 E .3 / 160 X .4; custom fixture source-row centre in host coordinates; fallback panel50%/30% (was host50%/30%) | Fixed origin; live Quick Look remains native | [`Components/ComponentMaterials.swift:371`](../../Sources/BeepbarApp/Components/ComponentMaterials.swift#L371) |
| `.ql.pa/.pb .page,.qt` | 260 E; page X ±28, title X ±8 | Same track; `Curve.ease`, linear 260 ms clock → `ComponentFrames.swift`: `QuickLookPageMotion` | Mapped (source); playback pending | [`Components/ComponentFrames.swift:175`](../../Sources/BeepbarApp/Components/ComponentFrames.swift#L175) |
| `.selbar`: `selbar-in/out` | In 400 S from Y +72; out 220 X to +72; origin bottom centre; no scale | Same track; `selectionBarIn`, `selectionBarOut` → `CourseLessonsScreen.swift`: `SelectionBarPhase` | Mapped (source); playback pending | [`CourseLessonsScreen.swift:35`](../../Sources/BeepbarApp/CourseLessonsScreen.swift#L35) |
| `.setw`: `pop`, `.setw.out` | In 220 E scale .97; origin (−40px, height+60px); out 140 X scale .96 | Same track; `ease(0.22)`, `easeIn(0.14)` → `WindowPopEntrance(settings: true)`, `SettingsScreen.swift` | Settings handoff; not edited | [`OverlayMotion.swift:642`](../../Sources/BeepbarApp/OverlayMotion.swift#L642) |
| `.obw`: `pop/obout` | In 340 E scale .97; out 260 keyword `ease-in` scale .96 | Same track; `ease(0.34)`, `Curve.easeIn.animation(0.26)` → `WindowPopEntrance`, `OnboardingView.swift` | Mapped (source); playback pending | [`OverlayMotion.swift:642`](../../Sources/BeepbarApp/OverlayMotion.swift#L642) |
| `.logo.big::after`: `sheen` | 450 `ease-in-out`, delay 320; X −110%→110% | Same track; `Curve.easeInOut.animation(0.45, delay: 0.32)` → `LogoEntrance` | Mapped (source); playback pending | [`OverlayMotion.swift:613`](../../Sources/BeepbarApp/OverlayMotion.swift#L613) |
| `.content.ent .cbb`: `cb-a/b` | 340 E from opacity 0/Y +6; delay block index ×70 | Same track; `page`, `blockStagger` → `MotionCascade.blocks`, `ReplayEntranceModifier`; Home, course, Settings panes | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:451`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L451) |
| `.content.ent .cbr`, cards | 340 E from opacity 0/Y +6; delay loading + block×70 +110 + row×35; first six rows only | Same track; `page`, `rowStart`, `rowStagger` → `EntranceModifier`, `pageEntrance`, `MotionCascade.rows`; Home, course, Watchlist, News | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:510`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L510) |
| Course cover artwork `cover-a/b` | 450 E from scale 1.06 | Same track; `ease(0.45)` → `Components/ComponentFrames.swift`: cover artwork entrance | Mapped (source); playback pending | [`Components/ComponentFrames.swift:93`](../../Sources/BeepbarApp/Components/ComponentFrames.swift#L93) |
| `.setb > div`, `.setb .grpbox > .fr` | Groups 340 E, block×70; rows 340 E, inherited block delay +110 + row×35; rows ≥7 instant | Same track; `MotionCascade.blocks/rows` → `SettingsScreen.swift`, `Components/ComponentSurfaces.swift`: `ComponentSettingsGroup` | Settings handoff; not edited | [`SettingsScreen.swift:18`](../../Sources/BeepbarApp/SettingsScreen.swift#L18) |
| `.obb > :not(.chooser)`, choices | 340 E, Y +6; blocks ×70; chooser rows 210+110+row×35 | Same track; `page`, `blockStagger`, `MotionCascade.rows` → `OnboardingView.swift`: `block`, chooser | Mapped (source); playback pending | [`OnboardingView.swift:93`](../../Sources/BeepbarApp/OnboardingView.swift#L93) |
| Global enabled `:active` | Scale .97; 80 SS press, 300 SS release (final CSS override) | 97% globally; checkbox86%; compact quick play92% (was incorrectly normalized to97%); 80/300 SS. Other legacy scale arguments remain normalized to97%. | Fixed scoped override; global retained | [`Components/ComponentControls.swift:81`](../../Sources/BeepbarApp/Components/ComponentControls.swift#L81) |
| Global hover/background/text | Final control rule 200 C; `.row` background 120 C; `.it` original background 150 C | 200 C; row120 C; per-property overrides below | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:358`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L358) |
| `.sbpill`, anchored `.seg/.tabs/.mbar`, `.vtg`, `.hdsel` | Position 350 `(.3,1.25,.5,1)`; opacity 150 C | Same track; `selection` → `MotionSelection`, sidebar selection, segmented controls/tabs, layout switches | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:601`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L601) |
| `.tg` fill/thumb/stretch | Fill 250 C; thumb 320 `(.3,1.35,.5,1)`; stretch width 180 E | Same track; `toggleFill`, `toggle`, `toggleStretch` → `Components/ComponentControls.swift`: `ComponentToggle` | Mapped (source); playback pending | [`Components/ComponentControls.swift:220`](../../Sources/BeepbarApp/Components/ComponentControls.swift#L220) |
| `.radio` | 260 S ring transition | Same track; `radio` → `ComponentRadio`, choice cards | Mapped (source); playback pending | [`Components/ComponentControls.swift:247`](../../Sources/BeepbarApp/Components/ComponentControls.swift#L247) |
| `.chk:active i` | Scale .86 in 60 S; release 200 S | Same track; `checkboxPress`, `spring(0.2)` → checkbox-specific `ComponentPressStyle` | Mapped (source); playback pending | [`Components/ComponentControls.swift:81`](../../Sources/BeepbarApp/Components/ComponentControls.swift#L81) |
| `.chk.on.just i`: `chk-pop` | 420 E; scale 1@0%, .88@14%, 1.1@55%, 1@100%; cascade +45 per row | Same track; `Frames.checkbox`, linear keyframe clock → `Components/StyleComponents.swift`: `DoneCheckbox` | Mapped (source); playback pending | [`Components/StyleComponents.swift:628`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L628) |
| Checkbox `chk-fill` / off transition | On 300 S from scale 0/opacity .4; off scale→.3 in 160 keyword `ease-in`, opacity→0 in 140 keyword `ease-in` | Same track; `Curve.spring`, `Curve.easeIn` → `CheckboxFillPose` | Mapped (source); playback pending | [`Components/StyleComponents.swift:669`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L669) |
| Checkbox `chk-ring` | Delay 60 + cascade; 400 E; scale 1→1.75, opacity .55→0 | Same track; `ease(0.4)`, sampled linear clock → `DoneCheckbox` ring track | Mapped (source); playback pending | [`Components/StyleComponents.swift:628`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L628) |
| Checkbox `chk-stroke` | Delay 110 + cascade; 240 E; dash offset 1.25→0; off 120 keyword `ease-in` | Same track; `ease(0.24, delay:)`, `Curve.easeIn` → `DoneCheckbox` check trim | Mapped (source); playback pending | [`Components/StyleComponents.swift:628`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L628) |
| `.row.wd` title/subtitle / `strike` | Delay 150 + order×70; 300 E; title opacity .62/subtitle .55; line scaleX 0→1, left centre origin, 1.5 pt at centre+2.5 | Same track; `ease(0.3)`, `LessonStrikeModifier` → `StyleComponents.swift`: lesson rows | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:672`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L672) |
| `.row.out.wd`: `row-done` | Delay 650 + order×70; 320 E; height 40→22@55%→0; opacity 1→0@55%; scale 1→.97@55%→.96; JS removal 1000 + order×70 | Same track; `Frames.rowDoneHeight/Opacity/Scale` → `LessonCompletionPresentation`, `LessonCompletionFrame`, `LessonDonePose` | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:781`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L781) |
| `.row.out`: `row-out` | 240 `(.4,0,.2,1)`; opacity→0/scale→.97 at45%; height stays40 through45%, then0 | Same track; `rowOut`, `Frames.rowOut*` → `RowExitPose`, `AnyTransition.rowOut`, Watchlist removal | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:899`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L899) |
| `.row.back`: `row-back` | 450 E; height0/opacity0→40/1 at50%; selection wash holds through50%, then fades | Same track; `Frames.rowBack/rowBackWash` → `RowBackPose`, `RowEntryMotion`, Watchlist undo | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:888`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L888) |
| `.frow.in`: `row-in` | 300 E; Y −6; row×22 delay | Same track; `ease(0.3)` → `RowEntryMotion.stagger` | Mapped (source); playback pending | [`OverlayMotion.swift:917`](../../Sources/BeepbarApp/OverlayMotion.swift#L917) |
| `.disc .ic` | Rotation 240 E | Same track; `ease(0.24)` → `Components/ComponentSurfaces.swift`: disclosure | Mapped (source); playback pending | [`Components/ComponentSurfaces.swift:172`](../../Sources/BeepbarApp/Components/ComponentSurfaces.swift#L172) |
| `.row .acts` | Opacity 120 C; X +6→0 over220 E | Same track; `rowHover`, `ease(0.22)` → row actions (`ComponentMaterials`, lesson rows) | Mapped (source); playback pending | [`Components/StyleComponents.swift:856`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L856) |
| `.row.flash`: `row-wash/name-in` | Wash 450 `ease-out`; name300 E from opacity .3/Y+3 | Same track; `Curve.easeOut.animation(0.45)`, `ease(0.3)` → `RenameFlashMotion` | Mapped (source); playback pending | [`OverlayMotion.swift:945`](../../Sources/BeepbarApp/OverlayMotion.swift#L945) |
| `.sheet.org.fwd/bwd`: `step-in` | 300 E; X ±16; step bar stationary | Same track; `ease(0.3)` → `CourseOrganizeScreen.swift`: step transition | Mapped (source); playback pending | [`CourseOrganizeScreen.swift:756`](../../Sources/BeepbarApp/CourseOrganizeScreen.swift#L756) |
| `.osteps .ok i`: `step-ok` | 360 S from scale .6 | Same track; `spring(0.36)` → `Components/ComponentCards.swift`: `ComponentStepDisc` | Mapped (source); playback pending | [`Components/ComponentCards.swift:217`](../../Sources/BeepbarApp/Components/ComponentCards.swift#L217) |
| Organization preview `fade-up/fly-in` | Folder260 E +row×35; static file260 `ease-out` +120; moved file420 E from X−56, opaque at60%, delay140+row×40 | Same track; `ease`, `Curve.easeOut`, `Frames.flyOpacity` → `TreeRowMotion`, `AppearMotion`, `AppearOpacity` | Mapped (source); playback pending | [`CourseOrganizeScreen.swift:951`](../../Sources/BeepbarApp/CourseOrganizeScreen.swift#L951) |
| `.odone`: `ring-fill/bar-fill` | 1600 `(.45,0,.2,1)`; progress3%→100% | Same track; `organizeFill` → `CourseOrganizeScreen.swift`: progress bar | Mapped (source); playback pending | [`CourseOrganizeScreen.swift:13`](../../Sources/BeepbarApp/CourseOrganizeScreen.swift#L13) |
| `.odone .hi.ok`: `ok-pop/chk-draw` | 450 S scale .4/opacity0; check300 E after120 | Same track; `spring(0.45)`, `ease(0.3)` → `OrganizeDoneMark` | Mapped (source); playback pending | [`CourseOrganizeScreen.swift:867`](../../Sources/BeepbarApp/CourseOrganizeScreen.swift#L867) |
| `.pnl`: `bb-panel/bb-panel-out` | Open280 E: scale .96, Y−6, opacity0; close140 keyword `ease-in`: scale .98/Y−4/opacity0; origin(width−150,0) | Same track; `panelIn`, `panelOut`, `Curve.mediaTimingFunction` → `MenuPanelView.swift`: `PanelOpenEffect`; `MenuPanelController.swift`: window fade/travel | Mapped (source); playback pending | [`MenuPanelView.swift:12`](../../Sources/BeepbarApp/MenuPanelView.swift#L12) |
| Panel content `cb-a/b` | 340 E; blocks×70; course cards 140+50+row×35 | 340 E; header0/banner70/hero140/label210/courses330+35r/footer350 (compact panel cascade overrides legacy cards) | Mapped (source); playback pending | [`MenuPanelView.swift:51`](../../Sources/BeepbarApp/MenuPanelView.swift#L51) |
| `.hd .hi`: `bb-pop` / ring fade | 400 S scale .4/opacity0, delay140; ring200 C fade | Same track; `spring(0.4)` → `PanelPop`, `PanelFade` | Mapped (source); playback pending | [`MenuPanelView.swift:251`](../../Sources/BeepbarApp/MenuPanelView.swift#L251) |
| Sync/stop toolbar glyphs `bb-settle/bb-pop` | Sync450 E from rotation−180/opacity0; stop300 S from scale .4/opacity0 | Same track; `ease(0.45)`, `spring(0.3)` → `PanelIconButton`, `SettleEntranceModifier`, toolbar buttons | Mapped (source); playback pending | [`MenuPanelView.swift:122`](../../Sources/BeepbarApp/MenuPanelView.swift#L122) |
| `.hist`: `bb-wipe`, bars | Wipe600 E after row delay+120; bar heights450 E | Same track; `ease(0.6)`, `progress` → `PanelWipe`, `WipeEntranceModifier`, `ProgressHistogram` | Mapped (source); playback pending | [`MenuPanelView.swift:280`](../../Sources/BeepbarApp/MenuPanelView.swift#L280) |
| `.pie`: `bb-pie` | Sweep700 E after row delay+120; later value changes450 E | Same track; `ease(0.7)`, `progress` → `PanelEntrancePie`, `ProgressPie` | Mapped (source); playback pending | [`Components/StyleComponents.swift:171`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L171) |
| `.nbg`, `.it .bdg`, `.pdone .ic` | Pop from .4/opacity0: badge400 S after row+200; sidebar360 S; done450 S after80 | Same track; `spring(duration, delay:)` → `PopInMotion`, `popEntrance`, count badges/status icons | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:514`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L514) |
| `.ppl .rec i`: `bb-ping` | 1100 `ease-out`; delay row+450; shadow spread0→6/opacity .55→0 | Same track; `Curve.easeOut.animation(1.1)` → `PingDot` | Mapped (source); playback pending | [`OverlayMotion.swift:859`](../../Sources/BeepbarApp/OverlayMotion.swift#L859) |
| «In aula» `bb-tick` | 420 S; scale1.35 at45%, returns1 | Same track; `keyframes(... peak .45, curve: .spring)` → `ConfirmationPulse`, compact/grid marks | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:642`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L642) |
| «Annulla» `bb-grow` | 340 E; width0→own width, opacity0→1 | Same track; `ease(0.34)` → `Components/ComponentMedia.swift`: undo mark | Mapped (source); playback pending | [`Components/ComponentMedia.swift:121`](../../Sources/BeepbarApp/Components/ComponentMedia.swift#L121) |
| Course «In aula» `aula-ok/chk-stroke` | Green flash450 `ease-out`; check260 E +80 | Same track; `Curve.easeOut`, `ease(0.26)` → `ComponentPlayButton`, `DrawnCheck` | Mapped (source); playback pending | [`Components/ComponentMedia.swift:5`](../../Sources/BeepbarApp/Components/ComponentMedia.swift#L5) |
| Lesson done `donepulse/halo` | Pulse420 S, scale1.06 at40%; halo600 `ease-out`, spread0→10/opacity .45→0 | Same track; `Frames.donePulse`, `Curve.easeOut` → `DonePulseModifier`; lecture action | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:542`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L542) |
| Bookmark `bmdrop` | 420 S; opacity .4→1, Y−5→0, scale1.2→1 | Same track; `Curve.spring` → `BookmarkDrop`; component buttons, video chips, row bookmark glyphs | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:912`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L912) |
| Caught up `pari-dot` | 600 E; scale1.5 at40%; green ring0→8/opacity .55→0 | Same track; `Curve.ease` → `CaughtUpSignal`, `StatusIndicator` | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:933`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L933) |
| `tocfill`, `tocdone` | Fill320 E; completion500 S scale1.18 at40% | Same track; `iconFillDuration`, `iconPopDuration`, `Frames.iconPop` → `MenuPanelIcon.swift`: sampled template-image drawing | Mapped (source); playback pending | [`MenuPanelIcon.swift:23`](../../Sources/BeepbarApp/MenuPanelIcon.swift#L23) |
| `.skb`: `sk-pulse` | Full cycle1400 `ease-in-out`; opacity1→.45@50%→1; row delays0,−450,−900 repeating | Same track; `skeletonDuration`, `Frames.skeleton` → `SkeletonPulse`, `CourseListSkeleton` | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:794`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L794) |
| `.skel/.video .slide/.video .vctl` | Loading fades300 E; skeleton visibility removed after300 | Same track; `ease(0.3)` → course loading presentation and lecture chrome | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:256`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L256) |
| `.rd`: `rlo0/1,rli0/1` | 300 E; old digit moves0→−100%/opacity1→0; changed new digit moves+100%→0/opacity0→1; clip each digit | Same track; `rolling`, sampled E → `RollingText`, `RollingGlyph`; count badges/sidebar/panel counts | Mapped (source); playback pending | [`BeepbarStyleTokens.swift:811`](../../Sources/BeepbarApp/BeepbarStyleTokens.swift#L811) |
| Player `swap` | 260 S; opacity0/scale .5/blur2 | Same track; `spring(0.26)` → `IconButton`, `SwapPose` | Mapped (source); playback pending | [`Components/StyleComponents.swift:596`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L596) |
| Player ±10 glyph | Press rotation ±30° in100 S; release350 S | Same track; `spring(0.1/0.35)` → `IconPressStyle` | Mapped (source); playback pending | [`Components/StyleComponents.swift:605`](../../Sources/BeepbarApp/Components/StyleComponents.swift#L605) |
| Player `tick0/1/2` | 260 E; Y+6, opacity0, blur2 | Same track; `ease(0.26)` → `ComponentVideoChip`, `TickPose` | Mapped (source); playback pending | [`Components/ComponentMedia.swift:113`](../../Sources/BeepbarApp/Components/ComponentMedia.swift#L113) |
| Player scrub | Track height180 E; position/width500 E; thumb scale200 S | Same track; `ease(0.18/0.5)`, `spring(0.2)` → `ComponentScrubber` | Mapped (source); playback pending | [`Components/ComponentMedia.swift:205`](../../Sources/BeepbarApp/Components/ComponentMedia.swift#L205) |
| Fullscreen `fade/zoomin/rise/nxtin` | Backdrop280 `ease-out`; slide420 E scale .94; top300 C +120; controls360 E fromY+8 +100; next400 E fromX+16 +280 | Top 300 C +120 (was keyword ease-out); other tracks as design | Fixed top bar curve; others retained | [`LectureScreen.swift:476`](../../Sources/BeepbarApp/LectureScreen.swift#L476) |
| `spin` | Header1200 linear; busy button800 linear; status1000 linear | Same track; Linear repeating clock → `PanelSyncRing`, `ComponentSpinner` (mounted only while needed) | Mapped (source); playback pending | [`Components/ComponentControls.swift:390`](../../Sources/BeepbarApp/Components/ComponentControls.swift#L390) |
| Aura `drift` / colours | Durations42/51/47/58 seconds, delays0/−14/−7/−21, alternate; (0,0,1)→(48,34,1.08)@50%→(−36,22,.95); `ease-in-out` per segment; colour600 C | Same track; Shared curve math → `ShellSidebar.swift`: `ShellAura.drift`, colour transition | Mapped (source); playback pending | [`ShellSidebar.swift:519`](../../Sources/BeepbarApp/ShellSidebar.swift#L519) |
| Home pane blocks | 340 E, +6Y/opacity0; block×70 | Added left0 / lessons70 / files140; previously absent | Added | [`HomeScreen.swift:289`](../../Sources/BeepbarApp/HomeScreen.swift#L289) |
| Home week/semester interior | No independent week/column keyframe; only pane block | Removed invented week110+35r and semester110+20r entrances | Fixed | [`HomeLayoutViews.swift:141`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L141) |
| Home go-strip `.hgo/.hgp` | Row0 entrance340 E +110; hover fill200 C; disc1.08 in300 SS; press.98 80/300 SS | Added row entrance/fill; disc was340 SS; press tracks real button and respects Reduce Motion | Fixed / added | [`HomeLayoutViews.swift:41`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L41) |
| Home week slot `.hwb/.hwa` | Press.96 80/300 SS; done-opacity200 C; no hover zoom | Wired previously inert press; added opacity track; geometry suppressed under Reduce Motion | Fixed / added | [`HomeLayoutViews.swift:228`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L228) |
| Home backlog `.hwos` | brightness1.12 /150 C hover | Added multiplicative brightness; no geometric motion | Added | [`HomeLayoutViews.swift:180`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L180) |
| Home mosaic `.hmt` | left/top/width/height500 E; no tile entrance stagger | Data glide retained; resize glide added; origin centre | Fixed resize | [`HomeLayoutViews.swift:344`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L344) |
| Home mosaic `.hmcv/.hmo` | Cover hover1.05 /600 E; press.97 /80 SS; release300 SS; centre | 600 E (was keyword ease-out); cover-only press; text/actions remain stationary | Fixed | [`HomeLayoutViews.swift:381`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L381) |
| Home mosaic mark `.hmtop .mk` | Opacity200 E; Y−3→0 /300 SS; background200 C | Added independent opacity and slide; previously conditional instant insertion/600 ease-out inheritance | Added | [`HomeLayoutViews.swift:436`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L436) |
| Home mosaic play `.hmfb` | Hover1.1 /300 SS; press.94 /80 SS; release300 SS; filter200 C | Added scale feedback (was plain button); filter has no changed target in CSS | Added | [`HomeLayoutViews.swift:490`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L490) |
| Home caught-up `.hpc` / semester `.hlc` | Hover background150 C; press.96 /80 SS; release300 SS | Added real chip buttons and scoped feedback | Added | [`HomeLayoutViews.swift:692`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L692) |
| Home semester `.hsg > i` | brightness1.12 /150 C hover | Added filter track; decoration/new dot stays still | Added | [`HomeLayoutViews.swift:589`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L589) |
| Compact panel resume `pn-bar` | 700 E, delay2×70+50+120 =310; origin left centre | 310 (was370); 700 E retained | Fixed | [`MenuPanelRows.swift:81`](../../Sources/BeepbarApp/MenuPanelRows.swift#L81) |
| Compact panel `.pex/.pexc` | Height350 selection; opacity200 C; Y−4→0 /350 selection; opening delay50; no close delay | Added retained accordion layout; was one350 selection transition for everything | Fixed | [`MenuPanelRows.swift:493`](../../Sources/BeepbarApp/MenuPanelRows.swift#L493) |
| Compact panel `.pqp/.pmv` | Quickplay opacity150 C / scale.7→1 300 S; histogram opacity150 C; press.92; chevron X250 E | Split independent tracks; was whole-hover200 C; corrected global scale override | Fixed | [`MenuPanelRows.swift:305`](../../Sources/BeepbarApp/MenuPanelRows.swift#L305) |
| Material excluded group/rows `fade-up` | 280 E +6Y; group0; rows40+40r | Added (was immediate) | Added | [`CourseMaterialsScreen.swift:267`](../../Sources/BeepbarApp/CourseMaterialsScreen.swift#L267) |
| News last pending card `rcfade` | 340 E after100; continuous opacity1→0/scale1→.97 | Last card now uses continuous340 E fade/scale after100 (was rcout endpoints at30%); adaptive grid still has no flex collapse | Fixed last-card track; flex collapse pending | [`OverlayMotion.swift:692`](../../Sources/BeepbarApp/OverlayMotion.swift#L692) |
| Field/rename focus `ring-in` | 240 E: spread10 transparent→focused ring | Existing ComponentFocusRing; no motion under Reduce Motion | Mapped (source) | [`Components/ComponentControls.swift:339`](../../Sources/BeepbarApp/Components/ComponentControls.swift#L339) |
| Welcome `winin` / sidebar `rise` | 450 E scale.97; sidebar400 E +100, Y8 | Existing shell welcome modifier | Mapped (source) | [`OverlayMotion.swift:660`](../../Sources/BeepbarApp/OverlayMotion.swift#L660) |
| Native menu `mi-blink` | 140 step-end; transparent→blue at50%; JS action at140 | NSMenu owns timing and highlight | Native: exact CSS motion unavailable | [`CourseOrganizeScreen.swift:29`](../../Sources/BeepbarApp/CourseOrganizeScreen.swift#L29) |
| Native course swatches | Scale1.18 /200 S; shadow150 C | NSMenu owns hover rendering | Native: exact CSS motion unavailable | [`CourseOrganizeScreen.swift:59`](../../Sources/BeepbarApp/CourseOrganizeScreen.swift#L59) |
| Sidebar caught-up thumbnail `pari-th` | 700 E; scale1→1.12@40%→1; ring0→8/alpha.55→0 | No caught-up thumbnail input in current sidebar | Pending state/presentation | [`ShellSidebar.swift:111`](../../Sources/BeepbarApp/ShellSidebar.swift#L111) |
| File-drag lift/return/flight | dg-in260 E; dgc-in300 S from.96/rotate0; lift280 S; gaps250 E; flight350 E scale.26/rotate0, opacity200 X +150; return300 SS opacity120 C +200; auto-folder600 delay | No custom drag ghost/flight counterpart | Pending presentation (not a file-operation change) | [`CourseMaterialsScreen.swift:416`](../../Sources/BeepbarApp/CourseMaterialsScreen.swift#L416) |
| File-drag targets | slot-in250 E opacity0/scale.96; folder scale1.12 /280 S; fold-bnc420 S [1,1.3/Y−2@28%,.94@60%,1]; row wash600 ease-out; row opacity/translate250 E, scale280 S, background150 C/shadow200 C | No custom slot/ghost/folder-bounce state | Pending presentation | [`CourseMaterialsScreen.swift:416`](../../Sources/BeepbarApp/CourseMaterialsScreen.swift#L416) |
| Settings window resize/tabs | Window width/left/top/height340 E; groups340 E ×70; rows340 E +block×70+110+35r; first6; slider350 selection | Current Settings resize is immediate (setFrame without animation); owner must add340 E. Other motion requires owner verification | Handoff: Settings files/tokens excluded | [`SettingsScreen.swift:57`](../../Sources/BeepbarApp/SettingsScreen.swift#L57) |
| Aspetto theme/palette View Transition | Root old/new400 E; fade() snapshot commit waits45; no transition under reduced motion | Needs old/new surface crossfade, not per-token colour tween | Handoff: Aspetto owner | [`SettingsLookTab.swift:15`](../../Sources/BeepbarApp/SettingsLookTab.swift#L15) |
| Aspetto cards/rows | Cards340 E +70b+110+35r; thumbnail lift−2/300 SS, shadow200 C; check scale.5→1/300 S, opacity150 C; press.97 /80 SS, release300 SS | Owner must apply final cascade, not .easeOut(80) | Handoff: Aspetto owner | [`SettingsLookTab.swift:15`](../../Sources/BeepbarApp/SettingsLookTab.swift#L15) |
| Aspetto swatches/sliders/wallpaper | Swatch/colourwell/thumb/wallpaper scale200 S; swatch shadow150 C; course-dot background200 C; course swatch hover1.18; range thumb hover1.15 / active1.2 | Owner verification required | Handoff: Aspetto owner | [`SettingsLookTab.swift:15`](../../Sources/BeepbarApp/SettingsLookTab.swift#L15) |
| Aspetto palette editor / warning | pe-in380 E opacity0/scale.86, pe-out200 X opacity0/scale.9; origin clicked card --ox/--oy; removal200; warning cb-a300 E fromY6 | Owner must implement editor-specific motion instead of toolbar unroll | Handoff: Aspetto owner | [`SettingsLookTab.swift:15`](../../Sources/BeepbarApp/SettingsLookTab.swift#L15) |
| Tour spotlight/overlay | Overlay fade300 ease-out; rect left/top/width/height600 E, radius500 E, shadow450 C; dim.24–.46; pulse2600 E +1000 infinite (opacity.8→0/scale1→1.025 by70%) | Not built | Listed only (excluded) | Not built; design `app.css:1874–1960` / prototype `tourSteps()` |
| Tour card/content | Card entrance450 SS opacity0/scale.96/Y8; position650 SS,width500 E; content420 E opacity0/Y6 | Not built | Listed only (excluded) | Not built; design `app.css:1874–1960` / prototype `tourSteps()` |
| Tour controls/progress/tags | Skip background150 C,scale200 S; button background150 C/scale220 S; press.97 /60; dots width400 S,opacity/background250 C; final check500 E +250; tags opacity280 C/scale.9→1 400 S | Not built | Listed only (excluded) | Not built; design `app.css:1874–1960` / prototype `tourSteps()` |
| Tour cursor/ripple/notification | Cursor translate --cd default900 E,opacity300 C (snap opacity only); ripple600 E .3→1.5/alpha.9→0; notification fromX120% /600 SS,opacity300 C | Not built; scripted step schedules are in prototype tourSteps() | Listed only (excluded) | Not built; design `app.css:1874–1960` / prototype `tourSteps()` |
| Reduce Motion | Global animations/transitions none, active scale none, strike hidden; Tour card/content200 linear fade, tags/notification opacity200 linear, no cursor/pulse, final scripted state | Existing respectReducedMotion plus explicit geometric gates; Home fixes keep static geometry | Mapped; playback pending | [`HomeLayoutViews.swift:46`](../../Sources/BeepbarApp/HomeLayoutViews.swift#L46) |

Handoff: build and run `render-motion.sh` / `capture-app-motion.sh` for the new `home-*-entrance`, `home-mosaic-hover`, `home-mosaic-press`, `home-week-press`, `home-go-hover` cases. `home-mosaic-resize` is an app-only geometry probe. Pointer coordinates assume the default 1280 × 820 shell and require hit-target verification. Missing trigger entries explicitly identify captures still needed for panel accordion/bar, excluded rows, Quick Look and fullscreen. The custom Quick Look board now scales about its source row (or the panel's own default origin); live files still use system Quick Look. No account data, app launch, build, push or merge was used in this audit. The handoff changes are uncommitted: the sandbox prevents Git from creating its worktree index lock in the shared repository metadata. Syntax-only `swiftc -frontend -parse`, JSON parsing and `git diff --check` passed; these do not check SwiftUI types or rendering.

Remaining outside the owner exclusions: prototype drag ghost/drop-slot/folder motion, sidebar caught-up thumbnail state, News flex collapse, and native-menu effects do not yet match the design. These are explicit limits, not “match” entries. Existing system Quick Look/NSMenu rendering is platform-owned. No new files were introduced, so no Xcode registration is needed.

Tour state-driver schedule (absolute delay from entering each step; no auto-advance): Step 1: 200, 450, 1450, 2100, 2500, 2900, 3300, 3600, 4500 ms; Step 2: 200, 400, 1100, 1500, 1900, 2300, 2700, 3100, 3600, 4000, 4700 ms; Step 3: 200, 600, 1500, 1900, 2600, 3100, 4100 ms; Step 4: 200, 500, 1400, 1900, 2600, 4200, 4400, 5000, 5900, 7000 ms; Step 5: 700, 900, 1900, 2300, 3100, 3600, 4200 ms; Step 6: 700, 900, 1900, 3800 ms; Step 7: 600, 800, 1500, 1900, 2300, 3300, 3800, 4800 ms; Step 8: 600 ms. Cursor segment durations use event `d` (default900); Reduce Motion jumps to the final phase/tags/notification state and skips the script. `tourFocus` waits80 ms and refocus waits70 ms; onboarding schedules the optional Tour1400 ms after completion.

<details>
<summary>Complete 15 Dec CSS motion declarations and keyframes (source inventory)</summary>

The following inventory includes **every** line containing a transition, animation, keyframe, duration or delay in `app.css`. Earlier declarations can be overridden later in the cascade (for example `drop`/`sheet`/old segmented timings); the audit above uses the final rule. The source line prefixes are stable for import `0ed8e4a1`. This retains exact percentage stops, selectors, origins, easing, delays, negative phase offsets and reduced-motion overrides without substituting prose approximations.

```css
77: .tb-sync{position:absolute;bottom:1px;right:4px;width:9px;height:9px;border-radius:50%;border:1.6px solid currentColor;border-right-color:transparent;animation:spin 1s linear infinite}
84: .dd{position:absolute;z-index:40;min-width:236px;padding:5px;border-radius:12px;display:flex;flex-direction:column;animation:drop .16s ease-out both}
114: .it{position:relative;display:flex;align-items:center;gap:8px;width:100%;height:32px;padding:0 8px;border:0;border-radius:8px;background:none;text-align:left;transition:background-color .15s}
166: .btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;height:28px;padding:0 12px;border:0;border-radius:14px;background:var(--fill-2);font-weight:500;white-space:nowrap;transition:background-color .15s}
190: .tg{width:38px;height:22px;border:0;padding:0;border-radius:11px;background:var(--fill-2);position:relative;flex:none;transition:background-color .2s;box-shadow:inset 0 0 0 .5px var(--hair)}
191: .tg::after{content:"";position:absolute;top:2px;left:2px;width:18px;height:18px;border-radius:50%;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,.25);transition:transform .2s cubic-bezier(.3,.8,.3,1)}
213: .cc{display:flex;align-items:center;gap:12px;height:64px;padding:0 12px;border:0;border-radius:14px;text-align:left;background-color:var(--surface);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:0 0 0 .5px var(--hair);transition:background-color .15s}
223: .row{position:relative;display:flex;align-items:center;gap:10px;height:40px;flex:none;padding:0 8px;border-radius:8px;transition:background-color .12s}
233: .row .acts{position:absolute;right:6px;top:50%;margin-top:-14px;display:flex;gap:2px;padding-left:20px;opacity:0;transition:opacity .12s;background:linear-gradient(90deg,transparent,var(--row-h) 20px)}
242: .chk i{position:relative;width:20px;height:20px;border-radius:50%;display:grid;place-items:center;box-shadow:inset 0 0 0 1.25px var(--ter);color:transparent;transition:background-color .15s,box-shadow .18s}
243: .chk i::before{content:"";position:absolute;inset:0;border-radius:50%;background:linear-gradient(180deg,color-mix(in srgb,#fff 20%,var(--ok)),var(--ok) 70%);box-shadow:inset 0 .5px 0 rgba(255,255,255,.45),inset 0 0 0 .5px color-mix(in srgb,#000 10%,transparent),0 .5px 1.5px color-mix(in srgb,var(--ok) 55%,transparent);scale:.3;opacity:0;transition:scale .16s ease-in,opacity .14s ease-in}
250: path[pathLength]{stroke-dasharray:1 3;stroke-dashoffset:0;transition:stroke-dashoffset .12s ease-in}
262: .disc .ic{width:10px;height:10px;transition:transform .15s}
273: .selbar{position:absolute;left:12px;right:12px;bottom:12px;height:48px;display:flex;align-items:center;gap:8px;padding:0 6px 0 16px;border-radius:24px;z-index:4;animation:rise .3s cubic-bezier(.2,.8,.2,1) both}
330: .ql{position:absolute;z-index:20;left:300px;top:70px;width:780px;height:640px;border-radius:16px;display:flex;flex-direction:column;overflow:hidden;animation:pop .22s cubic-bezier(.2,.8,.2,1) both;box-shadow:inset 0 1px 0 var(--spec-2),0 0 0 .5px var(--rim),0 40px 80px -20px rgba(0,0,0,.55)}
344: .sheet{position:absolute;z-index:16;left:50%;top:60px;transform:translateX(-50%);border-radius:18px;padding:20px;display:flex;flex-direction:column;gap:14px;animation:sheet .25s cubic-bezier(.2,.8,.2,1) both}
350: .alert{position:absolute;z-index:16;left:50%;top:50%;transform:translate(-50%,-50%);width:300px;border-radius:18px;padding:20px 16px 16px;display:flex;flex-direction:column;align-items:center;gap:8px;text-align:center;animation:pop .22s cubic-bezier(.2,.8,.2,1) both}
356: .toast{position:absolute;z-index:14;left:50%;bottom:20px;transform:translateX(-50%);display:flex;align-items:center;gap:10px;height:40px;padding:0 6px 0 14px;border-radius:20px;white-space:nowrap;font-size:12px;animation:rise .3s cubic-bezier(.2,.8,.2,1) both}
385: .setw{position:absolute;z-index:22;left:380px;top:96px;width:680px;border-radius:18px;overflow:hidden;display:flex;flex-direction:column;background:var(--win);-webkit-backdrop-filter:blur(40px) saturate(1.5);backdrop-filter:blur(40px) saturate(1.5);box-shadow:var(--drop-big);animation:pop .22s cubic-bezier(.2,.8,.2,1) both}
426: .kbs{position:absolute;z-index:18;left:50%;top:44px;transform:translateX(-50%);width:920px;border-radius:20px;padding:20px 24px 24px;display:flex;flex-direction:column;gap:16px;animation:pop .22s cubic-bezier(.2,.8,.2,1) both}
450: .pnl{position:absolute;z-index:35;top:34px;right:14px;width:380px;padding:10px;border-radius:26px;display:flex;flex-direction:column;gap:8px;animation:drop .2s ease-out both}
458: .hi.ring svg{width:16px;height:16px;animation:spin 1.2s linear infinite}
476: .pcard{display:flex;flex-direction:column;gap:8px;padding:12px;border-radius:16px;background-color:var(--fill);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:inset 0 0 0 .5px var(--hair);transition:background-color .2s}
531: @keyframes rise{from{opacity:0;translate:0 8px}to{opacity:1;translate:0 0}}
532: @keyframes pop{from{opacity:0;scale:.97}to{opacity:1;scale:1}}
533: @keyframes sheet{from{opacity:0;translate:0 -12px}to{opacity:1;translate:0 0}}
534: @keyframes drop{from{opacity:0;translate:0 -4px}to{opacity:1;translate:0 0}}
535: @keyframes spin{to{transform:rotate(360deg)}}
536: @media (prefers-reduced-motion:reduce){.mac *{animation:none!important;transition:none!important}}
592: .aura i{position:absolute;border-radius:50%;filter:blur(70px);opacity:.6;will-change:translate,scale;animation:drift 42s ease-in-out infinite alternate}
595: .aura .b2{width:580px;height:560px;right:-180px;top:-140px;background:var(--a2);animation-duration:51s;animation-delay:-14s}
596: .aura .b3{width:760px;height:520px;left:28%;bottom:-300px;background:var(--a3);animation-duration:47s;animation-delay:-7s}
597: .aura .b4{width:440px;height:440px;right:6%;bottom:-160px;background:var(--a4);animation-duration:58s;animation-delay:-21s}
600: @keyframes drift{0%{translate:0 0;scale:1}50%{translate:48px 34px;scale:1.08}100%{translate:-36px 22px;scale:.95}}
603: .aura{transition:--a1 .6s,--a2 .6s}
617: .content.nv0 > .cover .bg{animation:cover-a .45s var(--ease) both}
618: .content.nv1 > .cover .bg{animation:cover-b .45s var(--ease) both}
619: @keyframes cover-a{from{scale:1.06}}
620: @keyframes cover-b{from{scale:1.06}}
623: .cbtn .pl{transition:scale .26s var(--spring)}
625: .cbtn.gl.just{animation:aula-ok .45s ease-out both}
626: .cbtn.gl.just .ic path{animation:chk-stroke .26s var(--ease) .08s both}
627: @keyframes aula-ok{from{background:var(--ok);box-shadow:inset 0 0 0 .5px rgba(255,255,255,.45)}}
630: .chk i{transition:background-color .15s,box-shadow .18s,scale .2s var(--spring)}
631: .chk:active i{scale:.86;transition-duration:.06s}
632: .chk.on.just i{animation:chk-pop .42s var(--ease) both;animation-delay:calc(var(--j,0) * 45ms)}
633: .chk.on.just i::before{animation:chk-fill .3s var(--spring) both;animation-delay:calc(var(--j,0) * 45ms)}
634: .chk.on.just i::after{animation:chk-ring .4s var(--ease) both;animation-delay:calc(var(--j,0) * 45ms + 60ms)}
635: .chk.on.just .ic path{animation:chk-stroke .24s var(--ease) both;animation-delay:calc(var(--j,0) * 45ms + 110ms)}
636: @keyframes chk-pop{0%{scale:1}14%{scale:.88}55%{scale:1.1}100%{scale:1}}
637: @keyframes chk-fill{from{scale:0;opacity:.4}}
638: @keyframes chk-ring{from{scale:1;opacity:.55}to{scale:1.75;opacity:0;box-shadow:0 0 0 .5px var(--ok)}}
639: @keyframes chk-stroke{from{stroke-dashoffset:1.25}}
640: @keyframes chk-draw{from{clip-path:inset(0 100% 0 0)}to{clip-path:inset(0 0 0 0)}}
641: .row .ttl2 b{transition:color .25s}
642: .sw::before{transition:background-color .3s}
645: .selbar{animation:selbar-in .4s var(--spring) both;transform-origin:50% 100%} /* sale dal bordo basso del suo pannello (il pannello ritaglia) */
646: @keyframes selbar-in{from{opacity:0;translate:0 72px}}
647: @keyframes selbar-out{to{opacity:0;translate:0 72px}}
648: .selbar.out{pointer-events:none;animation:selbar-out .22s var(--ease-in) both}
652: .seg.sl::before{content:"";position:absolute;top:2px;bottom:2px;left:2px;width:calc((100% - 4px - (var(--sn) - 1) * 2px) / var(--sn));border-radius:7px;background:var(--surface-2);box-shadow:0 .5px 2px rgba(0,0,0,.16);translate:calc(var(--k) * (100% + 2px)) 0;transition:translate .34s var(--spring-soft)}
654: .seg.sl button{position:relative;z-index:1;justify-content:center;transition:color .2s}
658: .disc .ic{transition:transform .24s var(--ease)}
659: .frow.in{animation:row-in .3s var(--ease) both;animation-delay:calc(var(--i,0) * 22ms)}
660: @keyframes row-in{from{opacity:0;translate:0 -6px}}
661: .row .acts{translate:6px 0;transition:opacity .12s,translate .22s var(--ease)}
665: .ren,.fld:focus{animation:ring-in .24s var(--ease)}
666: @keyframes ring-in{from{box-shadow:0 0 0 10px rgba(10,122,255,0)}}
667: .row.flash{animation:row-wash .45s ease-out backwards}
668: .row.flash .ttl2 b{animation:name-in .3s var(--ease) backwards}
669: @keyframes row-wash{from{background-color:var(--sel-strong)}}
670: @keyframes name-in{from{opacity:.3;translate:0 3px}}
673: .grp.exg,.row.exr{animation:fade-up .28s var(--ease) both;animation-delay:calc(var(--i,0) * 40ms + 40ms)}
674: .grp.exg{animation-delay:0ms}
675: @keyframes fade-up{from{opacity:0;translate:0 6px}}
678: .row.out,.row.exr.out{overflow:hidden;pointer-events:none;animation:row-out .24s cubic-bezier(.4,0,.2,1) both}
679: @keyframes row-out{0%{opacity:1;scale:1;height:40px}45%{opacity:0;scale:.97;height:40px}100%{opacity:0;scale:.97;height:0}}
682: .row.wd .ttl2 b{position:relative;align-self:flex-start;max-width:100%;opacity:.62;transition:color .25s,opacity .3s var(--ease) calc(150ms + var(--o,0) * 70ms)}
683: .row.wd .ttl2 small{opacity:.55;transition:opacity .3s var(--ease) calc(150ms + var(--o,0) * 70ms)}
684: .row.wd .ttl2 b::after{content:"";position:absolute;left:0;right:0;top:calc(50% + 2.5px);height:1.5px;margin-top:-.75px;border-radius:1px;background:var(--sec);transform-origin:0 50%;animation:strike .3s var(--ease) calc(150ms + var(--o,0) * 70ms) both}
685: @keyframes strike{from{scale:0 1}to{scale:1 1}}
686: .row.out.wd{overflow:hidden;pointer-events:none;animation:row-done .32s var(--ease) calc(650ms + var(--o,0) * 70ms) both}
687: @keyframes row-done{0%{opacity:1;scale:1;height:40px}55%{opacity:0;scale:.97;height:22px}100%{opacity:0;scale:.96;height:0}}
689: .row.back{overflow:hidden;animation:row-back .45s var(--ease) backwards}
690: @keyframes row-back{0%{height:0;opacity:0;background-color:var(--sel-strong)}50%{height:40px;opacity:1;background-color:var(--sel-strong)}}
693: .dd{animation:menu-in .18s var(--ease) both;transform-origin:var(--ox,0) var(--oy,0)} /* --ox/--oy: il punto da cui nasce (pulsante o clic) */
695: .dd.out{pointer-events:none;animation:menu-out .12s var(--ease-in) both}
696: @keyframes menu-in{from{opacity:0;scale:.96}}
697: @keyframes menu-out{to{opacity:0;scale:.96}}
698: .dd.mbdd .mi.blink{animation:mi-blink .14s step-end both}
699: @keyframes mi-blink{0%{background:transparent;color:var(--label)}50%{background:var(--new);color:#fff}}
700: .swr button{transition:scale .2s var(--spring),box-shadow .15s}
704: .ql{transform-origin:var(--ox,50%) var(--oy,30%);animation:ql-in .32s var(--ease) both;--dx:28px}
708: .ql.out{pointer-events:none;animation:ql-out .16s var(--ease-in) both}
709: @keyframes ql-in{0%{opacity:0;scale:.3}35%{opacity:1}}
710: @keyframes ql-out{to{opacity:0;scale:.4}}
711: .ql.pa .page,.ql.pa .qt{animation:ql-pa .26s var(--ease) both}
712: .ql.pb .page,.ql.pb .qt{animation:ql-pb .26s var(--ease) both}
713: @keyframes ql-pa{from{opacity:0;translate:var(--dx) 0}}
714: @keyframes ql-pb{from{opacity:0;translate:var(--dx) 0}}
717: .scrim{animation:fade-in .22s ease-out both}
718: .sheet{transform-origin:0 0;animation:sheet-in .34s var(--ease) both}
719: .alert{transform-origin:0 0;--sd:240px;animation:alert-in .34s var(--ease) both}
721: .kbs{transform-origin:0 0;animation:sheet-in .34s var(--ease) both}
722: .kbs .kg{animation:fade-up .3s var(--ease) both}
723: .kbs .kg:nth-child(2){animation-delay:40ms}
724: .kbs .kg:nth-child(3){animation-delay:80ms}
725: .sh-out .scrim{animation:fade-out .18s ease-in both}
726: .sh-out .sheet,.sh-out .kbs{animation:sheet-out .22s var(--ease-in) both}
727: .sh-out .alert{animation:alert-out .2s var(--ease-in) both}
728: @keyframes fade-in{from{opacity:0}}
729: @keyframes fade-out{to{opacity:0}}
731: @keyframes sheet-in{0%{opacity:0;translate:0 -100%;clip-path:inset(100% -60px -60px -60px)}25%{opacity:1}100%{clip-path:inset(0 -60px -60px -60px)}}
732: @keyframes sheet-out{0%{clip-path:inset(0 -60px -60px -60px)}75%{opacity:1}100%{opacity:0;translate:0 -100%;clip-path:inset(100% -60px -60px -60px)}}
733: @keyframes alert-in{from{opacity:0;translate:0 calc(-1 * var(--sd))}}
734: @keyframes alert-out{to{opacity:0;translate:0 calc(-1 * var(--sd))}}
735: @keyframes pop-out{to{opacity:0;scale:.96}}
740: .sheet.org:is(.fwd,.bwd) > :not(.osteps){animation:step-in .3s var(--ease) both}
741: @keyframes step-in{from{opacity:0;translate:var(--dx) 0}}
742: .osteps span,.osteps i{transition:color .25s,background-color .25s}
743: .osteps .ok i{animation:step-ok .36s var(--spring) both}
744: @keyframes step-ok{from{scale:.6}}
745: .otrees .otree:last-child .ofo{animation:fade-up .26s var(--ease) both;animation-delay:calc(var(--i,0) * 35ms)}
746: .otrees .otree:last-child .ofl:not(.mv){animation:fade-in .26s ease-out both;animation-delay:120ms}
747: .ofl.mv{animation:fly-in .42s var(--ease) both;animation-delay:calc(140ms + var(--i,0) * 40ms)}
748: @keyframes fly-in{0%{opacity:0;translate:-56px 0;color:var(--sec)}60%{opacity:1}}
749: .odone .hi.ring svg{animation:none;rotate:-90deg}
750: .odone .hi.ring circle:last-child{animation:ring-fill 1.6s cubic-bezier(.45,0,.2,1) both}
751: @keyframes ring-fill{from{stroke-dasharray:3 100}to{stroke-dasharray:100 100}}
752: .odone .pbar span{animation:bar-fill 1.6s cubic-bezier(.45,0,.2,1) both}
753: @keyframes bar-fill{from{width:3%}to{width:100%}}
754: .odone .hi.ok{animation:ok-pop .45s var(--spring) both}
755: .odone .hi.ok .ic{animation:chk-draw .3s var(--ease) .12s both}
756: @keyframes ok-pop{from{opacity:0;scale:.4}}
760: .toast.ta{animation:toast-a .38s var(--spring) both}
761: .toast.tb{animation:toast-b .38s var(--spring) both}
762: .toast.out{animation:toast-out .2s var(--ease-in) both}
763: @keyframes toast-a{from{opacity:0;translate:0 64px}}
764: @keyframes toast-b{from{opacity:0;translate:0 64px}}
765: @keyframes toast-out{to{opacity:0;translate:0 64px}} /* sale dal bordo basso della finestra e ci torna */
768: @media (prefers-reduced-motion:reduce){.mac *::before,.mac *::after{animation:none!important;transition:none!important}}
772: @keyframes bb-in{from{opacity:0;translate:0 6px}}
773: @keyframes bb-in-b{from{opacity:0;translate:0 6px}}
774: @keyframes bb-panel{from{opacity:0;scale:.96;translate:0 -6px}}
775: @keyframes bb-panel-out{to{opacity:0;scale:.98;translate:0 -4px}}
776: @keyframes bb-pop{from{opacity:0;scale:.4}}
777: @keyframes bb-fade{from{opacity:0}}
778: @keyframes bb-wipe{from{clip-path:inset(0 100% 0 0)}to{clip-path:inset(0 0 0 0)}}
779: @keyframes bb-pie{from{--p:0%}}
780: @keyframes bb-ping{from{box-shadow:0 0 0 0 color-mix(in srgb,var(--new) 55%,transparent)}to{box-shadow:0 0 0 6px transparent}}
781: @keyframes bb-tick{45%{scale:1.35}}
782: @keyframes bb-grow{from{max-width:0;opacity:0;padding-left:0;padding-right:0}to{max-width:120px;opacity:1}}
783: @keyframes bb-settle{from{rotate:-180deg;opacity:0}}
784: @keyframes bb-breathe{50%{opacity:.35}}
786: .mbt{transition:background-color .15s}
787: .mbt .ic,.cta .pl,.calm .chev,.pca .chev,.open .logo,.vtg .ic{transition:scale .3s var(--spring),translate .25s var(--ease),rotate .4s var(--spring),opacity .3s}
789: .pcard{transition:background-color .2s,scale .3s var(--spring-soft)}
793: .tb-dot,.tb-ring{animation:bb-pop .4s var(--spring) both}
794: .tb-sync{animation:spin 1s linear infinite,bb-fade .2s both}
795: .pnl{transform-origin:calc(100% - 150px) 0;animation:bb-panel .28s var(--ease) both}
796: .pnl.out{animation:bb-panel-out .14s ease-in forwards;pointer-events:none}
797: .hd .hi{animation:bb-pop .4s var(--spring) both;animation-delay:140ms}
798: .hd .hi.ring{animation:bb-fade .2s both}
799: :is(.hd .icb,.tbar .tbb)[aria-label^="Sincronizza"] .ic{animation:bb-settle .45s var(--ease) both}
800: :is(.hd .icb,.tbar .tbb)[aria-label^="Ferma"]{animation:bb-pop .3s var(--spring) both}
801: .pcard .hist{animation:bb-wipe .6s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms + 120ms)}
802: .pcard .pie{animation:bb-pie .7s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms + 120ms);transition:--p .45s var(--ease)}
803: .hb{transition:box-shadow .3s}
804: .hb span{transition:height .45s var(--ease)}
805: .nbg{animation:bb-pop .4s var(--spring) both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms + 200ms)}
806: .ppl .rec i{animation:bb-ping 1.1s ease-out both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms + 450ms)}
807: .rcw:has(.mk.undo) .mk:not(.undo) .ic{animation:bb-tick .42s var(--spring)}
808: .mk.undo{overflow:hidden;animation:bb-grow .34s var(--ease) both}
809: .pdone .ic{animation:bb-pop .45s var(--spring) both;animation-delay:80ms}
810: .home .scroll > .row.out:not(.wd){animation:row-out .3s .3s cubic-bezier(.4,0,.2,1) both}.home .scroll > .row.out.wd{animation:row-done .32s var(--ease) calc(650ms + var(--o,0) * 70ms) both}
811: .it .bdg{animation:bb-pop .36s var(--spring) both}
812: .dot{transition:background-color .3s}
813: .stt .dot.n,.who .dot.n{animation:bb-breathe 1.4s ease-in-out infinite}
815: .vtg::before{content:"";position:absolute;left:2px;top:2px;width:28px;height:20px;border-radius:7px;background:var(--surface-2);box-shadow:0 .5px 1.5px rgba(0,0,0,.15);transition:translate .34s var(--spring)}
818: .vtg button{position:relative;z-index:1;transition:color .2s}
822: @keyframes fade{from{opacity:0}}
823: @keyframes fadeout{to{opacity:0}}
824: @keyframes iconpop{from{opacity:0;scale:.4}}
825: @keyframes draw{from{stroke-dashoffset:20}to{stroke-dashoffset:0}}
826: .vctl > .icb:first-child .ic{animation:swap .26s var(--spring) backwards}
827: @keyframes swap{from{opacity:0;scale:.5;filter:blur(2px)}}
828: .vctl .icb .ic{transition:rotate .35s var(--spring)}
829: .vctl .icb[aria-label^="Indietro di 10"]:active .ic{rotate:-30deg;transition-duration:.1s}
830: .vctl .icb[aria-label^="Avanti di 10"]:active .ic{rotate:30deg;transition-duration:.1s}
831: .scrub i{transition:height .18s var(--ease)}
832: .scrub b{transition:height .18s var(--ease),width .5s var(--ease)}
833: .scrub s{transition:left .5s var(--ease),scale .2s var(--spring)}
837: .vlab.t0{animation:tick0 .26s var(--ease) backwards}
838: .vlab.t1{animation:tick1 .26s var(--ease) backwards}
839: .vlab.t2{animation:tick2 .26s var(--ease) backwards}
840: @keyframes tick0{from{opacity:0;translate:0 6px;filter:blur(2px)}}
841: @keyframes tick1{from{opacity:0;translate:0 6px;filter:blur(2px)}}
842: @keyframes tick2{from{opacity:0;translate:0 6px;filter:blur(2px)}}
843: .vpop{transform-origin:var(--ox,75%) var(--oy,100%);animation:vpopin .18s var(--ease) backwards} /* nasce dal punto del clic sul chip Audio */
844: .vpop.out{pointer-events:none;animation:menu-out .12s var(--ease-in) both}
845: @keyframes vpopin{from{opacity:0;scale:.96}}
847: .btn.donebtn.just{animation:donepulse .42s var(--spring),halo .6s ease-out}
848: .vchip.donechip.just{animation:donepulse .42s var(--spring)}
849: .donebtn.just .ic,.donechip.just .ic{animation:iconpop .4s var(--spring) backwards}
850: .donebtn.just .ic path,.donechip.just .ic path,.choice .hi.ok .ic path,.rcards .hi.ok .ic path{stroke-dasharray:20;animation:draw .3s .08s ease-out backwards}
851: .donebtn.just .lbl,.donechip.just .lbl{animation:tick0 .26s var(--ease) backwards}
853: @keyframes donepulse{40%{scale:1.06}}
854: @keyframes halo{from{box-shadow:0 0 0 0 color-mix(in srgb,var(--ok) 45%,transparent)}to{box-shadow:0 0 0 10px transparent}}
855: .btn.wlbtn .ic path{fill:currentColor;fill-opacity:0;transition:fill-opacity .2s}
857: .btn.wlbtn.just .ic{animation:bmdrop .42s var(--spring) backwards}
858: @keyframes bmdrop{from{opacity:.4;translate:0 -5px;scale:1.2}}
859: .pfull{animation:fade .28s ease-out backwards}
860: .pfull .slide{animation:zoomin .42s var(--ease) backwards}
861: .pfull .ptop{animation:fade .3s .12s backwards}
862: .pfull .vctl{animation:rise .36s .1s var(--ease) backwards}
863: .pfull .nxt{animation:nxtin .4s .28s var(--ease) backwards;transition:translate .25s var(--ease)}
865: @keyframes zoomin{from{opacity:0;scale:.94}}
866: @keyframes nxtin{from{opacity:0;translate:16px 0}}
869: .rc.out{pointer-events:none;animation:rcout .34s .1s var(--ease) forwards}
871: .rc.out.last{animation-name:rcfade}
875: @keyframes rcout{30%{opacity:0;scale:.97}to{opacity:0;scale:.97;flex-grow:0;padding-left:0;padding-right:0;margin-left:-12px}}
876: @keyframes rcfade{to{opacity:0;scale:.97}}
877: .rcards .hi.ok{animation:iconpop .4s var(--spring) backwards}
878: .tg{transition:background-color .25s}
879: .tg::after{transition:transform .32s cubic-bezier(.3,1.35,.5,1),width .18s var(--ease)}
882: .scrim.out{pointer-events:none;animation:fadeout .16s ease-in forwards}
883: .alert.out{pointer-events:none;animation:alertout .16s ease-in forwards}
884: @keyframes alertout{to{opacity:0;scale:.96}}
885: .obw{animation:pop .34s var(--ease) backwards}
886: .obw.out{pointer-events:none;animation:obout .26s ease-in forwards}
887: @keyframes obout{to{opacity:0;scale:.96}}
889: .logo.big::after{content:"";position:absolute;inset:0;pointer-events:none;background:linear-gradient(105deg,transparent 30%,rgba(255,255,255,.5) 50%,transparent 70%);translate:-110% 0;animation:sheen .45s .32s ease-in-out forwards}
890: @keyframes sheen{to{translate:110% 0}}
891: .radio{transition:box-shadow .26s var(--spring)}
892: .choice .hi.ok{animation:iconpop .4s var(--spring) backwards}
894: .btn.busy::before{content:"";width:12px;height:12px;border-radius:50%;border:1.6px solid currentColor;border-right-color:transparent;animation:spin .8s linear infinite}
895: .win.hello{animation:winin .45s var(--ease) backwards}
896: .win.hello .side{animation:rise .4s .1s var(--ease) backwards}
897: @keyframes winin{from{opacity:0;scale:.97}}
898: ::view-transition-old(root),::view-transition-new(root){animation-duration:.4s;animation-timing-function:cubic-bezier(.2,.8,.2,1)}
900:   .mac *::before,.mac *::after{animation:none!important;transition:none!important}
902:   ::view-transition-old(root),::view-transition-new(root){animation:none}
914: .tocfill{position:absolute;inset:0;display:grid;place-items:center;clip-path:inset(calc(75% - var(--p, 0%) * .542) 0 0 0);transition:clip-path .32s cubic-bezier(.2,.8,.2,1)}
916: .mbt.done .tocw > .ic{animation:tocdone .5s cubic-bezier(.34,1.56,.64,1)}
917: @keyframes tocdone{40%{scale:1.18}}
925: .sbpill{position:absolute;left:8px;top:0;width:216px;height:32px;border-radius:8px;background:var(--sel-strong);translate:0 var(--y,36px);opacity:0;pointer-events:none;transition:translate var(--slide),opacity .15s}
934:   .seg::before,.tabs::before,.mbar::after{content:"";position:absolute;z-index:0;top:anchor(top);bottom:anchor(bottom);left:anchor(left);right:anchor(right);position-anchor:--on;width:auto;height:auto;translate:none;pointer-events:none;transition:left var(--slide),right var(--slide),opacity .15s}
940:   .mbar.snap::after{transition:opacity .15s}
942:   .seg > button{position:relative;z-index:1;transition:color .2s,scale .32s var(--spring)}
949: .vtg::before{transition:translate var(--slide)}
955: .row.sel.sx.sl.sa::before{animation:sxa var(--slide) both}
956: .row.sel.sx.sl.sb::before{animation:sxb var(--slide) both}
957: .row.sel.sx.fd.sa::before{animation:sfa .15s ease-out both}
958: .row.sel.sx.fd.sb::before{animation:sfb .15s ease-out both}
959: @keyframes sxa{from{translate:0 var(--from,0px)}}
960: @keyframes sxb{from{translate:0 var(--from,0px)}}
961: @keyframes sfa{from{opacity:0}}
962: @keyframes sfb{from{opacity:0}}
969: .rd.r0::before{animation:rlo0 var(--roll) both}.rd.r1::before{animation:rlo1 var(--roll) both}
970: .rd.r0 > span{animation:rli0 var(--roll) both}.rd.r1 > span{animation:rli1 var(--roll) both}
971: @keyframes rlo0{from{opacity:1;translate:0 0}to{opacity:0;translate:0 -100%}}
972: @keyframes rlo1{from{opacity:1;translate:0 0}to{opacity:0;translate:0 -100%}}
973: @keyframes rli0{from{opacity:0;translate:0 100%}}
974: @keyframes rli1{from{opacity:0;translate:0 100%}}
979:   .sbpill,.seg::before,.tabs::before,.mbar::after,.vtg::before{transition:none!important}
980:   .row.sel.sx::before,.rd::before,.rd > span{animation:none!important}
985:    3 pressione · 4 scheletri · 5 «In pari» · 6 tema (view transition, già in setTheme)
989:    «.mac *{animation:none!important}» più in alto le spegne tutte (scheletri compresi: restano ferme).
993: @keyframes cb-a{from{opacity:0;translate:0 6px}}
994: @keyframes cb-b{from{opacity:0;translate:0 6px}}
997: .content.ent .cbb{animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd))}
998: .content.ent :is(.cbr,.pcards > .pcard,.rcards > .rc):not(.out):not(.back):not(.flash):not(.in){animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--ld,0ms) + var(--b,0) * var(--bd) + var(--r0) + var(--r,var(--i,0)) * 35ms)}
999: .content.nv1.ent .cbb,.content.nv1.ent :is(.cbr,.pcards > .pcard,.rcards > .rc):not(.out):not(.back):not(.flash):not(.in){animation-name:cb-b}
1005: .pnl > :is(.hd,.calm,.lb,.pft){animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b) * var(--bd))}
1006: .pnl .pcards > .pcard{animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b) * var(--bd) + var(--r0) + var(--r,0) * 35ms)}
1007: .pnl .pcards.grid > .pcard{animation-name:cb-b} /* il cambio di nome rilancia la cascata quando passi da elenco a griglia */
1010: .setb > div{animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd))}
1012: .setb .grpbox > .fr{animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms)}
1013: .setb .grpbox > .fr:nth-child(1){--r:0}.setb .grpbox > .fr:nth-child(2){--r:1}.setb .grpbox > .fr:nth-child(3){--r:2}.setb .grpbox > .fr:nth-child(4){--r:3}.setb .grpbox > .fr:nth-child(5){--r:4}.setb .grpbox > .fr:nth-child(6){--r:5}.setb .grpbox > .fr:nth-child(n+7){animation:none}
1014: .obb > :not(.chooser){animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd))}
1016: .obb .chooser > *{animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms)}
1024: .setw.out{pointer-events:none;animation:pop-out .14s var(--ease-in) both}
1028: .mac :is(.btn,.icb,.cbtn,.mk,.tbb,.seg button,.vtg button,.it,.cta,.open,.tile,.opt,button.choice,.tab,.vchip,.calm,.lnk,.pop,.ppl .fl,.mbt,.mbm,.who,.mi.au){transition:scale .3s var(--spring-soft),background-color .2s,color .2s,box-shadow .2s,opacity .2s}
1030: .pcard:has(> .pca:active){scale:.97;transition-duration:.08s}
1033: .skb{display:block;flex:none;border-radius:6px;background:var(--fill-2);animation:sk-pulse 1.4s ease-in-out infinite}
1034: @keyframes sk-pulse{50%{opacity:.45}}
1035: .skel > :nth-child(3n+2) .skb{animation-delay:-.45s}.skel > :nth-child(3n) .skb{animation-delay:-.9s}
1036: .skel{position:absolute;inset:0;z-index:1;padding:0 8px 8px;display:flex;flex-direction:column;pointer-events:none;transition:opacity .3s var(--ease),visibility 0s .3s}
1048: .vsk{position:absolute;inset:0;z-index:2;display:grid;place-items:center;pointer-events:none;background:linear-gradient(135deg,#1d1d28,#0b0b10);transition:opacity .3s var(--ease),visibility 0s .3s}
1053: .video .slide,.video .vctl{transition:opacity .3s var(--ease)}
1056: .pgsk{position:absolute;inset:0;z-index:2;display:flex;flex-direction:column;gap:16px;padding:7% 9%;pointer-events:none;background:linear-gradient(160deg,#fbfbfd,#eef0f6);transition:opacity .3s var(--ease),visibility 0s .3s}
1060: .ql .page > .slide{transition:opacity .3s var(--ease)}
1064: .sw.pari::before{animation:pari-dot .6s var(--ease)}
1065: @keyframes pari-dot{0%{scale:1;box-shadow:0 0 0 0 color-mix(in srgb,var(--ok) 55%,transparent)}40%{scale:1.5}100%{scale:1;box-shadow:0 0 0 8px transparent}}
1066: .pcard.pari .rbw{animation:bb-wipe .7s var(--ease) both}
1067: .it.pari .th{animation:pari-th .7s var(--ease)}
1068: @keyframes pari-th{0%{scale:1;box-shadow:inset 0 0 0 .5px rgba(0,0,0,.16),0 0 0 0 color-mix(in srgb,var(--ok) 55%,transparent)}40%{scale:1.12}100%{scale:1;box-shadow:inset 0 0 0 .5px rgba(0,0,0,.16),0 0 0 8px transparent}}
1070: .content.sk.ent .scroll > :not(.skel):not(.cbr){animation:cb-a .34s var(--ease) both;animation-delay:var(--ld)}
1071: .content.sk.nv1.ent .scroll > :not(.skel):not(.cbr){animation-name:cb-b}
1079: .scroll.dragging .frow{transition:background-color .15s,box-shadow .2s,opacity .25s var(--ease),translate .25s var(--ease),scale .28s var(--spring)}
1085: .frow.dto .fold{scale:1.12;transition:scale .28s var(--spring)}
1088: .frow.gp0::before,.frow.gpe::after{content:"In ordine alfabetico, come nel Finder";position:absolute;left:34px;right:0;height:calc(var(--gn,1) * 40px - 6px);display:flex;align-items:center;justify-content:center;border-radius:8px;border:1.5px dashed color-mix(in srgb,var(--c) 50%,transparent);background:color-mix(in srgb,var(--c) 9%,transparent);font-size:11px;font-weight:500;color:var(--sec);pointer-events:none;animation:slot-in .25s var(--ease) backwards}
1091: @keyframes slot-in{from{opacity:0;scale:.96}}
1092: .frow.bnc{animation:row-wash .6s ease-out backwards}
1093: .frow.bnc .fold{animation:fold-bnc .42s var(--spring) both}
1094: @keyframes fold-bnc{0%{scale:1}28%{scale:1.3;translate:0 -2px}60%{scale:.94;translate:0 0}100%{scale:1}}
1095: .dg{position:absolute;left:0;top:0;z-index:30;pointer-events:none;animation:dg-in .26s var(--ease) backwards}
1098:   box-shadow:inset 0 1px 0 var(--spec-2),0 0 0 .5px var(--rim),0 16px 30px -10px rgba(20,22,60,.42);animation:dgc-in .3s var(--spring) backwards;transition:scale .22s var(--spring),rotate .22s var(--spring)}
1106: .dg.fly{transition:translate .35s var(--ease)}
1107: .dg.fly .dgc{scale:.26;rotate:0deg;opacity:0;transition:scale .35s var(--ease),rotate .35s var(--ease),opacity .2s var(--ease-in) .15s}
1108: .dg.back{transition:translate .3s var(--spring-soft)}
1109: .dg.back .dgc{scale:1;rotate:0deg;opacity:0;transition:scale .3s var(--spring-soft),rotate .3s,opacity .12s ease .2s}
1110: .dg.nd,.dg.nd .dgc{animation:none}
1111: @keyframes dg-in{from{translate:var(--fx) var(--fy)}}
1112: @keyframes dgc-in{from{scale:.96;rotate:0deg;box-shadow:inset 0 1px 0 var(--spec-2),0 0 0 .5px var(--rim),0 1px 2px rgba(20,22,60,.1)}}
1117: .pnl > .pnext{animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b) * var(--bd))}
1118: .pnl .prows > .pg:not(.pslot){animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b) * var(--bd) + var(--r0) + min(var(--r,0),5) * 35ms)}
1119: .pnl .prows.gr > .pg:not(.pslot){animation-name:cb-b}
1120: .pnl .pnext .pn-bar i{animation:pn-bar .7s var(--ease) both;animation-delay:calc(var(--b) * var(--bd) + var(--r0) + 120ms)}
1121: @keyframes pn-bar{from{scale:0 1}}
1150: .prow{position:relative;border-radius:14px;transition:background-color .2s}
1153: .pra{display:flex;align-items:center;gap:10px;width:100%;height:44px;padding:0 10px 0 8px;border:0;border-radius:14px;background:none;text-align:left;transition:background-color .15s,scale .3s var(--spring-soft)}
1169: .pmv{width:76px;flex:none;display:flex;align-items:center;justify-content:flex-end;gap:6px;transition:opacity .15s}
1176: .pra .chev{transition:rotate var(--slide),translate .25s var(--ease)}
1179: .pqp{position:absolute;right:32px;top:50%;translate:0 -50%;width:26px;height:26px;border-radius:50%;border:0;padding:0;display:grid;place-items:center;background:var(--c0);color:#fff;opacity:0;scale:.7;pointer-events:none;transition:opacity .15s,scale .3s var(--spring)}
1187: .pex{display:grid;grid-template-columns:minmax(0,1fr);grid-template-rows:0fr;transition:grid-template-rows var(--slide)}
1189: .pexi{min-height:0;overflow:hidden;visibility:hidden;transition:visibility 0s .35s}
1190: .xo > .pex > .pexi,.pslot.xo .pexi{visibility:visible;transition-delay:0s}
1191: .pexc{display:flex;flex-direction:column;gap:8px;padding:0 8px 10px;opacity:0;translate:0 -4px;transition:opacity .2s,translate var(--slide)}
1192: .xo > .pex .pexc,.pslot.xo .pexc{opacity:1;translate:0 0;transition-delay:.05s}
1196: .pxbtn{flex:1;min-width:0;height:28px;padding:0 10px;border:0;border-radius:14px;background:var(--fill-2);color:var(--label);font-size:12px;font-weight:500;display:inline-flex;align-items:center;justify-content:center;gap:5px;white-space:nowrap;transition:background-color .15s,color .15s,scale .3s var(--spring-soft)}
1201: .pxbtn .chev{width:10px;height:10px;color:var(--sec);transition:translate .25s var(--ease)}
1209: .ptl{width:100%;height:100%;display:flex;flex-direction:column;gap:7px;padding:10px;border:0;border-radius:14px;text-align:left;background-color:var(--fill);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:inset 0 0 0 .5px var(--hair);transition:background-color .2s,box-shadow .25s,scale .3s var(--spring-soft)}
1219: .pslot{grid-column:1 / -1;border-radius:14px;margin-bottom:0;transition:margin-bottom var(--slide)}
1224: .pnl :is(.pra,.ptl,.pn-play,.pn-art,.pxbtn,.pqp):not(:disabled):active{scale:.97;transition-duration:.08s}
1226: @media (prefers-reduced-motion:reduce){.pnl .pn-bar i{animation:none}}
1236: .hc{position:relative;display:flex;flex-direction:column;min-width:0;border-radius:16px;background-color:var(--fill);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:inset 0 0 0 .5px var(--hair);transition:background-color .2s,scale .3s var(--spring-soft)}
1238: .hc:has(> .hca:active),.hc:has(> .hcvw > .hca:active),.hc:has(> .hgb:active),.hhero:has(> .hca:active){scale:.97;transition-duration:.08s}
1247: .hci{position:absolute;inset:0;display:block;transition:scale .6s var(--ease)}
1253: .hrg .rb{position:absolute;inset:0;border-radius:50%;background:conic-gradient(var(--c) 0 var(--p),var(--fill-2) 0);-webkit-mask:radial-gradient(farthest-side,transparent calc(100% - 4.5px),#000 calc(100% - 4px));mask:radial-gradient(farthest-side,transparent calc(100% - 4.5px),#000 calc(100% - 4px));transition:--p .45s var(--ease);animation:bb-pie .7s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms + 120ms)}
1257: .hc .hist{animation:bb-wipe .6s var(--ease) both;animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms + 120ms)}
1258: .hc.pari .hist{animation:bb-wipe .7s var(--ease) both}
1285: .hhero{position:relative;flex:none;margin-bottom:8px;border-radius:18px;background-color:var(--fill);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:inset 0 0 0 .5px var(--hair);transition:background-color .2s,scale .3s var(--spring-soft)}
1290: .hpl{position:absolute;right:12px;bottom:12px;width:46px;height:46px;border-radius:50%;display:grid;place-items:center;color:#fff;background:var(--c0);box-shadow:inset 0 .5px 0 rgba(255,255,255,.35),0 6px 16px -4px rgba(0,0,0,.4);transition:scale .3s var(--spring-soft),filter .2s}
1299: .hpg .pbar > span{display:block;height:100%;border-radius:2px;background:var(--c);transition:width .45s var(--ease)}
1309: .hl2{display:flex;align-items:center;justify-content:space-between;gap:10px;height:16px;transition:opacity .2s}
1310: .hl2 .hist{flex:none;width:80px;height:12px;gap:1.5px;transition:opacity .2s}
1319: .hx{position:absolute;right:calc(var(--cw) + 11px);bottom:9px;display:flex;gap:4px;align-items:center;opacity:0;translate:6px 0;pointer-events:none;transition:opacity .2s var(--ease),translate .3s var(--spring-soft)}
1326: .hrem{transition:opacity .2s}
1328: .hrow .hl2 .hpie{margin-left:auto;transition:opacity .2s}
1338: .hgt .mk{height:26px;padding:0 10px 0 8px;font-size:11.5px;background:var(--glass-menu);-webkit-backdrop-filter:blur(18px) saturate(1.8);backdrop-filter:blur(18px) saturate(1.8);box-shadow:inset 0 0 0 .5px var(--rim),0 2px 8px -2px rgba(0,0,0,.3);opacity:0;translate:0 -3px;transition:opacity .2s var(--ease),translate .3s var(--spring-soft),scale .3s var(--spring-soft),background-color .2s}
1341: .hfab{position:absolute;right:8px;bottom:8px;z-index:2;width:40px;height:40px;border:0;padding:0;border-radius:50%;display:grid;place-items:center;background:var(--c0);color:#fff;box-shadow:inset 0 .5px 0 rgba(255,255,255,.35),0 4px 12px -2px rgba(0,0,0,.35);transition:scale .3s var(--spring-soft),filter .2s}
1343: .hfab:active{scale:.94;transition-duration:.08s}
1354: @media (prefers-reduced-motion:reduce){.hc,.hhero,.hci,.hpl,.hx,.hfab,.hgt .mk,.hrg .rb{transition:none!important;animation:none!important}}
1362: @supports (animation-timeline: scroll()){
1363:   .prows.scr{animation:pscr linear both;animation-timeline:scroll(self)}
1364:   @keyframes pscr{
1371: .pft .open{gap:9px;padding:0 10px 0 5px;font-weight:590;color:var(--label);transition:background-color .2s,scale .3s var(--spring-soft)}
1373: .pft .open .logo{transition:none}
1374: .pft .open .ol{transition:color .2s}
1375: .pft .open .oa{width:11px;height:11px;margin-left:-2px;color:var(--ter);opacity:0;translate:-3px 0;transition:opacity .2s var(--ease),translate .25s var(--ease)}
1378: @media (prefers-reduced-motion: reduce){.pft .open .oa{transition:none}}
1407: .hmr{position:relative;flex:1 1 0;min-height:112px;max-height:206px;align-items:center;padding:6px 10px 6px 6px;border-radius:16px;background-color:var(--fill);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:inset 0 0 0 .5px var(--hair);transition:background-color .2s,scale .3s var(--spring-soft)}
1408: .hmc{align-self:stretch;display:flex;align-items:center;gap:12px;min-width:0;padding:0 8px;border-radius:12px;transition:background-color .15s,scale .3s var(--spring-soft)}
1410: .hmc:active{scale:.97;transition-duration:.08s}
1425: .hut{width:100%;align-items:center;gap:11px;padding:4px 6px;border-radius:12px;transition:scale .3s var(--spring-soft)}
1426: .hut:active{scale:.97;transition-duration:.08s}
1427: .hu .hrg .rb{animation-delay:calc(var(--b,0) * var(--bd) + var(--r0) + var(--r,0) * 35ms + 120ms)}
1439: .hdsel{position:absolute;left:8px;right:8px;top:4px;height:64px;border-radius:13px;background:var(--sel);box-shadow:inset 0 0 0 .5px var(--hair);translate:0 calc(var(--i,0) * 68px);transition:translate var(--slide);pointer-events:none}
1440: .hdr{position:relative;z-index:1;flex:none;width:100%;height:64px;display:flex;align-items:center;gap:12px;padding:0 12px 0 10px;border:0;border-radius:13px;background:none;text-align:left;transition:background-color .15s,scale .3s var(--spring-soft)}
1442: .hdr:active{scale:.97;transition-duration:.08s}
1459: @media (prefers-reduced-motion:reduce){.hmr,.hmc,.hut,.hdsel,.hdr{transition:none!important;animation:none!important}}
1695: .setw{transition:width .34s var(--ease),left .34s var(--ease),top .34s var(--ease),height .34s var(--ease)}
1704: .pvbox{position:relative;display:block;width:100%;height:84px;border-radius:10px;overflow:hidden;background:var(--fill);box-shadow:0 0 0 .5px var(--hair),0 1px 2px rgba(0,0,0,.08);transition:translate .3s var(--spring-soft),box-shadow .2s}
1723: .pck{position:absolute;right:6px;top:6px;z-index:2;width:18px;height:18px;border-radius:50%;display:grid;place-items:center;background:var(--accent);color:var(--on-accent);box-shadow:0 0 0 1.5px rgba(255,255,255,.7);scale:.5;opacity:0;transition:scale .3s var(--spring),opacity .15s}
1767: .ccsw{flex:none;width:22px;height:22px;padding:0;border:0;border-radius:50%;box-shadow:inset 0 0 0 .5px rgba(0,0,0,.25),0 0 0 2px var(--surface-2);transition:scale .2s var(--spring)}
1776: .sheet.pes{z-index:26;top:96px;width:724px;max-height:calc(100% - 108px);padding:0;gap:0;display:flex;flex-direction:column;overflow:visible;transform-origin:var(--ox,50%) var(--oy,0);animation:pe-in .38s var(--ease) both}
1777: .sheet.pes.out{pointer-events:none;animation:pe-out .2s var(--ease-in) both}
1778: @keyframes pe-in{from{opacity:0;scale:.86}}
1779: @keyframes pe-out{to{opacity:0;scale:.9}}
1795: .asw{width:22px;height:22px;padding:0;border:0;border-radius:50%;box-shadow:inset 0 0 0 .5px rgba(0,0,0,.25);transition:scale .2s var(--spring),box-shadow .15s}
1798: .cwell{position:relative;width:22px;height:22px;border-radius:50%;background:conic-gradient(#ff5e57,#ffb224,#e8e800,#34c759,#00c7be,#0a84ff,#bf5af2,#ff5e57);box-shadow:inset 0 0 0 .5px rgba(0,0,0,.25);transition:scale .2s var(--spring)}
1803: .wchip{display:grid;grid-template-columns:auto minmax(0,1fr);gap:6px 8px;align-items:start;padding:9px 10px;border-radius:10px;background:var(--warn-bg);box-shadow:inset 0 0 0 .5px color-mix(in srgb,var(--warn) 50%,transparent);animation:cb-a .3s var(--ease) both}
1817: .rng::-webkit-slider-thumb{-webkit-appearance:none;appearance:none;width:16px;height:16px;margin-top:-6px;border-radius:50%;background:#fff;box-shadow:0 0 0 .5px rgba(0,0,0,.25),0 1px 3px rgba(0,0,0,.35);transition:scale .2s var(--spring)}
1827: .wpc{height:30px;padding:0;border:0;border-radius:8px;box-shadow:inset 0 0 0 .5px rgba(0,0,0,.2);transition:scale .2s var(--spring),box-shadow .15s}
1831: .cdots i{display:block;flex:1;height:8px;border-radius:4px;transition:background-color .2s}
1864: .pgrid > .pcrd{animation:cb-a .34s var(--ease) both;animation-delay:calc(var(--b,1) * var(--bd) + var(--r0) + var(--r,0) * 35ms)}
1866: .thb,.pcrd,.pcpv{transition:scale .3s var(--spring-soft)}
1867: .thb:not(:disabled):active,.pcrd:is(button):active,.pcpv:active{scale:.97;transition-duration:.08s}
1868: @media (prefers-reduced-motion:reduce){.pgrid > .pcrd,.wchip,.sheet.pes{animation:none!important}}
1874: .tr{position:absolute;inset:0;z-index:60;pointer-events:none;--td:.46;animation:fade-in .3s ease-out both}
1875: .tr-hit,.tr-hole,.tr-spot{position:absolute;display:block;transition:left .6s var(--ease),top .6s var(--ease),width .6s var(--ease),height .6s var(--ease),border-radius .5s var(--ease),box-shadow .45s}
1882: .tr-spot::after{content:"";position:absolute;inset:-5px;border-radius:inherit;box-shadow:0 0 0 2px var(--focus);opacity:0;animation:tr-pulse 2.6s var(--ease) 1s infinite}
1884: @keyframes tr-pulse{0%{opacity:.8;scale:1}70%,100%{opacity:0;scale:1.025}}
1886: .tr-card{position:absolute;pointer-events:auto;padding:16px 18px 14px;border-radius:22px;outline:0;transition:left .65s var(--spring-soft),top .65s var(--spring-soft),width .5s var(--ease);animation:tr-card-in .45s var(--spring-soft) backwards}
1887: @keyframes tr-card-in{from{opacity:0;scale:.96;translate:0 8px}}
1889: .tr-c.ka{animation:tr-in-a .42s var(--ease) both}.tr-c.kb{animation:tr-in-b .42s var(--ease) both}
1890: @keyframes tr-in-a{from{opacity:0;translate:0 6px}}
1891: @keyframes tr-in-b{from{opacity:0;translate:0 6px}}
1896: .tr-skip{margin-left:auto;border:0;background:none;padding:2px 8px;margin-right:-8px;border-radius:7px;font-size:12px;font-weight:500;color:var(--sec);transition:background-color .15s,scale .2s var(--spring)}
1898: .tr-skip:active,.tr-card .btn:active{scale:.97;transition-duration:.06s}
1899: .tr-card .btn{transition:background-color .15s,scale .22s var(--spring)}
1903: .tr-dots i{display:block;width:6px;height:6px;border-radius:3px;background:var(--label);opacity:.16;transition:width .4s var(--spring),opacity .25s,background-color .25s}
1916: .tr-ok .ic path{stroke-dasharray:1.25;stroke-dashoffset:0;animation:chk-stroke .5s var(--ease) .25s backwards}
1923: .tr-tag{position:absolute;display:flex;align-items:center;height:26px;padding:0 11px;border-radius:13px;font-size:12px;font-weight:600;white-space:nowrap;color:var(--label);background:var(--glass-menu);-webkit-backdrop-filter:blur(18px) saturate(1.8);backdrop-filter:blur(18px) saturate(1.8);box-shadow:0 0 0 .5px var(--rim),0 8px 18px -8px rgba(0,0,0,.35);opacity:0;scale:.9;transition:opacity .28s,scale .4s var(--spring)}
1932: .tr-cur{position:absolute;left:0;top:0;width:22px;height:30px;pointer-events:none;opacity:0;transition:translate var(--cd,.9s) var(--ease),opacity .3s;filter:drop-shadow(0 3px 4px rgba(0,0,0,.35))}
1934: .tr-cur.snap{transition:opacity .3s}
1937: .tr-rip.ra{animation:tr-rip-a .6s var(--ease) both}.tr-rip.rb{animation:tr-rip-b .6s var(--ease) both}
1939: @keyframes tr-rip-a{from{opacity:.9;scale:.3}to{opacity:0;scale:1.5}}
1940: @keyframes tr-rip-b{from{opacity:.9;scale:.3}to{opacity:0;scale:1.5}}
1943: .tr-notif{position:absolute;right:16px;top:36px;width:340px;display:flex;align-items:center;gap:12px;padding:11px 14px;border-radius:20px;background:var(--glass-menu);-webkit-backdrop-filter:blur(26px) saturate(1.8);backdrop-filter:blur(26px) saturate(1.8);box-shadow:inset 0 1px 0 var(--spec-2),0 0 0 .5px var(--rim),0 18px 40px -12px rgba(0,0,0,.4);opacity:0;translate:120% 0;transition:translate .6s var(--spring-soft),opacity .3s;pointer-events:none}
1954:   .mac .tr .tr-hit,.mac .tr .tr-hole,.mac .tr .tr-spot,.mac .tr .tr-card,.mac .tr .tr-cur{transition:none!important}
1956:   .mac .tr .tr-card,.mac .tr .tr-c{animation:tr-fade .2s linear both!important}
1957:   .mac .tr .tr-tag,.mac .tr .tr-notif{transition:opacity .2s linear!important;scale:1!important;translate:0 0!important}
1960: @keyframes tr-fade{from{opacity:0}}
1974: .hgo{position:relative;border-radius:16px;background-color:var(--fill);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:inset 0 0 0 .5px var(--hair);transition:background-color .2s,scale .3s var(--spring-soft)}
1976: .hgo:has(> button.hgm:active){scale:.98;transition-duration:.08s}
1985: .hgp{width:36px;height:36px;border-radius:50%;display:grid;place-items:center;background:var(--accent);color:var(--on-accent);box-shadow:inset 0 .5px 0 rgba(255,255,255,.3),0 3px 10px -3px rgba(10,25,80,.45);transition:scale .3s var(--spring-soft)}
2010: .hwb{position:relative;flex:1 1 0;min-height:68px;max-height:128px;border-radius:12px;background-color:var(--surface-2);background-image:linear-gradient(135deg,var(--ta),var(--tb));box-shadow:inset 0 0 0 .5px var(--hair);transition:scale .3s var(--spring-soft),background-color .2s}
2011: .hwb:has(> .hwa:active){scale:.96;transition-duration:.08s}
2012: .hwa{position:absolute;inset:0;display:flex;flex-direction:column;align-items:flex-start;gap:2px;width:100%;padding:8px;border:0;background:none;color:inherit;text-align:left;border-radius:inherit;transition:opacity .2s}
2045: .hwos{flex:1 1 0;min-width:6px;padding:0;border:0;border-radius:4px;background:var(--c);transition:filter .15s}
2056: .hmt{position:absolute;padding:3px;transition:left .5s var(--ease),top .5s var(--ease),width .5s var(--ease),height .5s var(--ease)}
2057: .hmo{position:absolute;inset:3px;display:block;padding:0;border:0;border-radius:18px;overflow:hidden;background:var(--fill-2);box-shadow:inset 0 0 0 .5px rgba(0,0,0,.14);transition:scale .3s var(--spring-soft)}
2058: .hmcv{position:absolute;inset:0;display:block;transition:scale .6s var(--ease)}
2061: .hmt:has(> .hmo:active) .hmo{scale:.97;transition-duration:.08s}
2066: .hmtop .mk{height:26px;padding:0 10px 0 8px;font-size:11.5px;color:#fff;background:rgba(14,18,34,.52);-webkit-backdrop-filter:blur(14px) saturate(1.6);backdrop-filter:blur(14px) saturate(1.6);box-shadow:inset 0 0 0 .5px rgba(255,255,255,.22);opacity:0;translate:0 -3px;transition:opacity .2s var(--ease),translate .3s var(--spring-soft),background-color .2s}
2079: .hmfb{position:absolute;right:0;bottom:21px;flex:none;width:40px;height:40px;padding:0;border:0;border-radius:50%;display:grid;place-items:center;background:rgba(255,255,255,.94);color:#0A1630;box-shadow:inset 0 .5px 0 #fff,0 4px 14px -3px rgba(0,0,0,.45);transition:scale .3s var(--spring-soft),filter .2s}
2081: .hmfb:active{scale:.94;transition-duration:.08s}
2114: .hpc{display:inline-flex;align-items:center;gap:6px;height:28px;padding:0 9px 0 4px;border:0;border-radius:14px;background:var(--fill-2);font-size:12px;font-weight:600;transition:background-color .15s,scale .3s var(--spring-soft)}
2116: .hpc:active{scale:.96;transition-duration:.08s}
2143: .hsg > i{display:block;width:100%;height:100%;border-radius:4px;background:color-mix(in srgb,var(--c) 30%,transparent);transition:filter .15s}
2160: .hlc{display:inline-flex;align-items:center;gap:6px;height:30px;padding:0 11px 0 5px;border:0;border-radius:15px;background:var(--fill);font-size:12px;transition:background-color .15s,scale .3s var(--spring-soft)}
2162: .hlc:active{scale:.96;transition-duration:.08s}
2169: @media (prefers-reduced-motion:reduce){.hgo,.hgp,.hwb,.hwa,.hmt,.hmo,.hmcv,.hmfb,.hpc,.hlc,.hsg > i{transition:none!important;animation:none!important}}
```

</details>
