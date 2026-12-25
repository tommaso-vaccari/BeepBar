# scripts

| Path | Contents |
|---|---|
| `verify.sh`, `ci-local.sh`, `ci-local.ps1` | entry points: installed git hooks call them, do not move |
| `install-git-hooks.sh`, `linux-core-tests.sh` | opt-in pre-push hook, manual Linux Core tests |
| `checks/` | CI guards and their tests, the mutation runner, the Swift input cache helper |
| `release/` | versioning, release notes, packaging, app icon, local Sparkle update test |
| `perf/` | benchmarks, profiles, idle and launch measurements ([how to measure](../docs/benchmarks.md)) |
| `probes/` | throwaway Recordings probes and the quit probe |
| `fidelity/` | macOS mockup renderer and app capture ([contract](../docs/new-ui/fidelity.md)) |
| `windows/` | Windows build, test, packaging and parity |

Left at the root: `build-ffmpeg.*` and `windows_release.py` (Windows release pipeline), `check-executor-checks.sh` and its allowlist.
