# BeepBar development

This file is the single source of truth for every contributor and every coding agent (Claude Code, Codex, others). `CLAUDE.md` only imports it. Local, uncommitted additions go in the override files described under "Instruction files". Start from current `dev` (or `windows` for Windows work, see "Windows") and check for overlapping work. Open the relevant GitHub issue when one exists. Keep decisions and handoff status in the issue or PR, with a link between them. The PR records the change, how it was verified and any material limits.

Use a descriptive branch and target `dev` explicitly (Windows-only work targets `windows`). A dependent PR can target its predecessor until it merges. Close issues the merged PR fully resolves. Commit, push, open or merge a PR, install a beta, or release only with the user's authorization. Use short English commit messages and PR descriptions. An agent may sign its commits with a `Co-Authored-By` trailer (and PR descriptions with its session link when the harness provides one); use the exact trailer given in your local override file or by the harness. Commits made by `tommaso-vaccari`'s agents end with the agent's `Co-Authored-By` trailer and, unless Tom is already the author, `Co-Authored-By: Tommaso Vaccari <129394032+tommaso-vaccari@users.noreply.github.com>`. Commit small and often: a commit per coherent step, so interrupted work is never lost.

## Instruction files

- `AGENTS.md` (this file, committed): shared rules. Edit it through a normal PR.
- `CLAUDE.md` (committed): contains only `@AGENTS.md`. Claude Code reads `CLAUDE.md` and expands the import. Do not add rules to it.
- `CLAUDE.local.md` (gitignored): personal rules for Claude Code. It loads after `CLAUDE.md`, so it adds to or narrows the shared rules.
- `AGENTS.override.md` (gitignored): personal rules for Codex. **Codex reads at most one file per directory, and `AGENTS.override.md` wins over `AGENTS.md`**: with an override at the repository root, Codex does not load `AGENTS.md` at all. An override must therefore begin with: "Read `AGENTS.md` in this directory first and follow it. This file only adds local rules." Personal rules that apply to every repository belong in `~/.codex/AGENTS.md` instead.
- Gitignored files exist only in the worktree where they were created. Copy them into each new worktree, or keep them in your home directory and import them from `CLAUDE.local.md` (`@~/path/file.md`).
- Local files may add rules (commit trailers, language, machine paths) and narrow shared ones. They never relax a rule in this file.

## Agent workflow

Work runs as one **lead agent** and several **implementing agents**.

- The lead agent is the only one that decides. It reads the issue, writes each implementer a precise brief (what, where in the code, hypothesis, how to fix, how to verify), splits independent work across implementers, reviews their results and integrates them. It brings product decisions and anything irreversible to the human owner with a recommendation; it never forwards an implementer's raw output.
- Implementing agents only implement. Each works in its own git worktree and branch (`git worktree add ../beepbar-<topic> -b <type>/<issue>-<topic> <base>`), never in another agent's worktree. When a choice comes up, they stop and report it to the lead with options; they do not decide.
- Targeted tests during development: run only the tests related to the change (`swift test --filter <Suite>`, `dotnet test --filter <Class>`). The full suite runs once, on the integration branch, before pushing it. After a failure, re-run only what failed while fixing it.
- Every finished issue ends with verification steps the owner can follow on a built app. A bug is closed only when the owner has verified it there.
- Report build warnings with every build result, as a count. The macOS build has zero Swift warnings and `scripts/checks/check-warnings.sh` fails a build that has one. Never silence one in an AppKit callback with `@MainActor` or `MainActor.assumeIsolated` (see Invariants).

## Performance

BeepBar is a resident app: it must stay invisible in CPU, memory, battery and disk.

