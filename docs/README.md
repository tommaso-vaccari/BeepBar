# Documentation index

One topic, one document. Open the line that matches your task. Plans, task notes and screenshots live in GitHub issues and pull requests, not here.

## User-facing

| Document | Answers |
|---|---|
| [sync-behavior.en.md](sync-behavior.en.md) | what BeepBar does with files: sync, conflicts, recovery, folders, recordings (the contract) |
| [cli.md](cli.md) | `beepbar` terminal commands and their JSON |
| [privacy-notice.md](privacy-notice.md) | privacy notice, Italian and English (also bundled in the app) |

## Development

| Document | Answers |
|---|---|
| [AGENTS.md](../AGENTS.md) | rules for every contributor and agent |
| [ci.md](ci.md) | what CI runs where, how to replicate it, troubleshooting |
| [performance-plan.md](performance-plan.md) | product goals, performance budgets, past decisions |
| [benchmarks.md](benchmarks.md) | how to measure: Core, UI, launch, playback, profiles |
| [recordings-native-playback.md](recordings-native-playback.md) | how a lecture is resolved and played |
| [Sync oracle](../Tests/SyncOracle/README.md) | cross-platform sync scenarios |

## Windows

| Document | Answers |
|---|---|
| [windows-c-api.md](windows-c-api.md) | C ABI between the engine and the Windows app; schemas in [windows/contract/](windows/contract/) |
| [windows/ui-workflow.md](windows/ui-workflow.md) | steps to build or change a Windows screen |
| [windows/ui-harness-plan.md](windows/ui-harness-plan.md) | design of the Windows harness, hooks and test policy |
| [windows/README.md](../windows/README.md) | Windows build setup and commands |
| [windows/app/README.md](../windows/app/README.md) | the WinUI app |
| [windows/installer/README.md](../windows/installer/README.md) | the MSI installer |
| [windows/release/README.md](../windows/release/README.md) | Windows releases and updates |

## Design (macOS mockup)

| Document | Answers |
|---|---|
| [new-ui/README.md](new-ui/README.md) | the mockup files and the specifications written from them |

## Removed documents

The last commit with the redesign plan, briefs, screenshots, working notes, `sync-rules.*.md` and `ui-benchmarks.md` is [`e62d743d`](https://github.com/tommaso-vaccari/BeepBar/tree/e62d743d/docs).

Code comments citing `sync rules §n` use the numbers of [`sync-rules.en.md` at that commit](https://github.com/tommaso-vaccari/BeepBar/blob/e62d743d/docs/new-ui/sync-rules.en.md). The rules in force are in [sync-behavior.en.md](sync-behavior.en.md):

| `sync rules` | Now |
|---|---|
| §1, §1.1–1.3, §1.5 | [2.1 Renaming and moving](sync-behavior.en.md#21-renaming-and-moving-tracked-files) |
| §2, §2.1–2.4, §2.6 | [2.2 Trash and exclusion](sync-behavior.en.md#22-moving-tracked-files-to-the-trash-from-beepbar) |
| §3, §3.1–3.3 | [5.1 Layouts](sync-behavior.en.md#51-the-three-layouts-pr-364) |
| §1.4, §2.5, §3.4 (tables and journals), §4 (Windows notes), §5 (tests) | only in the old file; for the schema the code is the reference |
