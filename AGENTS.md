# BeepBar development

Read the local, ignored `AGENTS.override.md` if present. Start from current `dev` and check for overlapping work. Open the relevant GitHub issue when one exists. Keep decisions and handoff status in the issue or PR, with a link between them. The PR records the change, how it was verified and any material limits.

Use a descriptive branch and target `dev` explicitly. A dependent PR can target its predecessor until it merges. Close issues the merged PR fully resolves. Commit, push, open or merge a PR, install a beta, or release only with the user's authorization. Use short English commit messages and PR descriptions. An agent may sign its commits with a `Co-Authored-By` trailer (and PR descriptions with its session link when the harness provides one); use the exact trailer given in `AGENTS.override.md` or by the harness.

## Verification

- During development use the smallest check that can catch the regression. For bugs, reproduce the failure on the old behavior when practical. Reuse existing tests and fixtures.
- Changes to sync, local files, recovery, persisted data, account isolation, AppKit isolation or quit need a regression check and independent review. Use fault injection when a data-safety guarantee cannot otherwise be exercised. Run destructive fixtures in a disposable checkout. Also run `bash scripts/quit-probe.sh` for quit-path changes.
- Clones without a hook wrapper can enable the repository hooks with `git config --local core.hooksPath .githooks`. Existing wrappers should delegate to `.githooks/pre-push` and `.githooks/reference-transaction`. Start merges from a clean checkout.
- Merge into `dev` locally. Before Git updates `dev`, the installed hook runs the full Swift suite with `bash scripts/verify.sh --development` against the merge candidate. A failing suite leaves `dev` at its previous commit. Git may leave changes staged. Development pushes get a diff check. Pushes to `main` and tags use the full local release gate.
- Run a build or platform check earlier when it can catch a specific risk. PRs into `dev` that trigger Windows Core wait for the Windows x64 result. The `dev` → `main` release PR waits for the full macOS and Linux CI. Local checks use synthetic data. Launching the normal app build would share the installed app's state.
- Treat a failed check as evidence to investigate. Record unverified behavior and the reason in the PR.

## Invariants

- Preserve three-way sync, local edits, path containment, atomic changes, journaling and recovery. Overwriting local changes requires the user's choice. Preserve stored-data compatibility for users who skip releases. Verify rollback when it depends on a migration. Scope state and caches to the account, site and root, and discard stale async results.
- AppKit menu callbacks stay `nonisolated`, read `menuBarSnapshot` and use `Task { @MainActor in … }` for actions. Keep the hop and update the snapshot when its inputs change. The menu quit drains pending work before calling `NSApp.terminate`. Keep `prepareForTermination` cheap and synchronous so AppKit's nested termination loop cannot deadlock the main actor.
- Use `tr` for user-facing strings, `englishCount` for English plurals and `BilingualText` for app-layer messages displayed later. New menu text belongs in `MenuBarSnapshot`. Keep stored failure formats compatible. Tests leave the process-global `AppLanguage.current` alone.
- Register new app source files in the Xcode project. SwiftPM picks up Core sources. Comment invariants and surprising choices where future edits could break them.

## Writing tests

- No real-time waits. A test waits for a condition: a gate or continuation it controls, or an injected `Sleeper` that records the request and is released by the test. Never `Task.sleep`, `Thread.sleep`, `asyncAfter` or a fixed `RunLoop.run(until:)` to "let something happen"; to check that nothing happened, drain the queue deterministically. `scripts/check-test-waits.sh` (run by `verify.sh`) fails when a test file gains a wait beyond `scripts/test-waits-allowlist.txt`; lower the count when you remove one.
- Production code that waits (timeouts, retries, debounce, animation delays) takes the delay or a `sleep` closure as a parameter with the real wait as its default, as `RecordingPlayerController` does. Tests pass milliseconds or a controlled sleeper.
- Keep logic tests off the main actor and out of windows: test the model or state object. Core suites run in parallel (Swift Testing's default); serialize only what cannot overlap: tests that host a window, a web view or the global UI probes (`ProbeHostedUI`), and the loopback metadata suite.
- Prefer polling-free waiting: `await` the thing itself. If a poll is unavoidable, poll with a short step (1-2 ms) and a deadline, and record an issue on timeout.

```swift
// Production: the delay is a parameter.
init(retryDelay: Duration = .seconds(2), sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { ... }
// Test: no clock involved.
let sleeper = TestSleeper()
let model = Model(sleep: sleeper.sleep)
await sleeper.waitForRequest()      // the model asked to wait 2 s
sleeper.release()                   // let it continue
```

## References by task

- Sync, conflicts, recovery and folder behavior: [Sync contract](docs/sync-behavior.en.md). Update it when behavior changes and mark changes as unreleased until publication.
- Performance: [product goals, budgets and past decisions](docs/performance-plan.md) and [benchmark commands](docs/benchmarks.md). Windows Core: [C API](docs/windows-c-api.md). Linux Core: `bash scripts/linux-core-tests.sh` on Linux.
- Keep private inputs and real account data outside shared evidence.

## Releases

A production-path push to `main` publishes a Sparkle release. Integrate `dev` → `main` with a merge commit only for an authorized release. For an authorized hotfix from `main`, verify the full gate and merge `main` back into `dev` after release. Windows publication also requires authorization and a commit already on `main`. See [Windows release instructions](windows/release/README.md).

Record user-visible changes under `## Unreleased` in [CHANGELOG.md](CHANGELOG.md). At release, move them under a dated heading with `### Release highlights`, leave `## Unreleased` empty and clear the unreleased markers in the sync contract. Describe any first-launch migration or action. CI assigns the version.
