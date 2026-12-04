# Wave 3c — Materials and Quick Look (#340, epic #335)

Level 2. Branch `feature/new-ui-course-materials`; base implementation `d54b7b4`, checkout
`d6390df6bd332dd34c87b65df5d63966c6ef5177` (brief-only descendant). Dependencies #336 and #337
are in this base. No commit, push or PR. All implementation and tests are uncommitted.
The GitHub discussion/ownership could not be refreshed: `gh issue view 340` failed to connect.
This handoff records the available scope; it does not claim a GitHub assignment or integration.

## Side-by-side screenshot checklist

The orchestrator adds captures beside the named boards. No capture/build/test was run here.
Use the existing isolated shell harness with `--ui-preview --shell-preview --page=course`.
The materials sample activates only for course 101 under those flags. Add
`--materials-state=normal|rename|context|trash|excluded|quicklook|new|mine|empty` and
`--gallery-scheme=dark` for dark appearance. This uses the existing course route without
modifying the parallel slice's CourseScreen, hero, Lessons view or ShellPreview routing.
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
  glyph 22×26, folder 22×18; PDF/NB/MD use ComponentFileIcon. Name truncates before badges.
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
  inset, radius 6, focus stroke 3. Field is disabled; it cannot edit/commit a filename.
- **AppCourseCtx:** l22 shows ComponentMenu plus shortcuts and disabled destination choices.
  Native right-click menu and hover popup retain Preview, Open, Show in Finder, Rename,
  Move to destinations, Copy Path, Trash, Exclude. Mutations are disabled at control and
  dispatcher level. Excluded entries offer Download again; trashed entries additionally Restore.
- **AppCourseTrash:** static fixture removes p8 from active files, changes Problem set to 1,
  total to 13 and excluded to 3. A static UndoBanner matches the board's sentence, with Undo
  disabled and wave-5 help. No successful operation is claimed outside this DEBUG fixture.
- **AppCourseExcluded:** link reveals the excluded section below the active tree, as in the
  prototype (scroll to it when below the fold). Download again / Restore are disabled.
  No filesystem Trash browsing, restore, deletion or exclusion is implemented.
- **AppQuickLook / AppQuickLookDark:** Space with a visible file selected, double-click,
  context menu and eye trigger preview. Real injected sources use SwiftUI quickLookPreview
  (macOS 11+, API checked in the SDK overlay). Sample uses existing ComponentQuickLook:
  780×640, radius 16, header 48, body gap/padding 12, 3 thumbnail pages. Synthetic gradient
  descent slide includes title/caption/equation and an approximate contour illustration.
  Sample paper colours #fbfbfd → #eef0f6, ink #1d1d24 from .slide; slide/figure gaps 16/20, document padding 7%/9%.
- **Empty states:** separate no-materials / no-new-files / no-personal-files messages; no
  fabricated placeholders, time or counts. Filter changes reject hidden/stale preview targets.

## Data availability and feature parity

No controller-published full file listing exists. SyncDatabase.baselines(rootID:) is public in
Core, but the controller's database is private; baseline metadata has path/hash/revision and
optional course/module identity, not size/date/current local-edit state or personal/excluded
files. Activity's summary is a delta, not the complete course. Adding database access or disk
scanning here would break the authorized file boundary and no-new-disk-work constraint.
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
  The sample frame is anchored to the materials slot, not the whole course window, since the
  hero/course host is owned by 3b. It can extend outside the pane; full-window placement requires
  host integration. Sample lacks previous/next-file, Finder and disabled rename/trash controls
  in the Quick Look header. The slide/thumbnail graphics are illustrative, not exact board art;
  sample page clicks select thumbnails but do not load a multi-page PDF.
- Native context menus use system geometry. The screenshot-only menu lists Move to as a disabled
  item followed by destinations, whereas the native menu uses a submenu. Disabled controls are
  intentionally dimmer than the interactive board's controls.
- Date formatting and decimal separators follow app/system localization respectively; samples
  use a fixed reference date. Exclusion dates are not modeled: excluded rows show a truthful
  generic reason instead of fabricated historical Trash dates.
- Multi-select, arrow-file navigation and menu-bar selected-file integration are not introduced
  by this slice. No existing skeleton feature was removed. These additional spec interactions
  need host/menu coordination if required before wave 5.

## Verification and next step

Written Swift Testing suites: CourseMaterialsTests (tree/counts/collapse, filters/badges,
name/date/size ordering, footer/link, empty states, all disabled mutations, menus by state,
visible Quick Look target); CourseMaterialsActionTests (selection/view invalidation with
suspended resolvers, no resolution for disabled actions, open/Finder/copy/native-preview dispatch,
missing/unreadable messages). ComponentCSSParityTests.materialsTableGeometryFollowsCSS checks
new component dimensions against stylesheet/markup.

Independent read-only review found one P1: a delayed preview could outlive row selection.
Fixed with CourseMaterialsActions' selection/view generation and two suspended-resolver tests;
the same reviewer checked the fix and closed the P1. No open P0/P1 in static review.
Static checks: `git diff --check` and `plutil -lint Beepbar.xcodeproj/project.pbxproj` pass.
All four new app sources have PBXBuildFile, PBXFileReference, group and Sources-phase entries.

No Swift tests/builds/harness/screenshots were executed, as explicitly prohibited by the brief.
The evidence applies to the uncommitted working tree based on the SHA above, not a verified
commit. Orchestrator next: compile, run focused tests, capture/compare all states and both
appearances, address any compiler/runtime findings, then commit under its authorization.
Suggested focused command:

```sh
swift test --filter 'CourseMaterials|ComponentCSSParityTests'
```
