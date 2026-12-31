# CI: what runs where, and how to run it locally

Workflows in `.github/workflows/`: `ci.yml` (macOS), `windows-core.yml` (Windows Core), `windows-app.yml` (Windows app, C#), `windows-gate.yml` (pairs the Core and app jobs per architecture), `release-pr.yml` and `release-build.yml` (the release build, on the `dev` → `main` PR), `release.yml` (signing and publication, called by `ci.yml`), `gate.yml` (the full gate of `dev`), `windows-release.yml` (Windows test builds, by hand), `windows-build.yml` (the MSI build both use) and the Windows-only ones for FFmpeg, screens, installer and measurements. The steps of the macOS and Windows Core jobs live in scripts, not in the YAML, so the same command runs on a dev machine.

## What runs when

A pull request into `dev` runs nothing: run the [local checks](#before-a-push) and merge after review.

| Event | What runs |
|---|---|
| PR into `dev` | nothing |
| push to `dev` (a PR merged) | the **full gate** (`gate.yml`, below) |
| by hand: `Windows test build` on any branch | the MSI as an artifact of the run (x64; arm64 on request; #475, #976), only when a tester needs one |
| PR `dev` → `main` | `Release PR` (`release-pr.yml`): no tests. It checks that the merge tree passed the full gate of `dev`, then builds the DMG and MSIs once. **`Test`** passes only when those files exist ([how](../windows/release/README.md#how-to-release), #956) |
| push to `main` | No tests. For production changes `Release` checks the gate, takes the files the PR built, signs and publishes one `v<version>`; it compiles nothing ([how](../windows/release/README.md#how-to-release), #945, #956) |
| by hand: `CI` on `main` with `release` ticked | `Release`, with the same gate check; builds only what is missing or expired |
| by hand: `CI` on any branch with `dry_run` ticked | the release build, signed with a throwaway key; nothing is published |
| by hand: `Full gate`, `Windows Core`, `Windows App`, `Windows Installer`, `Windows FFmpeg`, `Windows screen parity`, `Windows measurements` | that workflow, on the chosen branch. `Full gate` records only on `dev`, and GitHub offers it once `gate.yml` is on `main` |

`dev` may be red while work is going on, provided the local checks passed before each push; fix it at the end of the work. A release needs a green full gate on that exact tree, so nothing is released from a red `dev`.

## Before a push

On every machine, for any change (documentation, script tests, test waits, Windows read models, theme and strings; seconds, in Git Bash on Windows):

```
bash scripts/checks/script-tests.sh
```

Then what the change can break:

| Machine | Command | When |
|---|---|---|
| macOS | `bash scripts/ci-local.sh full` (build and every test) | Swift sources, tests, the project, scripts the tests run |
| macOS | `bash scripts/ci-local.sh release app` | the Xcode project, packaging, app resources, FFmpeg |
| Windows | `./scripts/ci-local.ps1` | Core, engine or headless sources and tests |
| Windows | `dotnet test windows/app/BeepBar.sln -p:Platform=x64` | `windows/app/**` |
| Linux | `bash scripts/linux-core-tests.sh` | Core or engine sources and tests |

## Full gate of `dev`

`gate.yml` is the only full run (#945): `scripts/verify.sh --release` (every test pass, executor checks, Release build, packaging checks; split over two machines, `--part tests` and `--part app`), Windows Core and app tests on x64 and arm64, the Windows screen capture, and `scripts/checks/script-tests.sh`. When all pass, it records the git tree as the artifact `gate-<tree hash>` (kept 90 days). `scripts/tested_tree.py` accepts it only from a green `Full gate` run on `dev` of this repository; no record, a red, cancelled or unfinished run, a fork, or an API error stops the `dev` → `main` PR and the release. A newer push to `dev` cancels the older run. Its last job re-runs the check of an open `dev` → `main` PR that started before the gate ended. To run it again (cancelled or expired): **Actions → Full gate → Run workflow** on `dev`, or re-run the failed jobs.

Times, measured on 2026-12-30 with a warm Windows cache (run 52850080858, before the #960 change to the macOS tests job): 16:06 in all; macOS tests 15:29 (of which the debug build about 8 min), macOS Release 8:15, Windows Core x64 13:18 and arm64 13:08, Windows app 3:37 and 4:36, app tests 0:30. All in parallel but the app tests, so macOS tests set the total and Windows Core is about 1.5 min behind it. macOS runners vary by a minute between runs of the same code. The release PR takes about 20 minutes more (the Windows builds), and merge to published about 3.

The required check of `main` is **`Test`**: never rename it, and it runs with `always()`, because a skipped required check counts as passed. `dev` has no required check.

**Windows app (`windows-app.yml`, #468).** Builds `windows/app/BeepBar.sln`, publishes the app and checks the published folder size (B7) and CLI. In the full gate, `windows-gate.yml` runs this job alongside the Core job for each architecture. A downstream job downloads the compiled C# test assembly with its fixtures and the tested Core DLL with its runtime. It verifies the Core commit, architecture and SHA-256 checksums, reports the Core folder size and runs the entire assembly once with `BEEPBAR_CORE_DIR` set, including `RealCoreAbiVersionMatches` (#961). A standalone dispatch builds its own DLL and runs the solution's tests after building, on the same runner. Locally: `dotnet build windows/app/BeepBar.sln -p:Platform=x64` and `dotnet test windows/app/BeepBar.sln -p:Platform=x64` (set `BEEPBAR_CORE_DIR` to run the real-DLL test; without it that test is skipped).

**Windows theme and strings (`scripts/checks/windows-strings.sh`).** Part of the local and gate checks: it fails when the read models, `Theme/*.xaml` or the `.resw` files are not what `gen-read-models.py`, `gen-tokens.py` and `string-parity.py` write, when the app asks for a string key that does not exist, or when XAML or C# holds a colour, font size, weight or radius that is not a theme resource (`lint-visual-values.py`). After a new or changed Mac text run `python3 scripts/windows/string-parity.py` from the repository root (`gen-tokens.py` for the theme) and commit the result.

**Windows installer (`windows-installer.yml`, #474).** Builds the MSI, installs, upgrades and uninstalls it, and updates it through WinSparkle, x64 and arm64, by hand only. On the way to a release the MSI is built, installed, upgraded and uninstalled by the release PR (both architectures), and by any test build started by hand.

**Windows screens (`windows-parity.yml`, #477).** In the full gate and by hand. Builds the app with its previews, checks the capture on a page of known colours and positions (any difference fails), then captures every board of `scripts/windows/parity-app-boards.txt` and uploads the side-by-side report as `windows-screen-parity`. A board that cannot be captured fails; a low score does not, people judge the report. The runner has no Segoe UI Variable, so compare fonts on a Windows 11 PC. How to use it on one screen: [windows/ui-workflow.md](windows/ui-workflow.md).

**Windows measurements (`windows-measure.yml`, #467).** Runs `scripts/windows/measure.ps1 -Engine` alone on a runner and puts the report in the job summary (artifact `windows-measurements`). By hand only; informational. The budgets and the numbers of a PC are in [performance-plan.md](performance-plan.md#budget-windows).

Compiler warnings: zero. `verify.sh` (tests, and the Xcode Release build in the release gate) fails on any Swift warning in `Sources` or `Tests`. The check reads the build log, so it adds no build, and the gate builds clean. A local incremental build only shows the warnings of what it recompiles. It does not cover the Windows build. In AppKit callbacks, never silence a warning with `@MainActor` or `MainActor.assumeIsolated` (crash after wake, #30, #241): see `Sources/BeepbarApp/App/AppKitMainThread.swift`.

`verify.sh` then runs `scripts/checks/check-executor-checks.sh` on the built app: it fails if a guarded AppKit callback got a runtime executor check (#30, #241). The check takes about half a minute, so it runs beside the serial test pass, on a copy of the binary, and its result still decides the script's (#960).

Rules for tests: no sleeps or real timeouts (injectable clock/scheduler); pure Core suites stay parallel; a new suite that creates a web view or plays real media goes in the serial lists of `verify.sh`.

Dependabot (`.github/dependabot.yml`) opens one weekly PR into `dev` that bumps every GitHub Action together (`ci:` prefix, at most 2 open). Only the `github-actions` ecosystem is enabled; SHA-pinned actions are bumped too.

### Windows build cache

`.github/actions/windows-build-cache` restores `.build`, vcpkg's `installed` tree (SQLite; `env.ps1` then skips `vcpkg install`) and clang's default module cache (Foundation and WinSDK, which SwiftPM needs to compile the `Package.swift` manifests). The key holds the architecture, the Swift version, the runner image and its version (MSVC, Windows SDK), the hash of `Package.swift`, `Package.resolved`, `scripts/ci-local.ps1` and `scripts/windows/env.ps1`, not the commit. Anything that changes how `.build` is compiled belongs in those two scripts or in the key itself. An entry is saved only when none has that key, and is not updated after that.

No file gets its old mtime back, so SwiftPM compiles all our code again and reuses only the pinned dependencies (#960). The Core jobs (x64 and arm64) save right after their build and before the tests; standalone app dispatches only read from that cache. The gate app test jobs use the same-run bundle instead (#961). A run on another branch reads only its own entries and those of `main`, not those of `dev`, so its first Windows job builds everything (about 20 minutes for the gate). The repository's 10 GB cache limit is shared with the macOS caches and eviction is by last use. To discard a bad cache, bump `winbuild-v3` in the action.

## Run the same thing locally

macOS (Xcode 27, SDK 27.0/27.2/27.3, checked by `scripts/checks/check-toolchain.sh`):

```
bash scripts/ci-local.sh fast      # what the pre-push hook runs: build + Core tests, only if macOS-relevant files changed vs origin/dev
bash scripts/ci-local.sh full      # the whole test suite (build, parallel pass, serial pass)
bash scripts/ci-local.sh test serial   # one pass; add --skip-build to reuse an existing .build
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

- **A required check is "Expected, waiting"**: a renamed job.
- **A serial-pass test times out**: reproduce with `scripts/ci-local.sh test serial`. Never raise a timeout: fix the wait (injectable clock).
- **Unsupported macOS SDK**: edit the allowlist in `scripts/checks/check-toolchain.sh` deliberately.
- **Node 20 deprecation warnings**: all first-party actions are on Node 24 releases; `compnerd/gha-setup-swift` (SHA-pinned) still calls `actions/upload-artifact@v4` inside, which only upstream can fix.
- **`Windows Core x64` builds from scratch**: no cache for this key (new runner image, changed manifest or script, or evicted). The run saves one.
- Linux Core is not in CI. `bash scripts/linux-core-tests.sh` still works by hand.

## Not implemented: self-hosted runners (proposal)

Tom's Mac with the label `macOS-self` and a Windows machine would take jobs when online, with GitHub-hosted fallback: `runs-on: ${{ vars.CI_MAC_RUNNER || 'xcode-27' }}` (repository variable switches runners without a PR). Risks to settle first: a self-hosted runner executes PR code from branches (restrict to the repo's own branches, never fork PRs, run as an unprivileged user), and the test suite touches Keychain, Dock and app state on a personal machine (use a dedicated user or VM). No change until decided.

`windows-release.yml` runs by hand only. Its x64 test builds keep their own release build cache (`winbuild-v1-release-*`, saved on `dev` only); stable releases (`release-build.yml`) are built without cache.
