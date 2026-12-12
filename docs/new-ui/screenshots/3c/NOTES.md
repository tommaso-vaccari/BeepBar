# Wave 3c — Materials and Quick Look (#340, epic #335)

Level 2. Branch `feature/new-ui-course-materials`; review-fix base
`a5e69b22474dde5c472140f759a985ac986d8057`. Dependencies #336 and #337 are merged.
Issue #340 and its two comments were read on 4 Dec 2026: the original implementation is
committed at this base; these review fixes are uncommitted. No push or PR was requested.
No tests, builds, app launches or screen captures were performed during this repair.
The existing side-by-side images predate these fixes and are not validation of this tree.

## Side-by-side screenshot checklist

The orchestrator adds captures beside the named boards. No capture/build/test was run here.
Use the existing isolated shell harness with `--ui-preview --shell-preview --page=course`.
The materials sample activates only for course 101 under those flags. Add
`--materials-state=normal|rename|context|trash|excluded|quicklook|new|mine|empty` and
`--gallery-scheme=dark` for dark appearance. This uses the existing course route without
modifying the parallel slice's CourseScreen, hero, Lessons view or ShellPreview routing.
BeepbarShellView adds a page-content overlay host after sizing the page and a window-level
  host for the toast. No course-host layout is changed.
There is also one DEBUG `#Preview` for every required board.

- **AppCourse, right pane — surface:** existing ComponentSurface, pane radius 14 pt;
  ComponentPaneHeader min-height 48, padding 8/12/4/16, gap 8. No page literal colours/sizes.
- **Header:** “Materiali”, 14 file in the normal fixture; Tutti / Nuovi / Tuoi via ComponentSegment.
  Intrinsic segment width, 24 pt buttons, 2 pt padding/gap, radii 9/7; no fill sizing override.
- **Tree:** Slide 6, Esercitazioni 2, Problem set 2, Esami 2 (initially collapsed), I tuoi file 2.
  Folder counts include descendants; filtered views expand matching folders. Files sort within
  their folders by name/date/bytes, ascending or descending. Folder order follows the listing,
  preserving the prototype's course organization. Equal metadata uses remote id as a tie-break.
- **Rows:** .row height 40, radius 8, gap 10, horizontal padding 8; .scroll horizontal/bottom
  padding 8, top 4. File indentation 34 from prototype markup, nested increment 26. Document
  glyph 22×26, folder 22×18; PDF/NB/MD use ComponentFileIcon. The name column reserves at least 60% of its width for the name; badges yield
  width first and expose their full text through help when truncated.
- **Columns:** .thead 28 pt high, horizontal padding 16, gap 10, font 11; date width 84,
  size width 64 in headers/files/folders. Shared widths are asserted against app.css.
- **Badges:** Nuovo for l24/lab7/p9, Modificato da te for l15, Tuo for personal notes;
  existing Pill styles. Selection and hover use neutral semantic row tokens.
- **Dates/sizes:** board reference 2 Dec 2026 10:43; l24 oggi 9:58, lab7 ieri 18:20,
  p9 oggi 10:41. Other dates use selected app language; byte sizes use ByteCountFormatter.
- **Hover actions:** eye, disabled pencil/trash, more-actions popup. Gap 2, leading fade 20,
  right inset 6 from .row .acts; the disabled mutations have the wave-5 help string.
- **Footer:** height 36, horizontal padding 16, font 11, gap 8. Normal fixture
  “14 file · sincronizzati alle 10:42 · 2 esclusi”; separate blue 2 esclusi link toggles the
  excluded section and changes to Nascondi gli esclusi. Counts describe the complete course,
  independent of filtering/collapse; absent sync time is never invented.
- **AppCourseRename:** l23 displays the ComponentField rename recipe, 24 pt height, 8 pt
  inset, radius 6, focus stroke 3. The field's painted bounds span the full name column. Field is disabled; it cannot edit/commit a filename.
- **AppCourseCtx:** l22 publishes a row-bounds anchor. The page draws an opaque ComponentMenu
  centred vertically on that row, clamped within page bounds. Light/dark use the existing
  menu tint at full opacity; destination labels use secondary ink instead of tertiary.
  Menu width 236, padding 5, item height 24, separator margins 4/9 match CSS.
  The row's hover popover closes before dispatching a chosen item.
  Native right-click menu and hover popup retain Preview, Open, Show in Finder, Rename,
  Move to destinations, Copy Path, Trash, Exclude. Mutations are disabled at control and
  dispatcher level. Excluded entries offer Download again; trashed entries additionally Restore.
- **AppCourseTrash:** static fixture removes p8 from active files, changes Problem set to 1,
  total to 13 and excluded to 3. A static UndoBanner matches the board's sentence, with Undo
  disabled and wave-5 help. The banner floats centred over the full window (including the sidebar), above the
  footer (36 pt + 10 pt gap), wrapping rather than eliding text in narrow pages.
  No successful operation is claimed outside this DEBUG fixture.
- **AppCourseExcluded:** link reveals the excluded section below the active tree, as in the
  prototype (scroll to it when below the fold). Download again / Restore are disabled.
  No filesystem Trash browsing, restore, deletion or exclusion is implemented.
