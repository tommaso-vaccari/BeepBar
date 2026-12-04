# Wave 1b — component fidelity evidence (#336)

Level 2; branch `feature/new-ui-components`, based on `3b76676`. Only the isolated DEBUG style gallery with synthetic data was attempted. No installed app or locally built Release app was launched. No real account data was used.

## Capture blocked

Screen capture is denied by this session's sandbox. `screencapture -o -l<n>` reports:

```text
sandbox_extension_issue_file failed for /usr/sbin: 1 (Operation not permitted)
could not create image from window
```

The isolated harness also fails to connect to `com.apple.hiservices-xpcservice` and does not print `style-gallery-window <n>` in this environment. Therefore there are **no harness captures or side-by-side images** in this directory. The brief explicitly permits skipping them when capture is blocked. No images were synthesized or substituted for a capture. Visual matching, focus/hover appearance and macOS 14–15 runtime remain unverified.

The debug harness copy was prepared and inspected with the wave 2 Liquid Glass procedure; its `LC_BUILD_VERSION` records minimum macOS 14.0, SDK 27.2. SwiftPM on this machine places the executable under `.build/out/Products/Debug`, rather than `.build/debug`:

```sh
xcrun vtool -set-build-version macos 14.0 27.2 -replace \
  -output .build/out/Products/Debug/BeepbarGlass .build/out/Products/Debug/Beepbar
codesign --force -s - .build/out/Products/Debug/BeepbarGlass
.build/out/Products/Debug/BeepbarGlass --ui-preview --style-gallery \
  --gallery-page=3 -AppleLanguages '(it)'
```

On an environment with capture access, use pages 1–8 or `--gallery-component=alert|segment|courseTile|quickLook|…`, and repeat with `--gallery-scheme=dark`. Take the printed window number, run `screencapture -o -l<number> /tmp/component.png`, and encode with `cwebp -q 92 -m 6`. Compose a genuine board crop on the left and the captured component on the right, at matching point scale. References: `design/boards/AppCourse{,Dark}.webp`, `AppHome{,Dark}.webp`, `AppSettings{,Dark}.webp`, `AppNews{,Dark}.webp`, `AppSheetAdd.webp`, `AppUnsync.webp`, `AppShortcuts{,Dark}.webp`, and the corresponding lecture/player/organize boards.

## Checklist

These are source/test checks, **not an image fidelity sign-off**.

- [x] Inventory maps the reusable page-content classes and auxiliary states to components; whole-page and shell composition remains with its owning slice.
- [x] Added value-only controls: segment, settings tabs, radio, switch, popup, field/rename, page search and link.
- [x] Added play/cover actions, video chips, In class/Undo, panel tiles, material chips and done summary.
- [x] Added reusable glyphs, avatar, keycaps, table/group headers, form rows, content surfaces and choice/resolution cards.
- [x] Added alert/menu/selection/player/Quick Look frames, tree/step previews, cover/resume and brand tiles.
- [x] Corrected button press/focus/disabled/hover recipes, abbreviation tracking and file colours/labels; row actions retain their existing accessibility guarantees.
- [x] Component CSS parity reads actual metrics/colours and dark overrides; tested metrics are consumed by the views.
- [x] Existing `BeepbarStyleTokens.swift`, protected shell/toolbar source, pages, shell parity test and wave 2 screenshots are unchanged.
- [x] DEBUG previews contain light/dark synthetic examples; gallery supports individual samples.
- [ ] Italian board-crop | real harness-capture comparisons — sandbox blocked.
- [ ] Runtime Liquid Glass on 26+ and fallback material on 14–15 — not visually exercised.
- [ ] Live keyboard, VoiceOver and mouse hover/press inspection — not exercised.

## Verification

Focused command only (no full suite, gate or mutations):

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache" \
swift test --disable-sandbox --skip-update --filter 'ComponentCSSParityTests|NewUIStyleTests'
```

The sandbox's user cache is read-only and network DNS is unavailable. The exact already-cached Sparkle 2.10.0 checkout/artifact matching `Package.resolved` was copied into the worktree's ignored `.build`; dependency manifests and lockfiles are unchanged. Initial focused runs passed; final results are recorded below after the review fixes and the single Release build.

Independent review found no P0 and four P1s: missing Quick Look Open callback, intrinsic-width alert actions, unused checked grid metrics, and non-white player icons. Fixes add callback dispatch and hosted geometry regressions, bind all checked recipes to rendering and scope the player icon palette. Smaller fidelity findings add audio-menu subtitles, scrubber keyboard handling, cover checkmark and the cover-specific play hover scale.

No existing-token mismatch was found or fixed. This branch is local, unpushed, and awaits the owner's integration/review into the wave 2 branch. The full gate is deferred by the brief's owner decision.

## Review corrections — 4 December 2026

Level 2 follow-up to the independent review of `56d2d68` on
`feature/new-ui-components` (stack base `3b76676`, issue #336). This correction
addresses the content-width segment P1 and all nine P2 findings: dark CTA
specificity; checked asymmetric padding, toggle motion and focus geometry;
prototype-derived document mappings; Button focus tracking; frame colour tokens;
secondary menu icons; focus without row hover fill; segment badge padding; and
the switch accessibility trait. No new source files require Xcode registration.

Verification in this correction session: `git diff --check` and static source
checks for eleven padding recipes, toggle motion, prototype mapping extraction
and existing pbxproj registrations passed. Swift tests and Xcode builds were
explicitly deferred to the orchestrator; the new tests have **not** been run or
observed failing on the old implementation. Earlier test/build results above
are historical and do not validate this correction. Live keyboard focus,
VoiceOver, visual fidelity and supported macOS runtimes remain unexercised.

Delivery is local only, with no push or PR. HEAD remains `56d2d68`; all nine
changed files are unstaged. The requested single commit was blocked because
the sandbox denies creation of the Git index lock in the parent repository
(under `.git/worktrees/new-ui-components`). No correction commit exists yet.
Next: the orchestrator stages these files, commits once without attribution,
runs the focused component/style tests and build, and has the same independent
reviewer check the P1 correction before propagation to dependent branches.
