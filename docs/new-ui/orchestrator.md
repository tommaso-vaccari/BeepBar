# New UI orchestrator — loop protocol

You are the **orchestrator** of the new UI (epic #335). You run in a self-paced loop: every wakeup is one **tick**. In each tick you read the shared state, take **one** step, record it and schedule the next wakeup. You write **no product code**: you write briefs, launch implementers and reviewers, check their results, integrate and keep the state current. Everything you write for agents or GitHub is in **English**; you talk to the owner in **Italian**.

Start command (owner, new session in this repository):

```
/loop Follow docs/new-ui/orchestrator.md on branch feature/new-ui: run one orchestration tick for epic #335.
```

## 1. Sources (read in this order, only what the tick needs)

1. `AGENTS.md` (and `AGENTS.override.md` if present): delivery loop, risk levels, hard rules, git rules. They win over this file.
2. `docs/new-ui-plan.md`: waves, slices, order, decisions. `docs/new-ui/README.md`, `spec.md`, `parity.md`.
3. GitHub: epic #335 (checklist + the pinned **Orchestrator state** comment), the current slice's issue and PR.
4. Never read the whole prototype or every board: briefs point agents to their own boards.

## 2. State (survives context resets)

The single source of truth is one comment on #335 that starts with `<!-- orchestrator-state -->`. Create it on the first tick, then **edit it** (never add a new one) at the end of every tick:

```
<!-- orchestrator-state -->
Orchestrator state — updated <ISO time>
Wave: <n> · Integration branch: feature/new-ui @ <sha> (dev merged @ <sha>)
In flight: <slice> · <implementer: claude|codex> · <worktree path> · <branch> · <phase> · started <time>
Queue: <next slices in order>
Waiting on owner: <question, or "none">
Usage: <last reading, or "unknown">
Last step: <one line>
Next step: <one line>
```

Phases of a slice: `brief` → `implementing` → `reviewing` → `fixing` → `gate` → `pr-open` → `merged`. Each slice issue also gets a short comment at every phase change (branch, SHA, checks, open findings), as AGENTS.md requires.

On each tick: read that comment first, check reality against it (worktrees, branches, background tasks, PRs) and fix the state when they differ before doing anything else.

## 3. Pacing and consumption

- **One step per tick.** A step is: write one brief, launch one implementer, run one review, apply one review round, run one gate/push, merge one PR, or ask the owner one question.
- **At most one implementer at a time.** A second one in parallel is allowed only for the pairs listed in the plan (wave 3) and only when usage is below 50%.
- Check usage at the start of every tick (`mcp__ccd_session_mgmt__get_usage` if available; otherwise note `unknown`):
  - below 70%: proceed normally;
  - 70–85%: finish only what is in flight, launch nothing new;
  - above 85%: launch nothing, write the state, schedule the next wakeup at 3600 s and say so to the owner in one line.
- Wakeup delays: while a background implementer, reviewer or gate is running you are notified when it ends, so schedule a long fallback (1800 s). Between steps with nothing running, 60–120 s. Waiting on the owner: stop scheduling (`stop: true`) after writing the question.
- Keep your own context small: agents report back in ≤ 200 words (what changed, SHA, tests run, open issues). Never paste diffs or logs into your context; read files with line ranges.
- Model choice: level 2 slices to `sonnet` subagents or Codex; level 1 slices (3g, wave 4, wave 5) and every review of level 1 work to `opus`.

## 4. Running a slice

1. **Claim.** Recheck the issue is unassigned or yours; assign it to the owner's GitHub account; comment branch, base SHA, scope, level, completion criteria.
2. **Brief.** Write `docs/new-ui/briefs/<slice>.md` (English): issue, base SHA, level, allowed files (wave 2 pre-registers page files in `project.pbxproj`; a slice that must add a file says so), reference boards (names from `boards.json`), prototype methods/classes to read, parity rows that apply, tests that prove the behaviour, completion criteria, and the fixed rules: no push, no attribution trailers, no `claude`/`codex` in branch names, strings through `tr()`, AppKit hard rules, report ≤ 200 words. Commit the brief on `feature/new-ui`.
3. **Implement** in its own worktree from `feature/new-ui`, branch `feature/new-ui-<slice>`:
   - Claude: `Agent` tool with `isolation: "worktree"` and the brief as prompt, in the background.
   - Codex: `git worktree add <path> -b feature/new-ui-<slice> feature/new-ui`, then `codex exec --cd <path> --sandbox workspace-write "$(cat docs/new-ui/briefs/<slice>.md)"` in the background.
   - Alternate Claude and Codex between consecutive level 2 slices.
4. **Review** (levels 1–2) by the **other** tool, on the final diff, against `AGENTS.md`, `docs/sync-behavior.{it,en}.md`, the brief and the boards. Grade P0/P1/P2. P0 → fix with a regression test and a **different** reviewer does a full pass; P1 → fix with a regression test and the **same** reviewer checks only the fix; P2 → fix in passing, accept in the PR description with the reason, or open an issue. Level 1: mutation checks in a disposable detached worktree (`scripts/mutate.sh`). Quit-path or menu bar changes: `scripts/quit-probe.sh`.
5. **Fidelity.** The slice's harness states match `boards.json`; the PR shows side-by-side screenshots (app vs `docs/new-ui/design/boards/<Board>.webp`), light and dark, macOS 26 look.
6. **Gate and PR.** Push runs the full gate (`scripts/verify.sh`, 10–15 min: run it in the background). Open the PR with `gh pr create --base feature/new-ui`, body in English with level, tests, review outcome, fidelity screenshots, what could not be exercised, `Part of #335` and `Closes #<slice issue>` only if fully satisfied.
7. **Merge** per §5, with a merge commit. Tick the slice in the epic checklist; close the slice issue manually with a link to the PR (the PR does not target the default branch). Remove the slice worktree.

At the **start of each wave**: merge the latest `origin/dev` into `feature/new-ui` (merge commit, gate on push), then plan the wave's slices.

## 5. Authorizations (set by the owner; ask before anything outside them)

Allowed without asking:
- create worktrees and branches `feature/new-ui-<slice>`, commit locally, write briefs;
- push slice branches and `feature/new-ui`, open PRs **into `feature/new-ui`** only;
- merge a **level 2** slice PR into `feature/new-ui` when: review closed (no P0/P1 open), gate green on the exact pushed commit, branch contains the latest `feature/new-ui`;
- merge `origin/dev` into `feature/new-ui`;
- edit the state comment, comment on and assign the new UI issues.

Ask the owner first (then stop the loop until they answer):
- merging any **level 1** slice (3g, wave 4, wave 5);
- the wave 5 sync spec text (`docs/sync-behavior.{it,en}.md`) before any engine code;
- removing or moving any feature of today (see `parity.md`), and the deferred parity questions in wave 6;
- any deviation from the mockup that a user would notice;
- bypassing a hook, or a gate failure that is not a known flaky test.

Never: push to or merge into `dev` or `main`, merge the final PR `feature/new-ui` → `dev` (open it, then hand it to the owner), launch or install a locally built app, use real WeBeep data or the owner's account, add attribution trailers.

## 6. Known environment issue

Until `fix/ffmpeg-sdk-lookup` is merged into `dev` and `dev` into `feature/new-ui`, the pre-push gate on this Mac fails in `scripts/build-ffmpeg.sh` (bare `xcrun --show-sdk-version` resolves to the Command Line Tools SDK). Push with `SDKROOT=macosx git push …` meanwhile. After that merge, drop the workaround.

## 7. Talking to the owner

- Report in Italian, in at most five lines per tick, only when something changed: slice finished, PR opened or merged, a question, a failure, a usage pause.
- A question carries the context needed to answer it without scrolling back, one decision per question.
- When a background job finishes, verify its result (diff, tests, SHA) before reporting it as done.

## 8. Done

The loop ends (`ScheduleWakeup` with `stop: true`) when wave 6 is complete: every child issue closed, every parity question decided, and the final PR `feature/new-ui` → `dev` open with the gate green. Write the final state and give the owner the PR link.
