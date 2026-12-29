# CI: what runs where, and how to run it locally

Workflows in `.github/workflows/`: `ci.yml` (macOS), `windows-core.yml` (Windows Core), `windows-app.yml` (Windows app, C#), `release-pr.yml` and `release-build.yml` (the release build, on the `dev` → `main` PR), `release.yml` (signing and publication, called by `ci.yml`), `windows-release.yml` (Windows test builds from `dev`), `windows-build.yml` (the MSI build both use) and the Windows-only ones for screens, installer and measurements. The steps of the macOS and Windows Core jobs live in scripts, not in the YAML, so the same command runs on a dev machine.

## What runs when

| Event | macOS (`ci.yml`) | Windows (`windows-core.yml`) |
|---|---|---|
| PR into `dev` | `Build tests`, then `Test shard (parallel)` and `Test shard (serial)`; the stable check is **`Test (dev)`**. Skipped, and passing, if no macOS-relevant path changed | **`Windows Core x64`**, skipped (passing) if no Windows-relevant path changed. arm64 does not run on ordinary PRs |
| push to `dev` (a PR merged) | `Build tests` (compiles, refreshes the build cache) and **`Full gate`** (`gate.yml`, see below) | `Windows build cache`, and the Windows part of `Full gate` |
| PR into `windows` | none | `Windows Core x64` (**required** by the `windows` ruleset), arm64 informational |
| push to `windows` / `feature/new-ui` | none | x64 and arm64 (arm64 is informational). Other branches run on their PR, not on push |
| PR `dev` → `main` | `Release PR` (`release-pr.yml`): no tests. It checks that the merge tree passed the full gate of `dev`, then builds the DMG and MSIs once. **`Test`** passes only when those files exist ([how](../windows/release/README.md#how-to-release), #956) | built by `Release PR`, plus the updater test when the updater changed |
| push to `main` | No tests. For production changes `Release` checks the gate, takes the files the PR built, signs and publishes one `v<version>`; it compiles nothing ([how](../windows/release/README.md#how-to-release), #945, #956) | none |
| push to `dev` that changes the Windows package | none | `windows-release.yml` publishes a test build (x64, about 20 min; #475) |
| manual `CI` run on `main` with `release` ticked | `Release`, with the same gate check; builds only what is missing or expired | built by `Release` |
| PR into `dev` that touches the release tooling | `Release build` as a dry run (throwaway keys, nothing published) | the same run |

## Full gate of `dev`

`gate.yml` is the only full run (#945): `scripts/verify.sh --release` (every test pass, Release build, packaging checks; split over two machines, `--part tests` and `--part app`), Windows Core and app tests on x64 and arm64, and the script tests. When all pass, it records the git tree as the artifact `gate-<tree hash>` (kept 90 days). `scripts/tested_tree.py` accepts it only from a green `Full gate` run on `dev` of this repository; no record, a red, cancelled or unfinished run, a fork, or an API error stops the `dev` → `main` PR and the release. A newer push to `dev` cancels the older run. Its last job re-runs the check of an open `dev` → `main` PR that started before the gate ended. To run it again (cancelled or expired): **Actions → Full gate → Run workflow** on `dev`, or re-run the failed jobs.

Times, estimated from recent runs: macOS about 13 min per half, Windows Core about 20 (x64, the longest) and 15 (arm64), Windows app about 12, all in parallel: about 20 to 25 minutes. The release PR takes about 20 more (the Windows builds), and merge to published about 3.

Path filters are **job-level** (`changes` jobs), never `on.paths`: a workflow skipped by `on.paths` reports no checks, so a required check would stay pending forever, while a job skipped by `if` counts as passed. Never rename a check that a ruleset requires (`Windows Core x64`, `Test`, `Test (dev)`). Markdown alone starts no macOS or Windows job (`!**/*.md`), even under `Sources/` or `windows/`; the `Detect changes` job of `ci.yml` runs `scripts/checks/check-docs.py` on every PR into `dev` and `main` instead (links, the documentation index, the privacy notice rules). A text-only push to `dev` builds nothing on macOS.

**Windows app (`windows-app.yml`, #468).** Builds the Core DLL, builds `windows/app/BeepBar.sln`, runs `dotnet test` (with `BEEPBAR_CORE_DIR` pointing at the DLL, the Swift runtime and `sqlite3.dll`, so `RealCoreAbiVersionMatches` runs) and reports the published folder size (B7) in the job summary. Same triggers as `windows-core.yml`: **`Windows App x64`** on PRs into `dev` and `windows`; **`Windows App arm64`** on push to `windows` and by hand; both in the full gate of `dev`; other branches run on their PR, not on push. Job-level path filter: `windows/app/`, `Sources/BeepbarHeadless/`, `Sources/BeepbarHeadlessSwift/`, `docs/windows/contract/` and the workflow file. Locally: `dotnet build windows/app/BeepBar.sln -p:Platform=x64` and `dotnet test windows/app/BeepBar.sln -p:Platform=x64` (set `BEEPBAR_CORE_DIR` to run the real-DLL test; without it that test is skipped). **`Windows theme and strings`** runs on PRs into `windows` and on push to it: it fails when `Theme/*.xaml` or the `.resw` files are not what `gen-tokens.py` and `string-parity.py` write, when the app asks for a string key that does not exist, or when XAML or C# holds a colour, font size, weight or radius that is not a theme resource (`lint-visual-values.py`).

**Windows screens (`windows-parity.yml`, #477).** Builds the app with its previews, checks the capture on a page of known colours and positions (any difference fails), then captures every board of `scripts/windows/parity-app-boards.txt` and uploads the side-by-side report as `windows-screen-parity`. A board that cannot be captured fails; a low score does not, people judge the report. The runner has no Segoe UI Variable, so compare fonts on a Windows 11 PC. How to use it on one screen: [windows/ui-workflow.md](windows/ui-workflow.md).

**Windows measurements (`windows-measure.yml`, #467).** Runs `scripts/windows/measure.ps1 -Engine` alone on a runner and puts the report in the job summary (artifact `windows-measurements`). On PRs into `windows` that change the script or the workflow, and by hand. Informational, so no ruleset may require it and `on.paths` is safe; every push to such a PR measures again. The budgets and the numbers of a PC are in [performance-plan.md](performance-plan.md#budget-windows).

macOS-relevant paths: `Sources/ App/ Tests/ Beepbar.xcodeproj/ scripts/ Package.swift Package.resolved .github/workflows/ci.yml`. Windows-relevant paths: Core, `CSQLite`, `CWin*`, `BeepbarHeadless*`, `BeepbarEngine`, `Tests/BeepbarCoreTests`, `Tests/BeepbarEngineTests`, `scripts/checks/check-engine-imports.sh`, `Tests/SyncOracle`, `windows/`, `scripts/windows/`, `scripts/ci-local.ps1`, `Package.*`, `windows-core.yml`. Docs-only changes run neither.

### How the macOS PR job is built

1. `Build tests` starts from the `.build` of the same PR branch's previous run (the artifact below, if it is under a day old and has the same toolchain and lockfile); otherwise it restores `.build` from the cache (key: toolchain fingerprint + `Package.swift`/`Package.resolved` hash + commit; falls back to the newest cache of the same toolchain and lockfile, normally the one the last push to `dev` saved), tests the input-cache helper, restores timestamps for unchanged tracked Swift inputs using `.build/ci-inputs.json` (none after a removed input or an added non-Swift one), saves the current input manifest, runs `swift build --build-tests`, checks its warnings, and hands `.build` to the shards: on a PR as a one-day artifact (`build.tar.zst`), on a push to `dev` (and a manual run) as a cache under the commit key. PRs never save a cache, so the repository's 10 GB limit holds the entries PRs start from.
2. The two shards unpack that artifact and run `swift test --skip-build` for their pass: `parallel` (Core and every suite that tolerates load) and `serial` (the AppKit, web-view and player suites that starve under load, plus the loopback metadata suite). The lists of serial suites and their minimum test counts are in `scripts/verify.sh`.
3. `Test (dev)` passes when the shards passed or were skipped by the filter. New runs for a PR into `dev` cancel the entire older run for that PR, including queued shards; new dev pushes cancel older dev push runs, and other events use separate workflow concurrency groups.

For macOS-relevant PRs into `dev`, the Ubuntu change-detection job first tests the wait checker and checks wait counts against the PR base. A PR must not increase counted real-time waits in any file, even if the allowlist is raised. Keep fast model tests separate from hosted tests while preserving coverage.

Compiler warnings: zero. `Build tests` (and `verify.sh`, which also checks the Xcode Release build in the release gate) fails on any Swift warning in `Sources` or `Tests`. The check reads the build log, so it adds no build, and it works on incremental builds because a failing job saves no build products: the next run compiles the file again. A local incremental build only shows the warnings of what it recompiles. It does not cover the Windows build. In AppKit callbacks, never silence a warning with `@MainActor` or `MainActor.assumeIsolated` (crash after wake, #30, #241): see `Sources/BeepbarApp/App/AppKitMainThread.swift`.

`Build tests` then runs `scripts/checks/check-executor-checks.sh` on the built app: it fails if a guarded AppKit callback got a runtime executor check (#30, #241).

Rules for tests: no sleeps or real timeouts (injectable clock/scheduler); pure Core suites stay parallel; a new suite that creates a web view or plays real media goes in the serial lists of `verify.sh`.

Dependabot (`.github/dependabot.yml`) opens one weekly PR into `dev` that bumps every GitHub Action together (`ci:` prefix, at most 2 open). Only the `github-actions` ecosystem is enabled; SHA-pinned actions are bumped too.

### Windows build cache

`Windows Core x64` restores `.build`, vcpkg's `installed` tree (SQLite; `env.ps1` then skips `vcpkg install`) and clang's default module cache (Foundation and WinSDK, which SwiftPM needs to compile the `Package.swift` manifests) before building. The key holds the runner image and its version (MSVC, Windows SDK), the architecture, the Swift version (`SWIFT_VERSION` in the job, which also picks the installed toolchain), the hash of `Package.swift`, `Package.resolved`, `scripts/ci-local.ps1` and `scripts/windows/env.ps1`, and the commit. Anything that changes how `.build` is compiled belongs in those two scripts or in the key itself: `test.ps1` and the workflow are not hashed, so editing them keeps the cache. The restore falls back to the newest cache with the same key except the commit. `scripts/checks/ci-swift-inputs.py` gives a tracked Swift or C input its old mtime only if its content and mode are those of the cached build, so a changed file is recompiled. Added Swift files keep that: the incremental Swift build compiles them and whatever they change. After a removed or renamed input, or an added file of another kind, no mtime is restored: our modules compile again and only the dependencies (BoringSSL) are reused. The macOS `Build tests` job follows the same rule; a file added to `BeepbarCore` still recompiles the targets that depend on it.

Only pushes (`dev`, `windows`, `feature/new-ui`) and manual runs save; pull requests only read, from their base branch. The repository's 10 GB cache limit is shared with the macOS caches and eviction is by last use, so a PR may find nothing and build from scratch. arm64 is not cached. To discard a bad cache, bump `winbuild-v2` in the workflow.

## Run the same thing locally

macOS (Xcode 27, SDK 27.0/27.2/27.3, checked by `scripts/checks/check-toolchain.sh`):

```
bash scripts/ci-local.sh fast      # what the pre-push hook runs: build + Core tests, only if macOS-relevant files changed vs origin/dev
bash scripts/ci-local.sh full      # everything `Test (dev)` runs (build, parallel pass, serial pass)
bash scripts/ci-local.sh test serial   # one shard; add --skip-build to reuse an existing .build
bash scripts/ci-local.sh release   # the macOS part of the full gate of dev (slow: Release build, FFmpeg, packaging)
```

Windows (pwsh 7.4+; `./scripts/windows/check.ps1` lists the prerequisites and `./scripts/windows/bootstrap.ps1 -Apply` installs the missing ones; vcpkg is found through `VCPKG_INSTALLATION_ROOT`, `VCPKG_ROOT` or `%LOCALAPPDATA%\vcpkg`). `ci-local.ps1` runs the engine-import lint, then `check.ps1 -Scope Core`, then `scripts/windows/env.ps1`, exactly as CI does. The tests run through `scripts/windows/test.ps1` (also used by `windows-core.yml`, and so by the full gate): a parallel pass for each test target, then a serial pass with the suites that cannot overlap, listed there with the reason; it fails if the two passes do not add up to `swift test list`. Test fixtures that are thrown away open `SyncDatabase` with `durability: .unflushed`, since each flush costs milliseconds on the Windows runners.

```
./scripts/ci-local.ps1             # = Windows Core x64
./scripts/ci-local.ps1 -Fast       # build + Core tests, no DLL / C ABI / tray smokes
./scripts/ci-local.ps1 -Arch arm64 # = Windows Core arm64
```

Pre-push hook (opt-in, runs `ci-local.sh fast`; skip once with `git push --no-verify`):

```
bash scripts/install-git-hooks.sh
bash scripts/install-git-hooks.sh --remove
```

It only writes `pre-push`. The existing pull/merge hook that runs `scripts/verify.sh` is not touched, so pull and merge are no slower.

## Troubleshooting

- **A required check is "Expected, waiting"**: a workflow with `on.paths` or a renamed job. Keep the filters at job level and the names stable.
- **`Test shard` fails to download the build products**: the artifact is older than its one day; re-run all jobs, not only the failed one.
- **Build is slow even with a cache**: SwiftPM compares file mtimes; the input manifest restores timestamps only when tracked input content and mode match the cached build. Compare the `Build tests` duration with a cold run before tuning.
- **A serial-pass test times out**: reproduce with `scripts/ci-local.sh test serial`. Never raise a timeout: fix the wait (injectable clock).
- **Unsupported macOS SDK**: edit the allowlist in `scripts/checks/check-toolchain.sh` deliberately.
- **Node 20 deprecation warnings**: all first-party actions are on Node 24 releases; `compnerd/gha-setup-swift` (SHA-pinned) still calls `actions/upload-artifact@v4` inside, which only upstream can fix.
- **`Windows Core x64` builds from scratch**: no cache for this key (new runner image, changed manifest or script, or evicted). The next push to the base branch saves one.
- Linux Core is not in CI. `bash scripts/linux-core-tests.sh` still works by hand.

## Not implemented: self-hosted runners (proposal)

Tom's Mac with the label `macOS-self` and a Windows machine would take jobs when online, with GitHub-hosted fallback: `runs-on: ${{ vars.CI_MAC_RUNNER || 'xcode-27' }}` (repository variable switches runners without a PR). Risks to settle first: a self-hosted runner executes PR code from branches (restrict to the repo's own branches, never fork PRs, run as an unprivileged user), and the test suite touches Keychain, Dock and app state on a personal machine (use a dedicated user or VM). No change until decided.

`windows-release.yml` runs on a PR only when a release file changes (`windows-release.yml`, `windows-build.yml`, `scripts/windows_release.py`, `scripts/test_windows_release.py`, `windows/release/**`; the PR run builds and smoke-tests both MSIs, x64 as a test build and arm64 as a stable one), so it no longer duplicates the Windows Core builds; otherwise it runs on a push to `dev` that changes the package, or manually. Its x64 test builds keep their own release build cache (`winbuild-v1-release-*`, saved on `dev` only); stable releases (`release-build.yml`) are built without cache.

