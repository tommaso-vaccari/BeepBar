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

| Mockup CSS / interaction | CSS values and geometry | SwiftUI token / track → where used |
|---|---|---|
| `.sheet`, `.kbs`: `sheet-in` | 340 E; translateY −100% of own height; clip inset top 100%→0 with other insets −60; opacity 0→1 at 25%; origin 0 0 | `sheetIn`, `Frames.sheetInOpacity` → `OverlayMotion.swift`: `OverlayHost`, `OverlayPanelPose` |
| `.sh-out .sheet,.sh-out .kbs`: `sheet-out` | 220 X; reverse full-height translation/clip; opacity 1 through 75%, then 0; JS `shut()` removes at 180 | `sheetOut`, `overlayRemoval`, `Frames.sheetOutOpacity` → same host/pose |
| `.alert`: `alert-in` | 340 E; opacity 0; Y −240; in `.setw`, Y −170; no scale | `sheetIn`, `motionAlertTravel` → `OverlayPanelPose`; `SettingsScreen.swift` sets 170 |
| `.sh-out .alert`: `alert-out` | 200 X; Y −240/−170, opacity 0; host removed at 180 | `alertOut`, `overlayRemoval` → `OverlayHost` |
| `.scrim` / `.sh-out .scrim` | 220 `ease-out` fade in; 180 `ease-in` fade out | `scrimIn`, `scrimOut` → `OverlayHost` |
| `.toast.ta/.tb`: `toast-a/b`, `.toast.out` | In 380 S; out 200 X; Y +64 both ends; **no scale** | `toastIn`, `toastOut` → `OverlayMotion.swift`: `ToastMotion`, `HeldPresence` |
| `.dd`: `menu-in/out` | In 180 E from .96 scale/0 opacity; out 120 X to .96/0; origin is trigger or secondary-click location; no translation | `menuIn`, `menuOut` → `MenuEntrance`, `DropdownHost`, `ContextDropdown`; exit retained with `HeldPresence` |
| `.vpop`: `vpopin/menu-out` | 180 E from .96/0 at chip origin (default 75% 100%); out 120 X | `menuIn`, `menuOut` → `LecturePlayer.swift`: `menuView`; `MenuEntrance` |
| `.ql`: `ql-in/out` | In 320 E scale .3→1, opacity 1 at 35%; out 160 X scale→.4; origin at clicked row (default 50% 30%) | `Frames.quickLookOpacity`, `ease(0.32)`, `easeIn(0.16)` → `QuickLookMotion`, `QuickLookPose` |
| `.ql.pa/.pb .page,.qt` | 260 E; page X ±28, title X ±8 | `Curve.ease`, linear 260 ms clock → `ComponentFrames.swift`: `QuickLookPageMotion` |
| `.selbar`: `selbar-in/out` | In 400 S from Y +72; out 220 X to +72; origin bottom centre; no scale | `selectionBarIn`, `selectionBarOut` → `CourseLessonsScreen.swift`: `SelectionBarPhase` |
| `.setw`: `pop`, `.setw.out` | In 220 E scale .97; origin (−40px, height+60px); out 140 X scale .96 | `ease(0.22)`, `easeIn(0.14)` → `WindowPopEntrance(settings: true)`, `SettingsScreen.swift` |
| `.obw`: `pop/obout` | In 340 E scale .97; out 260 keyword `ease-in` scale .96 | `ease(0.34)`, `Curve.easeIn.animation(0.26)` → `WindowPopEntrance`, `OnboardingView.swift` |
| `.logo.big::after`: `sheen` | 450 `ease-in-out`, delay 320; X −110%→110% | `Curve.easeInOut.animation(0.45, delay: 0.32)` → `LogoEntrance` |
| `.content.ent .cbb`: `cb-a/b` | 340 E from opacity 0/Y +6; delay block index ×70 | `page`, `blockStagger` → `MotionCascade.blocks`, `ReplayEntranceModifier`; Home, course, Settings panes |
| `.content.ent .cbr`, cards | 340 E from opacity 0/Y +6; delay loading + block×70 +110 + row×35; first six rows only | `page`, `rowStart`, `rowStagger` → `EntranceModifier`, `pageEntrance`, `MotionCascade.rows`; Home, course, Watchlist, News |
| Course cover artwork `cover-a/b` | 450 E from scale 1.06 | `ease(0.45)` → `Components/ComponentFrames.swift`: cover artwork entrance |
| `.setb > div`, `.setb .grpbox > .fr` | Groups 340 E, block×70; rows 340 E, inherited block delay +110 + row×35; rows ≥7 instant | `MotionCascade.blocks/rows` → `SettingsScreen.swift`, `Components/ComponentSurfaces.swift`: `ComponentSettingsGroup` |
| `.obb > :not(.chooser)`, choices | 340 E, Y +6; blocks ×70; chooser rows 210+110+row×35 | `page`, `blockStagger`, `MotionCascade.rows` → `OnboardingView.swift`: `block`, chooser |
| Global enabled `:active` | Scale .97; 80 SS press, 300 SS release (final CSS override) | `press`, `release` → `ComponentPressStyle`, `IconPressStyle`, `BeepbarButtonStyle`, card press feedback |
| Global hover/background/text | Final control rule 200 C; `.row` background 120 C; `.it` original background 150 C | `hover`, `control`, `rowHover` → component button/row styles |
| `.sbpill`, anchored `.seg/.tabs/.mbar`, `.vtg`, `.hdsel` | Position 350 `(.3,1.25,.5,1)`; opacity 150 C | `selection` → `MotionSelection`, sidebar selection, segmented controls/tabs, layout switches |
| `.tg` fill/thumb/stretch | Fill 250 C; thumb 320 `(.3,1.35,.5,1)`; stretch width 180 E | `toggleFill`, `toggle`, `toggleStretch` → `Components/ComponentControls.swift`: `ComponentToggle` |
| `.radio` | 260 S ring transition | `radio` → `ComponentRadio`, choice cards |
| `.chk:active i` | Scale .86 in 60 S; release 200 S | `checkboxPress`, `spring(0.2)` → checkbox-specific `ComponentPressStyle` |
| `.chk.on.just i`: `chk-pop` | 420 E; scale 1@0%, .88@14%, 1.1@55%, 1@100%; cascade +45 per row | `Frames.checkbox`, linear keyframe clock → `Components/StyleComponents.swift`: `DoneCheckbox` |
| Checkbox `chk-fill` / off transition | On 300 S from scale 0/opacity .4; off scale→.3 in 160 keyword `ease-in`, opacity→0 in 140 keyword `ease-in` | `Curve.spring`, `Curve.easeIn` → `CheckboxFillPose` |
| Checkbox `chk-ring` | Delay 60 + cascade; 400 E; scale 1→1.75, opacity .55→0 | `ease(0.4)`, sampled linear clock → `DoneCheckbox` ring track |
| Checkbox `chk-stroke` | Delay 110 + cascade; 240 E; dash offset 1.25→0; off 120 keyword `ease-in` | `ease(0.24, delay:)`, `Curve.easeIn` → `DoneCheckbox` check trim |
| `.row.wd` title/subtitle / `strike` | Delay 150 + order×70; 300 E; title opacity .62/subtitle .55; line scaleX 0→1, left centre origin, 1.5 pt at centre+2.5 | `ease(0.3)`, `LessonStrikeModifier` → `StyleComponents.swift`: lesson rows |
| `.row.out.wd`: `row-done` | Delay 650 + order×70; 320 E; height 40→22@55%→0; opacity 1→0@55%; scale 1→.97@55%→.96; JS removal 1000 + order×70 | `Frames.rowDoneHeight/Opacity/Scale` → `LessonCompletionPresentation`, `LessonCompletionFrame`, `LessonDonePose` |
| `.row.out`: `row-out` | 240 `(.4,0,.2,1)`; opacity→0/scale→.97 at45%; height stays40 through45%, then0 | `rowOut`, `Frames.rowOut*` → `RowExitPose`, `AnyTransition.rowOut`, Watchlist removal |
| `.row.back`: `row-back` | 450 E; height0/opacity0→40/1 at50%; selection wash holds through50%, then fades | `Frames.rowBack/rowBackWash` → `RowBackPose`, `RowEntryMotion`, Watchlist undo |
| `.frow.in`: `row-in` | 300 E; Y −6; row×22 delay | `ease(0.3)` → `RowEntryMotion.stagger` |
| `.disc .ic` | Rotation 240 E | `ease(0.24)` → `Components/ComponentSurfaces.swift`: disclosure |
| `.row .acts` | Opacity 120 C; X +6→0 over220 E | `rowHover`, `ease(0.22)` → row actions (`ComponentMaterials`, lesson rows) |
| `.row.flash`: `row-wash/name-in` | Wash 450 `ease-out`; name300 E from opacity .3/Y+3 | `Curve.easeOut.animation(0.45)`, `ease(0.3)` → `RenameFlashMotion` |
| `.sheet.org.fwd/bwd`: `step-in` | 300 E; X ±16; step bar stationary | `ease(0.3)` → `CourseOrganizeScreen.swift`: step transition |
| `.osteps .ok i`: `step-ok` | 360 S from scale .6 | `spring(0.36)` → `Components/ComponentCards.swift`: `ComponentStepDisc` |
| Organization preview `fade-up/fly-in` | Folder260 E +row×35; static file260 `ease-out` +120; moved file420 E from X−56, opaque at60%, delay140+row×40 | `ease`, `Curve.easeOut`, `Frames.flyOpacity` → `TreeRowMotion`, `AppearMotion`, `AppearOpacity` |
| `.odone`: `ring-fill/bar-fill` | 1600 `(.45,0,.2,1)`; progress3%→100% | `organizeFill` → `CourseOrganizeScreen.swift`: progress bar |
| `.odone .hi.ok`: `ok-pop/chk-draw` | 450 S scale .4/opacity0; check300 E after120 | `spring(0.45)`, `ease(0.3)` → `OrganizeDoneMark` |
| `.pnl`: `bb-panel/bb-panel-out` | Open280 E: scale .96, Y−6, opacity0; close140 keyword `ease-in`: scale .98/Y−4/opacity0; origin(width−150,0) | `panelIn`, `panelOut`, `Curve.mediaTimingFunction` → `MenuPanelView.swift`: `PanelOpenEffect`; `MenuPanelController.swift`: window fade/travel |
| Panel content `cb-a/b` | 340 E; blocks×70; course cards 140+50+row×35 | `page`, `rowStagger` → `PanelEntrance`, `MenuPanelCardView.delay` |
| `.hd .hi`: `bb-pop` / ring fade | 400 S scale .4/opacity0, delay140; ring200 C fade | `spring(0.4)` → `PanelPop`, `PanelFade` |
| Sync/stop toolbar glyphs `bb-settle/bb-pop` | Sync450 E from rotation−180/opacity0; stop300 S from scale .4/opacity0 | `ease(0.45)`, `spring(0.3)` → `PanelIconButton`, `SettleEntranceModifier`, toolbar buttons |
| `.hist`: `bb-wipe`, bars | Wipe600 E after row delay+120; bar heights450 E | `ease(0.6)`, `progress` → `PanelWipe`, `WipeEntranceModifier`, `ProgressHistogram` |
| `.pie`: `bb-pie` | Sweep700 E after row delay+120; later value changes450 E | `ease(0.7)`, `progress` → `PanelEntrancePie`, `ProgressPie` |
| `.nbg`, `.it .bdg`, `.pdone .ic` | Pop from .4/opacity0: badge400 S after row+200; sidebar360 S; done450 S after80 | `spring(duration, delay:)` → `PopInMotion`, `popEntrance`, count badges/status icons |
| `.ppl .rec i`: `bb-ping` | 1100 `ease-out`; delay row+450; shadow spread0→6/opacity .55→0 | `Curve.easeOut.animation(1.1)` → `PingDot` |
| «In aula» `bb-tick` | 420 S; scale1.35 at45%, returns1 | `keyframes(... peak .45, curve: .spring)` → `ConfirmationPulse`, compact/grid marks |
| «Annulla» `bb-grow` | 340 E; width0→own width, opacity0→1 | `ease(0.34)` → `Components/ComponentMedia.swift`: undo mark |
| Course «In aula» `aula-ok/chk-stroke` | Green flash450 `ease-out`; check260 E +80 | `Curve.easeOut`, `ease(0.26)` → `ComponentPlayButton`, `DrawnCheck` |
| Lesson done `donepulse/halo` | Pulse420 S, scale1.06 at40%; halo600 `ease-out`, spread0→10/opacity .45→0 | `Frames.donePulse`, `Curve.easeOut` → `DonePulseModifier`; lecture action |
| Bookmark `bmdrop` | 420 S; opacity .4→1, Y−5→0, scale1.2→1 | `Curve.spring` → `BookmarkDrop`; component buttons, video chips, row bookmark glyphs |
| Caught up `pari-dot` | 600 E; scale1.5 at40%; green ring0→8/opacity .55→0 | `Curve.ease` → `CaughtUpSignal`, `StatusIndicator` |
| `tocfill`, `tocdone` | Fill320 E; completion500 S scale1.18 at40% | `iconFillDuration`, `iconPopDuration`, `Frames.iconPop` → `MenuPanelIcon.swift`: sampled template-image drawing |
| `.skb`: `sk-pulse` | Full cycle1400 `ease-in-out`; opacity1→.45@50%→1; row delays0,−450,−900 repeating | `skeletonDuration`, `Frames.skeleton` → `SkeletonPulse`, `CourseListSkeleton` |
| `.skel/.video .slide/.video .vctl` | Loading fades300 E; skeleton visibility removed after300 | `ease(0.3)` → course loading presentation and lecture chrome |
| `.rd`: `rlo0/1,rli0/1` | 300 E; old digit moves0→−100%/opacity1→0; changed new digit moves+100%→0/opacity0→1; clip each digit | `rolling`, sampled E → `RollingText`, `RollingGlyph`; count badges/sidebar/panel counts |
| Player `swap` | 260 S; opacity0/scale .5/blur2 | `spring(0.26)` → `IconButton`, `SwapPose` |
| Player ±10 glyph | Press rotation ±30° in100 S; release350 S | `spring(0.1/0.35)` → `IconPressStyle` |
| Player `tick0/1/2` | 260 E; Y+6, opacity0, blur2 | `ease(0.26)` → `ComponentVideoChip`, `TickPose` |
| Player scrub | Track height180 E; position/width500 E; thumb scale200 S | `ease(0.18/0.5)`, `spring(0.2)` → `ComponentScrubber` |
| Fullscreen `fade/zoomin/rise/nxtin` | Backdrop280 `ease-out`; slide420 E scale .94; top300 C +120; controls360 E fromY+8 +100; next400 E fromX+16 +280 | `AppearMotion` → `LectureScreen.swift`: fullscreen chrome |
| `spin` | Header1200 linear; busy button800 linear; status1000 linear | Linear repeating clock → `PanelSyncRing`, `ComponentSpinner` (mounted only while needed) |
| Aura `drift` / colours | Durations42/51/47/58 seconds, delays0/−14/−7/−21, alternate; (0,0,1)→(48,34,1.08)@50%→(−36,22,.95); `ease-in-out` per segment; colour600 C | Shared curve math → `ShellSidebar.swift`: `ShellAura.drift`, colour transition |

