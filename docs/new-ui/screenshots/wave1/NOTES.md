# Wave 1 gallery (issue #336)

Four WebP images (`cwebp -q 92 -m 6`, as for the boards): `gallery-{light,dark}-page{1,2}.webp`. Taken from the isolated harness: `.build/debug/Beepbar --ui-preview --style-gallery --gallery-scheme=light|dark --gallery-page=1|2` (debug build, literal sample data, no account, store or network), on macOS 26 with real Liquid Glass. The sample data follows the prototype, including the skipped lesson 5 of AMSC and NMPDE (AMSC 5 of 20 left, NMPDE 10 of 16).

## Course tile picture and fallback

`CourseTile` and `CourseTileIcon` take an optional `image` (default `nil`). With a picture the tile shows it, clipped to the icon square's rounded shape (`.ci` in the mockup). Without one it shows the course colour with the abbreviation: this is the documented fallback, not a deviation. The gallery shows both: the second tile of the list and of the grid uses a placeholder picture drawn in code (no network, no real course image), the others use the fallback. Fetching the real pictures is a later task.

## Deviations from `app.css` and the prototype

- **«In pari» / "Caught up":** the prototype has a fourth word at 0 lessons left (and the same for a course with no lessons); the spec lists three. Kept as a separate state (`ProgressStatus.caughtUp`), English "Caught up" (not in the glossary).
- **Glass:** `glassEffect` on macOS 26; on 14-15 the system material (`regularMaterial`, `thickMaterial` for menus) with the 0.5 pt rim and a soft shadow instead of the hand-built `--glass` gradient. No highlights are drawn by hand.
- **Motion:** `spring` and `spring-soft` use SwiftUI springs (`bounce` 0.3 and 0.18), `ease` and `ease-in` use the exact bezier via `timingCurve`. The page entrance animations of the prototype belong to later waves.
- **Pie:** counts partial lessons as fractions of all lessons (the prototype counts only the first started one).
- **Row hover actions** fade in (kept mounted, hidden by opacity, shown on hover, selection and keyboard focus within the row); the prototype's slide-in translate is not reproduced.
- **File glyph colours** per extension are presentation only (not in the CSS, which sets them per file).
