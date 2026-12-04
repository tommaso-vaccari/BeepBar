# Brief — 3h · Settings

- **Issue:** #345 (epic #335). **Level:** 2. **Depends on:** wave 2 (#337) and the wave 1b components (#336).
- **Base:** branch `feature/new-ui-settings` at `c4284ed`. That commit is wave 2 at `8817768`, plus the wave 1b components.
- **Worktree:** `/Users/tommasozanatta/Developer/Beepbar/.claude/worktrees/new-ui-settings`. Commit locally; **do not push**.

## Read first (only these)

1. `AGENTS.md`: the hard rules (AppKit isolation, quit path, `tr()`, pbxproj, comments).
2. The new-UI docs:
   - `docs/new-ui/README.md`;
   - `docs/new-ui/spec.md`: §3 (row 3h), §6 (copy) and §7 (constraints);
   - `docs/new-ui/parity.md`, the rows for Settings: 17–21, and decisions 1–7, 10 and 16.
3. `docs/new-ui/components.md`. Build only from `Sources/BeepbarApp/Components/` and the `BeepbarStyle` tokens. If a component is missing, add it, with a CSS-parity assertion in `ComponentCSSParityTests.swift`. Never write a literal colour or size in the page.
4. Design:
   - boards: `docs/new-ui/design/boards/AppSettings.webp`, `AppSettingsDark.webp`, `AppSettingsSync.webp`, `AppSettingsLessons.webp`, `AppSettingsAccount.webp`, `AppSettingsAdvanced.webp`;
   - `app.css`: the settings classes (search for `.set`, `.tabs`, `.tg`, `.seg`, `.field`, `.grp`);
   - `Prototipo.dc.html`: search by name only, for «Generali», «Sincronizzazione», «Lezioni», «Account», «Avanzate». Never read the whole file.
5. Existing code: `SettingsScreen.swift` (the wave 2 skeleton), `SettingsPage.swift` (today's settings), and the controllers it uses.

## Scope

Implement the mockup's Settings in `SettingsScreen.swift`, with its five tabs: Generali, Sincronizzazione, Lezioni, Account, Avanzate. Light and dark, identical to the boards.

- **Bindings:** every control binds to the existing preference or controller. Same keys, same scope; no new persisted format, no migration.
- **Today's features:** no setting from today may disappear (`parity.md`). The deferred decisions (parity 1–7 and 10) **stay as today**: put each where the parity table suggests, with today's wording and behaviour. Where the mockup offers a different control for the same thing, keep today's behaviour and write the difference in NOTES. Examples: «Installa gli aggiornamenti da solo» vs «Controlla automaticamente gli aggiornamenti»; «Installa il comando» vs «Copia il comando».
- **Lezioni:** decision 16 applies. The 90% threshold and the 10 s skip are today's. The «Usa ffmpeg» line appears only when ffmpeg is present; otherwise today's hint.
- **Show known values immediately.** No new network or disk work.
- **Do not touch** `HomeScreen.swift`, the Home files, or the sidebar colours: other slices own them.

## Tests (proving, Swift Testing)

Each test says what it proves and which failure it guards against.

- **Per tab, a pure model:** the values shown come from the stores, and writing goes to the same keys and scope as today.
- **The ffmpeg line:** present or absent depending on whether ffmpeg is found.
- **Parity:** every feature from today's `SettingsPage` is reachable. Assert it by listing them.
- **No literal colours:** extend the parity test.
- **Never** change `AppLanguage.current` in tests.

## Proof

- Use the isolated harness only: `--ui-preview --shell-preview --page=settings` (add a tab argument if needed), `BeepbarGlass`, Italian, light and dark, as described in `docs/new-ui/screenshots/wave2/NOTES.md`.
- Produce side-by-side board | app WebP images for the six boards in `docs/new-ui/screenshots/3h/`.
- Write a per-element checklist in `NOTES.md`.
- Add one `#Preview` per board, inside `#if DEBUG`.
- Every remaining difference needs a reason in NOTES.

## Verification (owner decision)

Run only `swift test --filter` on your new and directly affected suites, plus one Release build at the end:

```bash
xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO SDKROOT=macosx
```

No full suite, no gate, no mutation checks.

## Fixed rules

- Do not push. No attribution trailers. Never use a bare `git stash`.
- Never launch or install a Release app. No real account and no WeBeep data.

## Report (≤ 200 words)

- the final SHA and the files changed;
- where each of today's settings now lives;
- the tests and their results, and the Release build;
- the screenshots path;
- the remaining differences and any open questions.