## Audit status (15 Dec)

Every `@keyframes` and `transition` of the final cascade in app.css was checked against the app. Status: **match** = same duration, curve, delay, from/to values and stagger by code reading (and, where marked, by frame sequence from `capture-app-motion.sh` against `render-motion.sh`); **fixed** = changed in this audit; **different** = deliberately not reproduced.

| Animation | Status |
|---|---|
| Sheets, alerts, scrim, keyboard sheet and its group stagger | match (frames: `sheet-add-open`, `sheet-shortcuts-open`, `alert-drop`) |
| Toasts, menus `.dd`, `.vpop`, selection bar, settings/onboarding window pop, logo sheen | match (code) |
| Sidebar pill, segmented/tab/layout sliders, toggle, radio, checkbox, press scale, hover timings | match (frames: `sidebar-selection`; code for the rest) |
| Page entrance cascade (`cb-a/b`, rows ×35 ms, first six), Settings/onboarding cascades, cover zoom | match (frames: `page-entrance-cascade`) |
| Watchlist done/removal/undo, rename flash, disclosure, row actions, Organize steps and done mark | match (code) |
| Menu bar panel open/close and content cascade, histogram wipe, pie, badges, ping, «In aula» tick/undo grow, icon fill/pop | match (code) |
| `pn-bar` (resume card progress bar grows from the left, .7 s ease, after 370 ms) | **fixed**: was drawn at its final width |
| `bb-breathe` (syncing dot in the sidebar footer: blue dot, 1.4 s ease-in-out, opacity 1 to .35) | **fixed**: the app showed a spinning ring instead |
| `rcout/rcfade` (a «Da risolvere» card leaves after a choice: 100 ms pause, 340 ms fade and shrink to .97, then the cards after it move up) | **fixed**: the card vanished at once; the held-card list lives in `NewsScreen` (`departed`) |
| `ring-in` (focus ring of `.fld`/`.ren` closes from a 10 pt transparent spread, .24 s ease) | **fixed**: the ring appeared instantly |
| `.win.hello` / `.win.hello .side` (window `winin` .45 s from .97, sidebar `rise` .4 s after 100 ms, once after onboarding) | **fixed**: the shell appeared without the welcome |
| Quick Look grows from the clicked row | different: the board presentation uses the default 50%/30% origin; real files use the system Quick Look |
| `mi-blink` (menu-bar menu item blink) | different: the menu bar menus are native `NSMenu` |
| Drag ghost `dg/dgc`, `slot-in`, `fold-bnc`, `frow.dto` | different: the prototype's Finder-like drag of files has no counterpart in the app |
| Swatch hover `.swr button` | different: the swatches live in a native context menu |
| `pari-th` (caught-up course thumbnail pulse in the sidebar) | different: the sidebar has no caught-up state to pulse |
| Reduce Motion | match: every addition above is static under `accessibilityReduceMotion` |