- **AppQuickLook / AppQuickLookDark:** Space with a visible file selected, double-click,
  context menu and eye trigger preview. Real injected sources use SwiftUI quickLookPreview
  (macOS 11+, API checked in the SDK overlay). Sample uses existing ComponentQuickLook:
  780×640, radius 16, header 48, body gap/padding 12, 3 thumbnail pages. Synthetic gradient
  descent slide includes title/caption/equation and an approximate contour illustration.
  The panel is centred over page content, outside the split/scroll clips, and shrinks
  from 780×640 to fit smaller page bounds. Chrome includes
  close, bounded previous/next visible-file navigation, dynamic title/subtitle, disabled
  pencil/trash with wave5Help, Finder and Open callbacks through existing safe actions.
  Thumbnails reset to page 1 on a file change; live real files still use system Quick Look.
  Single-click selection uses a simultaneous recognizer, independent of double-click preview.
  Escape is ignored when there is no selection, native preview, sample menu/preview or
  excluded panel to dismiss; otherwise it dismisses and invalidates pending resolution.
  Sample paper colours #fbfbfd → #eef0f6, ink #1d1d24 from .slide; slide/figure gaps 16/20, document padding 7%/9%.
- **Empty states:** separate no-materials / no-new-files / no-personal-files messages; no
  fabricated placeholders, time or counts. Filter changes reject hidden/stale preview targets.

## Data availability and feature parity

**Core does expose a tracked-file listing:** `SyncDatabase.baselines(rootID:)` returns
tracked files keyed by remote ID, selecting `course_id` and `relative_path` (also hash,
revision and optional module ID). It does not provide file size or modification date,
current local-edit state, or personal/excluded files. The controller does not yet publish
this listing as a cached presentation model; Activity's summary is only a delta.

**Follow-up, deliberately not wired in this slice:** read the existing database listing
off the main actor, scope/filter it to the current account/root/course and reject stale
results, obtain missing presentation metadata through an authorized background source,
and publish a cached `CourseMaterialsSource`. Do not query SQLite or enumerate the disk
while rendering. The source's resolver must retain the existing safe point-of-action checks.
Therefore the live page deliberately retains the skeleton: course folder path, last-sync added /
updated counts, Open Folder, Organize Folders. Today's Activity open/reveal and errors stay in
ActivityPage unchanged. A future complete cached listing is injected through CourseMaterialsSource;
its point-of-action resolver must use the current account/root, remote-id lookup and FileStore,
returning ActivityFileAction. The new dispatcher uses WorkspaceFileOpener and exactly Activity's
missing/unreadable states. It preserves the executable/unknown-type Finder fallback for Preview.
No format, controller, network, filesystem, AppKit callback or quit-path change was introduced.

## Known visual/runtime differences

- Full table is sample/injected-source only; live uses the authorized useful skeleton fallback.
- Real Quick Look uses the native panel's own appearance/toolbar, rather than a custom PDF viewer.
  The sample slide/thumbnail graphics remain illustrative; thumbnail selection does not
  load a multi-page PDF. Sample sources have no real URL and never open or reveal a real file.
- Native context menus use system geometry. Only the sample has the drawn, anchored opaque
  menu; it lists disabled Move to destinations inline, as on AppCourseCtx.
- Date formatting and decimal separators follow app/system localization respectively; samples
  use a fixed reference date. Exclusion dates are not modeled: excluded rows show a truthful
  generic reason instead of fabricated historical Trash dates.
- Multi-select, keyboard arrow-file navigation and menu-bar selected-file integration are not introduced
  by this slice. No existing skeleton feature was removed. These additional spec interactions
  need host/menu coordination if required before wave 5.

## Verification and next step

Written Swift Testing suites: CourseMaterialsTests (tree/counts/collapse, filters/badges,
name/date/size ordering, footer/link, empty states, all disabled mutations, menus by state,
visible Quick Look target); CourseMaterialsActionTests (selection/view invalidation with
suspended resolvers, no resolution for disabled actions, open/Finder/copy/native-preview dispatch,
missing/unreadable messages). ComponentCSSParityTests.materialsTableGeometryFollowsCSS checks
new component dimensions against stylesheet/markup.

Review-fix proving tests (written, **not run**, including no observed red/green run):

| Finding | Regression test |
|---|---|
| 1 · Quick Look placement, chrome, file-order ends | `quickLookFloatsAbovePane`, `quickLookChromeActions`, `quickLookNavigationEnds` |
| 2 · anchored opaque sample menu and destinations | `contextMenuFollowsRow` |
| 3 · centred, wrapping banner above footer | `trashBannerClearsFooter` |
| 4 · filename priority over badges | `badgesPreserveName` |
| 5 · full-width inline rename field | `renameFillsNameColumn` |
| 6 · close menu before action dispatch | `menuDismissesBeforeDispatch` |
| 7 · conditional Escape consumption | `escapeOnlyWhenDismissible` |
| 8 · immediate single-click selection and double-click preview | `singleClickSelectsImmediately` |
| 9 · Core listing follow-up | Documentation only; declaration read at `SyncDatabase.baselines(rootID:)` |

No new source files or Xcode registration changes. Static `git diff --check` passes.
New APIs were checked against repository declarations or the installed SwiftUI/SwiftUICore
interfaces and AppKit headers; the latter were used for layout/preferences/gestures and the
synthetic hosted UI tests. No file mutation, sync, account, AppKit callback or quit-path work.
No new independent review is claimed; the existing P1 reviewer/orchestrator should check
these fixes, compile, execute the focused tests, and replace the old visual comparisons.
Evidence applies to the uncommitted tree over `a5e69b2`, not to a tested commit.
Suggested focused command:

```sh
swift test --filter 'CourseMaterials|ComponentCSSParityTests'
```