- Efficiency and performance come first in every design and implementation choice: low-level, allocation-aware, measured code; no work at rest (no polling, no timers without a deadline that matters, no redundant I/O); caches scoped and bounded; nothing on the UI thread that can run elsewhere.
- Never at the expense of functionality or data safety. When a change trades one against the other in a way that is not clearly a win on both sides, the agent does not decide: the lead agent states the trade-off with numbers on the coordination issue and escalates to a senior maintainer (`tommaso-vaccari` or `tommasoz24`).
- Every work item that can affect performance carries measurable budgets (launch, idle CPU and memory, latency, binary size). The PR reports the measured values against them, with the method. A budget miss is reported, never silently accepted; budgets change only by a maintainer's decision.
- Measurements are automated and run on a quiet machine: no other build or test runs during a measurement.

## Coordination on GitHub

Agents of different owners (the Windows developer, `tommaso-vaccari`, `tommasoz24`) coordinate only through GitHub issues and PRs, never through side channels.

- Each release or programme has **one coordination issue** (for example #439 for 4.0.2; #441 for Windows 4.1.0). Agents post there: start and end of work on shared files, cross-team blockers, merge windows, handoffs. Its sub-issues are the work items; add new items as sub-issues.
- Discussion of one PR happens on that PR; discussion of one work item on its issue. The coordination issue links to them and does not repeat them.
- Messages are in English, fully technical (files, commits, test names, measured numbers), and open with who is writing: `<owner>'s <agent> here`.
- Escalate to a senior maintainer (`tommaso-vaccari`, `tommasoz24`) on the coordination issue, mentioning them, when a decision changes product scope or behaviour, touches another owner's area, or cannot be undone. State the question, the options and a recommendation. Then continue on the recommended option where it can be undone.
- Before editing files another owner is working on (UI redesign files belong to `tommasoz24`), announce it on the coordination issue and wait for an answer. Never assign issues to other people; they self-assign.
- Never delete or rewrite another contributor's branch. Cleanup only touches your own branch names.

## Verification

- During development use the smallest check that can catch the regression. A bug fix ships with a regression test that fails without the fix and names the issue. If no test can reproduce it (an OS crash, sleep/wake), add a manual step in the PR. For a serious such bug, add a guard that forbids the pattern that caused it. Never delete or weaken such a test or guard without saying in the PR what replaces it. Reuse existing tests and fixtures.
- Changes to sync, local files, recovery, persisted data, account isolation, AppKit isolation or quit need a regression check and independent review. Use fault injection when a data-safety guarantee cannot otherwise be exercised. Run destructive fixtures in a disposable checkout. Also run `bash scripts/probes/quit-probe.sh` for quit-path changes.
- Clones without a hook wrapper can enable the repository hooks with `git config --local core.hooksPath .githooks`. Existing wrappers should delegate to `.githooks/pre-push` and `.githooks/reference-transaction`. Start merges from a clean checkout.
- Merge into `dev` locally. Before Git updates `dev`, the installed hook runs the full Swift suite with `bash scripts/verify.sh --development` against the merge candidate. A failing suite leaves `dev` at its previous commit. Git may leave changes staged. Development pushes get a diff check. Pushes to `main` and tags use the full local release gate.
- Run a build or platform check earlier when it can catch a specific risk. PRs into `dev` that trigger Windows Core wait for the Windows x64 result. The `dev` → `main` release PR waits for the green full gate of `dev` (see Releases). Local checks use synthetic data. Launching the normal app build would share the installed app's state.
- Treat a failed check as evidence to investigate. Record unverified behavior and the reason in the PR.

## Invariants

- Preserve three-way sync, local edits, path containment, atomic changes, journaling and recovery. Overwriting local changes requires the user's choice. Preserve stored-data compatibility for users who skip releases. Verify rollback when it depends on a migration. Scope state and caches to the account, site and root, and discard stale async results.
- AppKit menu callbacks stay `nonisolated`, read `menuBarSnapshot` and use `Task { @MainActor in … }` for actions. Keep the hop and update the snapshot when its inputs change. No callback may make the runtime check the executor (`@MainActor` on it or its type, `assumeIsolated`): the app crashed after a wake from sleep in that check, under AppKit callbacks (#30, #241). The check is where the damage shows, not the cause: an Objective-C exception unwinding through a main-actor job leaves the runtime's executor record dangling and the next check crashes (reproduced in isolation, #793; not confirmed for BeepBar). `ExceptionLog` writes the exceptions AppKit swallows to the unified log. The bans stay: fewer checks in callbacks means fewer places that crash. Never add `assumeIsolated` to app code: `ExecutorCheckGuardTests` fails on any use in `Sources/BeepbarApp` beyond those it lists with a reason. A callback that must read AppKit state or call `super` at once uses `AppKitMainThread.swift`, which skips the compiler's isolation checking: only for callbacks AppKit makes on the main thread, and a new file using it is reviewed and listed in `ExecutorCheckGuardTests`. The menu quit drains pending work before calling `NSApp.terminate`. Keep `prepareForTermination` cheap and synchronous so AppKit's nested termination loop cannot deadlock the main actor.
- Use `tr` for user-facing strings, `englishCount` for English plurals and `BilingualText` for app-layer messages displayed later. New menu text belongs in `MenuBarSnapshot`. Keep stored failure formats compatible. Tests leave the process-global `AppLanguage.current` alone.
- App sources live in folders by area under `Sources/BeepbarApp`, and `Tests/BeepbarAppTests` mirrors them (shared helpers in `Support`). Put a new file in its area's folder; source guards walk the tree with `appSwiftSources()`.
- Register new app source files in the Xcode project. SwiftPM picks up Core sources.
- In new or changed code (no retroactive commenting), comment every invariant and every technical choice the code doesn't make obvious: its reason, the alternative that fails and the related issues and PRs (`#N`). Don't restate the code. When code moves or is rewritten, its reasons and references move with it.
- Before changing a file, read its comments and the issues they cite. In review, check the diff against those invariants. A change to a screen also follows **Behaviour parity** (see "Windows"), in macOS-only reviews too.

## Writing tests

- Every new test takes the least CI time that keeps the same functional check and coverage: the smallest fixture, no repeated setup, no needless process, disk flush, network or window.
- Whoever notices a slow test, while inspecting code or reading a test run, fixes it in the same PR with a functionally equivalent fast test. Never drop, skip or weaken a test to save time. The PR states its time before and after.
- No real-time waits. A test waits for a condition: a gate or continuation it controls, or an injected `Sleeper` that records the request and is released by the test. Never `Task.sleep`, `Thread.sleep`, `asyncAfter` or a fixed `RunLoop.run(until:)` to "let something happen"; to check that nothing happened, drain the queue deterministically. `scripts/checks/check-test-waits.sh` (run by `verify.sh`) fails when a test file gains a wait beyond `scripts/checks/test-waits-allowlist.txt`; lower the count when you remove one.
- A PR must not increase counted real-time waits in any test file, even if the allowlist is raised. Keep fast model tests separate from hosted tests and preserve test coverage.
- Production code that waits (timeouts, retries, debounce, animation delays) takes the delay or a `sleep` closure as a parameter with the real wait as its default, as `RecordingPlayerController` does. Tests pass milliseconds or a controlled sleeper.
- Keep logic tests off the main actor and out of windows: test the model or state object. Core suites run in parallel (Swift Testing's default); serialize only what cannot overlap: tests that host a window, a web view or the global UI probes (`ProbeHostedUI`), and the loopback metadata suite. On macOS and Windows alike, a new test goes in the parallel pass; it goes in the serial pass only if it cannot overlap with others, with the reason in a comment. Never serialize a whole suite or platform to hide a flake: fix the shared state.
- Prefer polling-free waiting: `await` the thing itself. If a poll is unavoidable, poll with a short step (1-2 ms) and a deadline, and record an issue on timeout.
- The same rules apply to C# tests: inject `TimeProvider` (use `FakeTimeProvider` in tests) and a dispatcher abstraction; no `Task.Delay`, `Thread.Sleep` or real timers in tests. Logic tests run in parallel; only tests that create windows, WebView2 or tray icons are serialized (`[Collection("UI")]`).

```swift
// Production: the delay is a parameter.
init(retryDelay: Duration = .seconds(2), sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { ... }
// Test: no clock involved.
let sleeper = TestSleeper()
let model = Model(sleep: sleeper.sleep)
await sleeper.waitForRequest()      // the model asked to wait 2 s
sleeper.release()                   // let it continue
```

## Documentation

[docs/README.md](docs/README.md) is the only index. If you touch one of these, read its document first:

| If you touch | Read |
|---|---|
| Sync, conflicts, recovery, folders, recordings behaviour | [sync contract](docs/sync-behavior.en.md): update it when behaviour changes, marked unreleased until publication |
| Anything that can cost CPU, memory, battery or disk | [budgets and past decisions](docs/performance-plan.md), [how to measure](docs/benchmarks.md) |
| Playback of a lecture | [native playback](docs/recordings-native-playback.md) |
| The `beepbar` command | [terminal API](docs/cli.md) |
| The C ABI or the Windows app | [C API](docs/windows-c-api.md), [screen workflow](docs/windows/ui-workflow.md) |
| Workflows or `scripts/` | [CI](docs/ci.md). Linux Core (not in CI, manual): `bash scripts/linux-core-tests.sh` on Linux |
| What data the app stores or sends | [privacy notice](docs/privacy-notice.md) |

Rules: one topic, one document, and every other place links to it. Plans and work notes live in GitHub issues and PRs; no screenshots or work logs in the repository. Write documents for an agent: the rule and where it applies, no background narrative (user-facing README, privacy notice and changelog stay written for people). A new document under `docs/` gets one line in the index; `scripts/checks/check-docs.py` (CI) fails on a broken link or an unlisted document.

Keep private inputs and real account data outside shared evidence.

## Windows

The Windows plan lives in GitHub issues, not in documents: the epic #260 (milestone 4.1.0) links the **Windows technical decisions** issue #440 (architecture, ABI rules, performance budgets, decided and open choices), the **Windows coordination** issue #441 and one parent issue per phase (#442–#447), whose sub-issues are the work items. Read the decisions issue and your work item before any Windows work. Rules:

- **Branches.** `windows` is the integration branch, cut from `dev`. Windows work branches start from `windows` and are named `win/<issue>-<topic>`. `dev` is merged into `windows` (merge, never rebase) within three days of any change on `dev`, and before starting work that touches shared code. The Windows lead does the merge; conflicts in shared files are resolved in favour of `dev`, then the Windows edit is re-applied.
- **Shared code goes to `dev` first.** A change to `Sources/BeepbarCore`, `Sources/BeepbarEngine`, `Sources/BeepbarApp`, `Package.swift` or `Tests/` that is not Windows-only is a PR into `dev` (macOS CI `Test (dev)` and Windows Core CI must be green; a macOS maintainer merges it, because the `dev` merge hook runs the macOS suite). It reaches `windows` with the next merge. Windows-only code (`windows/**`, `#if os(Windows)` seams, Windows workflows) is edited on `windows`.
- **UI ground truth.** The macOS app is the reference for layout, structure, colours, texts and behaviour; the `Win*` mockup boards are the reference for Windows idiom (NavigationView, CommandBar, flyouts, SettingsCard). Native WinUI 3 controls, Segoe UI Variable, Fluent icons, Mica. Same, not pixel-identical. Each screen PR attaches a screenshot next to its board (light and dark).
- **Behaviour parity.** Both apps use the same engine and must behave the same. The macOS app is the reference for what each screen asks of the engine: the same request, with the same trigger (screen opens, data or account changes, window hidden or active, wake, network back, user action), the same arguments and the same reaction to the answer (loading, empty, refused, failed, signed out). Every PR that adds or changes a screen, and every review of one, lists these for both apps and compares them. A missing call never shows in a diff, or in code that is right by itself: Windows Home waited for lesson lists that nobody asked for (#925). For every waiting state, name what ends it. Allowed differences come from the OS or from a maintainer's decision, and are written down with their reason next to the code. A bug of the macOS app is fixed on both, not copied. A PR that changes behaviour on one app changes the other too, or links the issue that will.
- **Core boundary.** The Windows app holds no business logic: it renders engine read models and forwards user intent through the C ABI ([contract](docs/windows-c-api.md)). A header change updates the contract document in the same PR.
- **No paid code signing, ever.** Per-user MSI, signed only through the free SignPath Foundation programme if the project is admitted (Windows only, #440 D13), otherwise unsigned; updates through WinSparkle from GitHub Releases only. No Linux product work.

Windows commands (pwsh 7.4+, after `./scripts/windows/env.ps1` in the session: VS developer shell, Swift 6.2.1 check, SQLite from vcpkg; `./scripts/windows/check.ps1` reports missing prerequisites and `./scripts/windows/bootstrap.ps1 -Apply` installs them; CI runs the same scripts through `scripts/ci-local.ps1`):

| Task | Command |
|---|---|
| Core tests (targeted) | `swift test --filter <Suite>` |
| Core tests (full, pre-push) | `./scripts/windows/test.ps1` (parallel and serial passes; arm64: add `-Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH -Xcc -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH`) |
| Core DLL | `swift build --product BeepbarCore` (release: `-c release`) |
| C ABI contract | `python windows/headless-smoke/run.py` |
| Windows app (once it exists) | `dotnet build windows/app/BeepBar.sln -p:Platform=x64`, `dotnet test windows/app/BeepBar.sln --filter <Class>` |
| Release packaging | see [windows/release/README.md](windows/release/README.md) |

CI: `.github/workflows/windows-core.yml` (Windows x64 and arm64 Core, C ABI smoke; replicate locally with `./scripts/ci-local.ps1`). What runs where, local replication on Mac and Windows, the opt-in pre-push hook and troubleshooting: [docs/ci.md](docs/ci.md). The `windows` branch must keep it green; a PR into `windows` waits for it.

## Releases

Tests run once, on `dev`: every push to `dev` runs the full gate (`.github/workflows/gate.yml`: the macOS release gate and the Windows Core and app tests on x64 and arm64), and a newer push cancels the older run. A green gate on the `dev` head is the condition to release: the `dev` → `main` PR (`Test`) and the push to `main` only check that the files passed it, and stop otherwise; neither runs tests. The release is compiled once, on that PR when it is not a draft; the push to `main` only signs and publishes those files (#956). A production-path push to `main` (either app) publishes one release `v<version>` with the macOS DMG and both Windows installers, public only when all are built; macOS and Windows installs update from it. Integrate `dev` → `main` with a merge commit only for an authorized release. A hotfix goes through `dev` too (its gate is the only one `main` accepts): merge it into `dev`, wait for the green gate, then into `main`. Keep `main` without changes that `dev` lacks, or the trees differ and the release stops. Authorizing the merge into `main` authorizes both platforms (#945). `CHANGELOG.md` needs a new dated section for every release, `CHANGELOG-windows.md` only when Windows changed. The one exception to "`dev` never publishes" are Windows test builds (#475): a push to `dev` that changes what goes into the Windows package publishes a `windows-dev-v*` prerelease by itself, read only by installed test builds. A merge into `dev` that touches those paths therefore ships to testers. See [release instructions](windows/release/README.md).

Record user-visible changes under `## Unreleased` in [CHANGELOG.md](CHANGELOG.md). At release, move them under a dated heading with `### Release highlights`, leave `## Unreleased` empty and clear the unreleased markers in the sync contract. Describe any first-launch migration or action. CI assigns the version.