Reduce Motion follows the CSS `animation:none!important; transition:none!important` on `.mac *`, pseudo-elements and view transitions, plus `:active { scale:none }` and the hidden strike pseudo-element. It does **not** substitute a short fade. `respectReducedMotion` clears animation transactions; each standalone modifier also handles the environment. Skeletons stay at opacity 1, digits show their current value, press scaling and strike/ripple are absent, status-icon progress jumps, aura does not run. Existing prototype removal timers still run (including Watchlist 1000+order×70); retained surfaces remain at their underlying static pose until removal.

Verification: no physical `Animation.spring` or `SpringKeyframe` remains in app motion. Normal `swift build --product Beepbar` is blocked by sandbox module-cache permissions and, with a writable cache, by GitHub DNS while resolving Sparkle. A disposable offline package compiles the app/Core sources with only `UpdaterController` replaced by a no-op stand-in; this checks SwiftUI type correctness but does not validate Sparkle integration. No normal app was launched, no tests were added, and no account data was used. GitHub issue access was unavailable for the same network reason.

The table maps app counterparts, not additional product features. Live files still use system Quick Look; the custom Quick Look mapping applies to the isolated board presentation. Its host currently uses the default 50%/30% origin, rather than a captured row origin. Prototype-only interaction states without an app presentation (custom file-drag ghost/flight, compact-panel accordion, browser root view transitions) are not introduced here. Visual playback against the browser prototype remains unverified; source and type checking cannot establish frame-for-frame rendering equivalence.
