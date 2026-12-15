# Brief — wave 1b · component library identical to the mockup

- **Issue:** #336 (wave 1, epic #335), follow-up decided by the owner on 4 Dec 2026. **Level:** 2.
- **Base:** branch `feature/new-ui-components` at `3b76676`, which contains wave 1 and wave 2 so far. Commit locally; **do not push**. It is merged into `feature/new-ui-wave2-shell` afterwards.
- **Why:** wave 1 built tokens and a first set of components, but only the tokens are checked against `app.css`. The wave 3 pages must be assembled from finished components that are already identical to the mockup, so that no page slice restyles buttons or colours on its own.

## Read first (only these)

1. `AGENTS.md`: hard rules, `tr()`, pbxproj registration, comments.
2. `docs/new-ui/spec.md` §2 (tokens), §6 (copy glossary).
3. `docs/new-ui/design/app.css`: the source of every value.
4. `docs/new-ui/design/boards/*.webp` for visual comparison. In `Prototipo.dc.html`, search by class name only. Never read the whole file.
5. Existing code: `Sources/BeepbarApp/BeepbarStyleTokens.swift`, `StyleComponents.swift`, `StyleGallery.swift`, `DesignSystem.swift`, `Tests/BeepbarAppTests/DesignCSSParityTests.swift` (read only, it is a model for the parser).

## Scope

1. **Inventory.** List every reusable component class in `app.css` that the boards use in page content. For each, say whether wave 1 already has a SwiftUI component. Examples:
   - buttons `.btn`, `.cta`, `.cbtn`, `.icb`, `.pill`, `.tbb`;
   - `.seg`, `.tabs`/`.tab`, `.chk`, `.radio`, `.tg`;
   - `.bdg`, `.cab`, `.vchip`, `.donechip`;
   - `.row`, `.pcard`, `.tile`, `.prog`, `.hist`, `.pie`, `.dot`;
   - `.srch` (page-level), `.sheet`, `.alert`, `.toast`, `.pop`/`.mi` (glass menus), `.th`/`.thead` table headers;
   - file icons (`.fi`), `.kbs`/`.k` keycaps, `.av` avatar.
   Write the inventory in `docs/new-ui/components.md`.
2. **Implement the missing ones and correct the existing ones**, so that size, padding, radius, font, colours (light and dark), states (hover, pressed, selected, disabled, focus ring) and glass all match `app.css`. Put them in new files under `Sources/BeepbarApp/Components/` (register every file in `Beepbar.xcodeproj/project.pbxproj`). Components take plain values, have no controller access, and keep all text in `tr()`.
3. **Component CSS-parity test** in a **new** file `Tests/BeepbarAppTests/ComponentCSSParityTests.swift`. It parses `app.css` at test time and asserts each component's metrics and colour tokens. It fails on any drift.
4. **Previews:** one `#Preview` per component, light and dark, with the prototype's sample data, inside `#if DEBUG`. Extend the `--style-gallery` harness with the new components.
5. **Fidelity proof:** side-by-side board crop | harness capture images (WebP q92, Italian) in `docs/new-ui/screenshots/wave1b/`, and a checklist in `NOTES.md`. Make the harness binary draw Liquid Glass the way `docs/new-ui/screenshots/wave2/NOTES.md` describes (`BeepbarGlass` via `vtool`). Capture with `screencapture -o -l<n>`. If the sandbox blocks screen capture, write that in the report and skip the images: never fake them.

## Do not touch (another agent is editing them now)

`ShellSidebar.swift`, `BeepbarShellView.swift`, `ShellPreview.swift`, `ShellCommands.swift`, the toolbar code, `DesignCSSParityTests.swift`, `docs/new-ui/screenshots/wave2/`. In `BeepbarStyleTokens.swift`, only append new tokens; do not change existing ones. If a mismatch is in an existing token, write it in the report instead. Do not change any page view (that is wave 3).

## Verification (owner decision)

Only focused tests: `swift test --filter 'ComponentCSSParityTests|NewUIStyleTests'`, plus one Release build at the end: `xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO` (add `SDKROOT=macosx` if `build-ffmpeg` fails). Do not run the full suite, the gate or mutation checks.

## Fixed rules

- Do not push. Add no attribution trailer of any kind to commits.
- Never launch or install a locally built Release app. Only the isolated `--ui-preview` / `--style-gallery` debug harness, with synthetic data.
- Never change `AppLanguage.current` in tests. Never use bare `git stash`.

## Report (≤ 200 words)

Final SHA, the inventory summary (which components were added, which were corrected), the parity test and what it caught, the previews, the screenshots path, and the token mismatches you did not fix.
